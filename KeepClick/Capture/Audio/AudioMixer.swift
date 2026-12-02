import AVFoundation
import Foundation
import os

/// Fixed-capacity stereo Float32 ring buffer protected by `OSAllocatedUnfairLock` for real-time audio safety.
public final class StereoRingBuffer: Sendable {
    private struct State {
        var left: [Float]
        var right: [Float]
        var readIndex: Int = 0
        var writeIndex: Int = 0
        var availableFrames: Int = 0
        let capacity: Int
    }

    private let state: OSAllocatedUnfairLock<State>

    public init(capacityFrames: Int) {
        let cap = max(1024, capacityFrames)
        self.state = OSAllocatedUnfairLock(
            initialState: State(
                left: Array(repeating: 0, count: cap),
                right: Array(repeating: 0, count: cap),
                capacity: cap
            )
        )
    }

    public var availableFrames: Int {
        state.withLock { $0.availableFrames }
    }

    public func reset() {
        state.withLock { s in
            s.readIndex = 0
            s.writeIndex = 0
            s.availableFrames = 0
        }
    }

    public func write(left: UnsafePointer<Float>, right: UnsafePointer<Float>, frameCount: Int) {
        guard frameCount > 0 else { return }
        state.withLockUnchecked { s in
            let count = min(frameCount, s.capacity)
            let startOffset = frameCount - count

            // Drop oldest frames if incoming chunk exceeds free space (prevents unbounded drift)
            let overflow = (s.availableFrames + count) - s.capacity
            if overflow > 0 {
                s.readIndex = (s.readIndex + overflow) % s.capacity
                s.availableFrames -= overflow
            }

            for i in 0..<count {
                s.left[s.writeIndex] = left[startOffset + i]
                s.right[s.writeIndex] = right[startOffset + i]
                s.writeIndex = (s.writeIndex + 1) % s.capacity
            }
            s.availableFrames += count
        }
    }

    public func read(intoLeft outLeft: UnsafeMutablePointer<Float>, intoRight outRight: UnsafeMutablePointer<Float>, frameCount: Int) -> Int {
        guard frameCount > 0 else { return 0 }
        return state.withLockUnchecked { s in
            let toRead = min(frameCount, s.availableFrames)
            for i in 0..<toRead {
                outLeft[i] = s.left[s.readIndex]
                outRight[i] = s.right[s.readIndex]
                s.readIndex = (s.readIndex + 1) % s.capacity
            }
            if toRead < frameCount {
                for i in toRead..<frameCount {
                    outLeft[i] = 0
                    outRight[i] = 0
                }
            }
            s.availableFrames -= toRead
            return toRead
        }
    }
}

/// Synchronizes and mixes microphone and system audio streams into canonical 48 kHz Stereo Float32 buffers.
public final class AudioMixer: Sendable {
    public let sampleRate: Double
    public let channels: AVAudioChannelCount = 2
    public let format: AVAudioFormat

    private let micBuffer: StereoRingBuffer
    private let systemBuffer: StereoRingBuffer

    public init(sampleRate: Double = 48_000, bufferDurationSeconds: Double = 0.35) {
        self.sampleRate = sampleRate
        let capacity = Int(sampleRate * bufferDurationSeconds)
        self.micBuffer = StereoRingBuffer(capacityFrames: capacity)
        self.systemBuffer = StereoRingBuffer(capacityFrames: capacity)
        guard let fmt = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 2) else {
            fatalError("Failed to create canonical stereo AVAudioFormat")
        }
        self.format = fmt
    }

    public func reset() {
        micBuffer.reset()
        systemBuffer.reset()
    }

    public func pushMicrophone(buffer: AVAudioPCMBuffer) {
        push(buffer: buffer, into: micBuffer)
    }

    public func pushSystemAudio(buffer: AVAudioPCMBuffer) {
        push(buffer: buffer, into: systemBuffer)
    }

    public func pushMicrophoneSamples(left: [Float], right: [Float]) {
        let count = min(left.count, right.count)
        guard count > 0 else { return }
        left.withUnsafeBufferPointer { lPtr in
            right.withUnsafeBufferPointer { rPtr in
                if let lBase = lPtr.baseAddress, let rBase = rPtr.baseAddress {
                    micBuffer.write(left: lBase, right: rBase, frameCount: count)
                }
            }
        }
    }

    public func pushSystemSamples(left: [Float], right: [Float]) {
        let count = min(left.count, right.count)
        guard count > 0 else { return }
        left.withUnsafeBufferPointer { lPtr in
            right.withUnsafeBufferPointer { rPtr in
                if let lBase = lPtr.baseAddress, let rBase = rPtr.baseAddress {
                    systemBuffer.write(left: lBase, right: rBase, frameCount: count)
                }
            }
        }
    }

    public func renderMixedBuffer(
        frameCount: AVAudioFrameCount,
        includeMicrophone: Bool,
        includeSystemAudio: Bool
    ) -> AVAudioPCMBuffer? {
        guard let outBuffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frameCount),
              let channelData = outBuffer.floatChannelData else {
            return nil
        }
        outBuffer.frameLength = frameCount
        let count = Int(frameCount)
        let outLeft = channelData[0]
        let outRight = channelData[1]

        var micL = Array<Float>(repeating: 0, count: count)
        var micR = Array<Float>(repeating: 0, count: count)
        var sysL = Array<Float>(repeating: 0, count: count)
        var sysR = Array<Float>(repeating: 0, count: count)

        if includeMicrophone {
            _ = micBuffer.read(intoLeft: &micL, intoRight: &micR, frameCount: count)
        }
        if includeSystemAudio {
            _ = systemBuffer.read(intoLeft: &sysL, intoRight: &sysR, frameCount: count)
        }

        for i in 0..<count {
            let sumL = micL[i] + sysL[i]
            let sumR = micR[i] + sysR[i]
            outLeft[i] = Self.softLimit(sumL)
            outRight[i] = Self.softLimit(sumR)
        }

        return outBuffer
    }

    /// Transparent below ±0.85, smooth soft-knee limiting above ±0.85 so simultaneous speech never clips harshly.
    @inline(__always)
    public static func softLimit(_ sample: Float) -> Float {
        let threshold: Float = 0.85
        let absVal = abs(sample)
        if absVal <= threshold {
            return sample
        }
        let sign: Float = sample >= 0 ? 1.0 : -1.0
        let excess = absVal - threshold
        let compressed = threshold + (1.0 - threshold) * tanh(excess / (1.0 - threshold))
        return sign * min(1.0, compressed)
    }

    private func push(buffer: AVAudioPCMBuffer, into ring: StereoRingBuffer) {
        let frames = Int(buffer.frameLength)
        guard frames > 0, let channelData = buffer.floatChannelData else { return }
        let leftPtr = channelData[0]
        let rightPtr = buffer.format.channelCount > 1 ? channelData[1] : channelData[0]
        ring.write(left: leftPtr, right: rightPtr, frameCount: frames)
    }
}

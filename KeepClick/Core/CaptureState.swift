import Foundation

/// Independent recording state following the spec state diagram:
/// Idle -> Starting -> Recording -> Stopping -> Idle
/// {Starting, Recording, Stopping} -> Error -> Idle
public enum CaptureState: Equatable, Sendable {
    case idle
    case starting
    case recording(startedAt: Date, fileURL: URL)
    case stopping
    case error(CaptureError)

    public var isRecording: Bool {
        if case .recording = self { return true }
        return false
    }

    public var isBusy: Bool {
        switch self {
        case .starting, .stopping:
            return true
        case .idle, .recording, .error:
            return false
        }
    }

    public var activeStartedAt: Date? {
        if case .recording(let startedAt, _) = self {
            return startedAt
        }
        return nil
    }

    public var activeFileURL: URL? {
        if case .recording(_, let url) = self {
            return url
        }
        return nil
    }

    public var label: String {
        switch self {
        case .idle: return "Idle"
        case .starting: return "Starting"
        case .recording: return "Recording"
        case .stopping: return "Stopping"
        case .error: return "Error"
        }
    }
}

public struct CaptureStateMachine: Sendable {
    public private(set) var state: CaptureState = .idle

    public init(initialState: CaptureState = .idle) {
        self.state = initialState
    }

    public mutating func beginStarting() throws {
        // Recover from Error -> Idle automatically before starting a fresh attempt
        if case .error = state {
            state = .idle
        }
        guard state == .idle else {
            if state.isBusy {
                throw CaptureError.busyTransitioning
            }
            throw CaptureError.invalidStateTransition(from: state.label, to: "Starting")
        }
        state = .starting
    }

    public mutating func didStartRecording(at date: Date = Date(), fileURL: URL) throws {
        guard state == .starting else {
            throw CaptureError.invalidStateTransition(from: state.label, to: "Recording")
        }
        state = .recording(startedAt: date, fileURL: fileURL)
    }

    public mutating func beginStopping() throws {
        guard case .recording = state else {
            if state.isBusy {
                throw CaptureError.busyTransitioning
            }
            throw CaptureError.invalidStateTransition(from: state.label, to: "Stopping")
        }
        state = .stopping
    }

    public mutating func didStop() throws {
        guard state == .stopping else {
            throw CaptureError.invalidStateTransition(from: state.label, to: "Idle")
        }
        state = .idle
    }

    public mutating func fail(with error: CaptureError) {
        switch state {
        case .starting, .recording, .stopping:
            state = .error(error)
        case .idle, .error:
            state = .error(error)
        }
    }

    public mutating func resetErrorToIdle() {
        if case .error = state {
            state = .idle
        }
    }
}

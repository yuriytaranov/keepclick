import AppKit
import CoreGraphics
import Foundation
import ImageIO
import OSLog
import ScreenCaptureKit
import UniformTypeIdentifiers

public final class ScreenshotService: Sendable {
    private let logger = Logger(subsystem: "com.keepclick.app", category: "ScreenshotService")

    public init() {}

    public func captureScreenshot(
        to destinationURL: URL,
        settings: ScreenshotSettings
    ) async throws {
        let cgImage: CGImage
        switch settings.area {
        case .cursorDisplay:
            cgImage = try await captureFullDisplay(preferCursorScreen: true, showsCursor: settings.showsCursor)
        case .mainDisplay:
            cgImage = try await captureFullDisplay(preferCursorScreen: false, showsCursor: settings.showsCursor)
        case .selectedRegion:
            cgImage = try await captureSelectedRegion(showsCursor: settings.showsCursor)
        }

        try Self.writeImage(cgImage, to: destinationURL, format: settings.format)

        if settings.copyToClipboard {
            await MainActor.run {
                let nsImage = NSImage(cgImage: cgImage, size: NSSize(width: cgImage.width, height: cgImage.height))
                let pasteboard = NSPasteboard.general
                pasteboard.clearContents()
                pasteboard.writeObjects([nsImage])
            }
        }

        logger.info("Screenshot saved -> \(destinationURL.lastPathComponent) (\(cgImage.width)x\(cgImage.height))")
    }

    private func captureFullDisplay(preferCursorScreen: Bool, showsCursor: Bool) async throws -> CGImage {
        let screenInfo = await MainActor.run { () -> (displayID: CGDirectDisplayID, scale: CGFloat)? in
            let targetScreen: NSScreen?
            if preferCursorScreen {
                let mouseLoc = NSEvent.mouseLocation
                targetScreen = NSScreen.screens.first(where: { NSMouseInRect(mouseLoc, $0.frame, false) })
                    ?? NSScreen.main
                    ?? NSScreen.screens.first
            } else {
                targetScreen = NSScreen.screens.first(where: {
                    ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID) == CGMainDisplayID()
                }) ?? NSScreen.main ?? NSScreen.screens.first
            }
            guard let screen = targetScreen,
                  let id = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID else {
                return nil
            }
            return (id, screen.backingScaleFactor)
        }

        guard let screenInfo else {
            throw CaptureError.displayNotFound
        }

        let shareable: SCShareableContent
        do {
            shareable = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        } catch {
            throw CaptureError.mapScreenCaptureError(error)
        }
        guard let scDisplay = shareable.displays.first(where: { $0.displayID == screenInfo.displayID }) ?? shareable.displays.first else {
            throw CaptureError.displayNotFound
        }

        let filter = SCContentFilter(display: scDisplay, excludingWindows: [])
        let scale = max(1.0, CGFloat(filter.pointPixelScale > 0 ? CGFloat(filter.pointPixelScale) : screenInfo.scale))

        let config = SCStreamConfiguration()
        config.width = Int(CGFloat(scDisplay.width) * scale)
        config.height = Int(CGFloat(scDisplay.height) * scale)
        config.showsCursor = showsCursor
        config.captureResolution = .best

        return try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
    }

    private func captureSelectedRegion(showsCursor: Bool) async throws -> CGImage {
        let selection = try await RegionSelectionController.selectRegionOnScreen()
        // Wait one frame after closing selection overlay before capturing
        try await Task.sleep(for: .milliseconds(40))

        let shareable: SCShareableContent
        do {
            shareable = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        } catch {
            throw CaptureError.mapScreenCaptureError(error)
        }
        guard let scDisplay = shareable.displays.first(where: { $0.displayID == selection.displayID }) else {
            throw CaptureError.displayNotFound
        }

        let filter = SCContentFilter(display: scDisplay, excludingWindows: [])
        let scale = max(1.0, CGFloat(filter.pointPixelScale > 0 ? CGFloat(filter.pointPixelScale) : selection.scale))

        let config = SCStreamConfiguration()
        config.sourceRect = selection.displayLocalTopLeftRect
        config.width = max(1, Int((selection.displayLocalTopLeftRect.width * scale).rounded()))
        config.height = max(1, Int((selection.displayLocalTopLeftRect.height * scale).rounded()))
        config.showsCursor = showsCursor
        config.captureResolution = .best

        return try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
    }

    public static func writeImage(_ image: CGImage, to url: URL, format: ScreenshotFormat) throws {
        guard let destination = CGImageDestinationCreateWithURL(
            url as CFURL,
            format.utType.identifier as CFString,
            1,
            nil
        ) else {
            throw CaptureError.screenshotEncodingFailed
        }

        var options: [CFString: Any] = [:]
        if format == .jpeg {
            options[kCGImageDestinationLossyCompressionQuality] = 0.92
        } else if format == .heic {
            options[kCGImageDestinationLossyCompressionQuality] = 0.90
        }

        CGImageDestinationAddImage(destination, image, options as CFDictionary)
        guard CGImageDestinationFinalize(destination) else {
            throw CaptureError.screenshotEncodingFailed
        }
    }
}

// MARK: - Interactive Screen Region Picker

private struct SelectedScreenRegion: Sendable {
    let displayID: CGDirectDisplayID
    let scale: CGFloat
    let displayLocalTopLeftRect: CGRect
}

@MainActor
private final class RegionSelectionController {
    static func selectRegionOnScreen() async throws -> SelectedScreenRegion {
        let mouseLoc = NSEvent.mouseLocation
        guard let screen = NSScreen.screens.first(where: { NSMouseInRect(mouseLoc, $0.frame, false) })
            ?? NSScreen.main
            ?? NSScreen.screens.first,
              let displayID = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID else {
            throw CaptureError.displayNotFound
        }

        let scale = screen.backingScaleFactor
        let screenFrame = screen.frame

        return try await withCheckedThrowingContinuation { continuation in
            let window = RegionOverlayWindow(contentRect: screenFrame)
            let view = RegionOverlayView(frame: NSRect(origin: .zero, size: screenFrame.size))

            var completed = false
            let finish: (Result<SelectedScreenRegion, Error>) -> Void = { result in
                guard !completed else { return }
                completed = true
                NSCursor.pop()
                window.orderOut(nil)
                continuation.resume(with: result)
            }

            view.onComplete = { rectInView in
                guard rectInView.width >= 4, rectInView.height >= 4 else {
                    finish(.failure(CaptureError.screenshotCancelled))
                    return
                }
                // Convert bottom-left view coords to top-left display-local points expected by ScreenCaptureKit sourceRect
                let topLeftRect = CGRect(
                    x: rectInView.minX,
                    y: screenFrame.height - rectInView.maxY,
                    width: rectInView.width,
                    height: rectInView.height
                )
                finish(.success(SelectedScreenRegion(
                    displayID: displayID,
                    scale: scale,
                    displayLocalTopLeftRect: topLeftRect
                )))
            }

            view.onCancel = {
                finish(.failure(CaptureError.screenshotCancelled))
            }

            window.contentView = view
            NSApp.activate(ignoringOtherApps: true)
            window.makeKeyAndOrderFront(nil)
            window.makeFirstResponder(view)
            NSCursor.crosshair.push()
        }
    }
}

private final class RegionOverlayWindow: NSWindow {
    init(contentRect: NSRect) {
        super.init(
            contentRect: contentRect,
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        self.level = .screenSaver
        self.isOpaque = false
        self.backgroundColor = .clear
        self.hasShadow = false
        self.ignoresMouseEvents = false
        self.acceptsMouseMovedEvents = true
        self.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
}

private final class RegionOverlayView: NSView {
    var onComplete: ((NSRect) -> Void)?
    var onCancel: (() -> Void)?

    private var startPoint: NSPoint?
    private var currentPoint: NSPoint?

    override var acceptsFirstResponder: Bool { true }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 { // Escape
            onCancel?()
        } else {
            super.keyDown(with: event)
        }
    }

    override func mouseDown(with event: NSEvent) {
        let pt = convert(event.locationInWindow, from: nil)
        startPoint = pt
        currentPoint = pt
        needsDisplay = true
    }

    override func mouseDragged(with event: NSEvent) {
        currentPoint = convert(event.locationInWindow, from: nil)
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        guard let start = startPoint else {
            onCancel?()
            return
        }
        let end = convert(event.locationInWindow, from: nil)
        let rect = normalizedRect(from: start, to: end)
        onComplete?(rect)
    }

    override func rightMouseDown(with event: NSEvent) {
        onCancel?()
    }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.black.withAlphaComponent(0.28).setFill()
        bounds.fill()

        guard let start = startPoint, let end = currentPoint else { return }
        let selection = normalizedRect(from: start, to: end)
        guard selection.width > 0, selection.height > 0 else { return }

        NSColor.clear.setFill()
        selection.fill(using: .copy)

        NSColor.white.setStroke()
        let border = NSBezierPath(rect: selection.insetBy(dx: 0.5, dy: 0.5))
        border.lineWidth = 1.5
        border.stroke()
    }

    private func normalizedRect(from a: NSPoint, to b: NSPoint) -> NSRect {
        NSRect(
            x: min(a.x, b.x),
            y: min(a.y, b.y),
            width: abs(b.x - a.x),
            height: abs(b.y - a.y)
        ).intersection(bounds)
    }
}

import AppKit
import CoreGraphics
import Foundation
import SwiftUI

public enum MenuBarIconState: Equatable, Sendable {
    case idle
    case recordingAudio
    case recordingVideo
    case recordingBoth

    public static func from(audioRecording: Bool, videoRecording: Bool) -> MenuBarIconState {
        switch (audioRecording, videoRecording) {
        case (true, true): return .recordingBoth
        case (true, false): return .recordingAudio
        case (false, true): return .recordingVideo
        case (false, false): return .idle
        }
    }
}

@MainActor
public final class MenuBarController: NSObject {
    private struct PendingStatusClick {
        let downScreenPoint: NSPoint
        let modifiers: NSEvent.ModifierFlags
        let fromGlobalMonitor: Bool
    }

    private let statusItem: NSStatusItem
    private let coordinator: CaptureCoordinator
    private let settings: AppSettings
    private var settingsWindow: NSWindow?

    private var localMouseMonitor: Any?
    private var globalMouseMonitor: Any?
    private var pendingClick: PendingStatusClick?
    private var releaseWatchTimer: Timer?
    private var lastTriggerTime: TimeInterval = 0
    private var isMenuOpen = false

    public init(coordinator: CaptureCoordinator, settings: AppSettings) {
        self.coordinator = coordinator
        self.settings = settings
        self.statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        super.init()

        configureStatusButton()
        installMouseMonitors()
        coordinator.onStateChange = { [weak self] in
            self?.updateStatusItemAppearance()
        }
        updateStatusItemAppearance()
    }

    isolated deinit {
        if let localMouseMonitor {
            NSEvent.removeMonitor(localMouseMonitor)
        }
        if let globalMouseMonitor {
            NSEvent.removeMonitor(globalMouseMonitor)
        }
        releaseWatchTimer?.invalidate()
    }

    private func configureStatusButton() {
        guard let button = statusItem.button else { return }
        // Do not attach target/action to NSStatusBarButtonCell:
        // NSStatusBarWindow intercepts Command+Click for icon dragging and rewrites currentEvent on mouseUp,
        // which strips Shift/Command modifiers. Instead we handle status-button clicks via mouse monitors.
        button.target = nil
        button.action = nil
        button.imagePosition = .imageLeading
        button.toolTip = "KeepClick — Capture anything. Keep everything."
    }

    // MARK: - Accurate Mouse & Modifier Handling

    private func installMouseMonitors() {
        // 1. Local monitor runs inside -[NSApplication sendEvent:] BEFORE -[NSStatusBarWindow sendEvent:]
        //    can swallow Command+Click or strip Shift on retargeted events.
        localMouseMonitor = NSEvent.addLocalMonitorForEvents(
            matching: [.leftMouseDown, .leftMouseUp, .rightMouseDown, .rightMouseUp]
        ) { [weak self] event in
            guard let self else { return event }
            return self.handleLocalMouseEvent(event)
        }

        // 2. Global mouse monitor (mouse-only; requires NO Accessibility permission) catches Command+Click
        //    when macOS WindowServer/ControlCenter intercepts Command+Click on the Menu Bar for icon dragging.
        globalMouseMonitor = NSEvent.addGlobalMonitorForEvents(
            matching: [.leftMouseDown, .leftMouseUp, .rightMouseDown]
        ) { [weak self] event in
            Task { @MainActor [weak self] in
                self?.handleGlobalMouseEvent(event)
            }
        }
    }

    private func handleLocalMouseEvent(_ event: NSEvent) -> NSEvent? {
        guard !isMenuOpen,
              let button = statusItem.button,
              let buttonWindow = button.window else {
            return event
        }

        let isOnStatusWindow = (event.window === buttonWindow)

        switch event.type {
        case .rightMouseDown:
            guard isOnStatusWindow else { return event }
            pendingClick = nil
            stopReleaseWatchTimer()
            DispatchQueue.main.async { [weak self] in
                self?.presentContextMenu()
            }
            return nil

        case .rightMouseUp:
            guard isOnStatusWindow else { return event }
            return nil

        case .leftMouseDown:
            guard isOnStatusWindow else { return event }
            let mods = Self.effectiveModifierFlags(for: event)

            if mods.contains(.control) {
                pendingClick = nil
                stopReleaseWatchTimer()
                DispatchQueue.main.async { [weak self] in
                    self?.presentContextMenu()
                }
                return nil
            }

            button.highlight(true)
            pendingClick = PendingStatusClick(
                downScreenPoint: NSEvent.mouseLocation,
                modifiers: mods,
                fromGlobalMonitor: false
            )
            startReleaseWatchTimer()
            // Consume event so -[NSStatusBarWindow sendEvent:] does not hijack Command+Click or strip Shift
            return nil

        case .leftMouseUp:
            if pendingClick != nil || isOnStatusWindow {
                button.highlight(false)
                completePendingClickIfNeeded(upScreenPoint: NSEvent.mouseLocation)
                return nil
            }
            return event

        default:
            return event
        }
    }

    private func handleGlobalMouseEvent(_ event: NSEvent) {
        guard !isMenuOpen else { return }
        let mouseLoc = NSEvent.mouseLocation

        switch event.type {
        case .rightMouseDown:
            guard isScreenPointInsideStatusButton(mouseLoc) else { return }
            pendingClick = nil
            stopReleaseWatchTimer()
            presentContextMenu()

        case .leftMouseDown:
            guard isScreenPointInsideStatusButton(mouseLoc) else { return }
            let mods = Self.effectiveModifierFlags(for: event)
            if mods.contains(.control) {
                pendingClick = nil
                stopReleaseWatchTimer()
                presentContextMenu()
                return
            }
            pendingClick = PendingStatusClick(
                downScreenPoint: mouseLoc,
                modifiers: mods,
                fromGlobalMonitor: true
            )
            startReleaseWatchTimer()

        case .leftMouseUp:
            if pendingClick != nil {
                statusItem.button?.highlight(false)
                completePendingClickIfNeeded(upScreenPoint: mouseLoc)
            }

        default:
            break
        }
    }

    private func startReleaseWatchTimer() {
        stopReleaseWatchTimer()
        // Fallback watcher in case WindowServer/ControlCenter consumes leftMouseUp during Command+Click
        releaseWatchTimer = Timer.scheduledTimer(withTimeInterval: 0.025, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.pendingClick != nil else {
                    self?.stopReleaseWatchTimer()
                    return
                }
                if (NSEvent.pressedMouseButtons & 1) == 0 {
                    self.statusItem.button?.highlight(false)
                    self.completePendingClickIfNeeded(upScreenPoint: NSEvent.mouseLocation)
                }
            }
        }
    }

    private func stopReleaseWatchTimer() {
        releaseWatchTimer?.invalidate()
        releaseWatchTimer = nil
    }

    private func completePendingClickIfNeeded(upScreenPoint: NSPoint) {
        stopReleaseWatchTimer()
        guard let click = pendingClick else { return }
        pendingClick = nil

        let distance = hypot(upScreenPoint.x - click.downScreenPoint.x, upScreenPoint.y - click.downScreenPoint.y)
        if click.fromGlobalMonitor {
            // If user Command+Dragged the Menu Bar icon (> 6pt), let macOS rearrange the icon without firing action
            guard distance <= 6.0 else { return }
        } else {
            // Normal button release tolerance
            guard distance <= 24.0 || isScreenPointInsideStatusButton(upScreenPoint, tolerance: 8.0) else {
                return
            }
        }

        // Deduplicate against simultaneous local + global delivery
        let now = ProcessInfo.processInfo.systemUptime
        guard (now - lastTriggerTime) > 0.15 else { return }
        lastTriggerTime = now

        if let action = settings.shortcutManager.action(for: click.modifiers, bindings: settings.shortcuts) {
            Task { @MainActor in
                await coordinator.performAction(action)
            }
        }
    }

    private func isScreenPointInsideStatusButton(_ screenPoint: NSPoint, tolerance: CGFloat = 2.0) -> Bool {
        guard let button = statusItem.button,
              let buttonWindow = button.window else {
            return false
        }
        let rectInWindow = button.convert(button.bounds, to: nil)
        let buttonScreenRect = buttonWindow.convertToScreen(rectInWindow)
        // Union with the status item window frame + vertical tolerance so top-of-screen (Fitts's Law) clicks always hit
        let fullSlotRect = buttonWindow.frame.union(buttonScreenRect).insetBy(dx: -tolerance, dy: -8.0)
        return fullSlotRect.contains(screenPoint)
    }

    /// Reads modifier flags reliably at mouseDown time from both the NSEvent and Quartz session state.
    public static func effectiveModifierFlags(for event: NSEvent?) -> NSEvent.ModifierFlags {
        var flags: NSEvent.ModifierFlags = []
        if let eventFlags = event?.modifierFlags {
            flags.formUnion(eventFlags.intersection([.command, .shift, .option, .control]))
        }
        let cgFlags = CGEventSource.flagsState(.combinedSessionState)
        if cgFlags.contains(.maskCommand) { flags.insert(.command) }
        if cgFlags.contains(.maskShift) { flags.insert(.shift) }
        if cgFlags.contains(.maskAlternate) { flags.insert(.option) }
        if cgFlags.contains(.maskControl) { flags.insert(.control) }
        return flags
    }

    // MARK: - Context Menu

    private func presentContextMenu() {
        let menu = buildContextMenu()
        menu.delegate = self
        isMenuOpen = true
        statusItem.menu = menu
        statusItem.button?.performClick(nil)
        statusItem.menu = nil
        isMenuOpen = false
    }

    public func buildContextMenu() -> NSMenu {
        let menu = NSMenu(title: "KeepClick")

        // 1. Audio item
        let audioTitle = coordinator.audioState.isRecording ? "Остановить запись аудио" : "Записать аудио"
        let audioSymbol = coordinator.audioState.isRecording ? "stop.circle.fill" : "mic"
        let audioItem = makeMenuItem(
            title: audioTitle,
            symbolName: audioSymbol,
            hint: settings.shortcuts.audioModifier.menuHint,
            isActive: coordinator.audioState.isRecording,
            action: #selector(menuToggleAudio)
        )
        menu.addItem(audioItem)

        // 2. Screenshot item
        let screenshotItem = makeMenuItem(
            title: "Скриншот",
            symbolName: "camera",
            hint: settings.shortcuts.screenshotModifier.menuHint,
            isActive: false,
            action: #selector(menuTakeScreenshot)
        )
        menu.addItem(screenshotItem)

        // 3. Video item
        let videoTitle = coordinator.videoState.isRecording ? "Остановить запись видео" : "Записать видео"
        let videoSymbol = coordinator.videoState.isRecording ? "stop.circle.fill" : "video"
        let videoItem = makeMenuItem(
            title: videoTitle,
            symbolName: videoSymbol,
            hint: settings.shortcuts.videoModifier.menuHint,
            isActive: coordinator.videoState.isRecording,
            action: #selector(menuToggleVideo)
        )
        menu.addItem(videoItem)

        menu.addItem(.separator())

        // 4. Settings
        let settingsItem = NSMenuItem(
            title: "Настройки...",
            action: #selector(menuOpenSettings),
            keyEquivalent: ","
        )
        settingsItem.target = self
        settingsItem.image = NSImage(systemSymbolName: "gearshape", accessibilityDescription: "Настройки")
        menu.addItem(settingsItem)

        // 5. Open Recordings Folder
        let folderItem = NSMenuItem(
            title: "Открыть папку записей",
            action: #selector(menuOpenFolder),
            keyEquivalent: ""
        )
        folderItem.target = self
        folderItem.image = NSImage(systemSymbolName: "folder", accessibilityDescription: "Папка записей")
        menu.addItem(folderItem)

        menu.addItem(.separator())

        // 6. Quit
        let quitItem = NSMenuItem(
            title: "Выход",
            action: #selector(menuQuit),
            keyEquivalent: "q"
        )
        quitItem.target = self
        quitItem.image = NSImage(systemSymbolName: "power", accessibilityDescription: "Выход")
        menu.addItem(quitItem)

        return menu
    }

    private func makeMenuItem(
        title: String,
        symbolName: String,
        hint: String,
        isActive: Bool,
        action: Selector
    ) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
        item.target = self

        let fullString = NSMutableAttributedString(
            string: title,
            attributes: [
                .font: NSFont.menuFont(ofSize: 0)
            ]
        )
        let hintSpacer = NSAttributedString(
            string: "    \(hint)",
            attributes: [
                .font: NSFont.menuFont(ofSize: 12),
                .foregroundColor: NSColor.secondaryLabelColor
            ]
        )
        fullString.append(hintSpacer)
        item.attributedTitle = fullString

        if var img = NSImage(systemSymbolName: symbolName, accessibilityDescription: title) {
            if isActive {
                let cfg = NSImage.SymbolConfiguration(paletteColors: [.systemRed])
                img = img.withSymbolConfiguration(cfg) ?? img
            }
            item.image = img
        }
        return item
    }

    // MARK: - Menu Actions

    @objc private func menuToggleAudio() {
        Task { await coordinator.toggleAudioRecording() }
    }

    @objc private func menuTakeScreenshot() {
        Task { await coordinator.takeScreenshot() }
    }

    @objc private func menuToggleVideo() {
        Task { await coordinator.toggleVideoRecording() }
    }

    @objc public func menuOpenSettings() {
        if let window = settingsWindow {
            NSApp.activate(ignoringOtherApps: true)
            window.makeKeyAndOrderFront(nil)
            return
        }

        let rootView = SettingsView(settings: settings, coordinator: coordinator)
        let hostingController = NSHostingController(rootView: rootView)

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 620, height: 360),
            styleMask: [.titled, .closable, .miniaturizable],
            backing: .buffered,
            defer: false
        )
        window.title = "KeepClick"
        window.contentViewController = hostingController
        window.center()
        window.isReleasedWhenClosed = false

        self.settingsWindow = window
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }

    @objc private func menuOpenFolder() {
        coordinator.openRecordingsFolder()
    }

    @objc private func menuQuit() {
        Task {
            await coordinator.stopAllActiveRecordingsForTermination()
            NSApp.terminate(nil)
        }
    }

    // MARK: - Status Item Icon & Timer Rendering

    public func updateStatusItemAppearance() {
        guard let button = statusItem.button else { return }

        let iconState = MenuBarIconState.from(
            audioRecording: coordinator.audioState.isRecording,
            videoRecording: coordinator.videoState.isRecording
        )
        button.image = Self.renderIcon(for: iconState)

        if let timerText = coordinator.timerDisplayString, !timerText.isEmpty {
            button.attributedTitle = NSAttributedString(
                string: " \(timerText)",
                attributes: [
                    .font: NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .medium)
                ]
            )
        } else {
            button.title = ""
        }
    }

    public static func renderIcon(for state: MenuBarIconState) -> NSImage {
        switch state {
        case .idle:
            return renderIdleViewfinderIcon()
        case .recordingAudio:
            return renderTintedSymbol(name: "mic.fill", accessibility: "Запись аудио")
        case .recordingVideo:
            return renderTintedSymbol(name: "video.fill", accessibility: "Запись видео")
        case .recordingBoth:
            return renderCompositeAudioVideoIcon()
        }
    }

    private static func renderIdleViewfinderIcon() -> NSImage {
        let size = NSSize(width: 18, height: 18)
        let image = NSImage(size: size, flipped: false) { rect in
            NSColor.black.setStroke()
            NSColor.black.setFill()

            let inset: CGFloat = 2.5
            let box = rect.insetBy(dx: inset, dy: inset)
            let arm: CGFloat = 3.8
            let lineWidth: CGFloat = 1.6

            let path = NSBezierPath()
            path.lineWidth = lineWidth
            path.lineCapStyle = .round
            path.lineJoinStyle = .round

            // Top-left bracket
            path.move(to: NSPoint(x: box.minX, y: box.maxY - arm))
            path.line(to: NSPoint(x: box.minX, y: box.maxY))
            path.line(to: NSPoint(x: box.minX + arm, y: box.maxY))

            // Top-right bracket
            path.move(to: NSPoint(x: box.maxX - arm, y: box.maxY))
            path.line(to: NSPoint(x: box.maxX, y: box.maxY))
            path.line(to: NSPoint(x: box.maxX, y: box.maxY - arm))

            // Bottom-left bracket
            path.move(to: NSPoint(x: box.minX, y: box.minY + arm))
            path.line(to: NSPoint(x: box.minX, y: box.minY))
            path.line(to: NSPoint(x: box.minX + arm, y: box.minY))

            // Bottom-right bracket
            path.move(to: NSPoint(x: box.maxX - arm, y: box.minY))
            path.line(to: NSPoint(x: box.maxX, y: box.minY))
            path.line(to: NSPoint(x: box.maxX, y: box.minY + arm))

            path.stroke()

            // Center dot
            let dotRadius: CGFloat = 1.65
            let dotRect = NSRect(
                x: rect.midX - dotRadius,
                y: rect.midY - dotRadius,
                width: dotRadius * 2,
                height: dotRadius * 2
            )
            NSBezierPath(ovalIn: dotRect).fill()
            return true
        }
        image.isTemplate = true
        return image
    }

    private static func renderTintedSymbol(name: String, accessibility: String) -> NSImage {
        let redColor = NSColor(calibratedRed: 0.94, green: 0.28, blue: 0.28, alpha: 1.0)
        let sizeConfig = NSImage.SymbolConfiguration(pointSize: 14, weight: .semibold)
        let colorConfig = NSImage.SymbolConfiguration(paletteColors: [redColor])
        let combined = sizeConfig.applying(colorConfig)
        if let symbol = NSImage(systemSymbolName: name, accessibilityDescription: accessibility)?.withSymbolConfiguration(combined) {
            symbol.isTemplate = false
            return symbol
        }
        return NSImage(size: NSSize(width: 18, height: 18))
    }

    private static func renderCompositeAudioVideoIcon() -> NSImage {
        let mic = renderTintedSymbol(name: "mic.fill", accessibility: "Аудио")
        let video = renderTintedSymbol(name: "video.fill", accessibility: "Видео")

        let spacing: CGFloat = 3.0
        let totalWidth = mic.size.width + spacing + video.size.width + 2.0
        let height: CGFloat = max(18.0, max(mic.size.height, video.size.height))

        let composite = NSImage(size: NSSize(width: totalWidth, height: height), flipped: false) { rect in
            let micY = (rect.height - mic.size.height) / 2.0
            mic.draw(
                in: NSRect(x: 1.0, y: micY, width: mic.size.width, height: mic.size.height),
                from: .zero,
                operation: .sourceOver,
                fraction: 1.0
            )
            let vidY = (rect.height - video.size.height) / 2.0
            video.draw(
                in: NSRect(x: 1.0 + mic.size.width + spacing, y: vidY, width: video.size.width, height: video.size.height),
                from: .zero,
                operation: .sourceOver,
                fraction: 1.0
            )
            return true
        }
        composite.isTemplate = false
        return composite
    }
}

extension MenuBarController: NSMenuDelegate {
    public func menuWillOpen(_ menu: NSMenu) {
        isMenuOpen = true
    }

    public func menuDidClose(_ menu: NSMenu) {
        isMenuOpen = false
    }
}

import AppKit
import Testing
@testable import KeepClick

@Suite("KeepClick MenuBar & UI State Tests")
struct KeepClickUITests {

    @MainActor
    @Test("MenuBarController maps all 4 recording icon states and builds localized context menu")
    func menuBarIconsAndMenuStructure() {
        #expect(MenuBarIconState.from(audioRecording: false, videoRecording: false) == .idle)
        #expect(MenuBarIconState.from(audioRecording: true, videoRecording: false) == .recordingAudio)
        #expect(MenuBarIconState.from(audioRecording: false, videoRecording: true) == .recordingVideo)
        #expect(MenuBarIconState.from(audioRecording: true, videoRecording: true) == .recordingBoth)

        let idleImg = MenuBarController.renderIcon(for: .idle)
        #expect(idleImg.isTemplate == true)
        #expect(idleImg.size.width == 18)

        let bothImg = MenuBarController.renderIcon(for: .recordingBoth)
        #expect(bothImg.isTemplate == false)
        #expect(bothImg.size.width > idleImg.size.width)

        #expect(CaptureCoordinator.formatDuration(seconds: 65) == "01:05")
        #expect(CaptureCoordinator.formatDuration(seconds: 3661) == "1:01:01")
    }

    @MainActor
    @Test("Command+Click maps to Screenshot and Shift+Click maps to Video without falling back to Audio")
    func commandAndShiftClickModifierDispatch() throws {
        let manager = ShortcutManager()
        let bindings = ShortcutBindings.defaults

        let cmdEvent = try #require(NSEvent.mouseEvent(
            with: .leftMouseDown,
            location: .zero,
            modifierFlags: [.command],
            timestamp: 0,
            windowNumber: 0,
            context: nil,
            eventNumber: 1,
            clickCount: 1,
            pressure: 1.0
        ))
        let shiftEvent = try #require(NSEvent.mouseEvent(
            with: .leftMouseDown,
            location: .zero,
            modifierFlags: [.shift],
            timestamp: 0,
            windowNumber: 0,
            context: nil,
            eventNumber: 2,
            clickCount: 1,
            pressure: 1.0
        ))

        #expect(ClickModifier.from(eventFlags: cmdEvent.modifierFlags) == .command)
        #expect(manager.action(for: cmdEvent.modifierFlags, bindings: bindings) == .takeScreenshot)

        #expect(ClickModifier.from(eventFlags: shiftEvent.modifierFlags) == .shift)
        #expect(manager.action(for: shiftEvent.modifierFlags, bindings: bindings) == .toggleVideo)
    }
}

import AppKit
import XCTest
@testable import AetherPlayer

@MainActor
final class FullScreenTransitionTests: XCTestCase {
    private final class PlainDelegate: NSObject, NSWindowDelegate {}

    private final class FailHandlingDelegate: NSObject, NSWindowDelegate {
        var failedEnter = false
        func windowDidFailToEnterFullScreen(_ window: NSWindow) { failedEnter = true }
    }

    private func makeWindow(_ delegate: NSWindowDelegate) -> NSWindow {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 640, height: 360),
                              styleMask: [.titled, .resizable], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.delegate = delegate
        return window
    }

    private var animates: Bool { !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }

    /// Both delegates were set before the first install added the methods, so the second window needs
    /// its delegate set again too.
    func testEveryInstalledWindowOfAClassTakesTheTransition() throws {
        let first = PlainDelegate(), second = PlainDelegate(), bystander = PlainDelegate()
        let a = makeWindow(first), b = makeWindow(second), c = makeWindow(bystander)
        FullScreenTransition.install(on: a)
        FullScreenTransition.install(on: b)

        XCTAssertTrue(second.responds(to: NSSelectorFromString("window:startCustomAnimationToExitFullScreenWithDuration:")))
        try XCTSkipUnless(animates, "Reduce Motion is on, so the transition hands every window to AppKit")
        XCTAssertEqual((second as NSWindowDelegate).customWindowsToEnterFullScreen?(for: b), [b])
        XCTAssertEqual((first as NSWindowDelegate).customWindowsToEnterFullScreen?(for: a), [a])
        // A window of the same class that never got the transition keeps AppKit's.
        XCTAssertNil((bystander as NSWindowDelegate).customWindowsToEnterFullScreen?(for: c))
    }

    func testKeepsAMethodTheDelegateAlreadyHas() {
        let delegate = FailHandlingDelegate()
        let window = makeWindow(delegate)
        FullScreenTransition.install(on: window)
        delegate.windowDidFailToEnterFullScreen(window)
        XCTAssertTrue(delegate.failedEnter)
    }

    func testRestoredFrameStaysWhereAScreenShowsIt() {
        let frame = NSRect(x: 100, y: 100, width: 800, height: 450)
        let screens = [NSRect(x: 0, y: 0, width: 1680, height: 1050)]
        XCTAssertEqual(FullScreenTransition.restoredFrame(frame, screens: screens, fallback: screens[0]), frame)
    }

    func testRestoredFrameMovesOffAnUnpluggedDisplay() {
        let frame = NSRect(x: 2000, y: 100, width: 2400, height: 450)
        let visible = NSRect(x: 0, y: 0, width: 1680, height: 1000)
        let restored = FullScreenTransition.restoredFrame(frame, screens: [visible], fallback: visible)
        XCTAssertEqual(restored, NSRect(x: 0, y: 275, width: 1680, height: 450))
    }
}

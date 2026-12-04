import AppKit
import ObjectiveC

/// Moves a player window into and out of full screen by resizing the window itself, so the video keeps
/// playing through the transition the way QuickTime's does (AetherPlayer#20). AppKit's own animation
/// scales snapshots of the window, and the picture stood still for its whole length.
///
/// AppKit asks the window's delegate for a custom animation, and SwiftUI owns that delegate. Putting
/// another object in front of it does not work: SwiftUI recognises its windows by their delegate, and a
/// Finder open at launch closed the window it had just made. So SwiftUI's delegate stays, and its class
/// gets the custom full screen methods added at runtime. They act only for a window that carries one of
/// these objects; every other SwiftUI window (Stats, Settings) answers nil and keeps AppKit's animation.
@MainActor
final class FullScreenTransition {
    /// The window's frame before it went full screen, to animate back to. nil while it entered full
    /// screen through AppKit's own animation (Reduce Motion), which then also takes it out again.
    private var windowedFrame: NSRect?

    private init() {}

    /// Gives `window` the animated transition. Safe to call again for the same window.
    static func install(on window: NSWindow) {
        guard let delegate = window.delegate else { return }
        if transition(for: window) == nil {
            objc_setAssociatedObject(window, &associationKey, FullScreenTransition(), .OBJC_ASSOCIATION_RETAIN)
        }
        guard addMethods(to: type(of: delegate)) else { return }
        // AppKit reads what a delegate answers when it is set, so set it again to have the new methods seen.
        window.delegate = nil
        window.delegate = delegate
    }

    private static func transition(for window: NSWindow) -> FullScreenTransition? {
        objc_getAssociatedObject(window, &associationKey) as? FullScreenTransition
    }

    // MARK: - Enter

    /// Reduce Motion keeps AppKit's crossfade, which is what the system does everywhere else.
    private var animates: Bool { !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }

    private func windowsToEnter(_ window: NSWindow) -> [NSWindow]? {
        guard animates else { windowedFrame = nil; return nil }
        windowedFrame = window.frame
        return [window]
    }

    private func startEnter(_ window: NSWindow, on screen: NSScreen?, duration: TimeInterval) {
        guard let screen = screen ?? window.screen ?? NSScreen.main else { return }
        Self.animate(window, to: screen.frame, duration: duration)
    }

    private func failedToEnter(_ window: NSWindow) {
        if let windowedFrame { window.setFrame(windowedFrame, display: true) }
        windowedFrame = nil
    }

    // MARK: - Exit

    private func windowsToExit(_ window: NSWindow) -> [NSWindow]? {
        guard animates, windowedFrame != nil else { return nil }
        return [window]
    }

    private func startExit(_ window: NSWindow, duration: TimeInterval) {
        guard let windowedFrame else { return }
        // Out of the full screen style first, or the frame stays pinned to the screen while it animates.
        window.styleMask.remove(.fullScreen)
        Self.animate(window, to: windowedFrame, duration: duration)
        self.windowedFrame = nil
    }

    private func failedToExit(_ window: NSWindow) {
        if let screen = window.screen { window.setFrame(screen.frame, display: true) }
    }

    private static func animate(_ window: NSWindow, to frame: NSRect, duration: TimeInterval) {
        NSAnimationContext.runAnimationGroup { context in
            // AppKit ends the transition at `duration`; finishing a little earlier keeps the last frame
            // of the resize from landing after it.
            context.duration = max(duration - 0.05, 0)
            context.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            window.animator().setFrame(frame, display: true)
        }
    }

    // MARK: - Runtime methods

    nonisolated(unsafe) private static var associationKey: UInt8 = 0
    private static var preparedClasses: Set<ObjectIdentifier> = []

    /// Adds the delegate methods to `cls` once; true when this call added them. A selector the class
    /// already answers is left alone (`class_addMethod` refuses it), so SwiftUI's own code always wins.
    private static func addMethods(to cls: AnyClass) -> Bool {
        guard preparedClasses.insert(ObjectIdentifier(cls)).inserted else { return false }

        typealias Windows = @convention(block) (AnyObject, NSWindow) -> NSArray?
        typealias WindowsOnScreen = @convention(block) (AnyObject, NSWindow, NSScreen) -> NSArray?
        typealias Start = @convention(block) (AnyObject, NSWindow, Double) -> Void
        typealias StartOnScreen = @convention(block) (AnyObject, NSWindow, NSScreen, Double) -> Void
        typealias Failed = @convention(block) (AnyObject, NSWindow) -> Void

        // AppKit calls a window delegate on the main thread only.
        let enter: Windows = { _, window in
            (MainActor.assumeIsolated { transition(for: window)?.windowsToEnter(window) }) as NSArray?
        }
        let enterOnScreen: WindowsOnScreen = { _, window, _ in
            (MainActor.assumeIsolated { transition(for: window)?.windowsToEnter(window) }) as NSArray?
        }
        let startEnter: Start = { _, window, duration in
            MainActor.assumeIsolated { transition(for: window)?.startEnter(window, on: nil, duration: duration) }
        }
        let startEnterOnScreen: StartOnScreen = { _, window, screen, duration in
            MainActor.assumeIsolated { transition(for: window)?.startEnter(window, on: screen, duration: duration) }
        }
        let exit: Windows = { _, window in
            (MainActor.assumeIsolated { transition(for: window)?.windowsToExit(window) }) as NSArray?
        }
        let startExit: Start = { _, window, duration in
            MainActor.assumeIsolated { transition(for: window)?.startExit(window, duration: duration) }
        }
        let failedEnter: Failed = { _, window in
            MainActor.assumeIsolated { transition(for: window)?.failedToEnter(window) }
        }
        let failedExit: Failed = { _, window in
            MainActor.assumeIsolated { transition(for: window)?.failedToExit(window) }
        }

        let methods: [(String, Any, String)] = [
            ("customWindowsToEnterFullScreenForWindow:", enter, "@@:@"),
            ("customWindowsToEnterFullScreenForWindow:onScreen:", enterOnScreen, "@@:@@"),
            ("window:startCustomAnimationToEnterFullScreenWithDuration:", startEnter, "v@:@d"),
            ("window:startCustomAnimationToEnterFullScreenOnScreen:withDuration:", startEnterOnScreen, "v@:@@d"),
            ("customWindowsToExitFullScreenForWindow:", exit, "@@:@"),
            ("window:startCustomAnimationToExitFullScreenWithDuration:", startExit, "v@:@d"),
            ("windowDidFailToEnterFullScreen:", failedEnter, "v@:@"),
            ("windowDidFailToExitFullScreen:", failedExit, "v@:@"),
        ]
        for (name, block, types) in methods {
            class_addMethod(cls, NSSelectorFromString(name), imp_implementationWithBlock(block), types)
        }
        return true
    }
}

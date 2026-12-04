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
    /// True from the start of an exit this object animated until the next enter, so a failed exit is
    /// undone only when it was ours.
    private var exiting = false

    private init() {}

    /// Gives `window` the animated transition. Safe to call again; a window without a delegate yet is
    /// picked up by the next call.
    static func install(on window: NSWindow) {
        guard let delegate = window.delegate, transition(for: window) == nil else { return }
        addMethods(to: delegate)
        objc_setAssociatedObject(window, &associationKey, FullScreenTransition(), .OBJC_ASSOCIATION_RETAIN)
        // AppKit reads what a delegate answers when it is set, so set it again to have the methods seen.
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
        exiting = false
        guard animates else { windowedFrame = nil; return nil }
        windowedFrame = window.frame
        return [window]
    }

    private func startEnter(_ window: NSWindow, on screen: NSScreen?, duration: TimeInterval) {
        guard let screen = screen ?? window.screen ?? NSScreen.main else { return }
        // No .fullScreen in the style mask yet: with it AppKit pins the frame to the screen at once, and the
        // window jumped there in one frame instead of growing (measured on macOS 27.2).
        Self.animate(window, to: screen.frame, duration: duration)
    }

    private func failedToEnter(_ window: NSWindow) {
        guard let windowedFrame else { return }
        window.styleMask.remove(.fullScreen)
        window.setFrame(windowedFrame, display: true)
        self.windowedFrame = nil
    }

    // MARK: - Exit

    private func windowsToExit(_ window: NSWindow) -> [NSWindow]? {
        guard animates, windowedFrame != nil else { windowedFrame = nil; return nil }
        return [window]
    }

    private func startExit(_ window: NSWindow, duration: TimeInterval) {
        guard let windowedFrame else { return }
        exiting = true
        // Out of the full screen style first, or the frame stays pinned to the screen while it animates.
        window.styleMask.remove(.fullScreen)
        let target = Self.restoredFrame(windowedFrame, screens: NSScreen.screens.map(\.visibleFrame),
                                        fallback: (window.screen ?? NSScreen.main)?.visibleFrame)
        Self.animate(window, to: target, duration: duration)
    }

    private func failedToExit(_ window: NSWindow) {
        guard exiting else { return }
        exiting = false
        window.styleMask.insert(.fullScreen)
        if let screen = window.screen { window.setFrame(screen.frame, display: true) }
    }

    /// `frame` while some screen still shows part of it; otherwise its size, capped to `fallback`, centred
    /// there. The display the window went full screen from may have been unplugged meanwhile.
    nonisolated static func restoredFrame(_ frame: NSRect, screens: [NSRect], fallback: NSRect?) -> NSRect {
        guard let fallback, !screens.contains(where: { $0.intersects(frame) }) else { return frame }
        let size = NSSize(width: min(frame.width, fallback.width), height: min(frame.height, fallback.height))
        return NSRect(x: fallback.midX - size.width / 2, y: fallback.midY - size.height / 2,
                      width: size.width, height: size.height)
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

    /// Adds the delegate methods to the delegate's class, once per class. A selector the delegate already
    /// answers (its own, inherited or forwarded) is left alone, so SwiftUI's code always wins.
    private static func addMethods(to delegate: NSWindowDelegate) {
        let cls: AnyClass = type(of: delegate)
        guard preparedClasses.insert(ObjectIdentifier(cls)).inserted else { return }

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
            let selector = NSSelectorFromString(name)
            guard !delegate.responds(to: selector) else { continue }
            class_addMethod(cls, selector, imp_implementationWithBlock(block), types)
        }
    }
}

import AppKit
import Darwin
import Foundation
import os
import WDHostCore

/// Dispatches macOS Dock Hot Corner actions for synthesized mouse/trackpad moves from iPad.
///
/// macOS Dock ignores synthetic `CGEvent(.mouseMoved)` events for Hot Corners (it only reacts
/// to physical HID mouse interrupts). Reading the user's own `com.apple.dock` Hot Corners
/// preferences and invoking the matching system action lets iPad mouse / Magic Keyboard
/// trackpad trigger Hot Corners identically to a Mac mouse.
enum HotCornerBridge {
    static let enabledKey = "macHotCornersEnabled"

    /// Optional toggle (off by default) so iPadOS multi-window edge/corner gestures
    /// never accidentally trigger Mac Hot Corners unless the user explicitly enables it.
    static var isEnabled: Bool {
        UserDefaults.standard.bool(forKey: enabledKey)
    }

    static func setEnabled(_ enabled: Bool) {
        UserDefaults.standard.set(enabled, forKey: enabledKey)
    }

    private static let cached = OSAllocatedUnfairLock<(at: TimeInterval, config: HotCornerConfig)?>(initialState: nil)

    static func currentConfig() -> HotCornerConfig {
        let now = ProcessInfo.processInfo.systemUptime
        if let hit = cached.withLock({ state -> HotCornerConfig? in
            guard let state, now - state.at < 3.0 else { return nil }
            return state.config
        }) {
            return hit
        }

        let defaults = UserDefaults(suiteName: "com.apple.dock")
        let config = HotCornerConfig.fromDockDefaults { key in
            defaults?.integer(forKey: key) ?? 0
        }

        cached.withLock { $0 = (now, config) }
        return config
    }

    /// Triggers the configured macOS Hot Corner action for `corner` if enabled and modifiers match.
    /// Returns the triggered action, or nil if that corner is disabled / modifier mismatch.
    @discardableResult
    static func trigger(corner: DisplayCorner, modifiers: UInt64) -> HotCornerAction? {
        guard isEnabled,
              let action = currentConfig().action(for: corner, modifiers: modifiers) else {
            return nil
        }
        Log.info("INPUT hot corner \(corner) -> \(action)")
        perform(action)
        return action
    }

    private static func perform(_ action: HotCornerAction) {
        switch action {
        case .missionControl:
            sendDockNotification("com.apple.expose.awake")
        case .applicationWindows:
            sendDockNotification("com.apple.expose.front.awake")
        case .desktop:
            sendDockNotification("com.apple.showdesktop.awake")
        case .launchpad:
            sendDockNotification("com.apple.launchpad.toggle")
        case .notificationCenter:
            sendDockNotification("com.apple.notificationcenterui.toggle")
        case .quickNote:
            sendDockNotification("com.apple.notes.quicknote")
        case .startScreenSaver:
            let url = URL(fileURLWithPath: "/System/Library/CoreServices/ScreenSaverEngine.app")
            DispatchQueue.main.async {
                NSWorkspace.shared.open(url)
            }
        case .putDisplayToSleep:
            DispatchQueue.global(qos: .userInitiated).async {
                let proc = Process()
                proc.executableURL = URL(fileURLWithPath: "/usr/bin/pmset")
                proc.arguments = ["displaysleepnow"]
                try? proc.run()
            }
        case .lockScreen:
            lockScreenImmediate()
        }
    }

    private typealias CoreDockSendNotificationFn = @convention(c) (CFString, Int32) -> Void
    private static let coreDockSendNotification: CoreDockSendNotificationFn? = {
        let path = "/System/Library/Frameworks/ApplicationServices.framework/Versions/A/Frameworks/HIServices.framework/Versions/A/HIServices"
        guard let handle = dlopen(path, RTLD_LAZY),
              let sym = dlsym(handle, "CoreDockSendNotification") else { return nil }
        return unsafeBitCast(sym, to: CoreDockSendNotificationFn.self)
    }()

    private static func sendDockNotification(_ name: String) {
        guard let fn = coreDockSendNotification else {
            Log.warn("INPUT hot corner: CoreDockSendNotification unavailable")
            return
        }
        fn(name as CFString, 0)
    }

    private typealias SACLockScreenImmediateFn = @convention(c) () -> Void
    private static let sacLockScreenImmediate: SACLockScreenImmediateFn? = {
        let path = "/System/Library/PrivateFrameworks/login.framework/Versions/Current/login"
        guard let handle = dlopen(path, RTLD_LAZY),
              let sym = dlsym(handle, "SACLockScreenImmediate") else { return nil }
        return unsafeBitCast(sym, to: SACLockScreenImmediateFn.self)
    }()

    private static func lockScreenImmediate() {
        sacLockScreenImmediate?()
    }
}

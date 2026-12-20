import AppKit
import CoreGraphics
import os
import WDHostCore

/// The Mac's power/lock state, readable from any thread (input gating).
let currentPowerState = OSAllocatedUnfairLock(initialState: PowerState())

@MainActor
final class PowerMonitor {
    static let shared = PowerMonitor()

    private var current: OSAllocatedUnfairLock<PowerState> { currentPowerState }
    /// Main queue: (old, new) on every change.
    var onChange: [(PowerState, PowerState) -> Void] = []
    private var tokens: [NSObjectProtocol] = []
    private var started = false

    func start() {
        guard !started else { return }
        started = true
        // The session can already be locked at launch (login item after a
        // restart with "require password").
        // No answer from the system yet: drop input until one arrives (CR-019).
        let snapshot = Self.sessionSnapshot()
        update(snapshot == nil ? "launch (session unknown)" : "launch") {
            SessionSnapshot.apply(snapshot, to: &$0, atLaunch: true)
        }

        let workspace = NSWorkspace.shared.notificationCenter
        observe(workspace, NSWorkspace.willSleepNotification) { $0.systemAsleep = true }
        observe(workspace, NSWorkspace.didWakeNotification) { $0.systemAsleep = false }
        observe(workspace, NSWorkspace.screensDidSleepNotification) { $0.displaysAsleep = true }
        observe(workspace, NSWorkspace.screensDidWakeNotification) { $0.displaysAsleep = false }
        observe(workspace, NSWorkspace.sessionDidResignActiveNotification) { $0.sessionActive = false }
        observe(workspace, NSWorkspace.sessionDidBecomeActiveNotification) { $0.sessionActive = true }
        let distributed = DistributedNotificationCenter.default()
        observe(distributed, Notification.Name("com.apple.screenIsLocked")) { $0.locked = true }
        observe(distributed, Notification.Name("com.apple.screenIsUnlocked")) { $0.locked = false }
        observe(distributed, Notification.Name("com.apple.screensaver.didstart")) { $0.screensaver = true }
        observe(distributed, Notification.Name("com.apple.screensaver.didstop")) { $0.screensaver = false }
        // Notifications can be missed (a screensaver that exits without
        // "didstop", an event before launch): every 2 s, compare with what
        // the system reports and correct the state (measured: a screensaver
        // ended without notifications left it stale).
        let timer = Timer(timeInterval: 2, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.reconcile() }
        }
        RunLoop.main.add(timer, forMode: .common)
        reconcileTimer = timer
    }

    private var reconcileTimer: Timer?

    private static func sessionSnapshot() -> SessionSnapshot? {
        SessionSnapshot(dictionary: CGSessionCopyCurrentDictionary() as? [String: Any])
    }

    /// The session dictionary is the authority for "locked" and "on console";
    /// the screensaver runs as its own app. When the dictionary is missing,
    /// the last lock and console state stays (CR-019).
    private func reconcile() {
        let snapshot = Self.sessionSnapshot()
        let saverRunning = NSWorkspace.shared.runningApplications
            .contains { $0.bundleIdentifier == "com.apple.ScreenSaver.Engine" }
        let mainDisplayAsleep = CGDisplayIsAsleep(CGMainDisplayID()) != 0
        let state = current.withLock { $0 }
        var target = state
        SessionSnapshot.apply(snapshot, to: &target, atLaunch: false)
        target.screensaver = saverRunning
        target.displaysAsleep = mainDisplayAsleep
        guard target != state, !state.systemAsleep else { return }
        update("reconcile") {
            SessionSnapshot.apply(snapshot, to: &$0, atLaunch: false)
            $0.screensaver = saverRunning
            $0.displaysAsleep = mainDisplayAsleep
        }
    }

    private func observe(_ center: NotificationCenter, _ name: Notification.Name, _ change: @escaping @Sendable (inout PowerState) -> Void) {
        tokens.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.update(name.rawValue, change) }
        })
    }

    private func update(_ event: String, _ change: (inout PowerState) -> Void) {
        // Unchecked: the closure runs synchronously under the lock.
        let (old, new) = current.withLockUnchecked { state -> (PowerState, PowerState) in
            let old = state
            change(&state)
            return (old, state)
        }
        Log.info("power: \(event) -> \(new)")
        guard old != new else { return }
        for handler in onChange { handler(old, new) }
    }
}

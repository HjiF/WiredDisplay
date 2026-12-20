/// What `CGSessionCopyCurrentDictionary()` says about the login session.
///
/// The call returns nil when the window server has no answer (no GUI session
/// yet, a transient failure). Nil means "unknown", never "unlocked": treating
/// it as unlocked let iPad input through while the Mac was locked (audit CR-019).
public struct SessionSnapshot: Equatable, Sendable {
    public static let lockedKey = "CGSSessionScreenIsLocked"
    public static let onConsoleKey = "kCGSSessionOnConsoleKey"

    public var locked: Bool
    public var onConsole: Bool

    public init(locked: Bool, onConsole: Bool) {
        self.locked = locked
        self.onConsole = onConsole
    }

    /// Nil for a missing dictionary. In a dictionary, a missing lock key means
    /// unlocked (macOS only adds it while locked) and a missing console key
    /// means on console.
    public init?(dictionary: [String: Any]?) {
        guard let dictionary else { return nil }
        locked = dictionary[Self.lockedKey] as? Bool ?? false
        onConsole = dictionary[Self.onConsoleKey] as? Bool ?? true
    }

    /// Applies the snapshot to `state`. Without one, a launch state drops
    /// input (session not active) until the system answers or a session
    /// notification arrives; a later state keeps what it had.
    public static func apply(_ snapshot: SessionSnapshot?, to state: inout PowerState, atLaunch: Bool) {
        if let snapshot {
            state.locked = snapshot.locked
            state.sessionActive = snapshot.onConsole
        } else if atLaunch {
            state.sessionActive = false
        }
    }
}

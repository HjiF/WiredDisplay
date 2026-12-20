/// What the Mac does with a Face ID / Touch ID public key an iPad sends (CL-010).
///
/// The key is used to check approvals for ssh-agent and password autofill when
/// no root-installed key exists, so a paired iPad must not swap it silently.
public enum BiometricKeyPin: Equatable, Sendable {
    /// First key from this iPad: pin it and use it.
    case pinFirst
    /// Same key as pinned: use it.
    case matches
    /// A different key: do not use it unless the user approves the change.
    case changed

    public static func evaluate(pinned: [UInt8]?, offered: [UInt8]) -> Self {
        guard let pinned else { return .pinFirst }
        return pinned == offered ? .matches : .changed
    }
}

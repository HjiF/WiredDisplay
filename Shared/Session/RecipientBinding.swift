/// Ties a file the user chose to the device that was connected when the
/// picker opened. The picker can stay open for minutes; if another device is
/// connected by then, nothing is sent (audit CR-038 on the iPad, CR-057 on the Mac).
public struct RecipientBinding: Sendable, Equatable {
    /// Fingerprint of the device connected when the picker opened, nil if none was.
    public let expected: String?

    public init(expected: String?) {
        self.expected = expected
    }

    /// Whether a transfer may start to the device connected now.
    public func allows(current: String?) -> Bool {
        guard let expected, let current else { return false }
        return expected == current
    }

    public static let changedMessage = "The connected device changed while you were choosing. Nothing was sent."
}

import Foundation

/// Pure, unit-tested security decisions for opt-in macOS LocalAuthentication (`coreautha`) autofill.
public enum LocalAuthAutofillStatus: Equatable, Sendable {
    case disabled
    case needsAccessibility
    case needsPassword
    case passwordExpired
    case ready

    public static func evaluate(
        enabled: Bool,
        accessibilityGranted: Bool,
        hasStoredPassword: Bool,
        passwordExpired: Bool
    ) -> Self {
        guard enabled else { return .disabled }
        guard accessibilityGranted else { return .needsAccessibility }
        guard hasStoredPassword else { return .needsPassword }
        if passwordExpired { return .passwordExpired }
        return .ready
    }
}

public enum RootKeyLoadResult: Equatable, Sendable {
    case loaded([UInt8])
    /// The root-owned key file does not exist (`ENOENT`); safe to verify against the paired iPad's live key.
    case absent
    /// The root-owned key file exists (or its parent path is invalid/untrusted) and failed security checks.
    /// Must always fail closed and never downgrade to another key.
    case untrusted
}

public enum LocalAuthPolicy {
    /// Fail-closed verification key selection:
    /// - `.loaded(key)` -> use the root-pinned key.
    /// - `.absent` -> allow fallback to the paired iPad's live Secure Enclave public key over `SecureChannel`.
    /// - `.untrusted` -> ALWAYS refuse (`nil`), never downgrade to `liveKey`.
    public static func selectVerificationKey(rootKey: RootKeyLoadResult, liveKey: [UInt8]?) -> [UInt8]? {
        switch rootKey {
        case .loaded(let key):
            return key
        case .absent:
            return liveKey
        case .untrusted:
            return nil
        }
    }

    /// App sheets (not the system's own authentication UI) that may hold a Mac password prompt.
    public enum AutofillSheetKind: String, Sendable {
        case systemSettings = "System Settings"
        case passwords = "Passwords"
        case safari = "Safari"
    }

    /// Whether an app sheet looks like a prompt for this Mac's password (CL-011, owner P-058).
    /// Fails closed: the sheet must hold exactly one secure field and no other text field
    /// (so a form that adds or changes a saved password never qualifies), must not sit
    /// inside a web page, and its text must not name a website.
    public static func allowsSheetAutofill(
        kind: AutofillSheetKind,
        isSheet: Bool,
        secureFields: Int,
        plainTextFields: [String],
        crossedWebArea: Bool,
        promptText: String?,
        macUserNames: Set<String> = []
    ) -> Bool {
        guard secureFields == 1, !crossedWebArea else { return false }
        // The only other field allowed is the user name of this Mac's account, as in the
        // System Settings unlock sheet ("Users & Groups is trying to unlock…"). Any other
        // text field means the sheet may ask for something else (CL-011).
        if !plainTextFields.isEmpty {
            let names = Set(macUserNames.map { $0.trimmingCharacters(in: .whitespaces).lowercased() }.filter { !$0.isEmpty })
            guard plainTextFields.count == 1,
                  names.contains(plainTextFields[0].trimmingCharacters(in: .whitespaces).lowercased()) else { return false }
        }
        if let promptText, mentionsWebAddress(promptText) { return false }
        switch kind {
        case .systemSettings, .safari:
            return isSheet
        case .passwords:
            return true // its unlock screen is a window or a sheet
        }
    }

    /// True if the text contains something like a host name or URL ("example.com", "https://").
    public static func mentionsWebAddress(_ text: String) -> Bool {
        let lower = text.lowercased()
        if lower.contains("://") || lower.contains("www.") { return true }
        let pattern = #"(?<![\w@])[a-z0-9-]+(\.[a-z0-9-]+)*\.[a-z]{2,24}(?![\w])"#
        return lower.range(of: pattern, options: .regularExpression) != nil
    }

    /// The prompt shown on the iPad names the app that asks, so the user sees
    /// where the password will go (CL-011).
    public static func labelledPrompt(_ text: String?, kind: AutofillSheetKind?) -> String? {
        guard let kind else { return text }
        guard let text, !text.isEmpty else { return "\(kind.rawValue) asks for your Mac password" }
        return "\(kind.rawValue): \(text)"
    }

    /// Sanitizes text scraped from `coreautha` `AXStaticText` elements for display on the iPad Touch ID / Face ID sheet.
    /// Strips control characters and collapses whitespace; falls back to a clear default if empty.
    public static func sanitizePromptReason(_ raw: String?, username: String, maxLength: Int = 110) -> String {
        let fallback = "Approve macOS System Prompt (\(username))"
        guard let raw else { return fallback }
        let scalars = raw.unicodeScalars.map { scalar -> Character in
            if CharacterSet.controlCharacters.contains(scalar) || CharacterSet.newlines.contains(scalar) {
                return " "
            }
            return Character(scalar)
        }
        let collapsed = String(scalars)
            .split(whereSeparator: { $0.isWhitespace })
            .joined(separator: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !collapsed.isEmpty else { return fallback }
        if collapsed.count <= maxLength {
            return collapsed
        }
        return String(collapsed.prefix(max(1, maxLength - 1))) + "…"
    }
}

import Foundation

/// The text the iPad shows with Face ID / Touch ID for a request from the Mac (CL-008).
///
/// The first line comes from the service and user name that the iPad signs, so it always says
/// what the signature approves. The Mac's own description (the app or command that asked) is
/// shown after "Mac says:", cleaned of control and direction-changing characters and shortened,
/// so it can add detail but cannot replace or disguise the first line.
public enum BiometricPrompt {
    public static let maxDetailLength = 80
    static let maxFieldLength = 48

    public static func text(service: String, username: String, macDetail: String) -> String {
        let user = clean(username, limit: maxFieldLength)
        let who = user.isEmpty ? "" : " as \(user)"
        let headline: String
        switch service {
        case "lockscreen":
            headline = "Unlock your Mac\(user.isEmpty ? "" : " (\(user))")"
        case "admin":
            headline = "Approve an administrator change\(who) on your Mac"
        case "ssh":
            headline = "Approve an SSH signature\(who) on your Mac"
        case "localauth":
            headline = "Fill in your Mac password\(user.isEmpty ? "" : " for \(user)")"
        default:
            let name = clean(service, limit: maxFieldLength)
            headline = "Approve \(name.isEmpty ? "a request" : name)\(who) on your Mac"
        }
        let detail = clean(macDetail, limit: maxDetailLength)
        guard !detail.isEmpty, detail != headline else { return headline }
        return "\(headline)\nMac says: \(detail)"
    }

    /// One line of plain text: control, format (bidi, zero-width) and line-break characters
    /// become spaces, runs of spaces collapse, and the result is cut to `limit` characters.
    static func clean(_ raw: String, limit: Int) -> String {
        var out = ""
        var lastWasSpace = true
        for scalar in raw.unicodeScalars {
            let category = scalar.properties.generalCategory
            let isBlank = category == .control || category == .format || category == .lineSeparator
                || category == .paragraphSeparator || scalar.properties.isWhitespace
            if isBlank {
                if !lastWasSpace { out.append(" ") }
                lastWasSpace = true
            } else {
                out.unicodeScalars.append(scalar)
                lastWasSpace = false
            }
        }
        let trimmed = out.trimmingCharacters(in: .whitespaces)
        guard trimmed.count > limit else { return trimmed }
        return String(trimmed.prefix(max(1, limit - 1))) + "…"
    }
}

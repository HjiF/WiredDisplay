import XCTest
@testable import WDSession

/// CL-008: the Face ID / Touch ID text states what the signature approves; the Mac's text is a
/// labelled, cleaned detail.
final class BiometricPromptTests: XCTestCase {
    func testTheHeadlineComesFromTheSignedFields() {
        XCTAssertEqual(BiometricPrompt.text(service: "sudo", username: "alice", macDetail: ""),
                       "Approve sudo as alice on your Mac")
        XCTAssertEqual(BiometricPrompt.text(service: "lockscreen", username: "alice", macDetail: ""),
                       "Unlock your Mac (alice)")
        XCTAssertTrue(BiometricPrompt.text(service: "admin", username: "alice", macDetail: "Installer: system.install.software")
            .hasPrefix("Approve an administrator change as alice on your Mac\nMac says: Installer"))
    }

    func testTheMacCannotReplaceTheHeadline() {
        let text = BiometricPrompt.text(service: "sudo", username: "alice", macDetail: "Unlock AirDrop photo")
        XCTAssertTrue(text.hasPrefix("Approve sudo as alice on your Mac\n"))
        XCTAssertTrue(text.hasSuffix("Mac says: Unlock AirDrop photo"))
    }

    func testControlAndDirectionCharactersAreRemoved() {
        let text = BiometricPrompt.text(service: "sudo", username: "al\u{202E}ice",
                                        macDetail: "line1\nline2\u{200B}\u{0007}end")
        XCTAssertFalse(text.unicodeScalars.contains { $0.value == 0x202E || $0.value == 0x200B || $0.value == 0x07 })
        XCTAssertEqual(text.components(separatedBy: "\n").count, 2, "only the one line break the iPad adds")
    }

    func testTheDetailIsBounded() {
        let text = BiometricPrompt.text(service: "ssh", username: "alice", macDetail: String(repeating: "x", count: 500))
        let detail = text.components(separatedBy: "Mac says: ").last ?? ""
        XCTAssertLessThanOrEqual(detail.count, BiometricPrompt.maxDetailLength)
    }

    func testAnEmptyServiceStillReadsAsARequest() {
        XCTAssertEqual(BiometricPrompt.text(service: "", username: "", macDetail: ""), "Approve a request on your Mac")
    }
}

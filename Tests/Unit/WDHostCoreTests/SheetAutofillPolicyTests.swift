import WDHostCore
import XCTest

/// CL-011: app sheets get the Mac password only when they look like a prompt for it.
final class SheetAutofillPolicyTests: XCTestCase {
    private func allows(_ kind: LocalAuthPolicy.AutofillSheetKind, sheet: Bool = true, secure: Int = 1,
                        plain: [String] = [], web: Bool = false, text: String? = "Enter your password to allow this.") -> Bool {
        LocalAuthPolicy.allowsSheetAutofill(kind: kind, isSheet: sheet, secureFields: secure,
                                            plainTextFields: plain, crossedWebArea: web, promptText: text,
                                            macUserNames: ["alice", "Alice Example"])
    }

    /// The System Settings unlock sheet shows this Mac's user name above the password.
    func testUserNameOfThisMacIsAllowed() {
        XCTAssertTrue(allows(.systemSettings, plain: ["Alice Example"],
                             text: "Users & Groups is trying to unlock system settings."))
        XCTAssertTrue(allows(.systemSettings, plain: [" alice "]))
        XCTAssertFalse(allows(.systemSettings, plain: ["bob"]))
        XCTAssertFalse(allows(.systemSettings, plain: [""]))
        XCTAssertFalse(allows(.systemSettings, plain: ["alice", "note"]))
    }

    func testPlainPasswordSheetIsAllowed() {
        XCTAssertTrue(allows(.systemSettings))
        XCTAssertTrue(allows(.safari))
        XCTAssertTrue(allows(.passwords, sheet: false))
    }

    func testFormsWithOtherFieldsAreRefused() {
        XCTAssertFalse(allows(.passwords, plain: ["example.com"])) // new or edited saved password
        XCTAssertFalse(allows(.systemSettings, secure: 2)) // change password
        XCTAssertFalse(allows(.systemSettings, secure: 0))
    }

    func testWebsitesAreRefused() {
        XCTAssertFalse(allows(.safari, text: "Log in to example.com"))
        XCTAssertFalse(allows(.safari, text: "Enter the password for https://intranet"))
        XCTAssertFalse(allows(.safari, web: true))
        XCTAssertFalse(allows(.safari, sheet: false))
    }

    func testWebAddressDetection() {
        XCTAssertTrue(LocalAuthPolicy.mentionsWebAddress("accounts.google.com wants"))
        XCTAssertTrue(LocalAuthPolicy.mentionsWebAddress("www.test"))
        XCTAssertFalse(LocalAuthPolicy.mentionsWebAddress("Touch ID or enter your password to allow this."))
        XCTAssertFalse(LocalAuthPolicy.mentionsWebAddress("macOS 26.1 update"))
    }

    func testPromptNamesTheApp() {
        XCTAssertEqual(LocalAuthPolicy.labelledPrompt("Unlock", kind: .passwords), "Passwords: Unlock")
        XCTAssertEqual(LocalAuthPolicy.labelledPrompt(nil, kind: .safari), "Safari asks for your Mac password")
        XCTAssertEqual(LocalAuthPolicy.labelledPrompt("x", kind: nil), "x")
    }
}

import WDLoopbackRingBridge
import XCTest

/// CL-009: the admin text leads with authd's right and shows where an unusual app lives.
final class AdminReasonTests: XCTestCase {
    private func reason(_ path: String?, _ right: String?, _ user: String = "alice") -> String {
        var out = [CChar](repeating: 0, count: 128)
        wd_format_admin_reason(path, right, user, &out, out.count)
        return String(cString: out)
    }

    func testSystemAppsShowTheirName() {
        XCTAssertEqual(reason("/System/Library/CoreServices/Installer.app/Contents/MacOS/Installer", "system.install.software"),
                       "system.install.software by Installer (alice)")
        XCTAssertEqual(reason("/Applications/Utilities/Disk Utility.app", "system.privilege.admin"),
                       "system.privilege.admin by Disk Utility (alice)")
    }

    func testAnAppElsewhereShowsItsFolder() {
        XCTAssertEqual(reason("/Users/alice/Downloads/Installer.app/Contents/MacOS/Installer", "system.install.software"),
                       "system.install.software by Downloads/Installer (alice)")
        XCTAssertEqual(reason("/tmp/x/tool", "system.privilege.admin"), "system.privilege.admin by x/tool (alice)")
    }

    func testMissingHints() {
        XCTAssertEqual(reason(nil, nil), "Admin action (alice)")
        XCTAssertEqual(reason("", "system.preferences"), "system.preferences (alice)")
        XCTAssertEqual(reason("/Applications/Foo.app", nil), "Admin action by Foo (alice)")
        XCTAssertEqual(reason("relative/path", nil), "Admin action (alice)", "only absolute paths from authd")
    }

    func testTheTextIsBounded() {
        let long = "/Users/alice/" + String(repeating: "d", count: 200) + "/" + String(repeating: "n", count: 200) + ".app"
        XCTAssertLessThan(reason(long, String(repeating: "r", count: 95)).utf8.count, 128)
    }
}

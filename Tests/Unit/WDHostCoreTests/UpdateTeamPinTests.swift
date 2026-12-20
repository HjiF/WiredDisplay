import WDHostCore
import XCTest

/// CL-014: in-app updates need the Developer ID team pinned at build time.
final class UpdateTeamPinTests: XCTestCase {
    func testPinnedTeamFormat() {
        XCTAssertEqual(UpdateCheck.pinnedUpdateTeam("ABCDE12345"), "ABCDE12345")
        XCTAssertNil(UpdateCheck.pinnedUpdateTeam(nil))
        XCTAssertNil(UpdateCheck.pinnedUpdateTeam(""))
        XCTAssertNil(UpdateCheck.pinnedUpdateTeam("abc"))
        XCTAssertNil(UpdateCheck.pinnedUpdateTeam("ABCDE 12345"))
    }

    func testStagedTeamMustEqualPinned() {
        XCTAssertTrue(UpdateCheck.updateTeamAllowed(staged: "ABCDE12345", pinned: "ABCDE12345"))
        XCTAssertFalse(UpdateCheck.updateTeamAllowed(staged: "ZZZZZ99999", pinned: "ABCDE12345"))
        XCTAssertFalse(UpdateCheck.updateTeamAllowed(staged: "ABCDE12345", pinned: nil))
        XCTAssertFalse(UpdateCheck.updateTeamAllowed(staged: nil, pinned: "ABCDE12345"))
    }
}

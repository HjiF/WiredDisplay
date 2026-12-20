import WDHostCore
import XCTest

/// B05b-08: Wi-Fi approvals need a flag only an administrator can create.
final class RootFlagFileTests: XCTestCase {
    func testRootOwnedFileInRootFolderIsTrusted() {
        XCTAssertTrue(RootFlagFile.isTrusted(fileOwner: 0, fileMode: 0o644, fileIsRegular: true, folderOwner: 0, folderMode: 0o755))
    }

    func testUserOwnedOrWritableIsRefused() {
        XCTAssertFalse(RootFlagFile.isTrusted(fileOwner: 501, fileMode: 0o644, fileIsRegular: true, folderOwner: 0, folderMode: 0o755))
        XCTAssertFalse(RootFlagFile.isTrusted(fileOwner: 0, fileMode: 0o666, fileIsRegular: true, folderOwner: 0, folderMode: 0o755))
        XCTAssertFalse(RootFlagFile.isTrusted(fileOwner: 0, fileMode: 0o644, fileIsRegular: true, folderOwner: 501, folderMode: 0o755))
        XCTAssertFalse(RootFlagFile.isTrusted(fileOwner: 0, fileMode: 0o644, fileIsRegular: true, folderOwner: 0, folderMode: 0o777))
        XCTAssertFalse(RootFlagFile.isTrusted(fileOwner: 0, fileMode: 0o644, fileIsRegular: false, folderOwner: 0, folderMode: 0o755))
    }
}

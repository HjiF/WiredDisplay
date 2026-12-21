#if os(macOS)
import XCTest
@testable import WDSession

/// CL-003: a file from the iPad is marked as downloaded when it is created, and is only reported
/// as saved while it still carries that mark.
final class FileQuarantineTests: XCTestCase {
    private var folder: URL!

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("wd-quarantine-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: folder)
    }

    func testANewFileIsMarkedBeforeAnyByteIsWritten() throws {
        let (url, handle) = try FileTransferSupport.createUniqueFile(in: folder, filename: "Tool.app.zip")
        XCTAssertFalse(FileTransferSupport.isMarkedAsDownloaded(url))
        try FileTransferSupport.markAsDownloaded(url)
        XCTAssertTrue(FileTransferSupport.isMarkedAsDownloaded(url))
        try handle.write(contentsOf: Data("payload".utf8))
        try handle.close()
        XCTAssertTrue(FileTransferSupport.isMarkedAsDownloaded(url), "writing must not clear the mark")
    }

    func testALostMarkIsDetected() throws {
        let (url, handle) = try FileTransferSupport.createUniqueFile(in: folder, filename: "notes.txt")
        try handle.close()
        try FileTransferSupport.markAsDownloaded(url)
        XCTAssertEqual(removexattr(url.path, "com.apple.quarantine", 0), 0)
        XCTAssertFalse(FileTransferSupport.isMarkedAsDownloaded(url))
    }

    func testMarkingAMissingFileThrows() {
        let missing = folder.appendingPathComponent("gone.txt")
        XCTAssertThrowsError(try FileTransferSupport.markAsDownloaded(missing))
        XCTAssertFalse(FileTransferSupport.isMarkedAsDownloaded(missing))
    }
}
#endif

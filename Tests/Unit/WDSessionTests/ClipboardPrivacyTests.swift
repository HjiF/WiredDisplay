import WDSession
import XCTest

/// CL-016: the iPad sends copied text only while the Mac's Shared Clipboard is on,
/// and never items marked secret.
final class ClipboardPrivacyTests: XCTestCase {
    func testSendsOnlyWhenMacIsOn() {
        XCTAssertTrue(ClipboardPrivacy.iPadMaySend(macSharedClipboardOn: true, pasteboardTypes: ["public.utf8-plain-text"]))
        XCTAssertFalse(ClipboardPrivacy.iPadMaySend(macSharedClipboardOn: false, pasteboardTypes: ["public.utf8-plain-text"]))
    }

    func testSkipsSecretItems() {
        XCTAssertFalse(ClipboardPrivacy.iPadMaySend(macSharedClipboardOn: true,
                                                    pasteboardTypes: ["public.utf8-plain-text", "org.nspasteboard.ConcealedType"]))
        XCTAssertFalse(ClipboardPrivacy.iPadMaySend(macSharedClipboardOn: true, pasteboardTypes: ["com.agilebits.onepassword"]))
    }

    func testStateMessageRoundTrips() throws {
        for enabled in [true, false] {
            let message: ControlMessage = .clipboardState(enabled: enabled)
            XCTAssertEqual(try SessionCodec.decodeControl(SessionCodec.encode(message)), message)
        }
    }
}

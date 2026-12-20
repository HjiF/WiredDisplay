import CoreMedia
import XCTest
@testable import WDVideo

/// CR-004: picture ranges from one scan are not copied out of a different, shorter array.
final class SampleBufferRangeTests: XCTestCase {
    func testRangesOutsideTheGivenBytesAreRefused() throws {
        // One HEVC IDR slice NAL (type 19) after a start code.
        let frame: [UInt8] = [0, 0, 0, 1, 0x26, 0x01] + [UInt8](repeating: 0xAA, count: 64)
        let parsed = SampleBuffers.scanAnnexB(frame, codec: .hevc)
        var format: CMVideoFormatDescription?
        XCTAssertEqual(CMVideoFormatDescriptionCreate(allocator: nil, codecType: kCMVideoCodecType_HEVC,
                                                      width: 16, height: 16, extensions: nil,
                                                      formatDescriptionOut: &format), noErr)
        let shorter = Array(frame.prefix(10))
        XCTAssertThrowsError(try SampleBuffers.sampleBuffer(fromAnnexB: shorter, parsed: parsed, format: try XCTUnwrap(format),
                                                            presentationTime: .zero))
        XCTAssertNoThrow(try SampleBuffers.sampleBuffer(fromAnnexB: frame, parsed: parsed, format: try XCTUnwrap(format),
                                                        presentationTime: .zero))
    }
}

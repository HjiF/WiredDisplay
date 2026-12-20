import WDVideo
import XCTest

/// CR-007: 10-bit video range decodes white to 1 and black to 0.
final class VideoRangeCoefficientsTests: XCTestCase {
    private func decodeLuma(code: Float, tenBit: Bool) -> Float {
        let c = VideoRangeCoefficients.forTenBit(tenBit)
        let normalized = tenBit ? code * 64 / 65535 : code / 255
        return (normalized - c.lumaOffset) * c.lumaScale
    }

    func testTenBitBlackAndWhite() {
        XCTAssertEqual(decodeLuma(code: 64, tenBit: true), 0, accuracy: 1e-6)
        XCTAssertEqual(decodeLuma(code: 940, tenBit: true), 1, accuracy: 1e-5)
    }

    func testEightBitBlackAndWhite() {
        XCTAssertEqual(decodeLuma(code: 16, tenBit: false), 0, accuracy: 1e-6)
        XCTAssertEqual(decodeLuma(code: 235, tenBit: false), 1, accuracy: 1e-5)
    }

    func testTenBitChromaRange() {
        let c = VideoRangeCoefficients.forTenBit(true)
        XCTAssertEqual((960 * 64 / 65535 - c.chromaOffset) * c.chromaScale, 0.5, accuracy: 1e-5)
        XCTAssertEqual((512 * 64 / 65535 - c.chromaOffset) * c.chromaScale, 0, accuracy: 1e-6)
        XCTAssertEqual(c.lumaWhite, 940 * 64 / 65535, accuracy: 1e-6)
    }
}

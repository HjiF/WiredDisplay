import XCTest
import WDHostCore

final class EncoderRateLimitsTests: XCTestCase {
    func testUSBKeepsOnePointFiveTimesPerSecond() {
        XCTAssertEqual(EncoderRateLimits.dataRateLimits(bitsPerSecond: 80_000_000, wifi: false),
                       [15_000_000, 1])
    }

    /// P1-170: 35 Mbit/s over Wi-Fi allows ~38.5 Mbit/s per second and
    /// ~52.5 Mbit/s over any 100 ms, not 52.5 Mbit/s for a whole second.
    func testWiFiAddsAShortWindowAndTightensTheSecond() {
        let limits = EncoderRateLimits.dataRateLimits(bitsPerSecond: 35_000_000, wifi: true)
        XCTAssertEqual(limits, [4_812_500, 1, 656_250, 0.1])
    }

    func testLimitsStayWithinInt32() {
        let limits = EncoderRateLimits.dataRateLimits(bitsPerSecond: Int(Int32.max) * 16, wifi: false)
        XCTAssertLessThanOrEqual(limits[0], Double(Int32.max))
    }

    func testUSBTargetBitrateScalesWithLinkSpeedAndRefreshRate() {
        // USB 2.0 (480 Mbps) and unknown speed stay conservative.
        XCTAssertEqual(EncoderRateLimits.usbTargetBitrateMbps(baseMbps: 80, fps: 60, usbLinkSpeedBps: 480_000_000), 80)
        XCTAssertEqual(EncoderRateLimits.usbTargetBitrateMbps(baseMbps: 80, fps: 120, usbLinkSpeedBps: 480_000_000), 110)
        XCTAssertEqual(EncoderRateLimits.usbTargetBitrateMbps(baseMbps: 80, fps: 60, usbLinkSpeedBps: nil), 80)
        XCTAssertEqual(EncoderRateLimits.usbTargetBitrateMbps(baseMbps: 80, fps: 120, usbLinkSpeedBps: nil), 110)

        // SuperSpeed USB 3 / USB 4 / Thunderbolt (>= 5 Gbps) unlocks higher headroom.
        XCTAssertEqual(EncoderRateLimits.usbTargetBitrateMbps(baseMbps: 80, fps: 60, usbLinkSpeedBps: 5_000_000_000), 110)
        XCTAssertEqual(EncoderRateLimits.usbTargetBitrateMbps(baseMbps: 80, fps: 120, usbLinkSpeedBps: 10_000_000_000), 160)
        XCTAssertEqual(EncoderRateLimits.usbTargetBitrateMbps(baseMbps: 80, fps: 120, usbLinkSpeedBps: 40_000_000_000), 160)

        // Explicit user --bitrate overrides are always respected verbatim.
        XCTAssertEqual(EncoderRateLimits.usbTargetBitrateMbps(baseMbps: 50, fps: 120, usbLinkSpeedBps: 10_000_000_000), 50)
        XCTAssertEqual(EncoderRateLimits.usbTargetBitrateMbps(baseMbps: 140, fps: 60, usbLinkSpeedBps: 480_000_000), 140)

        // Pro bitrate (200 Mb/s) applies only on SuperSpeed USB 3 / Thunderbolt and never saturates USB 2.0.
        XCTAssertEqual(EncoderRateLimits.usbTargetBitrateMbps(baseMbps: 80, fps: 60, usbLinkSpeedBps: 10_000_000_000, proBitrate: true), 200)
        XCTAssertEqual(EncoderRateLimits.usbTargetBitrateMbps(baseMbps: 80, fps: 120, usbLinkSpeedBps: 5_000_000_000, proBitrate: true), 200)
        XCTAssertEqual(EncoderRateLimits.usbTargetBitrateMbps(baseMbps: 80, fps: 60, usbLinkSpeedBps: 480_000_000, proBitrate: true), 80)
        XCTAssertEqual(EncoderRateLimits.usbTargetBitrateMbps(baseMbps: 80, fps: 120, usbLinkSpeedBps: nil, proBitrate: true), 110)
        XCTAssertEqual(EncoderRateLimits.usbTargetBitrateMbps(baseMbps: 90, fps: 60, usbLinkSpeedBps: 10_000_000_000, proBitrate: true), 90)
    }

    func testUSBLinkSpeedLabelFormatting() {
        XCTAssertNil(EncoderRateLimits.usbLinkSpeedLabel(bps: nil))
        XCTAssertNil(EncoderRateLimits.usbLinkSpeedLabel(bps: 0))
        XCTAssertEqual(EncoderRateLimits.usbLinkSpeedLabel(bps: 480_000_000), "480M")
        XCTAssertEqual(EncoderRateLimits.usbLinkSpeedLabel(bps: 5_000_000_000), "5G")
        XCTAssertEqual(EncoderRateLimits.usbLinkSpeedLabel(bps: 10_000_000_000), "10G")
        XCTAssertEqual(EncoderRateLimits.usbLinkSpeedLabel(bps: 40_000_000_000), "40G")
    }

    func testIOKitUSBDeviceSpeedMapping() {
        XCTAssertEqual(EncoderRateLimits.usbLinkSpeedBps(iokitDeviceSpeed: 2), 480_000_000)
        XCTAssertEqual(EncoderRateLimits.usbLinkSpeedBps(iokitDeviceSpeed: 3), 5_000_000_000)
        XCTAssertEqual(EncoderRateLimits.usbLinkSpeedBps(iokitDeviceSpeed: 4), 10_000_000_000)
        XCTAssertEqual(EncoderRateLimits.usbLinkSpeedBps(iokitDeviceSpeed: 5), 20_000_000_000)
        XCTAssertEqual(EncoderRateLimits.usbLinkSpeedBps(iokitDeviceSpeed: 6), 40_000_000_000)
        XCTAssertNil(EncoderRateLimits.usbLinkSpeedBps(iokitDeviceSpeed: -1))
        XCTAssertNil(EncoderRateLimits.usbLinkSpeedBps(iokitDeviceSpeed: 99))
    }

    func testUSBTransportDisplayCategories() {
        let unknown = EncoderRateLimits.usbTransportDisplay(bps: nil)
        XCTAssertEqual(unknown.title, "USB-C")
        XCTAssertNil(unknown.detail)

        let usb2 = EncoderRateLimits.usbTransportDisplay(bps: 480_000_000)
        XCTAssertEqual(usb2.title, "USB-C 2.0")
        XCTAssertEqual(usb2.detail, "480 Mb/s")

        let usb30 = EncoderRateLimits.usbTransportDisplay(bps: 5_000_000_000)
        XCTAssertEqual(usb30.title, "USB 3.0")
        XCTAssertEqual(usb30.detail, "5 Gb/s")

        let usb32 = EncoderRateLimits.usbTransportDisplay(bps: 10_000_000_000)
        XCTAssertEqual(usb32.title, "USB 3.1/3.2")
        XCTAssertEqual(usb32.detail, "10 Gb/s")

        let usb32x2 = EncoderRateLimits.usbTransportDisplay(bps: 20_000_000_000)
        XCTAssertEqual(usb32x2.title, "USB 3.2")
        XCTAssertEqual(usb32x2.detail, "20 Gb/s")

        let tb = EncoderRateLimits.usbTransportDisplay(bps: 40_000_000_000)
        XCTAssertEqual(tb.title, "Thunderbolt")
        XCTAssertEqual(tb.detail, "40 Gb/s")
    }

    func testAdaptiveMotionPipeliningDecision() {
        // First frame or slow typing/idle (>= 25 ms gap): flush synchronously for ~9.6 ms latency.
        XCTAssertFalse(EncoderRateLimits.shouldPipelineHEVC(sinceLastSubmitNanos: nil))
        XCTAssertFalse(EncoderRateLimits.shouldPipelineHEVC(sinceLastSubmitNanos: 25_000_000))
        XCTAssertFalse(EncoderRateLimits.shouldPipelineHEVC(sinceLastSubmitNanos: 120_000_000))

        // Continuous 60 Hz (16.67 ms) and 120 Hz (8.33 ms) motion: pipeline asynchronously on 4:2:0.
        XCTAssertTrue(EncoderRateLimits.shouldPipelineHEVC(sinceLastSubmitNanos: 16_666_667))
        XCTAssertTrue(EncoderRateLimits.shouldPipelineHEVC(sinceLastSubmitNanos: 8_333_333))
        XCTAssertEqual(EncoderRateLimits.maxInFlightEncode(isFull444: false), 3)

        // Full 4:4:4 (Ultra) at <= 60 Hz stays at depth 1 with sync CompleteFrames to prevent queue buildup.
        XCTAssertFalse(EncoderRateLimits.shouldPipelineHEVC(sinceLastSubmitNanos: 16_666_667, isFull444: true, fps: 60))
        XCTAssertFalse(EncoderRateLimits.shouldPipelineHEVC(sinceLastSubmitNanos: 8_333_333, isFull444: true, fps: 60))
        XCTAssertEqual(EncoderRateLimits.maxInFlightEncode(isFull444: true, fps: 60), 1)

        // Full 4:4:4 (Ultra) at > 60 Hz (120 Hz ProMotion) pipelines up to depth 2 during continuous motion,
        // while still flushing synchronously on isolated/slow frames (>= 25 ms gap).
        XCTAssertTrue(EncoderRateLimits.shouldPipelineHEVC(sinceLastSubmitNanos: 8_333_333, isFull444: true, fps: 120))
        XCTAssertTrue(EncoderRateLimits.shouldPipelineHEVC(sinceLastSubmitNanos: 16_666_667, isFull444: true, fps: 120))
        XCTAssertFalse(EncoderRateLimits.shouldPipelineHEVC(sinceLastSubmitNanos: nil, isFull444: true, fps: 120))
        XCTAssertFalse(EncoderRateLimits.shouldPipelineHEVC(sinceLastSubmitNanos: 25_000_000, isFull444: true, fps: 120))
        XCTAssertEqual(EncoderRateLimits.maxInFlightEncode(isFull444: true, fps: 120), 2)

        // Idle flush delay stays safely above one frame interval at both 60 Hz and 120 Hz.
        XCTAssertGreaterThan(EncoderRateLimits.hevcIdleFlushDelay(fps: 60), 1.0 / 60.0)
        XCTAssertGreaterThan(EncoderRateLimits.hevcIdleFlushDelay(fps: 120), 1.0 / 120.0)
        XCTAssertEqual(EncoderRateLimits.hevcIdleFlushDelay(fps: 60), 0.022, accuracy: 0.0001)
        XCTAssertEqual(EncoderRateLimits.hevcIdleFlushDelay(fps: 120), 0.012, accuracy: 0.0001)
    }

    func testUnpaced444USBLaneGate() {
        // 60 Hz: Landscape, Portrait, More/Most Space, iPad 11"/mini, and USB-2 80 Mbps all qualify (P1-344).
        XCTAssertTrue(EncoderRateLimits.useUnpaced444USBLane(
            tenBit: true, wifi: false, fps: 60, width: 2732, height: 2048, bitrateMbps: 200
        ))
        XCTAssertTrue(EncoderRateLimits.useUnpaced444USBLane(
            tenBit: true, wifi: false, fps: 60, width: 2048, height: 2732, bitrateMbps: 200
        ))
        XCTAssertTrue(EncoderRateLimits.useUnpaced444USBLane(
            tenBit: true, wifi: false, fps: 60, width: 2388, height: 1668, bitrateMbps: 110
        ))
        XCTAssertTrue(EncoderRateLimits.useUnpaced444USBLane(
            tenBit: true, wifi: false, fps: 60, width: 2266, height: 1488, bitrateMbps: 80
        ))
        // 120 Hz ProMotion (Discussion #5 / K-092): iPad Pro 13"/11" at 110, 160, and 200 Mbps all qualify.
        XCTAssertTrue(EncoderRateLimits.useUnpaced444USBLane(
            tenBit: true, wifi: false, fps: 120, width: 2752, height: 2064, bitrateMbps: 160
        ))
        XCTAssertTrue(EncoderRateLimits.useUnpaced444USBLane(
            tenBit: true, wifi: false, fps: 120, width: 2752, height: 2064, bitrateMbps: 200
        ))
        XCTAssertTrue(EncoderRateLimits.useUnpaced444USBLane(
            tenBit: true, wifi: false, fps: 120, width: 2752, height: 2064, bitrateMbps: 110
        ))
        XCTAssertTrue(EncoderRateLimits.useUnpaced444USBLane(
            tenBit: true, wifi: false, fps: 120, width: 2420, height: 1668, bitrateMbps: 160
        ))
        // Non-10-bit, Wi-Fi, < 60 Hz, invalid dimensions, or low bitrate (< 80 Mbps) stay off.
        XCTAssertFalse(EncoderRateLimits.useUnpaced444USBLane(
            tenBit: false, wifi: false, fps: 60, width: 2732, height: 2048, bitrateMbps: 200
        ))
        XCTAssertFalse(EncoderRateLimits.useUnpaced444USBLane(
            tenBit: false, wifi: false, fps: 120, width: 2752, height: 2064, bitrateMbps: 160
        ))
        XCTAssertFalse(EncoderRateLimits.useUnpaced444USBLane(
            tenBit: true, wifi: true, fps: 60, width: 2732, height: 2048, bitrateMbps: 200
        ))
        XCTAssertFalse(EncoderRateLimits.useUnpaced444USBLane(
            tenBit: true, wifi: true, fps: 120, width: 2752, height: 2064, bitrateMbps: 160
        ))
        XCTAssertFalse(EncoderRateLimits.useUnpaced444USBLane(
            tenBit: true, wifi: false, fps: 30, width: 2732, height: 2048, bitrateMbps: 200
        ))
        XCTAssertFalse(EncoderRateLimits.useUnpaced444USBLane(
            tenBit: true, wifi: false, fps: 0, width: 2732, height: 2048, bitrateMbps: 200
        ))
        XCTAssertFalse(EncoderRateLimits.useUnpaced444USBLane(
            tenBit: true, wifi: false, fps: 60, width: 0, height: 2048, bitrateMbps: 200
        ))
        XCTAssertFalse(EncoderRateLimits.useUnpaced444USBLane(
            tenBit: true, wifi: false, fps: 120, width: 2752, height: 0, bitrateMbps: 160
        ))
        XCTAssertFalse(EncoderRateLimits.useUnpaced444USBLane(
            tenBit: true, wifi: false, fps: 60, width: 2732, height: 2048, bitrateMbps: 60
        ))
        XCTAssertFalse(EncoderRateLimits.useUnpaced444USBLane(
            tenBit: true, wifi: false, fps: 120, width: 2752, height: 2064, bitrateMbps: 60
        ))
    }
}

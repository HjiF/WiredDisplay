import XCTest
import WDHostCore

final class AcousticStageTests: XCTestCase {
    func testLowPassPassesBassAndAttenuatesTreble() {
        var bassFilter = BiquadLowPass(cutoffHz: 380, sampleRate: 48_000)
        var trebleFilter = BiquadLowPass(cutoffHz: 380, sampleRate: 48_000)
        var bassPeak: Float = 0
        var treblePeak: Float = 0
        for i in 0..<2400 {
            let t = Double(i) / 48_000.0
            let b = abs(bassFilter.process(Float(sin(2.0 * .pi * 100.0 * t))))
            let h = abs(trebleFilter.process(Float(sin(2.0 * .pi * 4000.0 * t))))
            if i >= 480 { // after transient settle
                bassPeak = max(bassPeak, b)
                treblePeak = max(treblePeak, h)
            }
        }
        XCTAssertGreaterThan(bassPeak, 0.95, "100 Hz bass should pass through nearly unattenuated")
        XCTAssertLessThan(treblePeak, 0.02, "4 kHz treble should be attenuated by >34 dB to prevent comb filtering")
    }

    func testStandardPlacementIsBitExactNoOp() {
        let samples: [Int16] = [12345, -23456, Int16.max, Int16.min]
        XCTAssertEqual(AcousticStageDSP.processIPadSamples(samples, channels: 2, placement: .standard), samples)
    }

    func testLeftRightPlacementSeparatesChannelsWithoutClipping() {
        // Pure Left impulse + full-scale extreme pair
        let samples: [Int16] = [20_000, 0, Int16.max, Int16.min]
        let leftMode = AcousticStageDSP.processIPadSamples(samples, channels: 2, placement: .leftOfMac)
        let rightMode = AcousticStageDSP.processIPadSamples(samples, channels: 2, placement: .rightOfMac)
        let leftAvg = (Int(leftMode[0]) + Int(leftMode[1])) / 2
        let rightAvg = (Int(rightMode[0]) + Int(rightMode[1])) / 2
        XCTAssertGreaterThan(leftAvg, rightAvg * 3, "Pure-left audio should be much stronger on iPad when iPad is on the left")
    }

    func testMacMirrorAboveMacBandPassesWarmBodyAndSuppressesSubBassAndTreble() {
        var dspSub = AcousticStageDSP()
        var dspWarm = AcousticStageDSP()
        var dspTreble = AcousticStageDSP()
        let frames = 4096
        var subL = (0..<frames).map { Float(sin(2.0 * .pi * 40.0 * Double($0) / 48_000.0)) }
        var subR = subL
        var warmL = (0..<frames).map { Float(sin(2.0 * .pi * 130.0 * Double($0) / 48_000.0)) }
        var warmR = warmL
        var highL = (0..<frames).map { Float(sin(2.0 * .pi * 5000.0 * Double($0) / 48_000.0)) }
        var highR = highL

        subL.withUnsafeMutableBufferPointer { lp in subR.withUnsafeMutableBufferPointer { rp in
            dspSub.processMacMirror(left: lp.baseAddress, right: rp.baseAddress, frames: frames, placement: .aboveMac)
        } }
        warmL.withUnsafeMutableBufferPointer { lp in warmR.withUnsafeMutableBufferPointer { rp in
            dspWarm.processMacMirror(left: lp.baseAddress, right: rp.baseAddress, frames: frames, placement: .aboveMac)
        } }
        highL.withUnsafeMutableBufferPointer { lp in highR.withUnsafeMutableBufferPointer { rp in
            dspTreble.processMacMirror(left: lp.baseAddress, right: rp.baseAddress, frames: frames, placement: .aboveMac)
        } }

        let subPeak = subL[1500...].map(abs).max() ?? 0
        let warmPeak = warmL[1500...].map(abs).max() ?? 0
        let highPeak = highL[1500...].map(abs).max() ?? 0
        XCTAssertLessThan(subPeak, 0.22, "40 Hz sub-bass should be rolled off to prevent Mac mini driver excursion")
        XCTAssertGreaterThan(warmPeak, 0.70, "130 Hz tight bass foundation should remain strong and clean")
        XCTAssertLessThan(highPeak, warmPeak * 0.55, "5 kHz treble should be rolled off (-8.5 dB) to prevent smearing iPad highs")

        // Center-panned (mono) bass/vocals on iPad stay strong (~0.96x) and hot peaks never hard-clip
        let monoSamples: [Int16] = [10_000, 10_000, -12_000, -12_000]
        let aboveMono = AcousticStageDSP.processIPadSamples(monoSamples, channels: 2, placement: .aboveMac)
        XCTAssertEqual(aboveMono[0], 9_600)
        XCTAssertEqual(aboveMono[1], 9_600)
        let hotStereo: [Int16] = [Int16.max, -Int16.max]
        let aboveHot = AcousticStageDSP.processIPadSamples(hotStereo, channels: 2, placement: .aboveMac)
        XCTAssertLessThan(abs(Int(aboveHot[0])), Int(Int16.max), "Soft limiter must prevent hard-clipping on hot stereo peaks")
    }

    func testSpeakerProfileAutoClassificationAndLowEndPreservation() {
        XCTAssertEqual(MacSpeakerProfile.classify(modelIdentifier: "com.apple.macmini-m6", isBuiltInSpeaker: true), .macMiniBuiltIn)
        XCTAssertEqual(MacSpeakerProfile.classify(modelIdentifier: "com.apple.macstudio-m4", isBuiltInSpeaker: true), .macStudioBuiltIn)
        XCTAssertEqual(MacSpeakerProfile.classify(modelIdentifier: "com.apple.macpro-m2", isBuiltInSpeaker: true), .macProBuiltIn)
        XCTAssertEqual(MacSpeakerProfile.classify(modelIdentifier: "com.apple.macbookpro-16-m4", isBuiltInSpeaker: true), .multiSpeakerBuiltIn)
        XCTAssertEqual(MacSpeakerProfile.classify(modelIdentifier: "com.apple.imac-24-m4", isBuiltInSpeaker: true), .multiSpeakerBuiltIn)
        XCTAssertEqual(MacSpeakerProfile.classify(modelIdentifier: "com.apple.macmini-m6", isBuiltInSpeaker: false), .fullRangeExternal)

        XCTAssertEqual(MacSpeakerProfile.currentMacSFSymbol(modelIdentifier: "com.apple.macmini-m6"), "macmini.fill")
        XCTAssertEqual(MacSpeakerProfile.currentMacSFSymbol(modelIdentifier: "com.apple.macbookpro-14"), "laptopcomputer")
        XCTAssertEqual(MacSpeakerProfile.currentMacSFSymbol(modelIdentifier: "com.apple.imac-24"), "desktopcomputer")

        // Verify MacBook/iMac profile preserves 80 Hz deep bass cleanly without over-cutting
        var mbpDSP = AcousticStageDSP(speakerProfile: .multiSpeakerBuiltIn)
        let frames = 4096
        var bassL = (0..<frames).map { Float(0.7 * sin(2.0 * .pi * 80.0 * Double($0) / 48_000.0)) }
        var bassR = bassL
        bassL.withUnsafeMutableBufferPointer { lp in bassR.withUnsafeMutableBufferPointer { rp in
            mbpDSP.processMacMirror(left: lp.baseAddress, right: rp.baseAddress, frames: frames, placement: .aboveMac)
        } }
        let peak80Hz = bassL[1500...].map(abs).max() ?? 0
        XCTAssertGreaterThan(peak80Hz, 0.50, "MacBook/iMac multi-speaker profile should preserve 80 Hz deep bass")
    }

    func testStereoTestChunksAndRecommendedDelayPresets() {
        XCTAssertEqual(AcousticStageDSP.recommendedSyncDelayMs(isWiFi: false), 45)
        XCTAssertEqual(AcousticStageDSP.recommendedSyncDelayMs(isWiFi: true), 65)

        let chunks = AcousticStageDSP.generateStereoTestChunks()
        XCTAssertGreaterThan(chunks.count, 100)
        // First active chime is pure Left (non-zero L, zero R)
        let leftChime = chunks[10]
        var maxL = 0, maxR = 0
        for i in stride(from: 0, to: leftChime.count, by: 2) {
            maxL = max(maxL, abs(Int(leftChime[i])))
            maxR = max(maxR, abs(Int(leftChime[i + 1])))
        }
        XCTAssertGreaterThan(maxL, 1000)
        XCTAssertEqual(maxR, 0)
    }

    func testIPadStageDSPWidensHighStageLiftsMidAndAvoidsClipping() {
        var dspMid = IPadStageDSP()
        var dspRef = IPadStageDSP()
        var dspWideLow = IPadStageDSP()
        var dspWideHigh = IPadStageDSP()
        let frames = 4096

        func measureMonoPeak(freqHz: Double, dsp: inout IPadStageDSP) -> Double {
            var input = [Int16](repeating: 0, count: frames * 2)
            for i in 0..<frames {
                let s = Int16((0.5 * sin(2.0 * .pi * freqHz * Double(i) / 48_000.0) * 32767.0).rounded())
                input[i * 2] = s
                input[i * 2 + 1] = s
            }
            let out = dsp.process(input, channels: 2, placement: .aboveMac)
            var peak = 0.0
            for i in 1500..<frames {
                peak = max(peak, abs(Double(out[i * 2])) / 32767.0)
            }
            return peak
        }

        // 1.35 kHz mid presence should sit clearly above 4.5 kHz reference band
        let midPeak = measureMonoPeak(freqHz: 1350, dsp: &dspMid)
        let refPeak = measureMonoPeak(freqHz: 4500, dsp: &dspRef)
        XCTAssertGreaterThan(midPeak, refPeak * 1.10, "1.35 kHz mid band should have a gentle +1.3 dB lift over upper mids")

        // Pure Side (L = +x, R = -x): >220 Hz (1 kHz) should be much wider than <120 Hz (80 Hz bass-tight mono)
        func measureSideGain(freqHz: Double, dsp: inout IPadStageDSP) -> Double {
            var input = [Int16](repeating: 0, count: frames * 2)
            for i in 0..<frames {
                let s = Int16((0.35 * sin(2.0 * .pi * freqHz * Double(i) / 48_000.0) * 32767.0).rounded())
                input[i * 2] = s
                input[i * 2 + 1] = -s
            }
            let out = dsp.process(input, channels: 2, placement: .aboveMac)
            var peak = 0.0
            for i in 1500..<frames {
                let side = abs(Double(out[i * 2]) - Double(out[i * 2 + 1])) * 0.5 / 32767.0
                peak = max(peak, side)
            }
            return peak
        }
        let lowSide = measureSideGain(freqHz: 80, dsp: &dspWideLow)
        let highSide = measureSideGain(freqHz: 1000, dsp: &dspWideHigh)
        XCTAssertGreaterThan(highSide, lowSide * 1.35, "Stereo width above 220 Hz should be wider while sub-120 Hz bass stays mono-tight")

        // Full-scale hot stereo signal must never hard-clip to Int16.max
        var dspHot = IPadStageDSP()
        let hot = [Int16](repeating: Int16.max, count: 960)
        let outHot = dspHot.process(hot, channels: 2, placement: .aboveMac)
        XCTAssertTrue(outHot.allSatisfy { abs(Int($0)) < Int(Int16.max) }, "Envelope limiter must prevent hard-clipping")

        // iPad speaker profile classification
        XCTAssertEqual(IPadSpeakerProfile.classify(modelIdentifier: "iPad16,5", modelName: "iPad Pro 13-inch (M4)"), .proQuadSpeaker)
        XCTAssertEqual(IPadSpeakerProfile.classify(modelIdentifier: "iPad14,10", modelName: "iPad Air 13-inch (M2)"), .airAndStandardStereo)
        XCTAssertEqual(IPadSpeakerProfile.classify(modelIdentifier: "iPad16,1", modelName: "iPad mini (A17 Pro)"), .miniCompactStereo)

        // Per-unit friendly test sequence has distinct Mac solo, iPad L->R solo, and Combined segments
        let seq = AcousticStageDSP.generatePerUnitTestSequence()
        XCTAssertGreaterThan(seq.macOnly.count, 40)
        XCTAssertGreaterThan(seq.iPadOnly.count, 80)
        XCTAssertGreaterThan(seq.combined.count, 50)
    }

    func testFollowDisplayPositionMappingAndHeadlessFallback() {
        XCTAssertEqual(SpeakerPlacement.from(displayPosition: .left), .leftOfMac)
        XCTAssertEqual(SpeakerPlacement.from(displayPosition: .right), .rightOfMac)
        XCTAssertEqual(SpeakerPlacement.from(displayPosition: .above), .aboveMac)
        XCTAssertEqual(SpeakerPlacement.from(displayPosition: .below), .belowMac)

        // Extended display with Follow Display ON tracks display position
        XCTAssertEqual(
            SpeakerPlacement.effective(manual: .standard, followDisplay: true, displayPosition: .left),
            .leftOfMac
        )
        XCTAssertEqual(
            SpeakerPlacement.effective(manual: .aboveMac, followDisplay: true, displayPosition: .below),
            .belowMac
        )
        // Headless Mac (displayPosition == nil) falls back to manual choice
        XCTAssertEqual(
            SpeakerPlacement.effective(manual: .aboveMac, followDisplay: true, displayPosition: nil),
            .aboveMac
        )
        // Follow Display OFF keeps manual choice even when extended
        XCTAssertEqual(
            SpeakerPlacement.effective(manual: .aboveMac, followDisplay: false, displayPosition: .left),
            .aboveMac
        )
    }

    func testMacHardwareFamilyDetection() {
        XCTAssertEqual(MacHardwareFamily.detect(modelIdentifier: "com.apple.macmini-m6"), .macMini)
        XCTAssertEqual(MacHardwareFamily.detect(modelIdentifier: "com.apple.macstudio-m4"), .macStudio)
        XCTAssertEqual(MacHardwareFamily.detect(modelIdentifier: "com.apple.macbookpro-16-2026"), .macBook)
        XCTAssertEqual(MacHardwareFamily.detect(modelIdentifier: "com.apple.macpro-2023"), .macPro)
        XCTAssertEqual(MacHardwareFamily.detect(modelIdentifier: "com.apple.imac-24"), .iMac)
        XCTAssertEqual(MacHardwareFamily.macMini.displayName, "Mac mini")
        XCTAssertEqual(MacHardwareFamily.macStudio.sfSymbol, "macstudio.fill")
    }
}

/// Review N-2: changing the speaker placement never steps the waveform.
final class PlacementCrossfadeTests: XCTestCase {
    private let frames = 4800
    private let rawSlope = Float(0.4 * 2.0 * Double.pi * 440.0 / 48_000.0)

    private func sine(_ count: Int, offset: Int) -> [Float] {
        (0..<count).map { Float(0.4 * sin(2.0 * .pi * 440.0 * Double($0 + offset) / 48_000.0)) }
    }

    /// The largest sample-to-sample jump right after a switch, compared with the steady
    /// jumps just before it.
    private func macJump(from: SpeakerPlacement, to: SpeakerPlacement) -> (atSwitch: Float, steady: Float) {
        var dsp = AcousticStageDSP()
        var l1 = sine(frames, offset: 0), r1 = l1
        l1.withUnsafeMutableBufferPointer { lp in r1.withUnsafeMutableBufferPointer { rp in
            dsp.processMacMirror(left: lp.baseAddress, right: rp.baseAddress, frames: frames, placement: from)
        } }
        var l2 = sine(frames, offset: frames), r2 = l2
        l2.withUnsafeMutableBufferPointer { lp in r2.withUnsafeMutableBufferPointer { rp in
            dsp.processMacMirror(left: lp.baseAddress, right: rp.baseAddress, frames: frames, placement: to)
        } }
        let steady = (frames - 200..<frames - 1).map { abs(l1[$0 + 1] - l1[$0]) }.max() ?? 0
        let atSwitch = ([abs(l2[0] - l1[frames - 1])] + (0..<480).map { abs(l2[$0 + 1] - l2[$0]) }).max() ?? 0
        return (atSwitch, steady)
    }

    func testMacMirrorSwitchesWithoutAStep() {
        let pairs: [(SpeakerPlacement, SpeakerPlacement)] = [
            (.aboveMac, .standard), (.standard, .aboveMac), (.aboveMac, .leftOfMac), (.rightOfMac, .standard),
        ]
        for (from, to) in pairs {
            let jump = macJump(from: from, to: to)
            // Either side's steady slope is the limit; the dry 440 Hz sine moves at most rawSlope per sample.
            XCTAssertLessThan(jump.atSwitch, max(jump.steady, rawSlope) * 1.2, "\(from) -> \(to)")
        }
    }

    func testIPadStageSwitchesWithoutAStep() {
        for (from, to) in [(SpeakerPlacement.aboveMac, SpeakerPlacement.standard), (.standard, .leftOfMac), (.leftOfMac, .aboveMac)] {
            var dsp = IPadStageDSP()
            func block(_ offset: Int) -> [Int16] {
                sine(frames, offset: offset).flatMap { [Int16(($0 * 32767).rounded()), Int16(($0 * 32767).rounded())] }
            }
            let a = dsp.process(block(0), channels: 2, placement: from)
            let b = dsp.process(block(frames), channels: 2, placement: to)
            let left = { (x: [Int16]) in stride(from: 0, to: x.count, by: 2).map { Float(x[$0]) } }
            let la = left(a), lb = left(b)
            let steady = (frames - 200..<frames - 1).map { abs(la[$0 + 1] - la[$0]) }.max() ?? 0
            let atSwitch = ([abs(lb[0] - la[frames - 1])] + (0..<480).map { abs(lb[$0 + 1] - lb[$0]) }).max() ?? 0
            XCTAssertLessThan(atSwitch, max(steady, rawSlope * 32767) * 1.2, "\(from) -> \(to)")
        }
    }
}

import Foundation
#if canImport(UniformTypeIdentifiers)
import UniformTypeIdentifiers
#endif

/// Physical placement of the iPad relative to the Mac when **Both Speakers (Mac + iPad)** is active.
/// Shapes the Mac mirror and iPad stereo feeds to avoid treble comb-filtering and widen the soundstage.
public enum SpeakerPlacement: String, CaseIterable, Sendable {
    /// Identical stereo on both Mac and iPad (classic Both Speakers behavior).
    case standard
    /// iPad positioned above a Mac mini (primary display): Mac plays a warm low-pass bass fill
    /// (< 380 Hz, immune to treble comb-filtering) while iPad plays full crisp wide stereo.
    case aboveMac
    /// iPad positioned below the Mac/monitor (closest to the listener): iPad leads crisp wide
    /// stereo while the Mac adds warm ambient depth above.
    case belowMac
    /// iPad positioned to the left of the Mac: iPad emphasizes Left, Mac emphasizes Right.
    case leftOfMac
    /// iPad positioned to the right of the Mac: Mac emphasizes Left, iPad emphasizes Right.
    case rightOfMac

    public var title: String {
        switch self {
        case .standard: return "Standard"
        case .aboveMac: return "Above"
        case .belowMac: return "Below"
        case .leftOfMac: return "Left"
        case .rightOfMac: return "Right"
        }
    }

    public var detail: String {
        switch self {
        case .standard:
            return "Identical stereo on both Mac and iPad."
        case .aboveMac:
            return "iPad above Mac: Mac adds bass-mid body (auto-tuned for your Mac speaker) while iPad plays wide stereo."
        case .belowMac:
            return "iPad below Mac: iPad leads close wide stereo while Mac adds warm ambient depth above."
        case .leftOfMac:
            return "iPad on the left: iPad leads the left channel, Mac leads the right."
        case .rightOfMac:
            return "iPad on the right: Mac leads the left channel, iPad leads the right."
        }
    }

    /// Maps an Extended Display arrangement side to its matching physical speaker placement.
    public static func from(displayPosition: DisplayPosition) -> SpeakerPlacement {
        switch displayPosition {
        case .above: return .aboveMac
        case .below: return .belowMac
        case .left:  return .leftOfMac
        case .right: return .rightOfMac
        }
    }

    /// Resolves the active speaker placement: when `followDisplay` is enabled and the Mac is
    /// in Extended Display mode (`displayPosition != nil`), follows the virtual display's side;
    /// otherwise keeps the user's manual choice (including headless single-screen setups).
    public static func effective(
        manual: SpeakerPlacement,
        followDisplay: Bool,
        displayPosition: DisplayPosition?
    ) -> SpeakerPlacement {
        if followDisplay, let pos = displayPosition {
            return from(displayPosition: pos)
        }
        return manual
    }
}

/// Hardware speaker capability profile for the Mac mirror in `.aboveMac` mode.
/// Auto-detected from the Mac model (via CoreTypes UTType) and CoreAudio output transport.
public enum MacSpeakerProfile: String, Sendable, Equatable {
    /// Mac mini built-in compact single driver: 90 Hz sub-bass protection + gentle treble shelf.
    case macMiniBuiltIn
    /// Mac Studio built-in driver (larger chassis): 75 Hz HPF + gentle treble shelf.
    case macStudioBuiltIn
    /// Mac Pro built-in driver: 70 Hz HPF + gentle treble shelf.
    case macProBuiltIn
    /// MacBook Pro / MacBook Air / iMac built-in multi-speaker array: 50 Hz HPF + subtle treble shelf.
    case multiSpeakerBuiltIn
    /// External speakers, monitors, USB DAC, HDMI, Bluetooth, or 3.5 mm line-out:
    /// full-range passband with DC rumble protection only.
    case fullRangeExternal

    /// Classifies a Mac from its UTType/model identifier string and whether output is built-in speaker.
    public static func classify(modelIdentifier: String, isBuiltInSpeaker: Bool) -> MacSpeakerProfile {
        guard isBuiltInSpeaker else { return .fullRangeExternal }
        let id = modelIdentifier.lowercased()
        if id.contains("macmini") { return .macMiniBuiltIn }
        if id.contains("macstudio") { return .macStudioBuiltIn }
        if id.contains("macpro") { return .macProBuiltIn }
        return .multiSpeakerBuiltIn
    }

    /// Resolves the current Mac's CoreTypes UTType identifier (works on Intel and Apple Silicon
    /// `Mac14,x`–`Mac18,x`+), falling back to raw `hw.model`.
    public static func currentMacModelIdentifier() -> String {
        var size = 0
        sysctlbyname("hw.model", nil, &size, nil, 0)
        guard size > 0 else { return "" }
        var buf = [CChar](repeating: 0, count: size)
        sysctlbyname("hw.model", &buf, &size, nil, 0)
        let hwModel = String(decoding: buf.prefix { $0 != 0 }.map(UInt8.init), as: UTF8.self)
        #if canImport(UniformTypeIdentifiers)
        if let uti = UTType(tag: hwModel,
                            tagClass: UTTagClass(rawValue: "com.apple.device-model-code"),
                            conformingTo: nil) {
            return uti.identifier
        }
        #endif
        return hwModel
    }

    /// Native SF Symbol matching the current Mac hardware family.
    public static func currentMacSFSymbol(modelIdentifier: String = currentMacModelIdentifier()) -> String {
        MacHardwareFamily.detect(modelIdentifier: modelIdentifier).sfSymbol
    }
}

/// Hardware form-factor family detected from the Mac's CoreTypes UTType / `hw.model`,
/// used to render matching device artwork and labels in Acoustic Placement.
public enum MacHardwareFamily: String, CaseIterable, Sendable, Equatable {
    case iMac
    case macBook
    case macMini
    case macStudio
    case macPro

    public static func detect(modelIdentifier: String = MacSpeakerProfile.currentMacModelIdentifier()) -> MacHardwareFamily {
        let id = modelIdentifier.lowercased()
        if id.contains("macbook") { return .macBook }
        if id.contains("macmini") { return .macMini }
        if id.contains("macstudio") { return .macStudio }
        if id.contains("macpro") { return .macPro }
        return .iMac
    }

    public var displayName: String {
        switch self {
        case .iMac:      return "iMac"
        case .macBook:   return "MacBook"
        case .macMini:   return "Mac mini"
        case .macStudio: return "Mac Studio"
        case .macPro:    return "Mac Pro"
        }
    }

    public var sfSymbol: String {
        switch self {
        case .iMac:      return "desktopcomputer"
        case .macBook:   return "laptopcomputer"
        case .macMini:   return "macmini.fill"
        case .macStudio: return "macstudio.fill"
        case .macPro:    return "macpro.gen3.fill"
        }
    }
}

/// Real-time safe 2nd-order Butterworth high-pass biquad filter (zero heap allocation).
/// Protects small Mac mini drivers from sub-bass over-excursion ("pok-pok" thumping).
public struct BiquadHighPass: Sendable {
    private let b0: Float, b1: Float, b2: Float
    private let a1: Float, a2: Float
    private var z1: Float = 0
    private var z2: Float = 0

    public init(cutoffHz: Double = 115, sampleRate: Double = 48_000) {
        let w0 = 2.0 * Double.pi * cutoffHz / sampleRate
        let cosW0 = cos(w0)
        let sinW0 = sin(w0)
        let q = sqrt(0.5)
        let alpha = sinW0 / (2.0 * q)
        let a0 = 1.0 + alpha
        self.b0 = Float(((1.0 + cosW0) * 0.5) / a0)
        self.b1 = Float((-(1.0 + cosW0)) / a0)
        self.b2 = Float(((1.0 + cosW0) * 0.5) / a0)
        self.a1 = Float((-2.0 * cosW0) / a0)
        self.a2 = Float((1.0 - alpha) / a0)
    }

    @inline(__always)
    public mutating func process(_ x: Float) -> Float {
        let y = b0 * x + z1
        z1 = b1 * x - a1 * y + z2
        z2 = b2 * x - a2 * y
        return y
    }

    public mutating func reset() {
        z1 = 0
        z2 = 0
    }
}

/// Real-time safe 2nd-order Butterworth low-pass biquad filter (zero heap allocation).
/// Used on the Mac mini mirror speaker in `.aboveMac` mode so treble never comb-filters
/// against the iPad's speakers while low frequencies (< 380 Hz) add natural warmth and body.
public struct BiquadLowPass: Sendable {
    private let b0: Float, b1: Float, b2: Float
    private let a1: Float, a2: Float
    private var z1: Float = 0
    private var z2: Float = 0

    public init(cutoffHz: Double = 380, sampleRate: Double = 48_000) {
        let w0 = 2.0 * Double.pi * cutoffHz / sampleRate
        let cosW0 = cos(w0)
        let sinW0 = sin(w0)
        let q = sqrt(0.5) // Butterworth maximally flat passband (Q = 0.7071)
        let alpha = sinW0 / (2.0 * q)
        let a0 = 1.0 + alpha
        self.b0 = Float(((1.0 - cosW0) * 0.5) / a0)
        self.b1 = Float((1.0 - cosW0) / a0)
        self.b2 = Float(((1.0 - cosW0) * 0.5) / a0)
        self.a1 = Float((-2.0 * cosW0) / a0)
        self.a2 = Float((1.0 - alpha) / a0)
    }

    @inline(__always)
    public mutating func process(_ x: Float) -> Float {
        // Transposed Direct Form II: numerically stable and branch-free for audio IO threads.
        let y = b0 * x + z1
        z1 = b1 * x - a1 * y + z2
        z2 = b2 * x - a2 * y
        return y
    }

    public mutating func reset() {
        z1 = 0
        z2 = 0
    }
}

/// Real-time safe 1st-order low-pass filter (6 dB/oct, zero heap allocation).
/// Introduces minimal phase shift in the bass-mid band (100–600 Hz) so the Mac speaker sums
/// constructively in phase with the iPad above instead of cancelling mid-bass detail.
public struct OnePoleLowPass: Sendable {
    private let alpha: Float
    private var state: Float = 0

    public init(cutoffHz: Double = 1400, sampleRate: Double = 48_000) {
        self.alpha = Float(1.0 - exp(-2.0 * Double.pi * cutoffHz / sampleRate))
    }

    @inline(__always)
    public mutating func process(_ x: Float) -> Float {
        state += alpha * (x - state)
        return state
    }

    public mutating func reset() {
        state = 0
    }
}

/// Real-time safe 2nd-order Peaking EQ biquad filter (Audio EQ Cookbook, zero heap allocation).
/// Adds warm, round bass-mid body (~185 Hz) to small Mac speakers so cutting sub-bass never sounds hollow.
public struct BiquadPeakingEQ: Sendable {
    private let b0: Float, b1: Float, b2: Float
    private let a1: Float, a2: Float
    private var z1: Float = 0
    private var z2: Float = 0

    public init(centerHz: Double = 185, q: Double = 0.85, gainDB: Double = 2.8, sampleRate: Double = 48_000) {
        let a = pow(10.0, gainDB / 40.0)
        let w0 = 2.0 * Double.pi * centerHz / sampleRate
        let cosW0 = cos(w0)
        let sinW0 = sin(w0)
        let alpha = sinW0 / (2.0 * q)
        let a0 = 1.0 + alpha / a
        self.b0 = Float((1.0 + alpha * a) / a0)
        self.b1 = Float((-2.0 * cosW0) / a0)
        self.b2 = Float((1.0 - alpha * a) / a0)
        self.a1 = Float((-2.0 * cosW0) / a0)
        self.a2 = Float((1.0 - alpha / a) / a0)
    }

    @inline(__always)
    public mutating func process(_ x: Float) -> Float {
        let y = b0 * x + z1
        z1 = b1 * x - a1 * y + z2
        z2 = b2 * x - a2 * y
        return y
    }

    public mutating func reset() {
        z1 = 0
        z2 = 0
    }
}

/// Real-time safe 2nd-order High-Shelf biquad filter (Audio EQ Cookbook, zero heap allocation).
/// Gently tames upper treble on the Mac speaker so the iPad above leads crisp vocals & highs
/// without muffling the Mac's natural midrange or altering its factory speaker voicing.
public struct BiquadHighShelf: Sendable {
    private let b0: Float, b1: Float, b2: Float
    private let a1: Float, a2: Float
    private var z1: Float = 0
    private var z2: Float = 0

    public init(cutoffHz: Double = 2400, gainDB: Double = -3.5, sampleRate: Double = 48_000) {
        let a = pow(10.0, gainDB / 40.0)
        let w0 = 2.0 * Double.pi * cutoffHz / sampleRate
        let cosW0 = cos(w0)
        let sinW0 = sin(w0)
        let alpha = sinW0 * sqrt(0.5) // Butterworth maximally flat shelf (S = 1.0)
        let twoSqrtAAlpha = 2.0 * sqrt(a) * alpha
        let a0 = (a + 1.0) - (a - 1.0) * cosW0 + twoSqrtAAlpha
        self.b0 = Float((a * ((a + 1.0) + (a - 1.0) * cosW0 + twoSqrtAAlpha)) / a0)
        self.b1 = Float((-2.0 * a * ((a - 1.0) + (a + 1.0) * cosW0)) / a0)
        self.b2 = Float((a * ((a + 1.0) + (a - 1.0) * cosW0 - twoSqrtAAlpha)) / a0)
        self.a1 = Float((2.0 * ((a - 1.0) - (a + 1.0) * cosW0)) / a0)
        self.a2 = Float(((a + 1.0) - (a - 1.0) * cosW0 - twoSqrtAAlpha) / a0)
    }

    @inline(__always)
    public mutating func process(_ x: Float) -> Float {
        let y = b0 * x + z1
        z1 = b1 * x - a1 * y + z2
        z2 = b2 * x - a2 * y
        return y
    }

    public mutating func reset() {
        z1 = 0
        z2 = 0
    }
}

/// Real-time safe stereo-linked peak-envelope limiter (zero heap allocation, 0 ms latency).
///
/// Unlike a per-sample `tanh` waveshaper (which bends sine waves above threshold and injects
/// odd harmonic distortion), this tracks `max(|L|, |R|)` with a fast 0.5 ms attack and smooth
/// 60 ms release, applying identical gain reduction to both channels so the sound stays round,
/// clean, and stereo-stable. A high 0.96 -> 0.995 safety catch protects only instant <0.5 ms peaks.
public struct StereoEnvelopeLimiter: Sendable {
    private let threshold: Float
    private let attackCoeff: Float
    private let releaseCoeff: Float
    private var envelope: Float = 0

    public init(threshold: Float = 0.88, attackMs: Double = 0.5, releaseMs: Double = 60.0, sampleRate: Double = 48_000) {
        self.threshold = threshold
        self.attackCoeff = Float(1.0 - exp(-1.0 / max(1.0, attackMs * 0.001 * sampleRate)))
        self.releaseCoeff = Float(1.0 - exp(-1.0 / max(1.0, releaseMs * 0.001 * sampleRate)))
    }

    @inline(__always)
    public mutating func process(left: Float, right: Float) -> (Float, Float) {
        let peak = max(abs(left), abs(right))
        let coeff = peak > envelope ? attackCoeff : releaseCoeff
        envelope += coeff * (peak - envelope)
        let gain: Float = envelope > threshold ? (threshold / envelope) : 1.0
        return (Self.safetyCatch(left * gain), Self.safetyCatch(right * gain))
    }

    @inline(__always)
    public mutating func processMono(_ x: Float) -> Float {
        let peak = abs(x)
        let coeff = peak > envelope ? attackCoeff : releaseCoeff
        envelope += coeff * (peak - envelope)
        let gain: Float = envelope > threshold ? (threshold / envelope) : 1.0
        return Self.safetyCatch(x * gain)
    }

    public mutating func reset() {
        envelope = 0
    }

    @inline(__always)
    private static func safetyCatch(_ x: Float) -> Float {
        let start: Float = 0.96
        let ceiling: Float = 0.995
        let ax = abs(x)
        if ax <= start { return x }
        let headroom = ceiling - start
        let compressed = start + headroom * tanh((ax - start) / headroom)
        return x >= 0 ? compressed : -compressed
    }
}

/// RT-safe acoustic DSP for Dual-Speaker placement (`HostAudioBridge`).
public struct AcousticStageDSP: Sendable {
    public let speakerProfile: MacSpeakerProfile
    private var highPassLeft: BiquadHighPass
    private var highPassRight: BiquadHighPass
    private var warmBodyLeft: BiquadPeakingEQ
    private var warmBodyRight: BiquadPeakingEQ
    private var boxyCutLeft: BiquadPeakingEQ
    private var boxyCutRight: BiquadPeakingEQ
    private var highShelfLeft: BiquadHighShelf
    private var highShelfRight: BiquadHighShelf
    private var crossfeedLowPassL: OnePoleLowPass
    private var crossfeedLowPassR: OnePoleLowPass
    private var limiter: StereoEnvelopeLimiter
    private let aboveMacLevel: Float
    private var lastPlacement: SpeakerPlacement = .standard
    /// The placement a running crossfade comes from.
    private var fadeFrom: SpeakerPlacement = .standard
    private var hasPlayed = false
    /// 10 ms (480 frames @ 48 kHz) linear crossfade counter for clickless placement switches.
    private var crossfadeRemaining = 0
    private static let crossfadeFrames = 480

    public init(speakerProfile: MacSpeakerProfile = .macMiniBuiltIn) {
        self.speakerProfile = speakerProfile
        self.crossfeedLowPassL = OnePoleLowPass(cutoffHz: 1200, sampleRate: 48_000)
        self.crossfeedLowPassR = OnePoleLowPass(cutoffHz: 1200, sampleRate: 48_000)
        switch speakerProfile {
        case .macMiniBuiltIn:
            // Clean 200 Hz 2-way acoustic crossover: tight bass punch at 115 Hz (+0.6 dB),
            // broad cabinet mud clearance at 320 Hz (-3.5 dB, Q=0.75), and deep upper roll-off
            // (-8.5 dB > 750 Hz) so the mono Mac speaker never piles up muffled 250-800 Hz energy
            // or smears the iPad's stereo mids and highs.
            highPassLeft = BiquadHighPass(cutoffHz: 80, sampleRate: 48_000)
            highPassRight = BiquadHighPass(cutoffHz: 80, sampleRate: 48_000)
            warmBodyLeft = BiquadPeakingEQ(centerHz: 115, q: 1.1, gainDB: 0.6, sampleRate: 48_000)
            warmBodyRight = BiquadPeakingEQ(centerHz: 115, q: 1.1, gainDB: 0.6, sampleRate: 48_000)
            boxyCutLeft = BiquadPeakingEQ(centerHz: 320, q: 0.75, gainDB: -3.5, sampleRate: 48_000)
            boxyCutRight = BiquadPeakingEQ(centerHz: 320, q: 0.75, gainDB: -3.5, sampleRate: 48_000)
            highShelfLeft = BiquadHighShelf(cutoffHz: 750, gainDB: -8.5, sampleRate: 48_000)
            highShelfRight = BiquadHighShelf(cutoffHz: 750, gainDB: -8.5, sampleRate: 48_000)
            aboveMacLevel = 0.84
            limiter = StereoEnvelopeLimiter(threshold: 0.90)
        case .macStudioBuiltIn:
            highPassLeft = BiquadHighPass(cutoffHz: 65, sampleRate: 48_000)
            highPassRight = BiquadHighPass(cutoffHz: 65, sampleRate: 48_000)
            warmBodyLeft = BiquadPeakingEQ(centerHz: 105, q: 1.1, gainDB: 0.5, sampleRate: 48_000)
            warmBodyRight = BiquadPeakingEQ(centerHz: 105, q: 1.1, gainDB: 0.5, sampleRate: 48_000)
            boxyCutLeft = BiquadPeakingEQ(centerHz: 320, q: 0.75, gainDB: -3.2, sampleRate: 48_000)
            boxyCutRight = BiquadPeakingEQ(centerHz: 320, q: 0.75, gainDB: -3.2, sampleRate: 48_000)
            highShelfLeft = BiquadHighShelf(cutoffHz: 800, gainDB: -8.0, sampleRate: 48_000)
            highShelfRight = BiquadHighShelf(cutoffHz: 800, gainDB: -8.0, sampleRate: 48_000)
            aboveMacLevel = 0.86
            limiter = StereoEnvelopeLimiter(threshold: 0.90)
        case .macProBuiltIn:
            highPassLeft = BiquadHighPass(cutoffHz: 60, sampleRate: 48_000)
            highPassRight = BiquadHighPass(cutoffHz: 60, sampleRate: 48_000)
            warmBodyLeft = BiquadPeakingEQ(centerHz: 100, q: 1.1, gainDB: 0.5, sampleRate: 48_000)
            warmBodyRight = BiquadPeakingEQ(centerHz: 100, q: 1.1, gainDB: 0.5, sampleRate: 48_000)
            boxyCutLeft = BiquadPeakingEQ(centerHz: 310, q: 0.75, gainDB: -3.0, sampleRate: 48_000)
            boxyCutRight = BiquadPeakingEQ(centerHz: 310, q: 0.75, gainDB: -3.0, sampleRate: 48_000)
            highShelfLeft = BiquadHighShelf(cutoffHz: 850, gainDB: -7.5, sampleRate: 48_000)
            highShelfRight = BiquadHighShelf(cutoffHz: 850, gainDB: -7.5, sampleRate: 48_000)
            aboveMacLevel = 0.86
            limiter = StereoEnvelopeLimiter(threshold: 0.90)
        case .multiSpeakerBuiltIn:
            // MacBook Pro / MacBook Air / iMac multi-speaker array: keep deep woofer bass intact.
            highPassLeft = BiquadHighPass(cutoffHz: 45, sampleRate: 48_000)
            highPassRight = BiquadHighPass(cutoffHz: 45, sampleRate: 48_000)
            warmBodyLeft = BiquadPeakingEQ(centerHz: 95, q: 1.0, gainDB: 0.4, sampleRate: 48_000)
            warmBodyRight = BiquadPeakingEQ(centerHz: 95, q: 1.0, gainDB: 0.4, sampleRate: 48_000)
            boxyCutLeft = BiquadPeakingEQ(centerHz: 300, q: 0.80, gainDB: -2.6, sampleRate: 48_000)
            boxyCutRight = BiquadPeakingEQ(centerHz: 300, q: 0.80, gainDB: -2.6, sampleRate: 48_000)
            highShelfLeft = BiquadHighShelf(cutoffHz: 950, gainDB: -6.5, sampleRate: 48_000)
            highShelfRight = BiquadHighShelf(cutoffHz: 950, gainDB: -6.5, sampleRate: 48_000)
            aboveMacLevel = 0.88
            limiter = StereoEnvelopeLimiter(threshold: 0.90)
        case .fullRangeExternal:
            // External speakers / monitors / DAC / line-out: clean low-mid separation.
            highPassLeft = BiquadHighPass(cutoffHz: 30, sampleRate: 48_000)
            highPassRight = BiquadHighPass(cutoffHz: 30, sampleRate: 48_000)
            warmBodyLeft = BiquadPeakingEQ(centerHz: 90, q: 1.0, gainDB: 0.2, sampleRate: 48_000)
            warmBodyRight = BiquadPeakingEQ(centerHz: 90, q: 1.0, gainDB: 0.2, sampleRate: 48_000)
            boxyCutLeft = BiquadPeakingEQ(centerHz: 280, q: 0.85, gainDB: -1.2, sampleRate: 48_000)
            boxyCutRight = BiquadPeakingEQ(centerHz: 280, q: 0.85, gainDB: -1.2, sampleRate: 48_000)
            highShelfLeft = BiquadHighShelf(cutoffHz: 1800, gainDB: -3.5, sampleRate: 48_000)
            highShelfRight = BiquadHighShelf(cutoffHz: 1800, gainDB: -3.5, sampleRate: 48_000)
            aboveMacLevel = 0.90
            limiter = StereoEnvelopeLimiter(threshold: 0.92)
        }
    }

    /// Processes planar Float32 stereo samples in-place on the Mac mirror render thread.
    /// Zero heap allocations, zero locks.
    ///
    /// A placement change crossfades over 10 ms from the old placement's output to
    /// the new one's, both computed from the same running filters, so the waveform
    /// never steps (review N-2: going back to Standard used to start at 0.5x dry).
    public mutating func processMacMirror(left: UnsafeMutablePointer<Float>?,
                                          right: UnsafeMutablePointer<Float>?,
                                          frames: Int,
                                          placement: SpeakerPlacement) {
        if placement != lastPlacement {
            if lastPlacement == .standard && crossfadeRemaining == 0 {
                // Leaving a steady Standard: the filters were idle, so start them clean.
                // The new output fades in from zero weight, so their warm-up is not heard.
                resetFilters()
            }
            // A change during a fade continues from the placement playing now. Before
            // the first sound there is nothing to fade from.
            fadeFrom = lastPlacement
            lastPlacement = placement
            crossfadeRemaining = hasPlayed ? Self.crossfadeFrames : 0
        }
        guard frames > 0, let left else { return }
        hasPlayed = true
        // Steady Standard: the Mac plays the source untouched.
        if placement == .standard && crossfadeRemaining == 0 { return }
        guard let right else {
            processMono(left, frames: frames, placement: placement)
            return
        }
        for i in 0..<frames {
            let rawL = left[i], rawR = right[i]
            let shaped = shape(rawL, rawR)
            let new = Self.select(placement, raw: (rawL, rawR), shaped: shaped)
            guard crossfadeRemaining > 0 else {
                let (l, r) = limiter.process(left: new.0, right: new.1)
                left[i] = l
                right[i] = r
                continue
            }
            let alpha = 1.0 - Float(crossfadeRemaining) / Float(Self.crossfadeFrames)
            crossfadeRemaining -= 1
            let old = Self.select(fadeFrom, raw: (rawL, rawR), shaped: shaped)
            let out: (Float, Float)
            switch (fadeFrom == .standard, placement == .standard) {
            case (true, false):
                let wet = limiter.process(left: new.0, right: new.1)
                out = (rawL * (1 - alpha) + wet.0 * alpha, rawR * (1 - alpha) + wet.1 * alpha)
            case (false, true):
                let wet = limiter.process(left: old.0, right: old.1)
                out = (wet.0 * (1 - alpha) + rawL * alpha, wet.1 * (1 - alpha) + rawR * alpha)
            case (true, true):
                out = (rawL, rawR)
            case (false, false):
                out = limiter.process(left: old.0 * (1 - alpha) + new.0 * alpha,
                                      right: old.1 * (1 - alpha) + new.1 * alpha)
            }
            left[i] = out.0
            right[i] = out.1
        }
    }

    /// Every stage's output for one stereo sample; all filters advance together.
    private struct Shaped {
        var aboveL: Float, aboveR: Float
        var baseL: Float, baseR: Float
        var crossL: Float, crossR: Float
    }

    @inline(__always)
    private mutating func shape(_ rawL: Float, _ rawR: Float) -> Shaped {
        let baseL = boxyCutLeft.process(warmBodyLeft.process(highPassLeft.process(rawL))) * aboveMacLevel
        let baseR = boxyCutRight.process(warmBodyRight.process(highPassRight.process(rawR))) * aboveMacLevel
        // The high shelf is linear, so shelving the scaled signal equals scaling the shelved one.
        return Shaped(aboveL: highShelfLeft.process(baseL), aboveR: highShelfRight.process(baseR),
                      baseL: baseL, baseR: baseR,
                      crossL: crossfeedLowPassL.process(baseL), crossR: crossfeedLowPassR.process(baseR))
    }

    /// The pre-limiter output of a placement.
    @inline(__always)
    private static func select(_ placement: SpeakerPlacement, raw: (Float, Float), shaped s: Shaped) -> (Float, Float) {
        switch placement {
        case .standard:
            return raw
        case .aboveMac:
            // Transparent, profile-adaptive shaping: protects small drivers from sub-bass
            // excursion and gently shelves treble.
            return (s.aboveL, s.aboveR)
        case .belowMac:
            // The iPad sits closest to the listener, so the Mac trims slightly (-0.5 dB).
            return (s.aboveL * 0.94, s.aboveR * 0.94)
        case .leftOfMac:
            // iPad on the left: the Mac emphasizes Right with a <1.2 kHz low-passed Left crossfeed.
            return (0.24 * s.crossL + 0.80 * s.baseR, 0.12 * s.crossL + 0.92 * s.baseR)
        case .rightOfMac:
            // iPad on the right: the Mac emphasizes Left with a <1.2 kHz low-passed Right crossfeed.
            return (0.92 * s.baseL + 0.12 * s.crossR, 0.80 * s.baseL + 0.24 * s.crossR)
        }
    }

    /// One channel: only Above and Below shape it; Left and Right need stereo and pass it on.
    private mutating func processMono(_ left: UnsafeMutablePointer<Float>, frames: Int, placement: SpeakerPlacement) {
        func mono(_ p: SpeakerPlacement, raw: Float, shaped: Float) -> (value: Float, wet: Bool) {
            switch p {
            case .aboveMac: return (shaped, true)
            case .belowMac: return (shaped * 0.94, true)
            case .standard, .leftOfMac, .rightOfMac: return (raw, false)
            }
        }
        for i in 0..<frames {
            let raw = left[i]
            let shaped = highShelfLeft.process(
                boxyCutLeft.process(warmBodyLeft.process(highPassLeft.process(raw))) * aboveMacLevel)
            let new = mono(placement, raw: raw, shaped: shaped)
            guard crossfadeRemaining > 0 else {
                left[i] = new.wet ? limiter.processMono(new.value) : new.value
                continue
            }
            let alpha = 1.0 - Float(crossfadeRemaining) / Float(Self.crossfadeFrames)
            crossfadeRemaining -= 1
            let old = mono(fadeFrom, raw: raw, shaped: shaped)
            if old.wet && new.wet {
                left[i] = limiter.processMono(old.value * (1 - alpha) + new.value * alpha)
            } else {
                let oldOut = old.wet ? limiter.processMono(old.value) : old.value
                let newOut = new.wet ? limiter.processMono(new.value) : new.value
                left[i] = oldOut * (1 - alpha) + newOut * alpha
            }
        }
    }

    private mutating func resetFilters() {
        highPassLeft.reset()
        highPassRight.reset()
        warmBodyLeft.reset()
        warmBodyRight.reset()
        boxyCutLeft.reset()
        boxyCutRight.reset()
        highShelfLeft.reset()
        highShelfRight.reset()
        crossfeedLowPassL.reset()
        crossfeedLowPassR.reset()
        limiter.reset()
    }

    /// Recommended Sync delay (ms) for Both Speakers based on active transport.
    public static func recommendedSyncDelayMs(isWiFi: Bool) -> Double {
        isWiFi ? 65 : 45
    }

    /// Per-unit speaker test sequence: Mac solo -> iPad Left -> iPad Right -> Combined warm chord.
    public struct PerUnitTestSequence: Sendable {
        public let macOnly: [[Int16]]
        public let iPadOnly: [[Int16]]
        public let combined: [[Int16]]
    }

    /// Synthesizes a friendly warm marimba/bell chord sequence for per-unit speaker verification:
    /// 1. Mac Speaker solo (warm C4 + G4 fifth)
    /// 2. iPad Left (E4 + B4) then iPad Right (G4 + D5)
    /// 3. Combined Mac + iPad (soft Cmaj9 chord) so the user hears sync & soundstage lock together.
    public static func generatePerUnitTestSequence(sampleRate: Int = 48_000, chunkFrames: Int = 480) -> PerUnitTestSequence {
        func renderChord(freqs: [Double], leftGain: Double, rightGain: Double, durationSec: Double, gapSec: Double) -> [Int16] {
            let toneFrames = Int(Double(sampleRate) * durationSec)
            let gapFrames = Int(Double(sampleRate) * gapSec)
            let amp = (0.24 / max(1.0, sqrt(Double(freqs.count)))) * Double(Int16.max)
            var out: [Int16] = []
            out.reserveCapacity((toneFrames + gapFrames) * 2)
            for i in 0..<toneFrames {
                let t = Double(i) / Double(sampleRate)
                let p = Double(i) / Double(toneFrames)
                // Friendly marimba-like envelope: smooth 12 ms rise + gentle natural exponential decay + tail fade
                let attack = min(1.0, t / 0.012)
                let decay = exp(-3.4 * p)
                let tailFade = p > 0.85 ? max(0.0, (1.0 - p) / 0.15) : 1.0
                let env = (0.5 - 0.5 * cos(.pi * attack)) * decay * tailFade
                var sample = 0.0
                for f in freqs {
                    // Warm fundamental + gentle 2nd harmonic + faint 3rd harmonic bell bloom
                    sample += 0.82 * sin(2.0 * .pi * f * t)
                        + 0.14 * sin(2.0 * .pi * f * 2.0 * t) * exp(-5.0 * p)
                        + 0.04 * sin(2.0 * .pi * f * 3.0 * t) * exp(-8.0 * p)
                }
                let v = sample * env * amp
                out.append(clampInt16(Float(v * leftGain)))
                out.append(clampInt16(Float(v * rightGain)))
            }
            out.append(contentsOf: repeatElement(Int16(0), count: gapFrames * 2))
            return out
        }

        func split(_ interleaved: [Int16]) -> [[Int16]] {
            let chunkSamples = chunkFrames * 2
            var chunks: [[Int16]] = []
            chunks.reserveCapacity((interleaved.count + chunkSamples - 1) / chunkSamples)
            var offset = 0
            while offset < interleaved.count {
                let end = min(offset + chunkSamples, interleaved.count)
                var slice = Array(interleaved[offset..<end])
                if slice.count < chunkSamples {
                    slice.append(contentsOf: repeatElement(Int16(0), count: chunkSamples - slice.count))
                }
                chunks.append(slice)
                offset = end
            }
            return chunks
        }

        // 1. Mac Speaker solo (warm C4 + G4)
        let macRaw = renderChord(freqs: [261.63, 392.00], leftGain: 0.85, rightGain: 0.85, durationSec: 0.50, gapSec: 0.14)
        // 2. iPad Left (E4 + B4) -> iPad Right (G4 + D5)
        var iPadRaw = renderChord(freqs: [329.63, 493.88], leftGain: 1.0, rightGain: 0.0, durationSec: 0.44, gapSec: 0.10)
        iPadRaw.append(contentsOf: renderChord(freqs: [392.00, 587.33], leftGain: 0.0, rightGain: 1.0, durationSec: 0.44, gapSec: 0.14))
        // 3. Combined Mac + iPad (warm Cmaj9 chord)
        let combinedRaw = renderChord(freqs: [261.63, 329.63, 392.00, 587.33], leftGain: 0.85, rightGain: 0.85, durationSec: 0.65, gapSec: 0.08)

        return PerUnitTestSequence(macOnly: split(macRaw), iPadOnly: split(iPadRaw), combined: split(combinedRaw))
    }

    /// Generates a friendly Left -> Center -> Right stereo chime sequence (48 kHz Int16 stereo)
    /// split into 10 ms packets (480 frames each).
    public static func generateStereoTestChunks(sampleRate: Int = 48_000, chunkFrames: Int = 480) -> [[Int16]] {
        let seq = generatePerUnitTestSequence(sampleRate: sampleRate, chunkFrames: chunkFrames)
        return seq.iPadOnly + seq.combined
    }

    /// Processes interleaved Int16 stereo samples for the iPad speaker when Both Speakers is active.
    /// Returns the original array untouched for `.standard` (zero copy).
    public static func processIPadSamples(_ samples: [Int16], channels: Int, placement: SpeakerPlacement) -> [Int16] {
        guard placement != .standard, channels == 2, samples.count >= 2 else { return samples }
        let frameCount = samples.count / 2
        var out = samples
        switch placement {
        case .standard:
            break
        case .aboveMac, .belowMac:
            // Keep center Mid full and warm (0.96x headroom) while gently widening Side (+14%),
            // with soft-knee limiting so hot deep-bass masters never hard-clip on iPad speakers.
            for i in 0..<frameCount {
                let idx = i * 2
                let l = Float(out[idx])
                let r = Float(out[idx + 1])
                let mid = (l + r) * 0.5 * 0.96
                let side = (l - r) * 0.5 * 1.14
                out[idx] = clampInt16Soft(mid + side)
                out[idx + 1] = clampInt16Soft(mid - side)
            }
        case .leftOfMac:
            // iPad is on the left -> emphasize Left channel while keeping natural stereo body.
            for i in 0..<frameCount {
                let idx = i * 2
                let l = Float(out[idx])
                let r = Float(out[idx + 1])
                out[idx] = clampInt16(0.92 * l + 0.12 * r)
                out[idx + 1] = clampInt16(0.75 * l + 0.28 * r)
            }
        case .rightOfMac:
            // iPad is on the right -> emphasize Right channel while keeping natural stereo body.
            for i in 0..<frameCount {
                let idx = i * 2
                let l = Float(out[idx])
                let r = Float(out[idx + 1])
                out[idx] = clampInt16(0.28 * l + 0.75 * r)
                out[idx + 1] = clampInt16(0.12 * l + 0.92 * r)
            }
        }
        return out
    }

    /// C1-smooth soft-knee limiter: linear up to `threshold`, smoothly compresses toward `ceiling`.
    @inline(__always)
    private static func softClip(_ x: Float, threshold: Float = 0.72, ceiling: Float = 0.92) -> Float {
        let ax = abs(x)
        if ax <= threshold { return x }
        let headroom = ceiling - threshold
        let compressed = threshold + headroom * tanh((ax - threshold) / headroom)
        return x >= 0 ? compressed : -compressed
    }

    @inline(__always)
    private static func clampInt16Soft(_ value: Float) -> Int16 {
        let norm = value / 32767.0
        let limited = softClip(norm, threshold: 0.90, ceiling: 0.995)
        return clampInt16(limited * 32767.0)
    }

    @inline(__always)
    private static func clampInt16(_ value: Float) -> Int16 {
        if value >= Float(Int16.max) { return Int16.max }
        if value <= Float(Int16.min) { return Int16.min }
        return Int16(value.rounded())
    }
}

/// Hardware speaker capability profile for the connected iPad.
/// Auto-detected from the iPad's model identifier / marketing name (via lockdownd or Hello).
public enum IPadSpeakerProfile: String, Sendable, Equatable {
    /// iPad Pro (11-inch / 13-inch / 12.9-inch) quad-speaker array: deeper bass response,
    /// balanced built-in mids, wide dispersion.
    case proQuadSpeaker
    /// iPad Air / iPad (10th/11th gen) dual landscape stereo speakers.
    case airAndStandardStereo
    /// iPad mini compact stereo speakers: needs slightly higher sub-bass protection and
    /// gentle warmth/mid support so small drivers stay round and distortion-free.
    case miniCompactStereo

    public static func classify(modelIdentifier: String?, modelName: String? = nil) -> IPadSpeakerProfile {
        let name = (modelName ?? "").lowercased()
        // Check "mini" and "air" before "pro" so "iPad mini (A17 Pro)" classifies as mini.
        if name.contains("mini") { return .miniCompactStereo }
        if name.contains("air") { return .airAndStandardStereo }
        if name.contains("ipad pro") || name.contains("pro") { return .proQuadSpeaker }

        let id = (modelIdentifier ?? "").lowercased()
        // Known iPad mini identifiers (mini 5 / 6 / A17 Pro)
        let minis: Set<String> = ["ipad11,1", "ipad11,2", "ipad14,1", "ipad14,2", "ipad16,1", "ipad16,2"]
        if minis.contains(id) { return .miniCompactStereo }
        // Known iPad Pro identifiers (2018-2025+ M1/M2/M4/M5)
        let pros: Set<String> = [
            "ipad8,1", "ipad8,2", "ipad8,3", "ipad8,4", "ipad8,5", "ipad8,6", "ipad8,7", "ipad8,8",
            "ipad8,9", "ipad8,10", "ipad8,11", "ipad8,12",
            "ipad13,4", "ipad13,5", "ipad13,6", "ipad13,7", "ipad13,8", "ipad13,9", "ipad13,10", "ipad13,11",
            "ipad14,3", "ipad14,4", "ipad14,5", "ipad14,6",
            "ipad16,3", "ipad16,4", "ipad16,5", "ipad16,6",
        ]
        if pros.contains(id) { return .proQuadSpeaker }
        return .airAndStandardStereo
    }
}

/// Real-time safe subtle early-reflection micro-space (zero heap allocation after init, 0 ms dry latency).
/// Adds a very faint (-20 dB) cross-channel acoustic bloom (7 ms / 11 ms, 300 Hz - 4.5 kHz) so
/// speakers sound open and alive in the room without adding audible reverb or smearing dialogue.
public struct SubtleMicroSpace: Sendable {
    private var bufL: [Float]
    private var bufR: [Float]
    private let delayL: Int
    private let delayR: Int
    private var writeIndex: Int = 0
    private var hpL: BiquadHighPass
    private var hpR: BiquadHighPass
    private var lpL: OnePoleLowPass
    private var lpR: OnePoleLowPass
    private let wetGain: Float

    public init(sampleRate: Double = 48_000, wetGain: Float = 0.095) {
        self.delayL = max(1, Int((0.007 * sampleRate).rounded())) // 7 ms
        self.delayR = max(1, Int((0.011 * sampleRate).rounded())) // 11 ms
        self.bufL = [Float](repeating: 0, count: self.delayL)
        self.bufR = [Float](repeating: 0, count: self.delayR)
        self.hpL = BiquadHighPass(cutoffHz: 300, sampleRate: sampleRate)
        self.hpR = BiquadHighPass(cutoffHz: 300, sampleRate: sampleRate)
        self.lpL = OnePoleLowPass(cutoffHz: 4500, sampleRate: sampleRate)
        self.lpR = OnePoleLowPass(cutoffHz: 4500, sampleRate: sampleRate)
        self.wetGain = wetGain
    }

    public mutating func reset() {
        for i in 0..<bufL.count { bufL[i] = 0 }
        for i in 0..<bufR.count { bufR[i] = 0 }
        writeIndex = 0
        hpL.reset()
        hpR.reset()
        lpL.reset()
        lpR.reset()
    }

    @inline(__always)
    public mutating func process(left: Float, right: Float) -> (Float, Float) {
        let idxL = writeIndex % delayL
        let idxR = writeIndex % delayR
        let delayedL = bufL[idxL]
        let delayedR = bufR[idxR]
        bufL[idxL] = lpL.process(hpL.process(left))
        bufR[idxR] = lpR.process(hpR.process(right))
        writeIndex &+= 1
        // Cross-feed early reflections softly (-20 dB) into the opposite channel for natural room width.
        return (left + delayedR * wetGain, right + delayedL * wetGain)
    }
}

/// Stateful, RT-safe stereo DSP for the iPad speaker stream (48 kHz Int16 stereo).
///
/// Auto-tuned per `IPadSpeakerProfile` (Pro quad-speaker, Air/standard stereo, mini compact)
/// for clean instrument separation, tight non-muddy low-end, clear mids, tamed highs, and sharp staging:
/// 1. Complementary HPF (95 / 110 / 125 Hz): prevents bass overlap/buildup with the Mac speaker.
/// 2. Mud-clearing cut (-1.6 dB @ 260 Hz, Q = 1.0): opens separation between bass and vocals.
/// 3. Clean mid presence (+1.3 to +1.5 dB @ 1.25 kHz, Q = 0.85): brings vocals & instruments forward.
/// 4. Gentle high tame (-1.4 dB @ 6.5 kHz): keeps treble smooth and never dominant or harsh.
/// 5. Pure frequency-selective M/S staging: tight mono bass (<180 Hz Side -65%) + crisp wide stage
///    (>280 Hz Side +28%) with zero cross-channel delay blur.
/// 6. Low-pass crossfeed (<1.2 kHz) in Left/Right modes + Stereo-linked envelope limiter + TPDF dither.
public struct IPadStageDSP: Sendable {
    public let profile: IPadSpeakerProfile
    private var subGuardL: BiquadHighPass
    private var subGuardR: BiquadHighPass
    private var mudCutL: BiquadPeakingEQ
    private var mudCutR: BiquadPeakingEQ
    private var midLiftL: BiquadPeakingEQ
    private var midLiftR: BiquadPeakingEQ
    private var highTameL: BiquadHighShelf
    private var highTameR: BiquadHighShelf
    private var sideBassLowPass: OnePoleLowPass
    private var sideHighPass: BiquadHighPass
    private var crossfeedLowPassL: OnePoleLowPass
    private var crossfeedLowPassR: OnePoleLowPass
    private var limiter: StereoEnvelopeLimiter
    private var ditherState: UInt32 = 0x9E37_79B9
    private var lastPlacement: SpeakerPlacement = .standard

    public init(profile: IPadSpeakerProfile = .airAndStandardStereo, sampleRate: Double = 48_000) {
        self.profile = profile
        switch profile {
        case .proQuadSpeaker:
            self.subGuardL = BiquadHighPass(cutoffHz: 140, sampleRate: sampleRate)
            self.subGuardR = BiquadHighPass(cutoffHz: 140, sampleRate: sampleRate)
            self.mudCutL = BiquadPeakingEQ(centerHz: 280, q: 0.85, gainDB: -1.8, sampleRate: sampleRate)
            self.mudCutR = BiquadPeakingEQ(centerHz: 280, q: 0.85, gainDB: -1.8, sampleRate: sampleRate)
            self.midLiftL = BiquadPeakingEQ(centerHz: 1700, q: 0.90, gainDB: 1.3, sampleRate: sampleRate)
            self.midLiftR = BiquadPeakingEQ(centerHz: 1700, q: 0.90, gainDB: 1.3, sampleRate: sampleRate)
            self.highTameL = BiquadHighShelf(cutoffHz: 6800, gainDB: -1.6, sampleRate: sampleRate)
            self.highTameR = BiquadHighShelf(cutoffHz: 6800, gainDB: -1.6, sampleRate: sampleRate)
        case .airAndStandardStereo:
            self.subGuardL = BiquadHighPass(cutoffHz: 155, sampleRate: sampleRate)
            self.subGuardR = BiquadHighPass(cutoffHz: 155, sampleRate: sampleRate)
            self.mudCutL = BiquadPeakingEQ(centerHz: 280, q: 0.85, gainDB: -2.0, sampleRate: sampleRate)
            self.mudCutR = BiquadPeakingEQ(centerHz: 280, q: 0.85, gainDB: -2.0, sampleRate: sampleRate)
            self.midLiftL = BiquadPeakingEQ(centerHz: 1700, q: 0.90, gainDB: 1.5, sampleRate: sampleRate)
            self.midLiftR = BiquadPeakingEQ(centerHz: 1700, q: 0.90, gainDB: 1.5, sampleRate: sampleRate)
            self.highTameL = BiquadHighShelf(cutoffHz: 6800, gainDB: -1.8, sampleRate: sampleRate)
            self.highTameR = BiquadHighShelf(cutoffHz: 6800, gainDB: -1.8, sampleRate: sampleRate)
        case .miniCompactStereo:
            self.subGuardL = BiquadHighPass(cutoffHz: 165, sampleRate: sampleRate)
            self.subGuardR = BiquadHighPass(cutoffHz: 165, sampleRate: sampleRate)
            self.mudCutL = BiquadPeakingEQ(centerHz: 290, q: 0.85, gainDB: -2.0, sampleRate: sampleRate)
            self.mudCutR = BiquadPeakingEQ(centerHz: 290, q: 0.85, gainDB: -2.0, sampleRate: sampleRate)
            self.midLiftL = BiquadPeakingEQ(centerHz: 1750, q: 0.90, gainDB: 1.6, sampleRate: sampleRate)
            self.midLiftR = BiquadPeakingEQ(centerHz: 1750, q: 0.90, gainDB: 1.6, sampleRate: sampleRate)
            self.highTameL = BiquadHighShelf(cutoffHz: 6800, gainDB: -2.0, sampleRate: sampleRate)
            self.highTameR = BiquadHighShelf(cutoffHz: 6800, gainDB: -2.0, sampleRate: sampleRate)
        }
        self.sideBassLowPass = OnePoleLowPass(cutoffHz: 160, sampleRate: sampleRate)
        self.sideHighPass = BiquadHighPass(cutoffHz: 450, sampleRate: sampleRate)
        self.crossfeedLowPassL = OnePoleLowPass(cutoffHz: 1200, sampleRate: sampleRate)
        self.crossfeedLowPassR = OnePoleLowPass(cutoffHz: 1200, sampleRate: sampleRate)
        self.limiter = StereoEnvelopeLimiter(threshold: 0.90, sampleRate: sampleRate)
    }

    public mutating func reset() {
        subGuardL.reset()
        subGuardR.reset()
        mudCutL.reset()
        mudCutR.reset()
        midLiftL.reset()
        midLiftR.reset()
        highTameL.reset()
        highTameR.reset()
        sideBassLowPass.reset()
        sideHighPass.reset()
        crossfeedLowPassL.reset()
        crossfeedLowPassR.reset()
        limiter.reset()
    }

    /// Processes interleaved Int16 stereo samples continuously across packets.
    /// `.standard` returns the original buffer untouched (bit-exact zero copy).
    /// The placement a running crossfade comes from, and its frames left (10 ms).
    private var fadeFrom: SpeakerPlacement = .standard
    private var hasPlayed = false
    private var crossfadeRemaining = 0
    private static let crossfadeFrames = 480

    /// A placement change crossfades over 10 ms from the old placement's output to
    /// the new one's, computed from the same running filters (review N-2).
    public mutating func process(_ samples: [Int16], channels: Int, placement: SpeakerPlacement) -> [Int16] {
        if placement != lastPlacement {
            if lastPlacement == .standard && crossfadeRemaining == 0 { reset() }
            fadeFrom = lastPlacement
            lastPlacement = placement
            // Before the first sound there is nothing to fade from.
            crossfadeRemaining = hasPlayed ? Self.crossfadeFrames : 0
        }
        guard channels == 2, samples.count >= 2 else { return samples }
        hasPlayed = true
        if placement == .standard && crossfadeRemaining == 0 { return samples }

        let frameCount = samples.count / 2
        var out = samples
        let invScale: Float = 1.0 / 32767.0
        for i in 0..<frameCount {
            let idx = i * 2
            let inL = Float(out[idx]) * invScale
            let inR = Float(out[idx + 1]) * invScale
            let shaped = shape(inL, inR)
            let new = Self.select(placement, raw: (inL, inR), shaped: shaped)
            let result: (Float, Float)
            if crossfadeRemaining > 0 {
                let alpha = 1.0 - Float(crossfadeRemaining) / Float(Self.crossfadeFrames)
                crossfadeRemaining -= 1
                let old = Self.select(fadeFrom, raw: (inL, inR), shaped: shaped)
                switch (fadeFrom == .standard, placement == .standard) {
                case (true, false):
                    let wet = limiter.process(left: new.0, right: new.1)
                    result = (inL * (1 - alpha) + wet.0 * alpha, inR * (1 - alpha) + wet.1 * alpha)
                case (false, true):
                    let wet = limiter.process(left: old.0, right: old.1)
                    result = (wet.0 * (1 - alpha) + inL * alpha, wet.1 * (1 - alpha) + inR * alpha)
                case (true, true):
                    result = (inL, inR)
                case (false, false):
                    result = limiter.process(left: old.0 * (1 - alpha) + new.0 * alpha,
                                             right: old.1 * (1 - alpha) + new.1 * alpha)
                }
            } else {
                result = limiter.process(left: new.0, right: new.1)
            }
            out[idx] = ditheredInt16(result.0)
            out[idx + 1] = ditheredInt16(result.1)
        }
        return out
    }

    private struct Shaped {
        var eqL: Float, eqR: Float
        var wideSide: Float
        var crossL: Float, crossR: Float
    }

    /// Every stage for one stereo sample; all filters advance together.
    @inline(__always)
    private mutating func shape(_ inL: Float, _ inR: Float) -> Shaped {
        let eqL = highTameL.process(midLiftL.process(mudCutL.process(subGuardL.process(inL))))
        let eqR = highTameR.process(midLiftR.process(mudCutR.process(subGuardR.process(inR))))
        // Tight mono bass (<160 Hz Side -65%) + natural stereo width (>450 Hz Side +14%)
        // so center vocals stay dry and intimate without exaggerating vocal room reverb.
        let side = (eqL - eqR) * 0.5
        let wideSide = side - sideBassLowPass.process(side) * 0.65 + sideHighPass.process(side) * 0.14
        return Shaped(eqL: eqL, eqR: eqR, wideSide: wideSide,
                      crossL: crossfeedLowPassL.process(eqL), crossR: crossfeedLowPassR.process(eqR))
    }

    /// The pre-limiter output of a placement.
    @inline(__always)
    private static func select(_ placement: SpeakerPlacement, raw: (Float, Float), shaped s: Shaped) -> (Float, Float) {
        let headroomGain: Float = 0.92
        switch placement {
        case .standard:
            return raw
        case .aboveMac, .belowMac:
            let mid = (s.eqL + s.eqR) * 0.5
            return ((mid + s.wideSide) * headroomGain, (mid - s.wideSide) * headroomGain)
        case .leftOfMac:
            // iPad on the left: clean mud-free mid + tamed highs + <1.2 kHz R crossfeed.
            return ((0.92 * s.eqL + 0.12 * s.crossR) * headroomGain, (0.76 * s.eqL + 0.28 * s.crossR) * headroomGain)
        case .rightOfMac:
            // iPad on the right: clean mud-free mid + tamed highs + <1.2 kHz L crossfeed.
            return ((0.28 * s.crossL + 0.76 * s.eqR) * headroomGain, (0.12 * s.crossL + 0.92 * s.eqR) * headroomGain)
        }
    }

    /// Fast xorshift32 TPDF dither (+/- 1 LSB triangular distribution) for smooth quiet tails.
    @inline(__always)
    private mutating func nextUniform() -> Float {
        var x = ditherState
        x ^= x << 13
        x ^= x >> 17
        x ^= x << 5
        ditherState = x
        return Float(x & 0x00FF_FFFF) * (1.0 / 16_777_216.0)
    }

    @inline(__always)
    private mutating func ditheredInt16(_ normalized: Float) -> Int16 {
        let dither = nextUniform() - nextUniform()
        let scaled = normalized * 32767.0 + dither
        if scaled >= Float(Int16.max) { return Int16.max }
        if scaled <= Float(Int16.min) { return Int16.min }
        return Int16(scaled.rounded())
    }
}

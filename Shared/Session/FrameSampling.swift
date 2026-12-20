/// Which frames get a latency line in the logs. Host and iPad apply it to the same wire
/// timestamp, so the sampled frames match on both sides.
import Foundation

public enum FrameSampling {
    /// Opt in with --frame-trace (host) or -WDFrameTrace YES (iPad).
    /// Keep normal streaming on the sampled path to avoid per-frame logging overhead.
    public static let traceEnabled = CommandLine.arguments.contains("--frame-trace")
        || UserDefaults.standard.bool(forKey: "WDFrameTrace")

    /// A replay can never displace a live picture. A delayed conversion or decoder
    /// completion can never displace a newer picture.
    public static func mayReplace(current: UInt64, currentReplay: Bool,
                                  incoming: UInt64, incomingReplay: Bool) -> Bool {
        if incomingReplay && !currentReplay { return false }
        return incoming >= current
    }

    /// One frame in `every`, about one line per 5 s at 60 Hz.
    public static let every: UInt64 = 300

    /// Uses microseconds: on Apple silicon the clock moves in 41.67 ns steps, so
    /// `nanos % 300` was true for 1 frame in 36 (audit LOG-01).
    public static func isSampled(_ timestampNanos: UInt64) -> Bool {
        traceEnabled || (timestampNanos / 1_000) % every == 0
    }
}

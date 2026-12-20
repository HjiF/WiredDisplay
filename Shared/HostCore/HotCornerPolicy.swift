import CoreGraphics

/// Standard macOS Dock Hot Corner action codes (`com.apple.dock` `wvous-*-corner`).
public enum HotCornerAction: Int, Equatable, Sendable {
    case missionControl = 2
    case applicationWindows = 3
    case desktop = 4
    case startScreenSaver = 5
    case putDisplayToSleep = 10
    case launchpad = 11
    case notificationCenter = 12
    case lockScreen = 13
    case quickNote = 14
}

/// One corner's configured action and optional modifier requirement (`wvous-*-modifier`).
public struct HotCornerBinding: Equatable, Sendable {
    /// Standard Shift | Control | Option | Command mask in CGEventFlags / NSEvent.ModifierFlags.
    public static let modifierMask: UInt64 = 0x001E_0000

    public let action: HotCornerAction
    public let requiredModifierMask: UInt64

    public init(action: HotCornerAction, requiredModifierMask: UInt64 = 0) {
        self.action = action
        self.requiredModifierMask = requiredModifierMask & Self.modifierMask
    }

    public func matches(modifiers: UInt64) -> Bool {
        (modifiers & Self.modifierMask) == requiredModifierMask
    }
}

/// Snapshot of macOS Dock Hot Corners preferences (`com.apple.dock`).
public struct HotCornerConfig: Equatable, Sendable {
    public let bindings: [DisplayCorner: HotCornerBinding]

    public init(bindings: [DisplayCorner: HotCornerBinding] = [:]) {
        self.bindings = bindings
    }

    public func action(for corner: DisplayCorner, modifiers: UInt64) -> HotCornerAction? {
        guard let binding = bindings[corner], binding.matches(modifiers: modifiers) else {
            return nil
        }
        return binding.action
    }

    /// Reads the four `wvous-{tl,tr,bl,br}-{corner,modifier}` keys via the supplied lookup.
    public static func fromDockDefaults(_ readInt: (String) -> Int) -> HotCornerConfig {
        let specs: [(DisplayCorner, String)] = [
            (.topLeft, "tl"),
            (.topRight, "tr"),
            (.bottomLeft, "bl"),
            (.bottomRight, "br"),
        ]
        var bindings: [DisplayCorner: HotCornerBinding] = [:]
        for (corner, prefix) in specs {
            let code = readInt("wvous-\(prefix)-corner")
            guard let action = HotCornerAction(rawValue: code) else { continue }
            let modifier = UInt64(max(0, readInt("wvous-\(prefix)-modifier")))
            bindings[corner] = HotCornerBinding(action: action, requiredModifierMask: modifier)
        }
        return HotCornerConfig(bindings: bindings)
    }
}

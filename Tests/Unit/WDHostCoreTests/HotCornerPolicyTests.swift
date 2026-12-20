import Testing
@testable import WDHostCore

@Suite("HotCornerPolicy")
struct HotCornerPolicyTests {
    @Test("Parses all four Dock Hot Corner keys and ignores disabled codes")
    func parsesDockDefaults() {
        let prefs: [String: Int] = [
            "wvous-tl-corner": 2,
            "wvous-tl-modifier": 0,
            "wvous-tr-corner": 1, // disabled
            "wvous-tr-modifier": 0,
            "wvous-bl-corner": 3,
            "wvous-bl-modifier": 0x10_0000, // Command
            "wvous-br-corner": 4,
            "wvous-br-modifier": 0,
        ]
        let config = HotCornerConfig.fromDockDefaults { prefs[$0] ?? 0 }

        #expect(config.action(for: .topLeft, modifiers: 0) == .missionControl)
        #expect(config.action(for: .topRight, modifiers: 0) == nil)
        #expect(config.action(for: .bottomLeft, modifiers: 0) == nil)
        #expect(config.action(for: .bottomLeft, modifiers: 0x10_0000) == .applicationWindows)
        #expect(config.action(for: .bottomRight, modifiers: 0) == .desktop)
    }

    @Test("Ignores non-standard modifier bits like Caps Lock or device masks")
    func ignoresExtraFlagBits() {
        let binding = HotCornerBinding(action: .missionControl, requiredModifierMask: 0)
        // Caps Lock (0x10000) + numeric pad (0x200000) should not block a no-modifier hot corner
        #expect(binding.matches(modifiers: 0x0021_0000))
        // Holding Command (0x100000) should NOT match a no-modifier hot corner
        #expect(!binding.matches(modifiers: 0x0010_0000))
    }

    @Test("Requires exact modifier combination when configured")
    func requiresExactModifiers() {
        let cmdShift: UInt64 = 0x10_0000 | 0x02_0000
        let binding = HotCornerBinding(action: .lockScreen, requiredModifierMask: cmdShift)
        #expect(binding.matches(modifiers: cmdShift))
        #expect(!binding.matches(modifiers: 0x10_0000))
        #expect(!binding.matches(modifiers: 0))
    }
}

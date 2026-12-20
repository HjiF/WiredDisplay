import WDHostCore
import XCTest

final class AudioStreamStatusTests: XCTestCase {
    func testMacSoundOffWhenDriverMissingEvenIfIPadToggleOn() {
        XCTAssertFalse(AudioStreamStatus.macSoundActive(
            iPadSpeakerEnabled: true,
            driverLoaded: false,
            microphonePermission: true,
            macOutputIsIPad: false
        ))
    }

    func testMacSoundOffWhenMacOutputIsNotIPad() {
        XCTAssertFalse(AudioStreamStatus.macSoundActive(
            iPadSpeakerEnabled: true,
            driverLoaded: true,
            microphonePermission: true,
            macOutputIsIPad: false
        ))
    }

    func testMacSoundOffWhenMicrophonePermissionMissing() {
        XCTAssertFalse(AudioStreamStatus.macSoundActive(
            iPadSpeakerEnabled: true,
            driverLoaded: true,
            microphonePermission: false,
            macOutputIsIPad: true
        ))
    }

    func testMacSoundOnOnlyWhenAllRequirementsActive() {
        XCTAssertTrue(AudioStreamStatus.macSoundActive(
            iPadSpeakerEnabled: true,
            driverLoaded: true,
            microphonePermission: true,
            macOutputIsIPad: true
        ))
        XCTAssertFalse(AudioStreamStatus.macSoundActive(
            iPadSpeakerEnabled: false,
            driverLoaded: true,
            microphonePermission: true,
            macOutputIsIPad: true
        ))
    }

    func testIPadMicrophoneRequiresDriverAndToggle() {
        XCTAssertFalse(AudioStreamStatus.iPadMicrophoneActive(iPadMicrophoneEnabled: true, driverLoaded: false))
        XCTAssertFalse(AudioStreamStatus.iPadMicrophoneActive(iPadMicrophoneEnabled: false, driverLoaded: true))
        XCTAssertTrue(AudioStreamStatus.iPadMicrophoneActive(iPadMicrophoneEnabled: true, driverLoaded: true))
    }
}

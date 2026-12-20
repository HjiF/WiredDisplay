import XCTest
@testable import WDHostCore

final class AudioMigrationGuideTests: XCTestCase {
    func testBlocksHALRemovalUntilAllRequiredStepsPass() {
        var guide = AudioMigrationGuide()

        // 1. DriverKit not ready -> blocked.
        let s1 = guide.evaluate(halInstalled: true, driverKitStatus: .needsApproval, activeBackend: .hal, activeAudioSession: false)
        XCTAssertFalse(s1.step1DriverKitReady)
        XCTAssertFalse(s1.canOfferHALRemoval)
        XCTAssertNotNil(s1.halRemovalBlockedReason)

        // 2. DriverKit ready, still on HAL -> blocked until switched.
        let s2 = guide.evaluate(halInstalled: true, driverKitStatus: .ready, activeBackend: .hal, activeAudioSession: false)
        XCTAssertTrue(s2.step1DriverKitReady)
        XCTAssertFalse(s2.step2PlaybackVerified)
        XCTAssertFalse(s2.canOfferHALRemoval)

        // 3. Switched to DriverKit + playback verified, microphone still pending -> blocked.
        guide.playbackVerified = true
        let s3 = guide.evaluate(halInstalled: true, driverKitStatus: .ready, activeBackend: .driverKit, activeAudioSession: false)
        XCTAssertTrue(s3.step2PlaybackVerified)
        XCTAssertFalse(s3.step3MicrophoneDone)
        XCTAssertFalse(s3.canOfferHALRemoval)

        // 4. User skips microphone (M3: skipping mic must NOT block migration) + acknowledges coexistence -> allowed.
        guide.microphone = .skipped
        guide.coexistenceAcknowledged = true
        let s4 = guide.evaluate(halInstalled: true, driverKitStatus: .ready, activeBackend: .driverKit, activeAudioSession: false)
        XCTAssertTrue(s4.step3MicrophoneDone)
        XCTAssertTrue(s4.step3MicrophoneSkipped)
        XCTAssertTrue(s4.step4CoexistenceDone)
        XCTAssertTrue(s4.canOfferHALRemoval)
        XCTAssertNil(s4.halRemovalBlockedReason)
    }

    func testBlocksHALRemovalDuringActiveAudioSessionOrWhenHALMissing() {
        let guide = AudioMigrationGuide(playbackVerified: true, microphone: .verified, coexistenceAcknowledged: true)

        let busy = guide.evaluate(halInstalled: true, driverKitStatus: .ready, activeBackend: .driverKit, activeAudioSession: true)
        XCTAssertFalse(busy.canOfferHALRemoval)
        XCTAssertTrue(busy.halRemovalBlockedReason?.contains("Pause active audio") == true)

        let noHAL = guide.evaluate(halInstalled: false, driverKitStatus: .ready, activeBackend: .driverKit, activeAudioSession: false)
        XCTAssertFalse(noHAL.canOfferHALRemoval)
    }

    func testConfirmationCopyStatesConsequencesAndNoEmDash() {
        XCTAssertTrue(AudioMigrationGuide.halRemovalConfirmationMessage.contains("restarts Core Audio"))
        XCTAssertTrue(AudioMigrationGuide.halRemovalConfirmationMessage.contains("Camera and Touch ID are not affected"))
        XCTAssertTrue(AudioMigrationGuide.halRemovalConfirmationMessage.contains("reinstall"))
        XCTAssertFalse(AudioMigrationGuide.halRemovalConfirmationMessage.contains("—"))
        XCTAssertFalse(AudioMigrationGuide.coexistenceNote.contains("—"))
    }

    func testDirectHALUninstallPolicyRespectsBundledDriverKitAndActiveSession() {
        // HAL-only build, idle -> existing direct Uninstall behavior stays unchanged.
        XCTAssertEqual(
            AudioMigrationGuide.evaluateDirectHALUninstall(
                isDriverKitBundled: false,
                isCallOrRecordingActive: false
            ),
            .allowDirectUninstall
        )

        // Active audio/call session -> always blocked (both HAL-only and DriverKit builds).
        XCTAssertEqual(
            AudioMigrationGuide.evaluateDirectHALUninstall(
                isDriverKitBundled: false,
                isCallOrRecordingActive: true
            ),
            .blockedActiveSession
        )
        XCTAssertEqual(
            AudioMigrationGuide.evaluateDirectHALUninstall(
                isDriverKitBundled: true,
                isCallOrRecordingActive: true
            ),
            .blockedActiveSession
        )

        // DriverKit-bundled build, idle -> must go through guided migration (never direct sudo/remove).
        XCTAssertEqual(
            AudioMigrationGuide.evaluateDirectHALUninstall(
                isDriverKitBundled: true,
                isCallOrRecordingActive: false
            ),
            .requireGuidedMigration
        )

        // Popover footer copy matches visible controls in each build flavor.
        let bundledFooter = AudioMigrationGuide.classicPanelFooter(isDriverKitBundled: true)
        XCTAssertFalse(bundledFooter.contains("Uninstall"))
        XCTAssertTrue(bundledFooter.contains("Settings > Audio"))

        let halOnlyFooter = AudioMigrationGuide.classicPanelFooter(isDriverKitBundled: false)
        XCTAssertTrue(halOnlyFooter.contains("Install and Uninstall"))
    }
}

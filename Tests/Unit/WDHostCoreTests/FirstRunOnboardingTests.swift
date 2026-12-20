import WDHostCore
import XCTest

final class FirstRunOnboardingTests: XCTestCase {
    func testActiveStepFollowsLiveReadiness() {
        // Missing Screen Recording -> Step 1 regardless of other flags.
        let step1 = FirstRunReadiness(inApplications: false, screenRecording: false, pairedCount: 0, firstFrameSent: false)
        XCTAssertEqual(step1.activeStep, .screenAccess)
        XCTAssertTrue(step1.needsApplicationsBanner)

        // Screen Recording granted, waiting for first frame -> Step 2.
        let step2 = FirstRunReadiness(inApplications: true, screenRecording: true, pairedCount: 0, firstFrameSent: false)
        XCTAssertEqual(step2.activeStep, .connectIPad)
        XCTAssertFalse(step2.needsApplicationsBanner)
        XCTAssertFalse(step2.isAwaitingCodeConfirmation)

        // Second iPad pairing code active -> still Step 2 with code confirmation flag.
        let pairing = FirstRunReadiness(screenRecording: true, pairedCount: 1, firstFrameSent: false,
                                        pairingCode: "670 059", pairingDeviceName: "iPad Air")
        XCTAssertEqual(pairing.activeStep, .connectIPad)
        XCTAssertTrue(pairing.isAwaitingCodeConfirmation)

        // Only once the first video frame is sent -> Done.
        let done = FirstRunReadiness(screenRecording: true, pairedCount: 1, firstFrameSent: true)
        XCTAssertEqual(done.activeStep, .done)
    }

    func testMacFirstRunLaunchSkipsReturningUsersAndSeenVersion() {
        let fresh = FirstRunReadiness(screenRecording: false, pairedCount: 0, firstFrameSent: false)
        XCTAssertTrue(FirstRunLaunchPolicy.shouldShowMacFirstRun(seenVersion: 0, currentVersion: 2, readiness: fresh))
        XCTAssertFalse(FirstRunLaunchPolicy.shouldShowMacFirstRun(seenVersion: 2, currentVersion: 2, readiness: fresh))

        // Returning user who already has Screen Recording + a paired iPad is never interrupted.
        let returning = FirstRunReadiness(screenRecording: true, pairedCount: 1, firstFrameSent: false)
        XCTAssertFalse(FirstRunLaunchPolicy.shouldShowMacFirstRun(seenVersion: 0, currentVersion: 2, readiness: returning))

        // Already streaming a frame -> never show first-run wizard.
        let streaming = FirstRunReadiness(screenRecording: true, pairedCount: 0, firstFrameSent: true)
        XCTAssertFalse(FirstRunLaunchPolicy.shouldShowMacFirstRun(seenVersion: 0, currentVersion: 2, readiness: streaming))
    }

    func testIPadWhatsNewNeverInterruptsFirstRun() {
        // Brand-new user (empty lastSeenVersion): never show What's New before or right after Welcome.
        XCTAssertFalse(FirstRunLaunchPolicy.shouldShowIPadWhatsNew(
            onboardingDone: false, lastSeenVersion: "", currentVersion: "0.5.18"
        ))
        XCTAssertFalse(FirstRunLaunchPolicy.shouldShowIPadWhatsNew(
            onboardingDone: true, lastSeenVersion: "", currentVersion: "0.5.18"
        ))

        // Stamping current version on Welcome completion keeps What's New off on first run.
        let stamp = FirstRunLaunchPolicy.initialWhatsNewStamp(existingStamp: "", currentVersion: "0.5.18")
        XCTAssertEqual(stamp, "0.5.18")
        XCTAssertFalse(FirstRunLaunchPolicy.shouldShowIPadWhatsNew(
            onboardingDone: true, lastSeenVersion: stamp, currentVersion: "0.5.18"
        ))

        // Returning user upgrading from 0.5.17 -> 0.5.18 sees What's New once.
        XCTAssertTrue(FirstRunLaunchPolicy.shouldShowIPadWhatsNew(
            onboardingDone: true, lastSeenVersion: "0.5.17", currentVersion: "0.5.18"
        ))
    }

    func testFirstRunCopyHonestStatusAndNoForbiddenTerms() {
        let texts = [
            FirstRunCopy.macDoneTitle,
            FirstRunCopy.macDoneBody,
            FirstRunCopy.macScreenRecordingNoticeForIPad,
        ]
        for t in texts {
            XCTAssertFalse(t.contains("—"), "no em dashes in UI copy")
            XCTAssertFalse(t.localizedCaseInsensitiveContains("notarized"))
            XCTAssertFalse(t.localizedCaseInsensitiveContains("AES"))
            XCTAssertFalse(t.localizedCaseInsensitiveContains("HAL"))
            XCTAssertFalse(t.localizedCaseInsensitiveContains("TCC"))
        }
        // Per PM review: Mac never claims the desktop is already visible on iPad, only that it is being sent.
        XCTAssertTrue(FirstRunCopy.macDoneTitle.contains("being sent"))
    }
}

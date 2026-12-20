import WDHostCore
import XCTest

final class AudioExtensionStateTests: XCTestCase {
    func testSevenExplicitStatesResolution() {
        // 1. notInstalled
        XCTAssertEqual(AudioExtensionSnapshot().resolvedStatus(), .notInstalled)

        // 2. needsApproval
        XCTAssertEqual(
            AudioExtensionSnapshot(isAwaitingApproval: true).resolvedStatus(),
            .needsApproval
        )

        // 3. needsRestart (activate / replace / deactivate)
        XCTAssertEqual(
            AudioExtensionSnapshot(isEnabledInSystem: true, devicesLoadedInCoreAudio: true, pendingRestart: .replace).resolvedStatus(),
            .needsRestart(pendingAction: .replace)
        )
        XCTAssertEqual(
            AudioExtensionSnapshot(isUninstalling: true).resolvedStatus(),
            .needsRestart(pendingAction: .deactivate)
        )

        // 4. enabledDeviceUnavailable (installed/enabled != ready)
        XCTAssertEqual(
            AudioExtensionSnapshot(isEnabledInSystem: true, devicesLoadedInCoreAudio: false).resolvedStatus(),
            .enabledDeviceUnavailable
        )

        // 5. ready (both after sysextd confirmation and on cold-start when all 4 Core Audio devices exist)
        let ready = AudioExtensionSnapshot(isEnabledInSystem: true, devicesLoadedInCoreAudio: true).resolvedStatus()
        XCTAssertEqual(ready, .ready)
        XCTAssertTrue(ready.isReady)
        let coldStartReady = AudioExtensionSnapshot(isEnabledInSystem: false, devicesLoadedInCoreAudio: true).resolvedStatus()
        XCTAssertEqual(coldStartReady, .ready)

        // 6. disabledInSettings
        XCTAssertEqual(
            AudioExtensionSnapshot(hasDisabledEntry: true).resolvedStatus(),
            .disabledInSettings
        )

        // 7. failed
        XCTAssertEqual(
            AudioExtensionSnapshot(lastFailure: "Blocked by MDM policy").resolvedStatus(),
            .failed("Blocked by MDM policy")
        )
    }

    func testNonReadyStatesAreNeverReportedReady() {
        let nonReady: [AudioExtensionStatus] = [
            .notInstalled,
            .needsApproval,
            .needsRestart(pendingAction: .activate),
            .needsRestart(pendingAction: .deactivate),
            .enabledDeviceUnavailable,
            .disabledInSettings,
            .failed("error"),
        ]
        for state in nonReady {
            XCTAssertFalse(state.isReady, "\(state) must not be ready")
        }
    }

    func testVersionComparisonAndUpdateDowngradePolicy() {
        let v0518b34 = AudioExtensionVersion(shortVersion: "0.5.18", buildVersion: "34")
        let v0518b35 = AudioExtensionVersion(shortVersion: "0.5.18", buildVersion: "35")
        let v060b36 = AudioExtensionVersion(shortVersion: "0.6.0", buildVersion: "36")

        XCTAssertTrue(v0518b34 < v0518b35)
        XCTAssertTrue(v0518b35 < v060b36)
        XCTAssertTrue(AudioExtensionVersion.shouldOfferUpdate(active: v0518b34, bundled: v0518b35))
        XCTAssertFalse(AudioExtensionVersion.shouldOfferUpdate(active: v0518b35, bundled: v0518b35))
        XCTAssertFalse(AudioExtensionVersion.shouldOfferUpdate(active: v060b36, bundled: v0518b34))
        XCTAssertTrue(AudioExtensionVersion.isDowngrade(active: v060b36, bundled: v0518b34))
        XCTAssertFalse(AudioExtensionVersion.isDowngrade(active: v0518b34, bundled: v0518b34))
        XCTAssertFalse(AudioExtensionVersion.shouldOfferUpdate(active: nil, bundled: v0518b34))
    }

    func testLocationPolicyRequiresApplicationsFolder() {
        XCTAssertTrue(AudioExtensionLocationPolicy.isEligible(bundlePath: "/Applications/WiredDisplayHost.app"))
        XCTAssertNil(AudioExtensionLocationPolicy.guidance(for: "/Applications/WiredDisplayHost.app"))

        for invalid in [
            "/Volumes/WiredDisplay/WiredDisplayHost.app",
            "/Users/example/Downloads/WiredDisplayHost.app",
            "/Users/example/Applications/WiredDisplayHost.app",
        ] {
            XCTAssertFalse(AudioExtensionLocationPolicy.isEligible(bundlePath: invalid))
            XCTAssertNotNil(AudioExtensionLocationPolicy.guidance(for: invalid))
        }
    }

    func testBackendsStatusReadinessAndDiagnosticSummary() {
        let halLoaded = AudioDriverSetup(installed: true, loaded: true, matchesBundled: true)
        let halNotLoaded = AudioDriverSetup(installed: true, loaded: false, matchesBundled: true)
        let v34 = AudioExtensionVersion(shortVersion: "0.5.18", buildVersion: "34")

        let status = AudioBackendsStatus(
            hal: halLoaded,
            driverKit: .enabledDeviceUnavailable,
            driverKitBundledVersion: v34,
            driverKitActiveVersion: v34,
            selectedBackend: .hal,
            activeStreamingBackend: .hal
        )
        XCTAssertTrue(status.isReady(backend: .hal))
        XCTAssertFalse(status.isReady(backend: .driverKit))
        XCTAssertTrue(status.diagnosticSummary.contains("selected=hal"))
        XCTAssertTrue(status.diagnosticSummary.contains("streaming=hal"))
        XCTAssertTrue(status.diagnosticSummary.contains("bundled=0.5.18 (34)"))
        XCTAssertTrue(status.diagnosticSummary.contains("active=0.5.18 (34)"))

        let dextReady = AudioBackendsStatus(
            hal: halNotLoaded,
            driverKit: .ready,
            driverKitBundledVersion: v34,
            driverKitActiveVersion: v34,
            selectedBackend: .driverKit,
            activeStreamingBackend: nil
        )
        XCTAssertFalse(dextReady.isReady(backend: .hal))
        XCTAssertTrue(dextReady.isReady(backend: .driverKit))
    }

    func testContextualExtensionNotFoundErrorMessages() {
        let v34 = AudioExtensionVersion(shortVersion: "0.5.18", buildVersion: "34")
        let v35 = AudioExtensionVersion(shortVersion: "0.5.18", buildVersion: "35")

        // 1. Missing from bundle -> do NOT tell user to restart Mac.
        let missingMsg = AudioExtensionErrorAdvisor.extensionNotFoundMessage(
            isBundledInApp: false,
            isInApplicationsFolder: true,
            isUninstalling: false,
            devicesLoadedInCoreAudio: false,
            activeVersion: nil,
            bundledVersion: nil
        )
        XCTAssertTrue(missingMsg.contains("missing"))
        XCTAssertFalse(missingMsg.localizedCaseInsensitiveContains("restart"))

        // 2. Outside /Applications -> guide to move app, not restart.
        let locationMsg = AudioExtensionErrorAdvisor.extensionNotFoundMessage(
            isBundledInApp: true,
            isInApplicationsFolder: false,
            isUninstalling: false,
            devicesLoadedInCoreAudio: false,
            activeVersion: nil,
            bundledVersion: v34
        )
        XCTAssertTrue(locationMsg.contains("/Applications"))
        XCTAssertFalse(locationMsg.localizedCaseInsensitiveContains("restart"))

        // 3. Downgrade / terminating slot (M2-B) -> explain active vs bundled and suggest restart or keeping active.
        let downgradeMsg = AudioExtensionErrorAdvisor.extensionNotFoundMessage(
            isBundledInApp: true,
            isInApplicationsFolder: true,
            isUninstalling: false,
            devicesLoadedInCoreAudio: true,
            activeVersion: v35,
            bundledVersion: v34
        )
        XCTAssertTrue(downgradeMsg.contains("0.5.18 (34)"))
        XCTAssertTrue(downgradeMsg.contains("0.5.18 (35)"))
        XCTAssertTrue(downgradeMsg.localizedCaseInsensitiveContains("restart"))

        // 4. Cold-start CLI/GUI when Core Audio already has an active DriverKit driver.
        let activeLoadedMsg = AudioExtensionErrorAdvisor.extensionNotFoundMessage(
            isBundledInApp: true,
            isInApplicationsFolder: true,
            isUninstalling: false,
            devicesLoadedInCoreAudio: true,
            activeVersion: nil,
            bundledVersion: v34
        )
        XCTAssertTrue(activeLoadedMsg.contains("already active"))
        XCTAssertTrue(activeLoadedMsg.contains("0.5.18 (34)"))

        // 4b. Active version matches bundled version -> tell user it is already active, not "Another version".
        let sameVersionMsg = AudioExtensionErrorAdvisor.extensionNotFoundMessage(
            isBundledInApp: true,
            isInApplicationsFolder: true,
            isUninstalling: false,
            devicesLoadedInCoreAudio: true,
            activeVersion: v34,
            bundledVersion: v34
        )
        XCTAssertTrue(sameVersionMsg.contains("0.5.18 (34)"))
        XCTAssertTrue(sameVersionMsg.contains("already active"))
        XCTAssertFalse(sameVersionMsg.contains("Another DriverKit"))

        // 5. Generic not-found with no active/uninstalling driver -> do NOT blindly suggest restart.
        let genericMsg = AudioExtensionErrorAdvisor.extensionNotFoundMessage(
            isBundledInApp: true,
            isInApplicationsFolder: true,
            isUninstalling: false,
            devicesLoadedInCoreAudio: false,
            activeVersion: nil,
            bundledVersion: v34
        )
        XCTAssertTrue(genericMsg.contains("/Applications"))
        XCTAssertFalse(genericMsg.localizedCaseInsensitiveContains("restart"))
    }

    func testAudioDriverKitPresentationSevenStatesAndPolicies() {
        let states: [(AudioExtensionStatus, String, AudioDriverKitPresentation.PrimaryAction, Bool)] = [
            (.notInstalled, "Off", .enableDriverKit, false),
            (.needsApproval, "Waiting", .openSystemSettings, false),
            (.needsRestart(pendingAction: .activate), "Restart", .recheck, false),
            (.needsRestart(pendingAction: .deactivate), "Restart", .recheck, false),
            (.enabledDeviceUnavailable, "Loading", .recheck, false),
            (.ready, "Ready", .useDriverKit, true),
            (.disabledInSettings, "Disabled", .openSystemSettings, false),
            (.failed("Something happened"), "Attention", .enableDriverKit, false),
        ]

        for (status, expectedBadge, expectedAction, expectedReady) in states {
            let p = AudioDriverKitPresentation.make(
                status: status,
                activeBackend: .hal,
                isBundledInApp: true,
                isInApplicationsFolder: true,
                microphoneAllowed: true,
                activeAudioSession: false
            )
            XCTAssertEqual(p.badge, expectedBadge, "badge mismatch for \(status)")
            XCTAssertEqual(p.primaryAction, expectedAction, "action mismatch for \(status)")
            XCTAssertEqual(p.isReady, expectedReady, "ready mismatch for \(status)")
            XCTAssertEqual(p.canSelectDriverKit, expectedReady, "selection gate mismatch for \(status)")
            XCTAssertNil(p.locationNotice)
            XCTAssertNil(p.microphoneNotice)
            XCTAssertFalse(p.detail.contains("—"), "no em dashes in shipped UI copy")
        }

        // Ready + already active on DriverKit shows Active pill with no redundant primary action.
        let activeNew = AudioDriverKitPresentation.make(
            status: .ready,
            activeBackend: .driverKit,
            isBundledInApp: true,
            isInApplicationsFolder: true,
            microphoneAllowed: true,
            activeAudioSession: false
        )
        XCTAssertEqual(activeNew.badge, "Active")
        XCTAssertEqual(activeNew.primaryAction, .none)
        XCTAssertNil(activeNew.primaryActionTitle)

        // Outside /Applications disables enable button and shows location guidance.
        let outside = AudioDriverKitPresentation.make(
            status: .notInstalled,
            isBundledInApp: true,
            isInApplicationsFolder: false,
            microphoneAllowed: false,
            activeAudioSession: false
        )
        XCTAssertEqual(outside.primaryAction, .none)
        XCTAssertNotNil(outside.locationNotice)
        XCTAssertTrue(outside.locationNotice!.contains("/Applications"))
        XCTAssertNotNil(outside.microphoneNotice)
        XCTAssertTrue(outside.microphoneNotice!.localizedCaseInsensitiveContains("display works without it"))

        // Active call/recording blocks backend switch and deactivation even when ready.
        let busy = AudioDriverKitPresentation.make(
            status: .ready,
            isBundledInApp: true,
            isInApplicationsFolder: true,
            microphoneAllowed: true,
            activeAudioSession: true
        )
        XCTAssertTrue(busy.isReady)
        XCTAssertFalse(busy.canSelectDriverKit)
        XCTAssertFalse(busy.canDeactivate)

        // Effective readiness recognizes DriverKit without HAL.
        XCTAssertTrue(AudioDriverKitPresentation.isEffectiveAudioDriverReady(
            activeBackend: .driverKit,
            halStatus: .notInstalled,
            driverKitStatus: .ready
        ))
        XCTAssertFalse(AudioDriverKitPresentation.isEffectiveAudioDriverReady(
            activeBackend: .driverKit,
            halStatus: .installed,
            driverKitStatus: .needsApproval
        ))
        XCTAssertTrue(AudioDriverKitPresentation.isEffectiveAudioDriverReady(
            activeBackend: .hal,
            halStatus: .installed,
            driverKitStatus: .notInstalled
        ))
    }
}

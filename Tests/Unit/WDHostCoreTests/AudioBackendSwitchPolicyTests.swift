import WDHostCore
import XCTest

final class AudioBackendSwitchPolicyTests: XCTestCase {
    private let halLoaded = AudioDriverSetup(installed: true, loaded: true, matchesBundled: true)
    private let halMissing = AudioDriverSetup(installed: false, loaded: false, matchesBundled: nil)
    private let v34 = AudioExtensionVersion(shortVersion: "0.5.18", buildVersion: "34")

    func testBlocksSwitchingDuringActiveCallOrRecording() {
        let backends = AudioBackendsStatus(
            hal: halLoaded,
            driverKit: .ready,
            driverKitBundledVersion: v34,
            driverKitActiveVersion: v34
        )
        XCTAssertEqual(
            AudioBackendSwitchPolicy.evaluateSwitch(
                from: .hal, to: .driverKit, backends: backends,
                isCallOrRecordingActive: true, microphonePermissionGranted: true
            ),
            .blockedActiveSession
        )
        XCTAssertEqual(
            AudioBackendSwitchPolicy.evaluateSwitch(
                from: .driverKit, to: .hal, backends: backends,
                isCallOrRecordingActive: true, microphonePermissionGranted: true
            ),
            .blockedActiveSession
        )
    }

    func testBlocksDriverKitUntilReady() {
        let nonReadyStates: [AudioExtensionStatus] = [
            .notInstalled,
            .needsApproval,
            .needsRestart(pendingAction: .activate),
            .enabledDeviceUnavailable,
            .disabledInSettings,
            .failed("MDM blocked"),
        ]
        for state in nonReadyStates {
            let backends = AudioBackendsStatus(
                hal: halLoaded,
                driverKit: state,
                driverKitBundledVersion: v34,
                driverKitActiveVersion: nil
            )
            XCTAssertEqual(
                AudioBackendSwitchPolicy.evaluateSwitch(
                    from: .hal, to: .driverKit, backends: backends,
                    isCallOrRecordingActive: false, microphonePermissionGranted: true
                ),
                .blockedDriverKitNotReady(state)
            )
            XCTAssertEqual(
                AudioBackendSwitchPolicy.effectiveBackend(preferred: .driverKit, backends: backends),
                .hal
            )
        }
    }

    func testAllowsSwitchWhenReadyAndSeparatesMicrophoneTCC() {
        let backends = AudioBackendsStatus(
            hal: halLoaded,
            driverKit: .ready,
            driverKitBundledVersion: v34,
            driverKitActiveVersion: v34
        )
        XCTAssertEqual(
            AudioBackendSwitchPolicy.evaluateSwitch(
                from: .hal, to: .driverKit, backends: backends,
                isCallOrRecordingActive: false, microphonePermissionGranted: false
            ),
            .allow(microphonePermissionNeeded: true)
        )
        XCTAssertEqual(
            AudioBackendSwitchPolicy.evaluateSwitch(
                from: .hal, to: .driverKit, backends: backends,
                isCallOrRecordingActive: false, microphonePermissionGranted: true
            ),
            .allow(microphonePermissionNeeded: false)
        )
        XCTAssertEqual(
            AudioBackendSwitchPolicy.effectiveBackend(preferred: .driverKit, backends: backends),
            .driverKit
        )
    }

    func testRollbackToHALRequiresLoadedHALAndDoesNotPromiseInstantRollbackWhenMissing() {
        let missingHAL = AudioBackendsStatus(
            hal: halMissing,
            driverKit: .ready,
            driverKitBundledVersion: v34,
            driverKitActiveVersion: v34
        )
        XCTAssertEqual(
            AudioBackendSwitchPolicy.evaluateSwitch(
                from: .driverKit, to: .hal, backends: missingHAL,
                isCallOrRecordingActive: false, microphonePermissionGranted: true
            ),
            .blockedHALUnavailable
        )

        let readyHAL = AudioBackendsStatus(
            hal: halLoaded,
            driverKit: .ready,
            driverKitBundledVersion: v34,
            driverKitActiveVersion: v34
        )
        XCTAssertEqual(
            AudioBackendSwitchPolicy.evaluateSwitch(
                from: .driverKit, to: .hal, backends: readyHAL,
                isCallOrRecordingActive: false, microphonePermissionGranted: true
            ),
            .allow(microphonePermissionNeeded: false)
        )
    }

    func testAlreadyActiveAndDefaultHALPreference() {
        let backends = AudioBackendsStatus(
            hal: halLoaded,
            driverKit: .ready,
            driverKitBundledVersion: v34,
            driverKitActiveVersion: v34
        )
        XCTAssertEqual(
            AudioBackendSwitchPolicy.evaluateSwitch(
                from: .hal, to: .hal, backends: backends,
                isCallOrRecordingActive: false, microphonePermissionGranted: true
            ),
            .alreadyActive
        )
        XCTAssertEqual(
            AudioBackendSwitchPolicy.effectiveBackend(preferred: .hal, backends: backends),
            .hal
        )
    }

    func testReconcileActiveBackendFallbackWhenDriverKitDisappears() {
        let readyBoth = AudioBackendsStatus(
            hal: halLoaded, driverKit: .ready,
            driverKitBundledVersion: v34, driverKitActiveVersion: v34
        )
        XCTAssertEqual(AudioBackendSwitchPolicy.reconcileActiveBackend(active: .hal, backends: readyBoth), .keep)
        XCTAssertEqual(AudioBackendSwitchPolicy.reconcileActiveBackend(active: .driverKit, backends: readyBoth), .keep)

        let dextLostWithHAL = AudioBackendsStatus(
            hal: halLoaded, driverKit: .disabledInSettings,
            driverKitBundledVersion: v34, driverKitActiveVersion: nil
        )
        XCTAssertEqual(AudioBackendSwitchPolicy.reconcileActiveBackend(active: .driverKit, backends: dextLostWithHAL), .fallbackToHAL)
        XCTAssertEqual(AudioBackendSwitchPolicy.reconcileActiveBackend(active: .hal, backends: dextLostWithHAL), .keep)

        let dextUninstallingWithoutHAL = AudioBackendsStatus(
            hal: halMissing, driverKit: .needsRestart(pendingAction: .deactivate),
            driverKitBundledVersion: v34, driverKitActiveVersion: nil
        )
        XCTAssertEqual(
            AudioBackendSwitchPolicy.reconcileActiveBackend(active: .driverKit, backends: dextUninstallingWithoutHAL),
            .restorePhysicalDevice
        )
    }

    func testEvaluateDriverKitDisableProtectsActiveCallsAndNoHALUsers() {
        // Active call or recording always blocks disabling DriverKit, regardless of HAL state.
        XCTAssertEqual(
            AudioBackendSwitchPolicy.evaluateDriverKitDisable(
                activeBackend: .driverKit, halLoaded: true, isCallOrRecordingActive: true
            ),
            .blockedActiveSession
        )
        XCTAssertEqual(
            AudioBackendSwitchPolicy.evaluateDriverKitDisable(
                activeBackend: .hal, halLoaded: true, isCallOrRecordingActive: true
            ),
            .blockedActiveSession
        )

        // Idle + DriverKit active + HAL loaded -> switch to HAL first, then uninstall.
        XCTAssertEqual(
            AudioBackendSwitchPolicy.evaluateDriverKitDisable(
                activeBackend: .driverKit, halLoaded: true, isCallOrRecordingActive: false
            ),
            .switchToHALThenUninstall
        )

        // Idle + DriverKit active + HAL missing -> require explicit confirmation before uninstall.
        XCTAssertEqual(
            AudioBackendSwitchPolicy.evaluateDriverKitDisable(
                activeBackend: .driverKit, halLoaded: false, isCallOrRecordingActive: false
            ),
            .requiresConfirmationNoHAL
        )

        // Idle + HAL already active -> uninstall directly.
        XCTAssertEqual(
            AudioBackendSwitchPolicy.evaluateDriverKitDisable(
                activeBackend: .hal, halLoaded: true, isCallOrRecordingActive: false
            ),
            .uninstallDirectly
        )
    }
}

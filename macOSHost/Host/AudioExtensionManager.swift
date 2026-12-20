import AppKit
import Foundation
import SystemExtensions
import WDHostCore
import WDMacAudio
import os

/// Manages activation, deactivation, version tracking, and status querying of
/// the bundled AudioDriverKit System Extension (`app.wireddisplay.host.audio.dext`)
/// via `OSSystemExtensionManager` (K-010 M1 & M2).
///
/// Phase A rules:
/// - Never activates automatically on app launch or update.
/// - Never silently moves, replaces, or deletes app copies outside `/Applications/`.
/// - Reports 7 explicit `AudioExtensionStatus` states and tracks bundled vs active
///   versions for diagnostics and safe upgrade/downgrade handling.
final class AudioExtensionManager: NSObject, OSSystemExtensionRequestDelegate, @unchecked Sendable {
    static let shared = AudioExtensionManager()
    static let extensionIdentifier = AudioDriverBackend.driverKitExtensionBundleID

    private enum ActiveRequest: Sendable {
        case none
        case activate
        case deactivate
    }

    /// Strong reference box so the active `OSSystemExtensionRequest` stays alive
    /// until completion and its pointer address can never be reused prematurely.
    private final class RequestBox: @unchecked Sendable {
        let request: OSSystemExtensionRequest
        init(_ request: OSSystemExtensionRequest) { self.request = request }
    }

    private struct InternalState: Sendable {
        var snapshot = AudioExtensionSnapshot()
        var activeRequest: ActiveRequest = .none
        var activeRequestBox: RequestBox?
        var activeVersion: AudioExtensionVersion?
        var openedSettingsForCurrentRequest = false
        var cliCompletion: (@Sendable (Int32, String) -> Void)?
        var verifyApprovalOnQuery = false
    }

    private let lock = OSAllocatedUnfairLock(initialState: InternalState())
    private var appActiveObserver: NSObjectProtocol?

    var onChange: (@Sendable () -> Void)?

    private override init() {
        super.init()
        // Only attach observer when the optional `.dext` is bundled so default
        // HAL-only builds have zero extra observers or `sysextd` queries.
        if Self.isBundledInCurrentApp {
            // Re-read actual status when the user returns from System Settings (M1).
            appActiveObserver = NotificationCenter.default.addObserver(
                forName: NSApplication.didBecomeActiveNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                self?.querySystemStatus()
            }
        }
    }

    static var isBundledInCurrentApp: Bool {
        FileManager.default.fileExists(atPath: bundledExtensionPath)
    }

    var isBundledInApp: Bool {
        Self.isBundledInCurrentApp
    }

    var isInApplicationsFolder: Bool {
        AudioExtensionLocationPolicy.isEligible(bundlePath: Bundle.main.bundlePath)
    }

    var locationGuidance: String? {
        AudioExtensionLocationPolicy.guidance(for: Bundle.main.bundlePath)
    }

    static var bundledExtensionPath: String {
        Bundle.main.bundlePath + "/Contents/Library/SystemExtensions/\(extensionIdentifier).dext"
    }

    /// Reads the bundled `.dext` Info.plist version pair, or `nil` when not bundled.
    var bundledVersion: AudioExtensionVersion? {
        let plistPath = Self.bundledExtensionPath + "/Info.plist"
        guard let dict = NSDictionary(contentsOfFile: plistPath) as? [String: Any],
              let short = dict["CFBundleShortVersionString"] as? String,
              let build = dict["CFBundleVersion"] as? String else {
            return nil
        }
        return AudioExtensionVersion(shortVersion: short, buildVersion: build)
    }

    var activeVersion: AudioExtensionVersion? {
        lock.withLock { $0.activeVersion }
    }

    /// Resolves the 7-state M1 status combining `sysextd` properties with live
    /// Core Audio device availability.
    func status(devicesLoadedInCoreAudio: Bool) -> AudioExtensionStatus {
        lock.withLock { st in
            var snap = st.snapshot
            snap.devicesLoadedInCoreAudio = devicesLoadedInCoreAudio
            return snap.resolvedStatus()
        }
    }

    func querySystemStatus() {
        guard isBundledInApp else { return }
        let req = OSSystemExtensionRequest.propertiesRequest(
            forExtensionWithIdentifier: Self.extensionIdentifier,
            queue: .main
        )
        req.delegate = self
        OSSystemExtensionManager.shared.submitRequest(req)
    }

    /// Explicit user-initiated activation/update request. Never called automatically.
    func install() {
        guard isBundledInApp else {
            recordFailure("Audio DriverKit extension is not bundled in this build.")
            return
        }
        if let guidance = locationGuidance {
            recordFailure(guidance)
            return
        }
        let req = OSSystemExtensionRequest.activationRequest(
            forExtensionWithIdentifier: Self.extensionIdentifier,
            queue: .main
        )
        req.delegate = self
        let box = RequestBox(req)
        lock.withLock { st in
            st.activeRequest = .activate
            st.activeRequestBox = box
            st.snapshot.lastFailure = nil
            st.openedSettingsForCurrentRequest = false
        }
        OSSystemExtensionManager.shared.submitRequest(req)
        Log.info("audio-ext: submitted activation request for \(Self.extensionIdentifier) (bundled=\(bundledVersion?.displayString ?? "none"))")
        onChange?()
    }

    /// Explicit user-initiated deactivation request.
    func uninstall() {
        if let guidance = locationGuidance {
            recordFailure(guidance)
            return
        }
        let req = OSSystemExtensionRequest.deactivationRequest(
            forExtensionWithIdentifier: Self.extensionIdentifier,
            queue: .main
        )
        req.delegate = self
        let box = RequestBox(req)
        lock.withLock { st in
            st.activeRequest = .deactivate
            st.activeRequestBox = box
            st.snapshot.lastFailure = nil
            st.openedSettingsForCurrentRequest = false
        }
        OSSystemExtensionManager.shared.submitRequest(req)
        Log.info("audio-ext: submitted deactivation request for \(Self.extensionIdentifier)")
        onChange?()
    }

    /// Internal CLI entrypoint replacing the temporary Step 1a `AudioDextSpikeCLI`.
    /// Supports `--test-audio-dext-activate` and `--test-audio-dext-deactivate`
    /// through the same `AudioExtensionManager` lifecycle used by the host app.
    @MainActor
    static func runCLIIfRequested() -> Bool {
        let activate = CommandLine.arguments.contains("--test-audio-dext-activate")
        let deactivate = CommandLine.arguments.contains("--test-audio-dext-deactivate")
        guard activate || deactivate else { return false }

        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        let manager = AudioExtensionManager.shared

        if let guidance = manager.locationGuidance {
            fputs("audio-ext-cli: error: \(guidance) (current: \(Bundle.main.bundlePath))\n", stderr)
            exit(2)
        }
        if activate && !manager.isBundledInApp {
            fputs("audio-ext-cli: error: \(extensionIdentifier).dext is not bundled in \(Bundle.main.bundlePath)\n", stderr)
            exit(3)
        }

        let verifyApproval = CommandLine.arguments.contains("--test-audio-dext-verify-approval")
        manager.lock.withLock { st in
            st.verifyApprovalOnQuery = verifyApproval
            st.cliCompletion = { code, message in
                if code == 0 {
                    print(message)
                    fflush(stdout)
                } else {
                    fputs("\(message)\n", stderr)
                }
                exit(code)
            }
        }

        if activate {
            print("audio-ext-cli: submitting activate request for \(extensionIdentifier)")
            fflush(stdout)
            manager.install()
        } else {
            print("audio-ext-cli: submitting deactivate request for \(extensionIdentifier)")
            fflush(stdout)
            manager.uninstall()
        }
        app.run()
        return true
    }

    private func recordFailure(_ message: String) {
        let completion = lock.withLock { st -> (@Sendable (Int32, String) -> Void)? in
            st.activeRequest = .none
            st.activeRequestBox = nil
            st.snapshot.isAwaitingApproval = false
            st.snapshot.lastFailure = message
            let cb = st.cliCompletion
            st.cliCompletion = nil
            return cb
        }
        onChange?()
        completion?(1, "audio-ext-cli: failed: \(message)")
    }

    // MARK: - OSSystemExtensionRequestDelegate

    func request(_ request: OSSystemExtensionRequest, foundProperties properties: [OSSystemExtensionProperties]) {
        let enabledProp = properties.first { $0.isEnabled && !$0.isUninstalling && !$0.isAwaitingUserApproval }
        let isEnabled = (enabledProp != nil)
        let awaiting = properties.contains { $0.isAwaitingUserApproval }
        let uninstalling = properties.contains { $0.isUninstalling }
        let disabled = properties.contains { !$0.isEnabled && !$0.isAwaitingUserApproval && !$0.isUninstalling }
        let activeVer = enabledProp.map {
            AudioExtensionVersion(shortVersion: $0.bundleShortVersion, buildVersion: $0.bundleVersion)
        }

        let changed = lock.withLock { st -> Bool in
            let prevSnap = st.snapshot
            let prevVer = st.activeVersion
            st.snapshot.isEnabledInSystem = isEnabled
            // Preserve needsApproval while an explicit activation request is still awaiting
            // user approval and the extension is not yet enabled/disabled/uninstalling.
            let keepPendingApproval = (st.activeRequest == .activate && st.snapshot.isAwaitingApproval && !isEnabled && !uninstalling && !disabled)
            st.snapshot.isAwaitingApproval = awaiting || keepPendingApproval
            st.snapshot.isUninstalling = uninstalling
            st.snapshot.hasDisabledEntry = disabled
            st.activeVersion = activeVer
            // Clear pending restart once sysextd reflects completion.
            if st.snapshot.pendingRestart == .activate && isEnabled {
                st.snapshot.pendingRestart = nil
            } else if st.snapshot.pendingRestart == .deactivate && !uninstalling && !isEnabled {
                st.snapshot.pendingRestart = nil
            }
            return prevSnap != st.snapshot || prevVer != st.activeVersion
        }
        if changed {
            Log.info("audio-ext: properties enabled=\(isEnabled) awaiting=\(awaiting) uninstalling=\(uninstalling) disabled=\(disabled) active=\(activeVer?.displayString ?? "none")")
            onChange?()
        }
    }

    func request(_ request: OSSystemExtensionRequest,
                 actionForReplacingExtension existing: OSSystemExtensionProperties,
                 withExtension ext: OSSystemExtensionProperties) -> OSSystemExtensionRequest.ReplacementAction {
        let existingVer = AudioExtensionVersion(shortVersion: existing.bundleShortVersion, buildVersion: existing.bundleVersion)
        let incomingVer = AudioExtensionVersion(shortVersion: ext.bundleShortVersion, buildVersion: ext.bundleVersion)
        let box = RequestBox(request)
        let isMatchingActivate = lock.withLock { $0.activeRequest == .activate && $0.activeRequestBox?.request === box.request }

        guard isMatchingActivate else {
            Log.info("audio-ext: canceling unexpected replacement \(existingVer.displayString) -> \(incomingVer.displayString)")
            return .cancel
        }
        if AudioExtensionVersion.isDowngrade(active: existingVer, bundled: incomingVer) {
            Log.info("audio-ext: explicit downgrade requested \(existingVer.displayString) -> \(incomingVer.displayString)")
        } else {
            Log.info("audio-ext: replacing \(existingVer.displayString) with \(incomingVer.displayString)")
        }
        return .replace
    }

    func requestNeedsUserApproval(_ request: OSSystemExtensionRequest) {
        let box = RequestBox(request)
        let (matched, shouldOpenSettings) = lock.withLock { st -> (Bool, Bool) in
            guard st.activeRequestBox?.request === box.request else { return (false, false) }
            st.snapshot.isAwaitingApproval = true
            if st.openedSettingsForCurrentRequest { return (true, false) }
            st.openedSettingsForCurrentRequest = true
            return (true, true)
        }
        guard matched else { return }
        Log.info("audio-ext: awaiting user approval in System Settings > General > Login Items & Extensions > Driver Extensions")
        onChange?()
        // Open System Settings at most once per explicit user request (M1).
        if shouldOpenSettings {
            Task { @MainActor in
                if let url = URL(string: "x-apple.systempreferences:com.apple.LoginItems-Settings.extension") {
                    NSWorkspace.shared.open(url)
                }
                // Only run the extra propertiesRequest probe when explicitly requested
                // via `--test-audio-dext-verify-approval`.
                if self.lock.withLock({ $0.verifyApprovalOnQuery }) {
                    try? await Task.sleep(for: .seconds(1.5))
                    self.querySystemStatus()
                    try? await Task.sleep(for: .seconds(0.8))
                    let st = self.status(devicesLoadedInCoreAudio: false)
                    print("audio-ext-cli: post-properties-query status=\(st)")
                    fflush(stdout)
                }
            }
        }
    }

    func request(_ request: OSSystemExtensionRequest, didFinishWithResult result: OSSystemExtensionRequest.Result) {
        let box = RequestBox(request)
        let label = result == .willCompleteAfterReboot ? "willCompleteAfterReboot" : "completed"
        let outcome = lock.withLock { st -> (actionName: String, completion: (@Sendable (Int32, String) -> Void)?)? in
            // Ignore completion callbacks from propertiesRequest (they never represent
            // activation/deactivation completion and must not re-trigger querySystemStatus).
            guard st.activeRequestBox?.request === box.request else { return nil }
            let currentAction = st.activeRequest
            st.activeRequest = .none
            st.activeRequestBox = nil
            st.snapshot.isAwaitingApproval = false
            st.snapshot.lastFailure = nil

            let name: String
            switch currentAction {
            case .deactivate:
                name = "deactivate"
                st.snapshot.isEnabledInSystem = false
                st.snapshot.pendingRestart = (result == .willCompleteAfterReboot) ? .deactivate : nil
            case .activate:
                name = "activate"
                if result == .willCompleteAfterReboot {
                    st.snapshot.pendingRestart = (st.activeVersion != nil) ? .replace : .activate
                } else {
                    st.snapshot.pendingRestart = nil
                    st.snapshot.isEnabledInSystem = true
                }
            case .none:
                return nil
            }
            let cb = st.cliCompletion
            st.cliCompletion = nil
            return (name, cb)
        }
        guard let outcome else { return }

        Log.info("audio-ext: \(outcome.actionName) finished with result=\(label) (\(result.rawValue))")
        onChange?()
        if let completion = outcome.completion {
            completion(0, "audio-ext-cli: \(outcome.actionName) finished with result=\(label) (\(result.rawValue))")
        } else {
            querySystemStatus()
        }
    }

    func request(_ request: OSSystemExtensionRequest, didFailWithError error: Error) {
        let box = RequestBox(request)
        let context = lock.withLock { st -> (isActive: Bool, isUninstalling: Bool, activeVersion: AudioExtensionVersion?) in
            let isActive = (st.activeRequestBox?.request === box.request)
            return (isActive, st.snapshot.isUninstalling, st.activeVersion)
        }
        guard context.isActive else {
            // Properties queries failing must not overwrite extension state or abort active requests.
            Log.error("audio-ext: properties query failed: \(error.localizedDescription)")
            return
        }
        let devicesLoaded = WiredAudioDevice.allCases.allSatisfy {
            (try? AudioDevices.find($0, backend: .driverKit)) != nil
        }
        let message = Self.userFacingErrorMessage(
            for: error,
            isBundledInApp: isBundledInApp,
            isInApplicationsFolder: isInApplicationsFolder,
            isUninstalling: context.isUninstalling,
            devicesLoadedInCoreAudio: devicesLoaded,
            activeVersion: context.activeVersion,
            bundledVersion: bundledVersion
        )
        Log.error("audio-ext: failed: \(error.localizedDescription)")
        recordFailure(message)
    }

    private static func userFacingErrorMessage(
        for error: Error,
        isBundledInApp: Bool,
        isInApplicationsFolder: Bool,
        isUninstalling: Bool,
        devicesLoadedInCoreAudio: Bool,
        activeVersion: AudioExtensionVersion?,
        bundledVersion: AudioExtensionVersion?
    ) -> String {
        let nsError = error as NSError
        if nsError.domain == OSSystemExtensionErrorDomain,
           let code = OSSystemExtensionError.Code(rawValue: nsError.code) {
            switch code {
            case .requestCanceled:
                return "DriverKit audio setup was canceled. The existing HAL driver remains available."
            case .authorizationRequired:
                return "Administrator approval is required to enable the DriverKit audio extension."
            case .forbiddenBySystemPolicy:
                return "DriverKit audio extension is restricted by your Mac's organization or system policy."
            case .unsupportedParentBundleLocation:
                return "Move WiredDisplayHost.app to /Applications and open that copy before enabling the DriverKit audio extension."
            case .extensionNotFound:
                return AudioExtensionErrorAdvisor.extensionNotFoundMessage(
                    isBundledInApp: isBundledInApp,
                    isInApplicationsFolder: isInApplicationsFolder,
                    isUninstalling: isUninstalling,
                    devicesLoadedInCoreAudio: devicesLoadedInCoreAudio,
                    activeVersion: activeVersion,
                    bundledVersion: bundledVersion
                )
            default:
                break
            }
        }
        return error.localizedDescription
    }
}

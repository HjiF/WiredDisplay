import AppKit
import ApplicationServices
import AVFoundation
import Foundation
import IOKit.pwr_mgt
import os
import WDHostCore
import WDSession
import WDTransport
import WDUsbmux

/// Several iPads at once (D-041): one HostController per cabled device, each
/// with its own display, encoder and input. Global settings go to all of
/// them; audio goes to the first iPad that asks (one driver); the menu panel
/// shows the iPad in focus (the first one streaming).
final class HostFleet: @unchecked Sendable {
    /// Launch options, kept current with the menu's choices (input, quality)
    /// so an iPad plugged in later starts with what the user chose since,
    /// never with input that was switched off after launch (D-006).
    private let currentOptions: OSAllocatedUnfairLock<HostController.Options>
    var options: HostController.Options { currentOptions.withLock { $0 } }
    let audioRouter = AudioRouter()
    let cameraBridge = CameraBridge()
    let localAuthAutofill = LocalAuthAutofill()
    let sshAgent = SSHAgentServer()
    let clipboardSync = ClipboardSync()
    private let touchIDHealthLock = OSAllocatedUnfairLock(initialState: (sudoConfigActive: true, screensaverRuleActive: true))
    var touchIDHealth: (sudoConfigActive: Bool, screensaverRuleActive: Bool) {
        touchIDHealthLock.withLock { $0 }
    }
    private var pamBridge: PamBridgeServer?
    private let activeLockscreen = OSAllocatedUnfairLock<PamBridgeServer.LockscreenSession?>(initialState: nil)
    /// Pauses admin Touch ID when a stale `WiredDisplayAuth:admin` mechanism re-arms in a loop.
    private let adminLoopGuard = OSAllocatedUnfairLock(initialState: AdminPromptGuard())
    /// Uptime until which admin Touch ID is paused after a loop, for the Security tab.
    var adminTouchIDPausedUntil: TimeInterval { adminLoopGuard.withLock { $0.pausedUntil } }
    private let confirmPairing: @Sendable (SecureChannel.Peer) -> Bool
    private let lock = OSAllocatedUnfairLock(initialState: (controllers: [HostController](), states: [ObjectIdentifier: HostController.State]()))
    private let stopping = OSAllocatedUnfairLock(initialState: false)
    /// Main queue: a controller was added or changed state.
    var onChange: (@Sendable () -> Void)?
    /// Main queue: a controller was created (for per-iPad brightness keys).
    var onControllerAdded: (@Sendable (HostController) -> Void)?
    /// Main queue: an unplugged idle controller was removed.
    var onControllerRemoved: (@Sendable (HostController) -> Void)?
    /// Main queue: file transfer progress or completion notification.
    var onFileTransferEvent: (@Sendable (_ title: String, _ detail: String?, _ progress: Double?, _ url: URL?) -> Void)?

    init(options: HostController.Options, confirmPairing: @escaping @Sendable (SecureChannel.Peer) -> Bool) {
        currentOptions = OSAllocatedUnfairLock(initialState: options)
        self.confirmPairing = confirmPairing
    }

    var controllers: [HostController] { lock.withLock { $0.controllers } }

    func state(of controller: HostController) -> HostController.State {
        lock.withLock { $0.states[ObjectIdentifier(controller)] } ?? .waitingForDevice
    }

    /// The iPad the menu shows: the first streaming, else the first one.
    var focus: HostController? {
        let all = controllers
        return all.first { $0.status.iPadName != nil } ?? all.first
    }

    static let pamAllowWiFiKey = "pamAllowWiFi"
    private let pamAllowWiFiLock = OSAllocatedUnfairLock<Bool>(
        initialState: UserDefaults.standard.bool(forKey: HostFleet.pamAllowWiFiKey))
    /// Wi-Fi approvals need the user's switch and a flag only an administrator
    /// can create, next to the root-owned Touch ID keys (B05b-08, owner P-058).
    var pamAllowWiFi: Bool { pamAllowWiFiLock.withLock { $0 } && Self.rootAllowsWiFiApprovals() }

    static let pamKeyFolder = "/Library/Application Support/WiredDisplay/pam_keys"
    static let pamAllowWiFiFlagPath = pamKeyFolder + "/allow-wifi-approvals"

    static func rootAllowsWiFiApprovals() -> Bool {
        var file = stat(), folder = stat()
        guard lstat(pamAllowWiFiFlagPath, &file) == 0, lstat(pamKeyFolder, &folder) == 0,
              folder.st_mode & S_IFMT == S_IFDIR else { return false }
        return RootFlagFile.isTrusted(fileOwner: file.st_uid, fileMode: UInt16(file.st_mode & 0o7777),
                                      fileIsRegular: file.st_mode & S_IFMT == S_IFREG,
                                      folderOwner: folder.st_uid, folderMode: UInt16(folder.st_mode & 0o7777))
    }

    func setPamAllowWiFi(_ allow: Bool) {
        pamAllowWiFiLock.withLock { $0 = allow }
        UserDefaults.standard.set(allow, forKey: Self.pamAllowWiFiKey)
        changed()
    }

    /// User-selected opt-in audio backend preference (defaults to legacy `.hal`).
    var selectedAudioBackend: AudioDriverBackend {
        AudioDriverBackend.resolved(from: UserDefaults.standard.string(forKey: AudioDriverBackend.preferenceKey))
    }

    /// Currently active audio backend in `AudioRouter` and live bridges (`.hal` by default).
    var activeAudioBackend: AudioDriverBackend {
        audioRouter.backend
    }

    /// True if any connected controller currently has active speaker or mic IO running (M2 guard).
    var isAudioCallOrRecordingActive: Bool {
        controllers.contains { $0.isAudioCallOrRecordingActive }
    }

    /// Explicit opt-in backend switch with M1 & M2 guards:
    /// - Never switches mid-call/recording (`blockedActiveSession`).
    /// - Never switches to `.driverKit` until `AudioExtensionStatus == .ready`.
    /// - Never promises instant HAL rollback when HAL is missing (`blockedHALUnavailable`).
    /// - Keeps Microphone TCC permission status separate.
    @MainActor
    @discardableResult
    func setAudioBackend(_ target: AudioDriverBackend, persist: Bool = true) -> AudioBackendSwitchDecision {
        let backends = AudioDriverProbe.backendsStatus(
            selectedBackend: selectedAudioBackend,
            activeStreamingBackend: isAudioCallOrRecordingActive ? activeAudioBackend : nil
        )
        let micGranted = AVCaptureDevice.authorizationStatus(for: .audio) == .authorized
        let decision = AudioBackendSwitchPolicy.evaluateSwitch(
            from: activeAudioBackend,
            to: target,
            backends: backends,
            isCallOrRecordingActive: isAudioCallOrRecordingActive,
            microphonePermissionGranted: micGranted
        )
        switch decision {
        case .allow(let micNeeded):
            if persist {
                UserDefaults.standard.set(target.rawValue, forKey: AudioDriverBackend.preferenceKey)
            }
            audioRouter.setBackend(target)
            for controller in controllers {
                controller.setAudioBackend(target)
            }
            let updated = AudioDriverProbe.backendsStatus(
                selectedBackend: persist ? target : selectedAudioBackend,
                activeStreamingBackend: isAudioCallOrRecordingActive ? target : nil
            )
            Log.info("audio-backend: switched to \(target.rawValue) (micTCCNeeded=\(micNeeded)); \(updated.diagnosticSummary)")
            changed()
        case .alreadyActive:
            if persist {
                UserDefaults.standard.set(target.rawValue, forKey: AudioDriverBackend.preferenceKey)
            }
        case .blockedActiveSession, .blockedDriverKitNotReady, .blockedHALUnavailable:
            Log.warn("audio-backend: switch to \(target.rawValue) blocked (\(decision)); \(backends.diagnosticSummary)")
        }
        return decision
    }

    /// Runtime fallback when `.driverKit` disappears mid-session (disabled in Settings,
    /// deactivated, or Core Audio devices gone): falls back to `.hal` if HAL is loaded,
    /// or restores physical Mac audio if HAL is unavailable (K-010 M1 & M2).
    @MainActor
    func reconcileAudioBackendIfNeeded() {
        let current = activeAudioBackend
        guard current == .driverKit else { return }
        let backends = AudioDriverProbe.backendsStatus(
            selectedBackend: selectedAudioBackend,
            activeStreamingBackend: isAudioCallOrRecordingActive ? current : nil
        )
        switch AudioBackendSwitchPolicy.reconcileActiveBackend(active: current, backends: backends) {
        case .keep:
            return
        case .fallbackToHAL:
            Log.warn("audio-backend: DriverKit became unavailable (\(backends.driverKit)); falling back to HAL. \(backends.diagnosticSummary)")
            audioRouter.setBackend(.hal)
            for controller in controllers {
                controller.setAudioBackend(.hal)
            }
            changed()
        case .restorePhysicalDevice:
            Log.warn("audio-backend: DriverKit became unavailable (\(backends.driverKit)) and HAL is not loaded; restoring physical Mac audio. \(backends.diagnosticSummary)")
            audioRouter.restoreToPhysicalDevices()
            changed()
        }
    }

    /// Applies the initial opt-in backend preference (or optional CLI override for A/B testing)
    /// safely at startup without ever auto-activating `.dext` or switching to an unready backend.
    @MainActor
    func applyInitialAudioBackend(cliOverride: AudioDriverBackend? = nil) {
        let preferred = cliOverride ?? selectedAudioBackend
        guard preferred != .hal || AudioExtensionManager.isBundledInCurrentApp else {
            return
        }
        let backends = AudioDriverProbe.backendsStatus(
            selectedBackend: preferred,
            activeStreamingBackend: nil
        )
        let effective = AudioBackendSwitchPolicy.effectiveBackend(preferred: preferred, backends: backends)
        if effective != audioRouter.backend {
            audioRouter.setBackend(effective)
        }
        Log.info("audio-backend: startup preferred=\(preferred.rawValue) effective=\(effective.rawValue); \(backends.diagnosticSummary)")
    }

    func start() {
        if AudioExtensionManager.isBundledInCurrentApp {
            audioRouter.onDevicesChanged = { [weak self] in
                Task { @MainActor in
                    AudioDriverProbe.invalidate()
                    self?.reconcileAudioBackendIfNeeded()
                }
            }
        }
        audioRouter.start()
        cameraBridge.onStatusChange = { [weak self] _ in
            self?.changed()
        }
        cameraBridge.onNeedKeyframe = { [weak self] in
            // Only the controller that owns the camera sends the request.
            self?.controllers.forEach { $0.requestCameraKeyframe() }
        }
        let bridge = PamBridgeServer(
            handler: { [weak self] request in
                guard let self else { return PamBridgeServer.Response(status: 2, signature: []) }
                let allowWiFi = self.pamAllowWiFi
                for controller in self.controllers {
                    if let response = controller.requestBiometricAuth(request, allowWiFi: allowWiFi) {
                        return response
                    }
                }
                return PamBridgeServer.Response(status: 2, signature: [])
            },
            onLockscreenStart: { [weak self] session in
                guard let self else { return }
                let now = ProcessInfo.processInfo.systemUptime
                if session.service == "admin" {
                    let suppressed = self.adminLoopGuard.withLock { $0.suppresses(at: now) }
                    if suppressed {
                        Log.warn("pam: suppressed rapid repeated admin session #\(session.requestID) (Touch ID paused for 30 s)")
                        // Answer "no" now: otherwise the Mac password dialog waits for the plugin's timeout.
                        session.resolve(PamBridgeServer.Response(status: 1, signature: []))
                        self.changed()
                        DispatchQueue.main.asyncAfter(deadline: .now() + 30.5) { [weak self] in self?.changed() }
                        return
                    }
                }
                let replaced: PamBridgeServer.LockscreenSession? = self.activeLockscreen.withLock { current in
                    defer { current = session }
                    return current
                }
                // The iPad answers only the newest request, so any superseded session gets a "no" right away.
                if let replaced {
                    replaced.resolve(PamBridgeServer.Response(status: 1, signature: []))
                }
                let allowWiFi = self.pamAllowWiFi
                let snapshot = self.controllers
                if snapshot.isEmpty {
                    Log.info("pam: \(session.service) session #\(session.requestID) declined immediately (no iPad connected)")
                    session.resolve(PamBridgeServer.Response(status: 2, signature: []))
                    return
                }
                let group = DispatchGroup()
                let dispatched = OSAllocatedUnfairLock(initialState: 0)
                for controller in snapshot {
                    if Self.hasMismatchedBiometricKey(controller: controller, username: session.username) {
                        Log.warn("pam: skipping \(session.service) prompt on iPad (enrolled key changed; install Touch ID again in the Touch ID & Security tab)")
                        continue
                    }
                    group.enter()
                    controller.pushLockscreenChallenge(
                        requestID: session.requestID, service: session.service, username: session.username,
                        reason: session.reason, nonce: session.nonce, allowWiFi: allowWiFi
                    ) { sent in
                        if sent { dispatched.withLock { $0 += 1 } }
                        group.leave()
                    }
                }
                group.notify(queue: DispatchQueue.global(qos: .userInitiated)) {
                    if dispatched.withLock({ $0 }) == 0 {
                        Log.info("pam: \(session.service) session #\(session.requestID) declined immediately (no eligible iPad with matching key)")
                        session.resolve(PamBridgeServer.Response(status: 2, signature: []))
                    }
                }
            },
            onLockscreenEnd: { [weak self] requestID in
                guard let self else { return }
                let endedService: String? = self.activeLockscreen.withLock { current in
                    guard current?.requestID == requestID else { return nil }
                    let svc = current?.service
                    current = nil
                    return svc
                }
                if endedService != nil {
                    for controller in self.controllers {
                        controller.clearLockscreenChallenge()
                    }
                }
            }
        )
        bridge.start()
        pamBridge = bridge
        localAuthAutofill.onCanAnswerBiometric = { [weak self] in
            guard let self else { return false }
            let allowWiFi = self.pamAllowWiFi
            return self.controllers.contains { $0.canAnswerBiometric(allowWiFi: allowWiFi) }
        }
        localAuthAutofill.onHasActiveSystemAuth = { [weak self] in
            guard let self else { return false }
            return self.activeLockscreen.withLock { $0 != nil }
        }
        localAuthAutofill.onRequestBiometricAuth = { [weak self] request in
            guard let self else { return (PamBridgeServer.Response(status: 2, signature: []), nil) }
            let allowWiFi = self.pamAllowWiFi
            for controller in self.controllers {
                if let response = controller.requestBiometricAuth(request, allowWiFi: allowWiFi) {
                    return (response, controller.biometricPublicKey)
                }
            }
            return (PamBridgeServer.Response(status: 2, signature: []), nil)
        }
        localAuthAutofill.onChange = { [weak self] in
            self?.changed()
        }
        localAuthAutofill.start()
        sshAgent.onCanAnswerBiometric = localAuthAutofill.onCanAnswerBiometric
        sshAgent.onRequestBiometricAuth = localAuthAutofill.onRequestBiometricAuth
        sshAgent.onChange = { [weak self] in
            self?.changed()
        }
        sshAgent.start()
        clipboardSync.isScreenLocked = { [weak self] in
            self?.controllers.first?.isScreenLocked ?? false
        }
        clipboardSync.onLocalCopy = { [weak self] text in
            guard let self else { return }
            for controller in self.controllers where controller.supportsClipboardSync {
                controller.sendClipboardText(text)
            }
        }
        refreshTouchIDHealth()
        if options.transportMode.allowsWiFi && controllers.isEmpty {
            add(serial: nil)
        }
        Thread.detachNewThread { [self] in watchDevices() }
    }

    func refreshTouchIDHealth() {
        DispatchQueue.global(qos: .utility).async { [weak self] in
            guard let self else { return }
            let sudoContents = try? String(contentsOfFile: "/etc/pam.d/sudo_local", encoding: .utf8)
            let sudoOK = TouchIDSetup.hasActiveSudoEntry(in: sudoContents)

            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: "/usr/bin/security")
            proc.arguments = ["authorizationdb", "read", "system.login.screensaver"]
            let pipe = Pipe()
            proc.standardOutput = pipe
            proc.standardError = FileHandle.nullDevice
            var ssPlist: String?
            if (try? proc.run()) != nil {
                proc.waitUntilExit()
                if proc.terminationStatus == 0 {
                    let data = pipe.fileHandleForReading.readDataToEndOfFile()
                    ssPlist = String(data: data, encoding: .utf8)
                }
            }
            let ssOK = TouchIDSetup.hasScreensaverRule(in: ssPlist)
            let changed: Bool = self.touchIDHealthLock.withLock { st in
                let prev = st
                st = (sudoOK, ssOK)
                return prev.sudoConfigActive != sudoOK || prev.screensaverRuleActive != ssOK
            }
            let hasAnyBinary = FileManager.default.fileExists(atPath: "/usr/local/lib/pam/pam_wireddisplay.so")
                || FileManager.default.fileExists(atPath: "/Library/Security/SecurityAgentPlugins/WiredDisplayAuth.bundle")
            if hasAnyBinary && (!sudoOK || !ssOK) {
                Log.warn("touchid health: sudo_local=\(sudoOK), screensaver_rule=\(ssOK) (may have been reset by a macOS update)")
            }
            if changed {
                self.changed()
            }
        }
    }

    func ensureAuthSocketsAlive() {
        pamBridge?.ensureSocketAlive()
        sshAgent.ensureSocketAlive()
    }

    func stop() {
        stopping.withLock { $0 = true }
        clipboardSync.stop()
        sshAgent.stop()
        localAuthAutofill.stop()
        pamBridge?.stop()
        pamBridge = nil
        for controller in controllers { controller.stop() }
    }

    /// Every 2 s: add a controller for each new cabled device (Apple usbmuxd),
    /// and remove idle controllers whose USB device has been absent for at least 10 s.
    private func watchDevices() {
        var lastSeen: [String: TimeInterval] = [:]
        while !stopping.withLock({ $0 }) {
            let now = ProcessInfo.processInfo.systemUptime
            var discoveredSerials: [String] = []
            if let devices = try? UsbmuxConnection().listDevices() {
                discoveredSerials.append(contentsOf: UsbmuxDevice.wiredOnly(devices).map(\.serialNumber))
            }
            let present = Set(discoveredSerials)
            for serial in present { lastSeen[serial] = now }
            let known = Set(controllers.compactMap(\.deviceSerial))
            let unbound = controllers.first { $0.deviceSerial == nil }
            for serial in discoveredSerials where !known.contains(serial) {
                if let unbound {
                    switch state(of: unbound) {
                    case .waitingForDevice, .backingOff, .stopped:
                        if !options.transportMode.allowsWiFi {
                            remove(unbound)
                        }
                    case .connecting, .streaming, .paused, .audioOnly, .pairing:
                        // Skip only the specific USB device that the unbound controller is already serving.
                        if unbound.activeUSBSerial == serial { continue }
                    }
                }
                add(serial: serial)
            }
            if options.transportMode.allowsWiFi && !controllers.contains(where: { $0.deviceSerial == nil }) {
                add(serial: nil)
            }
            let stale = controllers.filter { controller in
                guard let serial = controller.deviceSerial, !present.contains(serial) else { return false }
                guard now - (lastSeen[serial] ?? 0) >= 10 else { return false }
                switch state(of: controller) {
                case .waitingForDevice, .backingOff, .stopped: return true
                case .connecting, .streaming, .paused, .audioOnly, .pairing: return false
                }
            }
            for controller in stale {
                if let serial = controller.deviceSerial { lastSeen.removeValue(forKey: serial) }
                remove(controller)
            }
            ensureAuthSocketsAlive()
            Thread.sleep(forTimeInterval: 2)
        }
    }

    /// Adds a controller unless one for `serial` (or another unbound one) already exists.
    /// Check and append happen under one lock: the watcher thread and the main thread both add (audit BUG-03).
    private func add(serial: String?) {
        let controller = HostController(options: options, deviceSerial: serial, audioRouter: audioRouter,
                                        cameraBridge: cameraBridge,
                                        confirmPairing: confirmPairing) { _ in }
        if serial == nil {
            controller.claimedUSBSerials = { [weak self] in
                guard let self else { return [] }
                return Set(self.controllers.compactMap(\.deviceSerial))
            }
            controller.activePeerFingerprints = { [weak self, weak controller] in
                guard let self else { return [] }
                return Set(self.controllers.compactMap { other in
                    other === controller ? nil : other.activePeerFingerprint
                })
            }
        }
        controller.onCameraStateChange = { [weak self] in self?.changed() }
        controller.onFileTransferEvent = { [weak self] title, detail, progress, url in
            guard let self else { return }
            let notify = self.onFileTransferEvent
            DispatchQueue.main.async {
                notify?(title, detail, progress, url)
            }
            self.changed()
        }
        // The state closure above cannot see the controller; record states and notify here.
        controller.onStateRecorded = { [weak self, weak controller] state in
            guard let self, let controller else { return }
            self.lock.withLock { $0.states[ObjectIdentifier(controller)] = state }
            self.changed()
        }
        controller.onQualityChanged = { [weak self] preset in
            guard let self else { return }
            self.currentOptions.withLock { $0.chroma = preset.chroma; $0.tenBit = preset.tenBit }
            self.changed()
        }
        controller.onSessionReady = { [weak self] readyController in
            guard let self else { return }
            self.updateClipboardPeerCount()
            readyController.sendMacLockState(readyController.isScreenLocked)
            readyController.sendClipboardState(self.clipboardSync.isEnabled)
            guard let session = self.activeLockscreen.withLock({ $0 }),
                  session.service == "lockscreen" else { return }
            if Self.hasMismatchedBiometricKey(controller: readyController, username: session.username) {
                Log.warn("pam: skipping lockscreen prompt on reconnected iPad (enrolled key changed; install Touch ID again in the Touch ID & Security tab)")
                return
            }
            readyController.pushLockscreenChallenge(
                requestID: session.requestID, service: session.service, username: session.username,
                reason: session.reason, nonce: session.nonce, allowWiFi: self.pamAllowWiFi
            )
        }
        controller.onClipboardTextReceived = { [weak self] text in
            self?.clipboardSync.applyRemote(text)
        }
        controller.onBiometricKeyChanged = { [weak self] in
            self?.ensureAuthSocketsAlive()
            self?.changed()
        }
        controller.onBiometricKeyChangeNeedsApproval = { name, keyFingerprint, decide in
            DispatchQueue.main.async {
                NSApp.activate(ignoringOtherApps: true)
                let alert = NSAlert()
                alert.alertStyle = .warning
                alert.messageText = "\(name) has a new Face ID key"
                alert.informativeText = "This iPad sent a different Face ID / Touch ID key from the one saved when it was first set up "
                    + "(new key \(keyFingerprint)). This is expected after erasing the iPad or reinstalling WiredDisplay on it. "
                    + "If you did neither, choose Don't Use.\n\n"
                    + "Until you accept, ssh and password autofill approvals from this iPad are off."
                alert.addButton(withTitle: "Don't Use")
                alert.addButton(withTitle: "Use New Key")
                decide(alert.runModal() == .alertSecondButtonReturn)
            }
        }
        controller.onRemoteUnlockRequested = { [weak self] requester in
            guard let self else { return }
            self.handleRemoteUnlock(from: requester)
        }
        controller.onSessionEnded = { [weak self] endedController in
            guard let self else { return }
            self.updateClipboardPeerCount()
            if endedController.deviceSerial != nil {
                // Wake the unbound controller right away so USB-C -> Wi-Fi fallback on unplug is immediate.
                self.controllers.first { $0.deviceSerial == nil }?.wakeRunLoop()
            }
            guard let session = self.activeLockscreen.withLock({ $0 }),
                  session.service == "admin" || session.service == "lockscreen" else { return }
            let allowWiFi = self.pamAllowWiFi
            if !self.controllers.contains(where: { $0.canAnswerBiometric(allowWiFi: allowWiFi) }) {
                Log.info("pam: \(session.service) session #\(session.requestID) declined (last eligible iPad disconnected)")
                session.resolve(PamBridgeServer.Response(status: 2, signature: []))
            }
        }
        controller.onLockscreenAuthResponse = { [weak self] requestID, status, signature in
            guard let self, let session = self.activeLockscreen.withLock({ $0 }), session.requestID == requestID else { return }
            // Resolve on any answer (approved, cancelled, unavailable, unenrolled) for BOTH admin
            // and lockscreen so authd immediately falls back to the Mac password when not approved.
            session.resolve(PamBridgeServer.Response(status: status, signature: signature))
        }
        let appended: Bool = lock.withLock {
            guard !$0.controllers.contains(where: { $0.deviceSerial == serial }) else { return false }
            $0.controllers.append(controller)
            return true
        }
        guard appended else { return }
        if let serial {
            Log.info("fleet: serving cabled device \(serial.prefix(8))… (\(controllers.count) total)")
        } else {
            Log.info("fleet: serving wireless/auto controller (\(controllers.count) total)")
        }
        let added = onControllerAdded
        DispatchQueue.main.async { added?(controller) }
        controller.start()
        changed()
    }

    private static func hasMismatchedBiometricKey(controller: HostController, username: String) -> Bool {
        guard let installedKeyB64 = (try? String(
            contentsOfFile: "/Library/Application Support/WiredDisplay/pam_keys/\(username).pub",
            encoding: .utf8
        ))?.trimmingCharacters(in: .whitespacesAndNewlines),
              !installedKeyB64.isEmpty,
              let bioKey = controller.biometricPublicKey else {
            return false
        }
        return Data(bioKey).base64EncodedString() != installedKeyB64
    }

    /// Shared Clipboard switched on or off: tell every iPad (CL-016).
    func setClipboardSync(_ enabled: Bool) {
        clipboardSync.setEnabled(enabled)
        controllers.forEach { $0.sendClipboardState(enabled) }
    }

    private func updateClipboardPeerCount() {
        let count = controllers.filter { $0.supportsClipboardSync }.count
        clipboardSync.setActivePeerCount(count)
    }

    /// Wakes the Mac display and arms `WiredDisplayAuth:unlock` when the user taps 1-tap "Unlock Mac" on the iPad.
    private func handleRemoteUnlock(from requester: HostController) {
        if let session = activeLockscreen.withLock({ $0 }), session.service == "lockscreen" {
            requester.pushLockscreenChallenge(
                requestID: session.requestID, service: session.service, username: session.username,
                reason: session.reason, nonce: session.nonce, allowWiFi: pamAllowWiFi
            )
            return
        }
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            self?.ensureAuthSocketsAlive()
            var assertionID: IOPMAssertionID = 0
            _ = IOPMAssertionDeclareUserActivity("WiredDisplay iPad remote unlock" as CFString,
                                                 kIOPMUserActiveLocal, &assertionID)
            guard AXIsProcessTrusted() else {
                Log.warn("remote unlock: Accessibility permission not granted; press Enter on Mac to trigger Touch ID")
                return
            }
            Thread.sleep(forTimeInterval: 0.25)
            let src = CGEventSource(stateID: .combinedSessionState)
            if let down = CGEvent(keyboardEventSource: src, virtualKey: 0x24, keyDown: true),
               let up = CGEvent(keyboardEventSource: src, virtualKey: 0x24, keyDown: false) {
                down.post(tap: .cghidEventTap)
                up.post(tap: .cghidEventTap)
                Log.info("remote unlock: posted Return to arm WiredDisplayAuth:unlock")
            }
        }
    }

    private func remove(_ controller: HostController) {
        let removed: Bool = lock.withLock {
            guard let index = $0.controllers.firstIndex(where: { $0 === controller }) else { return false }
            $0.controllers.remove(at: index)
            $0.states.removeValue(forKey: ObjectIdentifier(controller))
            return true
        }
        guard removed else { return }
        controller.stop()
        Log.info("fleet: stopped idle controller for unplugged device \(controller.deviceSerial?.prefix(8) ?? "?")… (\(controllers.count) remaining)")
        let notify = onControllerRemoved
        DispatchQueue.main.async { notify?(controller) }
        changed()
    }

    private func changed() {
        let notify = onChange
        DispatchQueue.main.async { notify?() }
    }

    // MARK: settings for every iPad

    func setQuality(_ preset: QualityPreset) {
        UserDefaults.standard.set(preset.rawValue, forKey: QualityPreset.defaultsKey)
        currentOptions.withLock { $0.chroma = preset.chroma; $0.tenBit = preset.tenBit }
        controllers.forEach { $0.setQuality(preset) }
    }
    func setTransportMode(_ mode: TransportMode) {
        UserDefaults.standard.set(mode.rawValue, forKey: HostController.transportModeKey)
        currentOptions.withLock { $0.transportMode = mode }
        if mode.allowsWiFi && !controllers.contains(where: { $0.deviceSerial == nil }) {
            add(serial: nil)
        }
        controllers.forEach { $0.setTransportMode(mode) }
        changed()
    }
    func setInputEnabled(_ enabled: Bool) {
        UserDefaults.standard.set(enabled, forKey: HostController.allowInputKey)
        currentOptions.withLock { $0.allowInput = enabled }
        controllers.forEach { $0.setInputEnabled(enabled) }
    }
    func setRefreshFollowsIPad(_ follow: Bool) {
        UserDefaults.standard.set(follow, forKey: HostController.refreshKey)
        controllers.forEach { $0.setRefreshFollowsIPad(follow) }
    }

    func setProBitrate(_ enabled: Bool) {
        UserDefaults.standard.set(enabled, forKey: HostController.proBitrateKey)
        controllers.forEach { $0.setProBitrate(enabled) }
    }

    func setDisplayP3(_ enabled: Bool) {
        UserDefaults.standard.set(enabled, forKey: HostController.displayP3Key)
        controllers.forEach { $0.setDisplayP3(enabled) }
    }
    func setLocalCursor(_ enabled: Bool) {
        UserDefaults.standard.set(enabled, forKey: HostController.localCursorKey)
        controllers.forEach { $0.setLocalCursor(enabled) }
    }
    /// Forgets one paired device (or all with nil) and ends its live session (CL-002).
    func forgetPeers(_ fingerprints: Set<String>?) throws {
        let trust = controllers.first?.trust ?? TrustStore(keychainService: "dev.wireddisplay.host")
        // Save the marker first: if that fails, nothing is removed and the error is
        // shown, and this run still asks before pairing (CL-002).
        try trust.requirePairingConfirmation()
        if let fingerprints {
            for fingerprint in fingerprints { try trust.remove(fingerprint: fingerprint) }
        } else {
            trust.forgetAllPeers()
        }
        controllers.forEach { $0.endSession(ifPeerIn: fingerprints) }
        changed()
    }

    func forgetDecodeLimits() {
        UserDefaults.standard.removeObject(forKey: HostController.decodeLimitsKey)
        controllers.forEach { $0.forgetDecodeLimits() }
    }
    func resetDecodeLimits() {
        UserDefaults.standard.removeObject(forKey: HostController.decodeLimitsKey)
        controllers.forEach { $0.resetDecodeLimits() }
    }
    /// "Keep the display on" / "Keep the Mac awake" (General tab).
    func setKeepAwake(display: Bool? = nil, mac: Bool? = nil) {
        if let display { UserDefaults.standard.set(display, forKey: HostController.keepDisplayAwakeKey) }
        if let mac { UserDefaults.standard.set(mac, forKey: HostController.keepMacAwakeKey) }
        controllers.forEach { $0.updateAwakeAssertions() }
    }
    /// "Play on Mac speakers too" + sync delay (Audio tab).
    func setBothSpeakers(_ enabled: Bool) {
        UserDefaults.standard.set(enabled, forKey: HostController.bothSpeakersKey)
        controllers.forEach { $0.updateBothSpeakers() }
    }
    func setBothSpeakersDelayMs(_ delayMs: Double) {
        let clamped = BothSpeakersDelayPolicy.clamp(delayMs)
        let defaults = UserDefaults.standard
        // Run one-time legacy migration before writing so the other transport keeps its migrated value.
        _ = HostController.bothSpeakersDelayMs(isWiFi: false)
        let isWiFi = focus?.status.activeTransport == .wifi
        let key = isWiFi ? HostController.bothSpeakersDelayMsWiFiKey : HostController.bothSpeakersDelayMsUSBKey
        defaults.set(clamped, forKey: key)
        defaults.set(true, forKey: HostController.bothSpeakersDelayMigratedKey)
        controllers.forEach { $0.updateBothSpeakers() }
        changed()
    }
    func setBothSpeakersBalance(_ balance: Double) {
        let clamped = min(max(balance, 0), HostController.maxBothSpeakersBalance)
        UserDefaults.standard.set(clamped, forKey: HostController.bothSpeakersBalanceKey)
        controllers.forEach { $0.updateBothSpeakers() }
    }
    func setBothSpeakersPlacement(_ placement: SpeakerPlacement) {
        UserDefaults.standard.set(false, forKey: HostController.bothSpeakersFollowDisplayKey)
        UserDefaults.standard.set(placement.rawValue, forKey: HostController.bothSpeakersPlacementKey)
        controllers.forEach { $0.updateBothSpeakers() }
    }
    func setBothSpeakersFollowDisplay(_ follow: Bool) {
        UserDefaults.standard.set(follow, forKey: HostController.bothSpeakersFollowDisplayKey)
        controllers.forEach { $0.updateBothSpeakers() }
    }
    func playStereoTest() {
        focus?.playStereoTest()
    }

    func setCamera(enabled: Bool, centerStage: Bool) {
        focus?.setCamera(enabled: enabled, centerStage: centerStage)
        changed()
    }

    func setDisplayPosition(_ position: DisplayPosition) {
        focus?.setDisplayPosition(position)
        changed()
    }

    func setDisplayPlacement(_ placement: DisplayPlacement) {
        focus?.setDisplayPlacement(placement) { [weak self] in
            DispatchQueue.main.async { self?.changed() }
        }
    }

    func setMirrorMainDisplay(_ enabled: Bool, optimizeFor: VirtualDisplayController.MirrorOptimize = .mac) {
        focus?.setMirrorMainDisplay(enabled, optimizeFor: optimizeFor) { [weak self] in
            DispatchQueue.main.async { self?.changed() }
        }
    }

    /// Sends to the controller chosen when the picker opened (CR-057).
    func sendFile(url: URL, to controller: HostController, recipient: RecipientBinding) {
        guard controllers.contains(where: { $0 === controller }) else {
            controller.reportFileNotSent(RecipientBinding.changedMessage)
            return changed()
        }
        controller.sendFile(url: url, recipient: recipient)
        changed()
    }
}

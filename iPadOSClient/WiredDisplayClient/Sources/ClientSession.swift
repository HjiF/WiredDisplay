import AVFoundation
import CoreMedia
import CryptoKit
import Foundation
import Network
import NetworkExtension
import os
import UIKit
import WDProtocol
import WDSession
import WDVideo

/// Observable connection state for the UI. Main actor only.
@MainActor @Observable
final class ConnectionModel {
    enum Phase: Equatable {
        case starting
        case waitingForMac
        case connecting
        case streaming
        case failed(String)
    }

    var phase: Phase = .starting
    var macName = ""
    var activeTransport = "USB-C"
    var wifiConnected = false
    var wifiName: String?
    var streamConfig: StreamConfig?
    var lastError: String?
    /// Why the connected Mac sends no picture yet (`hostNotice`); nil once it streams.
    var hostNotice: String?
    var framesShown = 0
    var framesDropped = 0
    var liveFPS = 0
    var liveLatencyMs: Double?
    /// Current Mac Display Space (0 = Default, 1 = More, 2 = Most); nil if unknown.
    var displaySpace: Int?
    /// Current Mac Quality preset (0 = Balanced, 1 = Pro, 2 = Ultra, 3 = High Color); nil if unknown.
    var qualityPreset: Int?
    var proBitrateEnabled = false
    var proBitrateAvailable = false
    /// When true, the Mac host asked to hide the floating Controls circle while streaming.
    var controlsButtonHidden = false
    /// Layer 2 Wi-Fi congestion scale percent (100 = native, 75, 60).
    var streamScalePercent = 100
    /// Host-reported Live Performance telemetry (~1 Hz).
    var hostFPS: Double = 0
    var hostEncodeMs: Double?
    var hostRTTMs: Double?
    var hostBitrateMbps: Int?
    var hostDropped = 0
    var hostTransport: String?
    var speakerOn = false
    var microphoneOn = false
    /// Turned on for the next Mac; starts when it connects (P-057).
    var microphonePending = false
    /// Set while an unknown Mac waits for the user to confirm pairing (D-023).
    var pairingCode: String?
    var pairedMacs: [TrustStore.TrustedPeer] = []
    /// K-026 multi-Mac switcher state (all derived from `TargetMacPolicy`).
    var connectedMacFingerprint: String?
    var targetMacFingerprint: String?
    var fallbackMacFingerprint: String?
    var isPairingNewMac = false
    var switchTimedOut = false
    var pairRedirectMacFingerprint: String?
    var removeMacError: String?
    var peerAvailability: [String: PeerAvailability] = [:]
    /// Brightness indicator (D-033): the value and a token that changes on
    /// every Mac-driven change, so the overlay can hide after a moment.
    var brightnessHUD: (value: Float, token: Int)?
    /// Live iPad screen brightness (0...1), kept in sync with Mac brightness keys and slider.
    var screenBrightness: Float = 0.7
    struct PendingUnlock: Equatable, Sendable {
        let requestID: UInt32
        let service: String
        let username: String
        let reason: String
        let nonce: [UInt8]
    }

    /// Mac default output volume (0...1) and mute state.
    var macVolume: Float = 0.7
    var macMuted = false
    /// iPad front camera (FaceTime / Center Stage) webcam state.
    var cameraOn = false
    /// Turned on for the next Mac; starts when it connects (P-057).
    var cameraPending = false
    var cameraCenterStage = true
    var cameraCenterStageSupported = false
    /// Non-nil while the Mac is at the Lock Screen waiting for Touch ID / Face ID unlock.
    var pendingUnlock: PendingUnlock?
    /// True while the connected Mac's Lock Screen is active (enables 1-tap "Unlock Mac" pill).
    var macLocked = false
    /// Quick File Send status, progress (0...1), toast banner, and most recent file received from Mac.
    struct FileToast: Equatable, Sendable {
        enum Kind: Equatable, Sendable { case progress, success, error }
        let kind: Kind
        let title: String
        let detail: String?
        let progress: Double?
        let url: URL?
        let token: Int
    }
    var fileTransferStatus: String?
    var fileTransferProgress: Double?
    var fileTransferToast: FileToast?
    var lastReceivedFileURL: URL?
    private var fileToastToken = 0

    func showFileToast(kind: FileToast.Kind, title: String, detail: String?, progress: Double?, url: URL? = nil) {
        fileToastToken &+= 1
        let token = fileToastToken
        let resolvedKind: FileToast.Kind = progress != nil ? .progress : kind
        fileTransferToast = FileToast(kind: resolvedKind, title: title, detail: detail, progress: progress, url: url, token: token)
        if progress == nil {
            let delay: TimeInterval = url != nil ? 8.0 : 4.0
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                guard let self, self.fileTransferToast?.token == token else { return }
                self.fileTransferToast = nil
            }
        }
    }
}

/// Client side of a session (iPad). Listens on 127.0.0.1:9100; the Mac dials in
/// through usbmuxd over the cable (D-002, D-004, D-014). One Mac at a time.
///
/// Concurrency: all mutable state below is confined to `queue`; that is the
/// invariant behind `@unchecked Sendable`. UI updates hop to the main actor.
final class ClientSession: @unchecked Sendable {
    private let queue = DispatchQueue(label: "wireddisplay.client.session", qos: .userInteractive)
    private let model: ConnectionModel
    private let renderer: SwitchableSink
    private var decodeFailures = DecodeFailureDetector()
    private var hello: Hello

    private var listener: NWListener?
    private var wifiListener: NWListener?
    private var wifiMonitor: NWPathMonitor?
    private var activeIsUSB = true
    /// Last clock offset written to DevTrace.
    private var lastTraceOffset: Int64?
    /// The session this connection is tracing, if it got the trace.
    private var traceSessionID: UInt64?

    /// DevTrace `meta` facts known when a session starts.
    private static func traceMeta(usb: Bool) -> [String: Any] {
        var system = utsname()
        uname(&system)
        let model = withUnsafeBytes(of: &system.machine) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
        let info = Bundle.main.infoDictionary
        return ["app_version": info?["CFBundleShortVersionString"] as? String ?? NSNull(),
                "build": info?["CFBundleVersion"] as? String ?? NSNull(),
                "os": ProcessInfo.processInfo.operatingSystemVersionString,
                "model": model, "transport": usb ? "usb" : "wifi"]
    }
    private var connection: NWConnection?
    private var parser = FrameParser()
    private var validator: SequenceValidator?
    private var framer = SessionFramer(sessionID: 0, clock: { 0 })
    private var peerHello: Hello?
    private var config: StreamConfig?
    private var format: CMVideoFormatDescription?
    private var formatSets: [[UInt8]] = []
    private var lastKeyframeRequestUptime: TimeInterval = -.infinity
    private var lastHeardUptime: TimeInterval = ProcessInfo.processInfo.systemUptime
    private var connectedUptime: TimeInterval = 0
    /// D-023: this iPad's identity and the Macs it trusts (Keychain).
    let trust = TrustStore(keychainService: "dev.wireddisplay.client")
    /// K-026: pure target-locking & verified availability state machine (confined to `queue`).
    private var targetPolicy = TargetMacPolicy(pairedCount: 0)
    private var switchTimeoutWork: DispatchWorkItem?
    private var channel: SecureChannel?
    /// The Mac proved its identity but the user has not confirmed it yet.
    private var pendingPeer: SecureChannel.Peer?
    private var trustedPeer: SecureChannel.Peer?
    /// The Mac's hello can arrive before the user confirms pairing.
    private var pendingHostHello: Hello?
    private var outstandingSends = 0
    private var loggedUnknownControlTags: Set<UInt8> = []
    private var watchdog: DispatchSourceTimer?
    private var running = false
    /// What the user enabled; re-sent to the host on every new connection.
    private var audioRoute = (speaker: false, microphone: false)
    private var cameraState = (enabled: false, centerStage: true)
    /// After a dropped camera frame, only a keyframe may be sent (on `queue`).
    private var cameraGate = ReferenceChainGate()
    private var lastCameraKeyframeRequest: UInt64 = 0
    /// Grows 250 ms → 2 s while no delta frame gets through, so a link that stays congested
    /// is not flooded with keyframes; resets once a delta frame is sent.
    private var cameraKeyframeBackoff: UInt64 = 250_000_000
    /// Main queue: Mac requested camera on/off or Center Stage change.
    var onCameraStateRequest: ((_ enabled: Bool, _ centerStage: Bool) -> Void)?
    /// Any queue: Mac requested an immediate camera IDR keyframe.
    var onCameraKeyframeRequest: (() -> Void)?
    /// Main queue: a Mac session started (its hello arrived) or ended.
    /// The fingerprint of the Mac whose session started, or nil when it ended.
    var onMacSession: ((_ macFingerprint: String?) -> Void)?
    /// False while the app is in the background with audio running (D-018).
    private var videoActive = true
    /// Active Lock Screen challenge ID (for restoring the Unlock pill if user cancels Touch ID while still locked).
    private var activeLockscreenID: UInt32?
    /// When the user last cancelled an `admin` Touch ID prompt. For 15 s after that, new admin
    /// requests get an immediate "no", so a repeated request cannot spam prompts.
    private var lastAdminCancelUptime: TimeInterval = -.infinity
    private let speakerSink: AudioJitterBuffer
    private var speakerPackets = 0
    private let presentMeter = FrameRateMeter()
    /// Latency diagnostics: host clock minus iPad clock, estimated from pings
    /// (the largest sample is closest, since one-way delay only lowers it).
    private var clockOffset: Int64?
    /// Recent offset samples (one per ping, every 2 s). The offset is the max
    /// over the last 8 only: the Mac and iPad clocks drift ~20 ppm apart, and
    /// an all-time max made "sent->enqueued" climb 1.2 ms a minute (soak test,
    /// audit). Cleared on every connection.
    private var offsetSamples: [Int64] = []
    private var transitSamples: [Double] = []
    private var droppedMicrophone = 0
    private var reportedBattery: (level: UInt8, charging: Bool)?
    private struct IncomingFileTransfer {
        let id: UInt32
        let name: String
        let url: URL
        let totalBytes: UInt64
        var receivedBytes: UInt64 = 0
        var lastReportedPct: Int = -1
        let handle: FileHandle
    }
    private var incomingFile: IncomingFileTransfer?
    private struct OutgoingFileTransfer {
        let id: UInt32
        let sem: DispatchSemaphore
        var ack: (accepted: Bool, message: String)?
    }
    private var outgoingFile: OutgoingFileTransfer?
    private var nextFileTransferID: UInt32 = 1
    private let fileTransferQueue = DispatchQueue(label: "wireddisplay.client.filetransfer", qos: .userInitiated)

    private func showFileToast(
        kind: ConnectionModel.FileToast.Kind = .success,
        title: String,
        detail: String?,
        progress: Double?,
        url: URL? = nil
    ) {
        ui { $0.showFileToast(kind: kind, title: title, detail: detail, progress: progress, url: url) }
    }

    init(model: ConnectionModel, renderer: SwitchableSink, hello: Hello, speakerSink: AudioJitterBuffer) {
        self.model = model
        self.renderer = renderer
        self.hello = hello
        self.speakerSink = speakerSink
        let initialPeers = trust.peers
        self.targetPolicy = TargetMacPolicy(pairedCount: initialPeers.count)
        refreshPairedMacs()
        syncPolicyToModel(peers: initialPeers)
    }

    /// The user answered the pairing prompt for the current connection.
    func answerPairing(code: String, accept: Bool) {
        queue.async { [self] in
            guard let peer = pendingPeer, peer.pairingCode == code, let connection else { return }
            pendingPeer = nil
            ui { $0.pairingCode = nil }
            guard accept else { return endConnection(reason: "pairing declined on the iPad", sendBye: true) }
            do {
                try trust.trust(peer.identityKey, name: "Mac")
            } catch {
                return endConnection(reason: "could not save pairing: \(error)", sendBye: true)
            }
            ClientLog.write("paired with Mac \(peer.fingerprint)")
            refreshPairedMacs()
            becomeTrusted(peer, on: connection)
        }
    }

    func forgetPairedMacs() {
        queue.async { [self] in
            trust.forgetAllPeers()
            targetPolicy = TargetMacPolicy(pairedCount: 0)
            cancelSwitchTimeout()
            refreshPairedMacs()
            syncPolicyToModel()
        }
    }

    // MARK: - K-026 Multi-Mac Switching & Removal

    /// Explicitly select a paired Mac to connect or switch to without closing WiredDisplayHost on any Mac.
    func selectMac(fingerprint: String) {
        queue.async { [self] in
            ui {
                $0.pairRedirectMacFingerprint = nil
                $0.removeMacError = nil
                $0.switchTimedOut = false
            }
            if trustedPeer?.fingerprint == fingerprint, connection != nil {
                targetPolicy.didConnect(fingerprint: fingerprint, transport: activeIsUSB ? .usb : .wifi)
                cancelSwitchTimeout()
                syncPolicyToModel()
                return
            }
            targetPolicy.selectMac(fingerprint: fingerprint)
            if connection != nil {
                endConnection(reason: "switching Mac", sendBye: true)
            }
            startSwitchTimeout(for: fingerprint)
            syncPolicyToModel()
        }
    }

    /// Enter USB-C-only pairing mode for a new Mac while keeping all existing paired Macs intact.
    func beginConnectNewMac() {
        queue.async { [self] in
            ui {
                $0.pairRedirectMacFingerprint = nil
                $0.removeMacError = nil
                $0.switchTimedOut = false
            }
            cancelSwitchTimeout()
            targetPolicy.beginPairNewOverUSB()
            if connection != nil {
                endConnection(reason: "pairing new Mac over USB-C", sendBye: true)
            }
            syncPolicyToModel()
        }
    }

    /// Cancel switching or Connect a New Mac; restores prior Mac A explicitly if still paired (PM #1).
    func cancelMacSwitchOrPairing() {
        queue.async { [self] in
            cancelSwitchTimeout()
            ui {
                $0.pairRedirectMacFingerprint = nil
                $0.switchTimedOut = false
            }
            let paired = Set(trust.peers.map(\.fingerprint))
            targetPolicy.cancelSelection(pairedFingerprints: paired)
            if pendingPeer != nil {
                endConnection(reason: "pairing cancelled on the iPad", sendBye: true)
            }
            syncPolicyToModel()
        }
    }

    /// Remove a single paired Mac permanently (Keychain-first; keeps UI state consistent on failure, PM #3).
    func removePairedMac(fingerprint: String, completion: (@MainActor @Sendable (Bool) -> Void)? = nil) {
        queue.async { [self] in
            do {
                _ = try trust.remove(fingerprint: fingerprint)
            } catch {
                ClientLog.write("failed to remove paired Mac \(fingerprint): \(error)")
                ui { $0.removeMacError = "Couldn't remove this Mac. Try again." }
                if let completion { Task { @MainActor in completion(false) } }
                return
            }
            if trustedPeer?.fingerprint == fingerprint || pendingPeer?.fingerprint == fingerprint {
                endConnection(reason: "unpaired", sendBye: true)
            }
            let remaining = trust.peers
            targetPolicy.didRemoveMac(fingerprint: fingerprint, remainingCount: remaining.count)
            cancelSwitchTimeout()
            ui {
                $0.pairedMacs = remaining
                $0.removeMacError = nil
                $0.switchTimedOut = false
                $0.pairRedirectMacFingerprint = nil
            }
            syncPolicyToModel(peers: remaining)
            if let completion { Task { @MainActor in completion(true) } }
        }
    }

    /// Rename a saved Mac locally in TrustStore (persists across relaunch).
    func renamePairedMac(fingerprint: String, to name: String) {
        queue.async { [self] in
            trust.rename(fingerprint: fingerprint, to: name)
            let updated = trust.peers
            ui { $0.pairedMacs = updated }
            syncPolicyToModel(peers: updated)
        }
    }

    /// Refreshes TTL-bounded verified peer availability on the UI.
    func refreshPeerAvailability() {
        queue.async { [self] in
            syncPolicyToModel()
        }
    }

    private func startSwitchTimeout(for fingerprint: String) {
        cancelSwitchTimeout()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            guard case let .specific(wanted, _) = self.targetPolicy.target,
                  wanted == fingerprint,
                  self.targetPolicy.connectedFingerprint != fingerprint else { return }
            self.ui { $0.switchTimedOut = true }
        }
        switchTimeoutWork = work
        queue.asyncAfter(deadline: .now() + 12.0, execute: work)
    }

    private func cancelSwitchTimeout() {
        switchTimeoutWork?.cancel()
        switchTimeoutWork = nil
    }

    private func syncPolicyToModel(peers: [TrustStore.TrustedPeer]? = nil) {
        let allPeers = peers ?? trust.peers
        let now = Date()
        var avail: [String: PeerAvailability] = [:]
        for p in allPeers {
            avail[p.fingerprint] = targetPolicy.availability(for: p.fingerprint, now: now)
        }
        let connectedFP = targetPolicy.connectedFingerprint
        let targetFP: String?
        let fallbackFP: String?
        let pairingNew: Bool
        switch targetPolicy.target {
        case .auto, .idle:
            targetFP = nil
            fallbackFP = nil
            pairingNew = false
        case let .specific(fp, fb):
            targetFP = fp
            fallbackFP = fb
            pairingNew = false
        case let .pairNewOverUSB(prev):
            targetFP = nil
            fallbackFP = prev
            pairingNew = true
        }
        ui {
            $0.connectedMacFingerprint = connectedFP
            $0.targetMacFingerprint = targetFP
            $0.fallbackMacFingerprint = fallbackFP
            $0.isPairingNewMac = pairingNew
            $0.peerAvailability = avail
        }
    }

    private func refreshPairedMacs() {
        let peers = trust.peers
        ui { $0.pairedMacs = peers }
    }

    /// The Mac set the iPad's brightness (keys or menu slider, D-033). Main actor.
    var onBrightness: (@MainActor @Sendable (Float) -> Void)?
    /// Local cursor (D-038), delivered on the main queue.
    var onCursor: (@MainActor @Sendable (Float, Float, Bool) -> Void)?
    var onCursorImage: (@MainActor @Sendable (CursorImage) -> Void)?
    /// The Mac's volume and mute, whenever the Mac reports them (keeps the soft keyboard's mute key true).
    var onMacVolume: (@MainActor @Sendable (Float, Bool) -> Void)?
    private var reportedBrightness: Float?

    /// The iPad rotated (D-039): the next hello carries the new shape, and a
    /// live session tells the Mac now so it rebuilds the display.
    func setPanelSize(width: UInt32, height: UInt32) {
        queue.async { [self] in
            guard hello.pixelWidth != width || hello.pixelHeight != height else { return }
            hello.pixelWidth = width
            hello.pixelHeight = height
            ClientLog.write("panel now \(width)x\(height) (\(height > width ? "portrait" : "landscape"))")
            guard let connection, peerHello != nil else { return }
            send(stream: .control, payload: SessionCodec.encode(.panelSize(width: width, height: height)), on: connection)
        }
    }

    /// Layer 1 Adaptive Viewport: reports the iPad window's pixel dimensions, scale, and
    /// fullscreen state to the host. Older hosts safely ignore `.viewportSize` via unknown-tag handling.
    func setViewportSize(width: UInt32, height: UInt32, scale: UInt8, isFullscreen: Bool) {
        queue.async { [self] in
            let evenW = max(2, width & ~1)
            let evenH = max(2, height & ~1)
            if isFullscreen {
                hello.pixelWidth = evenW
                hello.pixelHeight = evenH
                hello.scale = max(scale, 1)
            }
            guard let connection, peerHello != nil else { return }
            ClientLog.write("viewport now \(evenW)x\(evenH)@\(scale)x (\(isFullscreen ? "fullscreen" : "windowed"))")
            send(stream: .control,
                 payload: SessionCodec.encode(.viewportSize(width: evenW, height: evenH, scale: max(scale, 1), isFullscreen: isFullscreen)),
                 on: connection)
        }
    }

    /// Tell the Mac the iPad's current brightness (connect, Control Center).
    func sendBrightness(_ value: Float) {
        queue.async { [self] in
            reportedBrightness = value
            guard let connection, peerHello != nil else { return }
            send(stream: .control, payload: SessionCodec.encode(.brightness(value)), on: connection)
        }
    }

    func setAudioRoute(speaker: Bool, microphone: Bool) {
        queue.async { [self] in
            audioRoute = (speaker, microphone)
            guard let connection, peerHello != nil else { return }
            send(stream: .control, payload: SessionCodec.encode(.audioRoute(speaker: speaker, microphone: microphone)),
                 on: connection)
        }
    }

    /// Background with audio: keep the connection, pause video (D-018).
    func setVideoActive(_ active: Bool) {
        queue.async { [self] in
            guard videoActive != active else { return }
            videoActive = active
            if !active {
                config = nil
                format = nil
                renderer.flush(removingImage: true)
            }
            guard let connection, peerHello != nil else { return }
            send(stream: .control, payload: SessionCodec.encode(.videoActive(active)), on: connection)
        }
    }

    func sendMicrophone(_ packet: AudioPacket) {
        queue.async { [self] in
            guard let connection, peerHello != nil, audioRoute.microphone else {
                droppedMicrophone += 1
                if droppedMicrophone == 1 || droppedMicrophone % 500 == 0 {
                    ClientLog.write("microphone packet not sent (connected \(self.connection != nil), " +
                                    "hello \(peerHello != nil), route \(audioRoute.microphone)) x\(droppedMicrophone)")
                }
                return
            }
            // Bounded: never let microphone audio pile up behind a slow link.
            guard outstandingSends <= 64 else { return }
            send(stream: .microphone, payload: packet.encoded(), on: connection)
        }
    }

    func setCameraState(enabled: Bool, centerStage: Bool) {
        queue.async { [self] in
            cameraState = (enabled, centerStage)
            guard let connection, peerHello != nil else { return }
            send(stream: .control, payload: SessionCodec.encode(.cameraState(enabled: enabled, centerStage: centerStage)),
                 on: connection)
        }
    }

    func sendCameraFrame(_ annexB: [UInt8], keyframe: Bool, timestampNanos: UInt64) {
        queue.async { [self] in
            guard let connection, peerHello != nil, cameraState.enabled else { return }
            // A dropped frame breaks the H.264 reference chain: send nothing but a keyframe
            // until one gets through, and ask the encoder for it (CAM-AUDIT-004).
            // Drop non-keyframes if the link is congested so display/input stay responsive.
            let congested = (!keyframe && outstandingSends > 16) || outstandingSends > 32
            guard cameraGate.admit(isKeyframe: keyframe, congested: congested) == .pass else {
                requestCameraKeyframeThrottled()
                return
            }
            if !keyframe { cameraKeyframeBackoff = 250_000_000 }
            send(stream: .camera, payload: annexB, keyframe: keyframe, timestampNanos: timestampNanos, on: connection)
        }
    }


    // MARK: lifecycle (call from main)

    func start() {
        queue.async { [self] in
            guard !running else { return }
            running = true
            startWiFiMonitor()
            startListener()
            startWiFiListener()
        }
    }

    /// App leaving the foreground or user disconnect: iPadOS suspends us, so
    /// close cleanly instead of pretending to stay connected.
    func stop(reason: String) {
        queue.async { [self] in
            running = false
            endConnection(reason: reason, sendBye: true)
            listener?.cancel()
            listener = nil
            wifiListener?.cancel()
            wifiListener = nil
            wifiMonitor?.cancel()
            wifiMonitor = nil
            ui { $0.phase = .starting }
        }
    }

    private func startWiFiMonitor() {
        guard wifiMonitor == nil else { return }
        let monitor = NWPathMonitor(requiredInterfaceType: .wifi)
        monitor.pathUpdateHandler = { [weak self] path in
            guard let self else { return }
            let connected = path.status == .satisfied
            self.ui { $0.wifiConnected = connected }
            if connected {
                self.refreshWiFiName()
            } else {
                self.ui { $0.wifiName = nil }
            }
        }
        wifiMonitor = monitor
        monitor.start(queue: queue)
    }

    /// Reads the current Wi-Fi SSID when iPadOS permits it (requires Access Wi-Fi
    /// Information capability + Location permission; returns nil cleanly otherwise).
    private func refreshWiFiName() {
        NEHotspotNetwork.fetchCurrent { [weak self] network in
            let ssid = network?.ssid.trimmingCharacters(in: .whitespacesAndNewlines)
            let cleaned = (ssid?.isEmpty == false) ? ssid : nil
            self?.ui { $0.wifiName = cleaned }
        }
    }

    func send(_ event: InputEvent) {
        queue.async { [self] in
            guard let connection, peerHello != nil else { return }
            // Bounded: if the link backs up, drop high-rate pointer/stylus moves first;
            // never drop button/pen down/up changes or releaseAll.
            if outstandingSends > 64 {
                switch event {
                case .pointer(.move, _, _, _), .stylus(.move, _, _, _):
                    return
                default:
                    break
                }
            }
            send(stream: .input, payload: SessionCodec.encode(event), on: connection)
        }
    }

    // MARK: listener

    private func startListener() {
        guard let port = NWEndpoint.Port(rawValue: SessionConstants.clientPort) else { return }
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: port) // BUG-011
        parameters.allowLocalEndpointReuse = true
        parameters.acceptLocalOnly = true
        parameters.serviceClass = .interactiveVideo
        if let options = parameters.defaultProtocolStack.transportProtocol as? NWProtocolTCP.Options {
            options.noDelay = true
            options.enableFastOpen = false
            // ACK every segment on the usbmuxd loopback socket too (matching wifiListener):
            // avoids stretched ACKs stalling multi-segment 50-65 KB video frames (K-072).
            options.disableAckStretching = true
        }
        do {
            let created = try NWListener(using: parameters)
            created.stateUpdateHandler = { [weak self, weak created] state in
                guard let self, let created else { return }
                self.listenerChanged(created, state)
            }
            created.newConnectionHandler = { [weak self, weak created] connection in
                guard let self, let created, self.listener === created else { return connection.cancel() }
                self.accept(connection, isUSB: true)
            }
            listener = created
            created.start(queue: queue)
        } catch {
            ui { $0.phase = .failed("listener: \(error)") }
        }
    }

    /// The Bonjour record: a generic name and a rotating tag that only paired Macs can match, never
    /// the key fingerprint (CL-005).
    private func bonjourService() -> NWListener.Service {
        var txt = NWTXTRecord()
        txt["v"] = BonjourIdentityTag.version
        if let identity = try? trust.identity() {
            let nonce = BonjourIdentityTag.randomNonce()
            txt["n"] = nonce
            txt["t"] = BonjourIdentityTag.tag(identityKey: Array(identity.publicKey.rawRepresentation), nonce: nonce)
        }
        return NWListener.Service(name: "WiredDisplay", type: "_wireddisplay._tcp", domain: nil, txtRecord: txt)
    }

    /// A new nonce every `rotationInterval` while this listener advertises.
    private func scheduleBonjourRotation(for listener: NWListener) {
        queue.asyncAfter(deadline: .now() + BonjourIdentityTag.rotationInterval) { [weak self, weak listener] in
            guard let self, let listener, self.wifiListener === listener else { return }
            listener.service = self.bonjourService()
            self.scheduleBonjourRotation(for: listener)
        }
    }

    private func startWiFiListener() {
        guard wifiListener == nil, let port = NWEndpoint.Port(rawValue: 9101) else { return }
        let tcp = NWProtocolTCP.Options()
        tcp.noDelay = true
        tcp.enableFastOpen = false
        tcp.enableKeepalive = true
        tcp.keepaliveIdle = 2
        tcp.keepaliveInterval = 2
        tcp.keepaliveCount = 3
        tcp.connectionTimeout = 5
        // ACK every segment: stretched ACKs hold the Mac's TCP window open
        // longer on Wi-Fi, which delays the cursor behind video (P1-156).
        tcp.disableAckStretching = true
        let parameters = NWParameters(tls: nil, tcp: tcp)
        parameters.allowLocalEndpointReuse = true
        parameters.serviceClass = .interactiveVideo
        // Advertise and accept over the direct Mac-iPad link (AWDL, as
        // Sidecar uses) as well as the router (P1-156).
        parameters.includePeerToPeer = true
        do {
            let created = try NWListener(using: parameters, on: port)
            // A generic name: the device name (often the owner's) is not broadcast on every network.
            created.service = bonjourService()
            scheduleBonjourRotation(for: created)
            created.stateUpdateHandler = { [weak self, weak created] state in
                guard let self, let created, self.wifiListener === created else { return }
                ClientLog.write("wifi listener \(state)")
                if case .failed = state {
                    self.wifiListener = nil
                    created.cancel()
                    self.queue.asyncAfter(deadline: .now() + 5) { [weak self] in
                        guard let self, self.running, self.wifiListener == nil else { return }
                        self.startWiFiListener()
                    }
                }
            }
            created.newConnectionHandler = { [weak self, weak created] connection in
                guard let self, let created, self.wifiListener === created else { return connection.cancel() }
                self.accept(connection, isUSB: false)
            }
            wifiListener = created
            created.start(queue: queue)
        } catch {
            ClientLog.write("wifi listener failed to start: \(error)")
        }
    }

    private func listenerChanged(_ source: NWListener, _ state: NWListener.State) {
        guard listener === source else { return }
        ClientLog.write("listener \(state)")
        switch state {
        case .ready:
            if connection == nil {
                ui { $0.phase = .waitingForMac; $0.hostNotice = nil }
            }
        case .failed(let error):
            listener = nil
            source.cancel()
            if connection == nil && wifiListener == nil {
                ui { $0.phase = .failed("listener: \(error)") }
            }
            // Retry while the app is in front.
            queue.asyncAfter(deadline: .now() + 2) { [weak self] in
                guard let self, self.running, self.listener == nil else { return }
                self.startListener()
            }
        default:
            break
        }
    }

    private func accept(_ incoming: NWConnection, isUSB: Bool) {
        if connection != nil {
            if isUSB && !activeIsUSB {
                ClientLog.write("USB-C connection arrived while on Wi-Fi; upgrading session to USB-C")
                endConnection(reason: "upgrading to USB-C", sendBye: true)
            } else {
                ClientLog.write("incoming \(isUSB ? "USB-C" : "Wi-Fi") connection refused: a session is still open")
                return incoming.cancel()
            }
        }
        activeIsUSB = isUSB
        speakerSink.configure(isUSB ? .wired : .wifi)
        let label = isUSB ? "USB-C" : "Wi-Fi"
        ClientLog.write("incoming \(label) connection from the Mac")
        ui { $0.activeTransport = label }
        if !isUSB { refreshWiFiName() }
        let channel: SecureChannel
        do {
            channel = SecureChannel(role: .client, identity: try trust.identity())
        } catch {
            ClientLog.write("identity unavailable: \(error)")
            ui { $0.lastError = "Keychain: \(error)" }
            return incoming.cancel()
        }
        connection = incoming
        self.channel = channel
        pendingPeer = nil
        trustedPeer = nil
        pendingHostHello = nil
        activeLockscreenID = nil
        parser = FrameParser()
        validator = nil
        peerHello = nil
        macClipboardOn = false // CL-016: the next Mac says its own setting
        config = nil
        format = nil
        formatSets = []
        decodeFailures.reset()
        outstandingSends = 0
        cameraGate.reset()
        cameraKeyframeBackoff = 250_000_000
        loggedUnknownControlTags = []
        clockOffset = nil
        offsetSamples = []
        transitSamples = []
        var generator = SystemRandomNumberGenerator()
        framer = SessionFramer(sessionID: generator.next(), channel: channel,
                               clock: { clock_gettime_nsec_np(CLOCK_UPTIME_RAW) })
        lastHeardUptime = ProcessInfo.processInfo.systemUptime
        connectedUptime = lastHeardUptime
        incoming.stateUpdateHandler = { [weak self, weak incoming] state in
            guard let self, let incoming, self.connection === incoming else { return }
            switch state {
            case .ready:
                if !isUSB {
                    let path = incoming.currentPath
                    let names = path?.availableInterfaces.map(\.name).joined(separator: ",") ?? "?"
                    let direct = path?.availableInterfaces.contains {
                        let n = $0.name
                        return n.hasPrefix("awdl") || n.hasPrefix("llw") || n.hasPrefix("nan")
                    } ?? false
                    ClientLog.write("Wi-Fi path: \(direct ? "direct (peer-to-peer)" : "through the router") via \(names), local \(path?.localEndpoint.map { "\($0)" } ?? "?")")
                }
                // In multi-Mac `.idle` mode, verify the incoming peer silently (to update Available status)
                // without flashing `.connecting` on the UI before the user taps a Mac card.
                if self.targetPolicy.target != .idle {
                    self.ui { $0.phase = .connecting; $0.hostNotice = nil }
                }
                // Handshake first (D-023); our hello follows once we trust the Mac.
                self.send(stream: .control, payload: channel.authHelloPayload, on: incoming)
                self.receive(on: incoming)
                self.startWatchdog()
            case .failed(let error):
                self.endConnection(reason: "connection failed: \(error)", sendBye: false)
            case .cancelled:
                self.endConnection(reason: "connection closed", sendBye: false)
            default:
                break
            }
        }
        incoming.start(queue: queue)
    }

    private func startWatchdog() {
        watchdog?.cancel()
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + 2, repeating: 2)
        timer.setEventHandler { [weak self] in
            guard let self, self.connection != nil else { return }
            let now = ProcessInfo.processInfo.systemUptime
            // Hard deadline to finish cryptographic handshake: prevents an unauthenticated
            // LAN peer from squatting on the Wi-Fi connection slot by sending pings.
            if self.trustedPeer == nil && self.pendingPeer == nil && (now - self.connectedUptime > 6) {
                self.endConnection(reason: "handshake timed out (6 s)", sendBye: false)
                return
            }
            if now - self.lastHeardUptime > 6 {
                self.endConnection(reason: "no traffic from Mac for 6 s", sendBye: false)
            }
        }
        timer.resume()
        watchdog = timer
    }

    private func endConnection(reason: String, sendBye: Bool) {
        watchdog?.cancel()
        watchdog = nil
        guard let current = connection else { return }
        DevMetrics.shared?.endSession(["reason": reason])
        if let id = traceSessionID { DevTrace.shared?.endSession(id) }
        traceSessionID = nil
        lastTraceOffset = nil
        let endingFingerprint = trustedPeer?.fingerprint
        connection = nil
        channel = nil
        pendingPeer = nil
        trustedPeer = nil
        pendingHostHello = nil
        activeLockscreenID = nil
        if let endingFingerprint {
            targetPolicy.didDisconnect(fingerprint: endingFingerprint)
            syncPolicyToModel()
        }
        if let incoming = incomingFile {
            try? incoming.handle.close()
            try? FileManager.default.removeItem(at: incoming.url)
            incomingFile = nil
        }
        if let outgoing = outgoingFile {
            outgoingFile = nil
            outgoing.sem.signal()
        }
        current.stateUpdateHandler = nil
        if sendBye, let wire = try? framer.frame(.control, payload: SessionCodec.encode(.bye(reason))) {
            current.send(content: Data(wire), completion: .contentProcessed { _ in current.cancel() })
        } else {
            current.cancel()
        }
        // The last picture stays in the (soon hidden) video view so it can recede into the icon;
        // the app clears it once that is done (`AppModel.clearVideoImage`, P1-178).
        renderer.flush(removingImage: false)
        let wasStreaming = config != nil
        config = nil
        shownInWindow = 0
        hudTransitSamples.removeAll(keepingCapacity: true)
        countersPublished = 0
        let stillRunning = running // read on `queue`, not on the main actor
        ui {
            $0.macName = ""
            $0.streamConfig = nil
            $0.pairingCode = nil
            $0.pendingUnlock = nil
            $0.macLocked = false
            $0.controlsButtonHidden = false
            $0.streamScalePercent = 100
            $0.liveFPS = 0
            $0.liveLatencyMs = nil
            $0.fileTransferProgress = nil
            if $0.fileTransferToast?.kind == .progress {
                $0.fileTransferToast = nil
            }
            $0.lastError = reason
            if case .failed = $0.phase { return }
            $0.phase = stillRunning ? .waitingForMac : .starting
        }
        ClientLog.write("connection ended (streaming \(wasStreaming)): \(reason)")
        let notifySession = onMacSession
        DispatchQueue.main.async { notifySession?(nil) }
    }

    // MARK: receive

    private func receive(on current: NWConnection) {
        current.receive(minimumIncompleteLength: 1, maximumLength: 512 * 1024) { [weak self] data, _, isComplete, error in
            guard let self, self.connection === current else { return }
            if let error { return self.endConnection(reason: "receive: \(error)", sendBye: false) }
            if let data, !data.isEmpty {
                do {
                    try self.parser.append(data)
                    while let frame = try self.parser.next() {
                        if self.validator == nil {
                            guard frame.header.stream == .control else {
                                return self.endConnection(reason: "first frame was not control", sendBye: false)
                            }
                            self.validator = SequenceValidator(sessionID: frame.header.sessionID)
                            DevMetrics.shared?.beginSession(frame.header.sessionID)
                            if DevTrace.shared?.beginSession(frame.header.sessionID, meta: Self.traceMeta(usb: self.activeIsUSB)) == true {
                                self.traceSessionID = frame.header.sessionID
                            }
                            self.lastVideoSequence = nil
                        }
                        try self.validator?.accept(frame.header)
                        self.lastHeardUptime = ProcessInfo.processInfo.systemUptime
                        guard let channel = self.channel else { return }
                        switch try channel.receive(frame) {
                        case .none: break
                        case .sendProof(let proof): self.send(stream: .control, payload: proof, on: current)
                        case .verified(let peer): self.verified(peer, on: current)
                        case .message(let opened): try self.handle(opened, on: current)
                        }
                        guard self.connection === current else { return }
                    }
                } catch {
                    return self.endConnection(reason: "protocol error: \(error)", sendBye: false)
                }
            }
            if isComplete { return self.endConnection(reason: "Mac closed the connection", sendBye: false) }
            self.receive(on: current)
        }
    }

    /// The Mac proved its identity: enforce `TargetMacPolicy` before accepting or pairing.
    private func verified(_ peer: SecureChannel.Peer, on current: NWConnection) {
        let isTrusted = trust.isTrusted(peer.identityKey)
        let transport: PeerTransport = activeIsUSB ? .usb : .wifi
        let decision = targetPolicy.evaluateIncomingOffer(
            fingerprint: peer.fingerprint,
            isTrusted: isTrusted,
            transport: transport
        )
        syncPolicyToModel()

        switch decision {
        case .accept:
            if isTrusted {
                ClientLog.write("Mac authenticated: paired key \(peer.fingerprint)")
                return becomeTrusted(peer, on: current)
            }
            ClientLog.write("unknown Mac \(peer.fingerprint): asking the user (code \(peer.pairingCode))")
            pendingPeer = peer
            ui { $0.pairingCode = peer.pairingCode }

        case .redirectToExistingCard(let existingFP):
            ClientLog.write("already-paired Mac \(existingFP) connected over USB-C during Connect a New Mac; guiding user to its card")
            ui { $0.pairRedirectMacFingerprint = existingFP }
            endConnection(reason: "already paired", sendBye: true)

        case .rejectWithBye(let reason):
            ClientLog.write("declining Mac \(peer.fingerprint) (\(transport.rawValue)): \(reason)")
            endConnection(reason: reason, sendBye: true)
        }
    }

    private func becomeTrusted(_ peer: SecureChannel.Peer, on current: NWConnection) {
        trustedPeer = peer
        trust.touchLastConnected(peer.identityKey)
        targetPolicy.didConnect(fingerprint: peer.fingerprint, transport: activeIsUSB ? .usb : .wifi)
        cancelSwitchTimeout()
        ui {
            $0.switchTimedOut = false
            $0.pairRedirectMacFingerprint = nil
        }
        refreshPairedMacs()
        syncPolicyToModel()
        send(stream: .control, payload: SessionCodec.encode(.hello(hello)), on: current)
        if let host = pendingHostHello {
            pendingHostHello = nil
            do { try acceptHostHello(host, on: current) } catch {
                endConnection(reason: "protocol error: \(error)", sendBye: false)
            }
        }
    }

    private func handle(_ frame: Frame, on current: NWConnection) throws {
        switch frame.header.stream {
        case .control:
            if SessionCodec.hasUnknownControlTag(frame.payload) {
                if loggedUnknownControlTags.insert(frame.payload[0]).inserted {
                    ClientLog.write("ignoring control message \(frame.payload[0]) from the Mac (a newer Mac app?)")
                }
                return
            }
            let controlMessage: ControlMessage
            do {
                controlMessage = try SessionCodec.decodeControl(frame.payload)
            } catch WireError.invalidValue("cursor image") {
                // Ignore out-of-range cursor image metadata from older hosts instead of closing the session (I2).
                ClientLog.write("ignoring invalid cursorImage payload from Mac")
                return
            }
            // Enforce pairing gate before processing privileged control messages:
            // - Before cryptographic auth proof (`pendingPeer == nil`), reject non-bye messages
            //   immediately so unauthenticated LAN peers cannot hold the Wi-Fi slot with pings.
            // - While the USB-C pairing prompt is open (`pendingPeer != nil`), allow `.hello`/`.bye`/`.ping`
            //   and silently drop + log everything else (e.g. `.volume` keepalive from 0.5.17 hosts,
            //   or unapproved clipboard/file/auth messages) without breaking the pairing prompt.
            if trustedPeer == nil {
                if pendingPeer == nil {
                    guard case .bye = controlMessage else {
                        throw WireError.invalidValue("control message before handshake")
                    }
                } else {
                    switch controlMessage {
                    case .hello, .bye:
                        break
                    case .ping where activeIsUSB:
                        break
                    default:
                        ClientLog.write("ignoring pre-pairing control message while awaiting user approval")
                        return
                    }
                }
            }
            switch controlMessage {
            case .hello(let host):
                guard peerHello == nil, pendingHostHello == nil, host.role == .host else {
                    throw WireError.invalidValue("unexpected hello")
                }
                guard trustedPeer != nil else {
                    pendingHostHello = host
                    ui { $0.macName = host.deviceName } // shown in the pairing prompt
                    return
                }
                try acceptHostHello(host, on: current)
            case .streamConfig(let streamConfig):
                if let metrics = DevMetrics.shared {
                    let facts: [String: Any] = ["stream_w": Int(streamConfig.pixelWidth), "stream_h": Int(streamConfig.pixelHeight),
                                                "fps": Int(streamConfig.refreshHz), "codec": "\(streamConfig.codec)"]
                    for (key, value) in facts { metrics.setContext(key, value) }
                    metrics.event("stream-config", facts)
                    MetalVideoRenderer.streamRefreshHz.withLock { $0 = Int(streamConfig.refreshHz) }
                }
                if let trace = DevTrace.shared {
                    trace.setMeta("width", Int(streamConfig.pixelWidth))
                    trace.setMeta("height", Int(streamConfig.pixelHeight))
                    trace.setMeta("fps_target", Int(streamConfig.refreshHz))
                    trace.setMeta("codec", "\(streamConfig.codec)")
                }
                guard peerHello != nil else { throw WireError.invalidValue("config before hello") }
                guard videoActive else { return } // late config from before a pause
                // A new point size alone (the Mac's "looks like" changed) keeps
                // the decoder; a new codec or pixel size starts over.
                if config?.codec != streamConfig.codec || config?.pixelWidth != streamConfig.pixelWidth
                    || config?.pixelHeight != streamConfig.pixelHeight {
                    format = nil
                    decodeFailures.reset()
                }
                config = streamConfig
                let scale = Double(max(hello.scale, 1))
                let pointLong = Double(max(streamConfig.pointWidth, streamConfig.pointHeight))
                let pointShort = Double(min(streamConfig.pointWidth, streamConfig.pointHeight))
                let panelLong = Double(max(hello.pixelWidth, hello.pixelHeight))
                let panelShort = Double(min(hello.pixelWidth, hello.pixelHeight))
                let inferredLargest = panelLong > 0 && panelShort > 0 && pointLong > 0 && pointShort > 0 &&
                    abs(pointLong / pointShort - panelLong / panelShort) < 0.02 &&
                    (pointLong * scale / panelLong) < 0.80
                ui {
                    $0.streamConfig = streamConfig
                    if inferredLargest { $0.displaySpace = 4 }
                    $0.phase = .streaming
                    $0.lastError = nil
                    $0.hostNotice = nil
                }
            case .ping(let value):
                send(stream: .control, payload: SessionCodec.encode(.pong(value)), on: current)
                let estimate = Int64(bitPattern: value) &- Int64(bitPattern: clock_gettime_nsec_np(CLOCK_UPTIME_RAW))
                offsetSamples.append(estimate)
                if offsetSamples.count > 8 { offsetSamples.removeFirst() }
                clockOffset = offsetSamples.max()
                if let metrics = DevMetrics.shared, let lo = offsetSamples.min(), let hi = offsetSamples.max() {
                    metrics.peerClockOffsetNanos = clockOffset
                    metrics.gauge("clock.offset_spread_ms", Double(hi &- lo) / 1e6)
                }
                // host = iPad + off; written when it moves by more than 0.1 ms.
                if let trace = DevTrace.shared, let offset = clockOffset, let lo = offsetSamples.min(),
                   lastTraceOffset.map({ abs($0 &- offset) > 100_000 }) ?? true {
                    lastTraceOffset = offset
                    trace.event("clock", fields: ["off": offset, "offs": offset &- lo, "samples": offsetSamples.count])
                }
            case .brightness(let value):
                if let apply = onBrightness { Task { @MainActor in apply(value) } }
            case .cursor(let x, let y, let visible):
                if let apply = onCursor { DispatchQueue.main.async { MainActor.assumeIsolated { apply(x, y, visible) } } }
            case .cursorImage(let image):
                if let apply = onCursorImage { DispatchQueue.main.async { MainActor.assumeIsolated { apply(image) } } }
            case .displaySpace(let raw):
                ui { $0.displaySpace = Int(raw) }
            case .qualityPreset(let raw):
                ui { $0.qualityPreset = min(Int(raw), 2) }
            case .proBitrate(let enabled, let available):
                ui {
                    $0.proBitrateEnabled = enabled
                    $0.proBitrateAvailable = available
                }
            case .liveStats(let fpsTenths, let encodeMsTenths, let rttMsTenths, let bitrateMbps, let dropped, let transport):
                if let metrics = DevMetrics.shared {
                    metrics.gauge("host.fps", Double(fpsTenths) / 10)
                    metrics.gauge("host.encode_p50_ms", Double(encodeMsTenths) / 10)
                    metrics.gauge("host.rtt_ms", Double(rttMsTenths) / 10)
                    metrics.gauge("host.bitrate_mbps", Double(bitrateMbps))
                    metrics.gauge("host.video_dropped_total", Double(dropped))
                    metrics.setContext("transport", transport)
                }
                ui {
                    $0.hostFPS = Double(fpsTenths) / 10.0
                    $0.hostEncodeMs = encodeMsTenths > 0 ? Double(encodeMsTenths) / 10.0 : nil
                    $0.hostRTTMs = rttMsTenths > 0 ? Double(rttMsTenths) / 10.0 : nil
                    $0.hostBitrateMbps = bitrateMbps > 0 ? Int(bitrateMbps) : nil
                    $0.hostDropped = Int(dropped)
                    $0.hostTransport = transport.isEmpty ? nil : transport
                }
            case .controlsButtonHidden(let hidden):
                ui { $0.controlsButtonHidden = hidden }
            case .viewportSize:
                break
            case .streamScale(let percent):
                ui { $0.streamScalePercent = Int(percent) }
            case .volume(let level, let muted):
                ui { $0.macVolume = level; $0.macMuted = muted }
                if let apply = onMacVolume { DispatchQueue.main.async { MainActor.assumeIsolated { apply(level, muted) } } }
            case .authChallenge(let requestID, let service, let username, let reason, let nonce):
                if service == "lockscreen" || service == "admin" {
                    guard BiometricAuthKey.publicKey() != nil else {
                        // Never leave Lock Screen or macOS admin dialog hanging until timeout when this iPad has no enrolled key.
                        send(stream: .control,
                             payload: SessionCodec.encode(.authResponse(requestID: requestID, status: 3, signature: [])),
                             on: current)
                        break
                    }
                    if service == "admin",
                       ProcessInfo.processInfo.systemUptime - lastAdminCancelUptime < 15.0 {
                        // Just cancelled: say no at once. The Mac dialog waits for this answer, so
                        // staying silent would freeze it; its password prompt takes over.
                        send(stream: .control,
                             payload: SessionCodec.encode(.authResponse(requestID: requestID, status: 1, signature: [])),
                             on: current)
                        break
                    }
                    activeLockscreenID = requestID
                    let pending = ConnectionModel.PendingUnlock(
                        requestID: requestID, service: service, username: username, reason: reason, nonce: nonce
                    )
                    // macOS invokes WiredDisplayAuth when submitting the Lock Screen or opening an Admin dialog,
                    // so trigger the native Touch ID / Face ID sheet right away (no extra tap needed).
                    triggerLockscreenSign(pending)
                    break
                }
                if service == "lockscreen-clear" {
                    activeLockscreenID = nil
                    ui { $0.pendingUnlock = nil }
                    break
                }
                // Run Touch ID / Face ID + Secure Enclave signing asynchronously so video/audio/input never stall.
                Task.detached(priority: .userInitiated) { [weak self, weak current] in
                    let (status, signature) = await BiometricAuthKey.sign(
                        service: service, username: username, reason: reason, nonce: nonce
                    )
                    guard let self, let current else { return }
                    self.queue.async {
                        guard self.connection === current else { return }
                        self.send(stream: .control,
                                  payload: SessionCodec.encode(.authResponse(requestID: requestID, status: status, signature: signature)),
                                  on: current)
                    }
                }
            case .cameraState(let enabled, let centerStage):
                let notify = onCameraStateRequest
                DispatchQueue.main.async { notify?(enabled, centerStage) }
            case .cameraRequestKeyframe:
                onCameraKeyframeRequest?()
            case .hostNotice(let text):
                ui { $0.hostNotice = text.isEmpty ? nil : text }
            case .clipboardText(let text):
                applyRemoteClipboard(text)
            case .clipboardState(let enabled):
                macClipboardOn = enabled
                ClientLog.write("Mac Shared Clipboard \(enabled ? "on" : "off")")
            case .macLockState(let locked):
                ui { $0.macLocked = locked }
            case .batteryStatus:
                break
            case .fileStart(let transferID, let name, let totalBytes):
                handleFileStart(transferID: transferID, name: name, totalBytes: totalBytes, on: current)
            case .fileChunk(let transferID, let offset, let data):
                handleFileChunk(transferID: transferID, offset: offset, data: data, on: current)
            case .fileEnd(let transferID, let cancelled):
                handleFileEnd(transferID: transferID, cancelled: cancelled, on: current)
            case .fileAck(let transferID, let accepted, let message):
                if var outgoing = outgoingFile, outgoing.id == transferID {
                    outgoing.ack = (accepted, message)
                    outgoingFile = outgoing
                    outgoing.sem.signal()
                } else {
                    ui {
                        $0.fileTransferStatus = accepted ? "Sent: \(message)" : "Transfer failed: \(message)"
                        $0.fileTransferProgress = nil
                    }
                    if !accepted {
                        showFileToast(kind: .error, title: "Transfer Failed", detail: message, progress: nil)
                    }
                }
            case .pong, .requestKeyframe, .audioRoute, .videoActive, .decodeFailed, .panelSize, .sleepMac, .authResponse, .biometricPublicKey, .requestUnlock:
                break
            case .authHello, .authProof:
                throw WireError.invalidValue("handshake message after handshake")
            case .bye(let reason):
                endConnection(reason: "Mac: \(reason)", sendBye: false)
            }
        case .video:
            guard trustedPeer != nil else { throw WireError.invalidValue("video before pairing") }
            guard videoActive else { return } // frames in flight when video paused
            guard let config else {
                // A frame can overtake its config (start, resume, rotation):
                // drop it and ask for a keyframe instead of ending the session (D-042).
                requestKeyframe(on: current)
                return
            }
            if let metrics = DevMetrics.shared { noteVideoReceived(frame.header, bytes: frame.payload.count, metrics: metrics) }
            if let trace = DevTrace.shared {
                var record = TraceFrame(kind: .client)
                record.wts = TraceFrame.nanos(frame.header.timestampNanos)
                record.d8 = TraceFrame.nanos(clock_gettime_nsec_np(CLOCK_UPTIME_RAW))
                if renderer.usesMetal {
                    // MetalVideoRenderer completes it (decode, draw, glass, GPU).
                    record.path = .metal
                    trace.open(record, needs: [.presented, .gpu])
                } else {
                    record.path = .layer
                    trace.record(record)
                }
            }
            present(annexB: frame.payload, codec: config.codec == .hevc ? .hevc : .h264,
                    timestamp: frame.header.timestampNanos, on: current)
        case .speaker:
            guard trustedPeer != nil else { throw WireError.invalidValue("audio before pairing") }
            speakerSink.push(try AudioPacket.decode(frame.payload, expectedChannels: SessionConstants.speakerChannels))
            speakerPackets += 1
            if let metrics = DevMetrics.shared {
                metrics.count("audio.speaker_packets")
                if speakerPackets % 50 == 0 {
                    let stats = speakerSink.stats
                    metrics.gauge("audio.speaker_underruns_total", Double(stats.underruns))
                    metrics.gauge("audio.speaker_dropped_total", Double(stats.droppedFrames))
                    metrics.gauge("audio.speaker_buffered_frames", Double(stats.bufferedFrames))
                    metrics.gauge("audio.speaker_drift_corrections_total", Double(stats.driftCorrections))
                }
            }
            if speakerPackets == 1 || speakerPackets % 6000 == 0 { // about every 30 s
                ClientLog.write("speaker packets received \(speakerPackets), jitter \(speakerSink.stats)")
            }
        case .input, .microphone, .camera:
            throw WireError.invalidValue("unexpected \(frame.header.stream) stream from Mac")
        }
    }

    /// Ask the Mac to change its Display Space (0 = Default, 1 = More, 2 = Most, 3 = Larger, 4 = Largest).
    func setDisplaySpace(_ index: Int) {
        guard (0...4).contains(index) else { return }
        queue.async { [self] in
            guard trustedPeer != nil, let connection else { return }
            send(stream: .control, payload: SessionCodec.encode(.displaySpace(UInt8(index))), on: connection)
        }
    }

    /// Ask the Mac to change its Quality preset (0 = Balanced, 1 = Pro, 2 = Ultra, 3 = High Color).
    func setQualityPreset(_ index: Int) {
        guard (0...3).contains(index) else { return }
        queue.async { [self] in
            guard trustedPeer != nil, let connection else { return }
            send(stream: .control, payload: SessionCodec.encode(.qualityPreset(UInt8(index))), on: connection)
        }
    }

    /// Ask the Mac to toggle Pro bitrate (200 Mb/s over USB 3 / Thunderbolt).
    func setProBitrate(_ enabled: Bool) {
        queue.async { [self] in
            guard trustedPeer != nil, let connection else { return }
            send(stream: .control, payload: SessionCodec.encode(.proBitrate(enabled: enabled, available: false)), on: connection)
        }
    }

    /// Ask the Mac to set its default output volume (0...1) and mute state.
    func setMacVolume(level: Float, muted: Bool) {
        let clamped = min(max(level, 0), 1)
        queue.async { [self] in
            guard trustedPeer != nil, let connection else { return }
            send(stream: .control, payload: SessionCodec.encode(.volume(level: clamped, muted: muted)), on: connection)
        }
    }

    /// Ask the Mac to enter system sleep.
    func sleepMac() {
        queue.async { [self] in
            guard trustedPeer != nil, let connection else { return }
            send(stream: .control, payload: SessionCodec.encode(.sleepMac), on: connection)
        }
    }

    /// Sends the iPad's Secure Enclave biometric public key to the connected Mac (for PAM enrollment).
    func sendBiometricPublicKey(_ key: [UInt8]) {
        queue.async { [self] in
            guard trustedPeer != nil, let connection else { return }
            send(stream: .control, payload: SessionCodec.encode(.biometricPublicKey(key)), on: connection)
        }
    }

    /// Triggered when the user taps the fallback Retry Touch ID / Face ID pill after cancelling.
    func approvePendingUnlock(_ pending: ConnectionModel.PendingUnlock) {
        triggerLockscreenSign(pending)
    }

    /// Dismisses the fallback Retry Touch ID / Face ID banner without unlocking.
    func dismissPendingUnlock() {
        queue.async { [self] in
            activeLockscreenID = nil
            lastAdminCancelUptime = ProcessInfo.processInfo.systemUptime
        }
        ui { $0.pendingUnlock = nil }
    }

    private func triggerLockscreenSign(_ pending: ConnectionModel.PendingUnlock) {
        ui {
            if $0.pendingUnlock?.requestID == pending.requestID {
                $0.pendingUnlock = nil
            }
        }
        Task.detached(priority: .userInitiated) { [weak self] in
            let (status, signature) = await BiometricAuthKey.sign(
                service: pending.service, username: pending.username, reason: pending.reason, nonce: pending.nonce
            )
            guard let self else { return }
            self.queue.async {
                guard self.activeLockscreenID == pending.requestID,
                      self.trustedPeer != nil, let current = self.connection else { return }
                if status == 0 {
                    self.activeLockscreenID = nil
                    self.send(stream: .control,
                              payload: SessionCodec.encode(.authResponse(requestID: pending.requestID, status: 0, signature: signature)),
                              on: current)
                } else {
                    // Both admin dialogs and Lock Screen (sequential k-of-n: 1) wait on this answer:
                    // reply immediately so macOS falls back to the Mac password without stalling.
                    self.activeLockscreenID = nil
                    if pending.service == "admin" {
                        self.lastAdminCancelUptime = ProcessInfo.processInfo.systemUptime
                    } else {
                        self.ui { $0.macLocked = true }
                    }
                    self.send(stream: .control,
                              payload: SessionCodec.encode(.authResponse(requestID: pending.requestID, status: status, signature: [])),
                              on: current)
                }
            }
        }
    }

    /// Sends 1-tap "Unlock Mac" request while the Mac's Lock Screen is active.
    func requestRemoteUnlock() {
        queue.async { [self] in
            guard let current = connection, trustedPeer != nil, peerHello != nil else { return }
            send(stream: .control, payload: SessionCodec.encode(.requestUnlock), on: current)
        }
    }

    /// Sends local iPad clipboard text to the Mac (deduplicated against remote echo).
    func sendLocalClipboardText(_ text: String, pasteboardTypes: [String]) {
        guard !text.isEmpty, text.utf8.count <= SessionConstants.maxClipboardBytes else { return }
        let hash = Data(SHA256.hash(data: Data(text.utf8)))
        queue.async { [self] in
            guard ClipboardPrivacy.iPadMaySend(macSharedClipboardOn: macClipboardOn, pasteboardTypes: pasteboardTypes) else { return }
            guard hash != lastClipboardHash else { return }
            lastClipboardHash = hash
            guard let current = connection, trustedPeer != nil, peerHello != nil else { return }
            send(stream: .control, payload: SessionCodec.encode(.clipboardText(text)), on: current)
        }
    }

    private var lastClipboardHash = Data()
    /// Whether the Mac's Shared Clipboard is on, as the Mac last said (session
    /// queue). Off until it says so, also with older Macs (CL-016).
    private var macClipboardOn = false

    private func applyRemoteClipboard(_ text: String) {
        guard !text.isEmpty, text.utf8.count <= SessionConstants.maxClipboardBytes else { return }
        lastClipboardHash = Data(SHA256.hash(data: Data(text.utf8)))
        DispatchQueue.main.async {
            if UIPasteboard.general.string != text {
                UIPasteboard.general.string = text
            }
        }
    }

    // MARK: battery & quick file send

    func sendBatteryStatus(level: UInt8, charging: Bool) {
        let clamped = min(level, 100)
        queue.async { [self] in
            reportedBattery = (clamped, charging)
            guard let current = connection, trustedPeer != nil, peerHello != nil else { return }
            send(stream: .control,
                 payload: SessionCodec.encode(.batteryStatus(level: clamped, charging: charging)),
                 on: current)
        }
    }

    /// Sends a local file (from `.fileImporter` or a temporary `PhotosPicker` `FileRepresentation`)
    /// in 48 KB chunks with bounded in-flight backpressure so video, input, mic, and camera stay responsive.
    /// The Mac whose session is up now; a picker records it when it opens (CR-038).
    func currentMacFingerprint() -> String? {
        queue.sync { trustedPeer?.fingerprint }
    }

    /// - Parameter recipient: the Mac connected when the picker opened; nothing is
    ///   sent if another Mac (or none) is connected when the transfer starts (CR-038).
    func sendFile(url: URL, displayName: String? = nil, deleteAfterSend: Bool = false, recipient: RecipientBinding) {
        fileTransferQueue.async { [weak self] in
            defer { if deleteAfterSend { try? FileManager.default.removeItem(at: url) } }
            guard let self else { return }
            let accessed = deleteAfterSend ? false : url.startAccessingSecurityScopedResource()
            defer { if accessed { url.stopAccessingSecurityScopedResource() } }
            let filename = FileTransferSupport.sanitizeFilename(displayName ?? url.lastPathComponent)
            guard let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
                  (attrs[.type] as? FileAttributeType) == .typeRegular,
                  let size = (attrs[.size] as? NSNumber)?.uint64Value else {
                self.ui {
                    $0.fileTransferStatus = "Could not read \(filename)"
                    $0.fileTransferProgress = nil
                }
                self.showFileToast(kind: .error, title: "Transfer Failed", detail: "Could not read \(filename)", progress: nil)
                return
            }
            guard size > 0, size <= FileTransferSupport.maxFileBytes else {
                let msg = size == 0 ? "\(filename) is empty" : "Maximum size is 100 MB"
                self.ui {
                    $0.fileTransferStatus = msg
                    $0.fileTransferProgress = nil
                }
                self.showFileToast(kind: .error, title: "Cannot Send File", detail: msg, progress: nil)
                return
            }
            guard let handle = try? FileHandle(forReadingFrom: url) else {
                self.ui {
                    $0.fileTransferStatus = "Could not open \(filename)"
                    $0.fileTransferProgress = nil
                }
                self.showFileToast(kind: .error, title: "Transfer Failed", detail: "Could not open \(filename)", progress: nil)
                return
            }
            defer { try? handle.close() }

            var transferID: UInt32 = 0
            var activeConn: NWConnection?
            var recipientChanged = false
            let ackSem = DispatchSemaphore(value: 0)
            self.queue.sync {
                guard self.trustedPeer != nil, let conn = self.connection else { return }
                guard recipient.allows(current: self.trustedPeer?.fingerprint) else {
                    recipientChanged = true
                    return
                }
                transferID = self.nextFileTransferID
                self.nextFileTransferID &+= 1
                if self.nextFileTransferID == 0 { self.nextFileTransferID = 1 }
                activeConn = conn
                self.outgoingFile = OutgoingFileTransfer(id: transferID, sem: ackSem, ack: nil)
                self.send(stream: .control,
                          payload: SessionCodec.encode(.fileStart(transferID: transferID, name: filename, totalBytes: size)),
                          on: conn)
            }
            if recipientChanged {
                ClientLog.write("file transfer: Mac changed while picking \(filename); not sent")
                self.ui {
                    $0.fileTransferStatus = "Not sent: the Mac changed"
                    $0.fileTransferProgress = nil
                }
                self.showFileToast(kind: .error, title: "Not Sent", detail: RecipientBinding.changedMessage, progress: nil)
                return
            }
            guard let conn = activeConn else {
                self.ui {
                    $0.fileTransferStatus = "Not connected to Mac"
                    $0.fileTransferProgress = nil
                }
                self.showFileToast(kind: .error, title: "Not Connected", detail: "Connect to your Mac first", progress: nil)
                return
            }
            defer {
                self.queue.sync {
                    if self.outgoingFile?.id == transferID {
                        self.outgoingFile = nil
                    }
                }
            }
            self.ui {
                $0.fileTransferStatus = "Sending \(filename)…"
                $0.fileTransferProgress = 0
            }
            self.showFileToast(kind: .progress, title: "Sending to Mac…", detail: filename, progress: 0)

            var offset: UInt64 = 0
            var lastReportedPct = -1
            var disconnected = false
            var readFailed = false
            var rejectedMessage: String?
            while offset < size {
                // Backpressure: keep in-flight sends <= 8 so input, mic, camera, and video are never starved.
                while true {
                    let state: (alive: Bool, congested: Bool, rejected: String?) = self.queue.sync {
                        if let out = self.outgoingFile, out.id == transferID, let ack = out.ack, !ack.accepted {
                            return (true, false, ack.message)
                        }
                        guard self.connection === conn, self.trustedPeer != nil else { return (false, false, nil) }
                        return (true, self.outstandingSends >= 8, nil)
                    }
                    if let msg = state.rejected { rejectedMessage = msg; break }
                    if !state.alive { disconnected = true; break }
                    if !state.congested { break }
                    Thread.sleep(forTimeInterval: 0.004)
                }
                if rejectedMessage != nil || disconnected { break }

                let chunk: Data
                do {
                    chunk = try handle.read(upToCount: FileTransferSupport.chunkSize) ?? Data()
                } catch {
                    readFailed = true
                    break
                }
                if chunk.isEmpty { break }
                let bytes = [UInt8](chunk)
                let currentOffset = offset
                let sendStatus: (sent: Bool, rejected: String?) = self.queue.sync {
                    if let out = self.outgoingFile, out.id == transferID, let ack = out.ack, !ack.accepted {
                        return (false, ack.message)
                    }
                    guard self.connection === conn, self.trustedPeer != nil else { return (false, nil) }
                    self.send(stream: .control,
                              payload: SessionCodec.encode(.fileChunk(transferID: transferID, offset: currentOffset, data: bytes)),
                              on: conn)
                    return (true, nil)
                }
                if let msg = sendStatus.rejected { rejectedMessage = msg; break }
                if !sendStatus.sent { disconnected = true; break }
                offset += UInt64(bytes.count)
                let fraction = min(1.0, Double(offset) / Double(size))
                let pct = Int((fraction * 100).rounded())
                if pct >= lastReportedPct + 5 || offset >= size {
                    lastReportedPct = pct
                    self.ui {
                        $0.fileTransferStatus = "Sending \(filename) (\(pct)%)"
                        $0.fileTransferProgress = fraction
                    }
                    self.showFileToast(kind: .progress, title: "Sending to Mac (\(pct)%)", detail: filename, progress: fraction)
                }
            }

            if let msg = rejectedMessage {
                self.ui {
                    $0.fileTransferStatus = "Transfer failed: \(msg)"
                    $0.fileTransferProgress = nil
                }
                self.showFileToast(kind: .error, title: "Transfer Failed", detail: msg, progress: nil)
                return
            }
            if disconnected || readFailed || offset != size {
                if !disconnected {
                    let endedID = transferID // a constant copy for the queued block (CR-039)
                    self.queue.async {
                        guard self.connection === conn, self.trustedPeer != nil else { return }
                        self.send(stream: .control,
                                  payload: SessionCodec.encode(.fileEnd(transferID: endedID, cancelled: true)),
                                  on: conn)
                    }
                }
                let reason = disconnected ? "Connection lost" : "Could not read \(filename)"
                self.ui {
                    $0.fileTransferStatus = "Transfer failed: \(reason)"
                    $0.fileTransferProgress = nil
                }
                self.showFileToast(kind: .error, title: "Transfer Failed", detail: reason, progress: nil)
                return
            }

            let finished: Bool = self.queue.sync {
                guard self.connection === conn, self.trustedPeer != nil else { return false }
                self.send(stream: .control,
                          payload: SessionCodec.encode(.fileEnd(transferID: transferID, cancelled: false)),
                          on: conn)
                return true
            }
            guard finished else {
                self.ui {
                    $0.fileTransferStatus = "Transfer failed: Connection lost"
                    $0.fileTransferProgress = nil
                }
                self.showFileToast(kind: .error, title: "Transfer Failed", detail: "Connection lost", progress: nil)
                return
            }
            // F2: wait for Mac confirmation before claiming the file was sent.
            _ = ackSem.wait(timeout: .now() + 10)
            let finalAck: (accepted: Bool, message: String)? = self.queue.sync {
                guard let out = self.outgoingFile, out.id == transferID else { return nil }
                return out.ack
            }
            if let finalAck {
                if finalAck.accepted {
                    self.ui {
                        $0.fileTransferStatus = "Sent \(filename)"
                        $0.fileTransferProgress = nil
                    }
                    self.showFileToast(kind: .success, title: "Sent to Mac", detail: filename, progress: nil)
                    ClientLog.write("file transfer: sent \(filename) (\(size) bytes, confirmed)")
                } else {
                    self.ui {
                        $0.fileTransferStatus = "Transfer failed: \(finalAck.message)"
                        $0.fileTransferProgress = nil
                    }
                    self.showFileToast(kind: .error, title: "Transfer Failed", detail: finalAck.message, progress: nil)
                }
            } else {
                self.ui {
                    $0.fileTransferStatus = "Transfer unconfirmed"
                    $0.fileTransferProgress = nil
                }
                self.showFileToast(kind: .error, title: "Transfer Failed", detail: "No confirmation from Mac", progress: nil)
            }
        }
    }

    private func handleFileStart(transferID: UInt32, name: String, totalBytes: UInt64, on current: NWConnection) {
        if let prev = incomingFile {
            try? prev.handle.close()
            try? FileManager.default.removeItem(at: prev.url)
            incomingFile = nil
        }
        guard totalBytes <= FileTransferSupport.maxFileBytes else {
            send(stream: .control,
                 payload: SessionCodec.encode(.fileAck(transferID: transferID, accepted: false, message: "File exceeds 100 MB limit")),
                 on: current)
            return
        }
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        let dir = docs.appendingPathComponent("Received", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        guard let (dest, handle) = try? FileTransferSupport.createUniqueFile(in: dir, filename: name) else {
            send(stream: .control,
                 payload: SessionCodec.encode(.fileAck(transferID: transferID, accepted: false, message: "Could not create file on iPad")),
                 on: current)
            return
        }
        let cleanName = dest.lastPathComponent
        incomingFile = IncomingFileTransfer(id: transferID, name: cleanName, url: dest, totalBytes: totalBytes, handle: handle)
        ui {
            $0.fileTransferStatus = "Receiving \(cleanName)…"
            $0.fileTransferProgress = 0
        }
        showFileToast(kind: .progress, title: "Receiving from Mac…", detail: cleanName, progress: 0)
    }

    private func handleFileChunk(transferID: UInt32, offset: UInt64, data: [UInt8], on current: NWConnection) {
        guard var transfer = incomingFile, transfer.id == transferID else { return }
        let nextTotal = transfer.receivedBytes + UInt64(data.count)
        guard offset == transfer.receivedBytes,
              nextTotal <= transfer.totalBytes,
              nextTotal <= FileTransferSupport.maxFileBytes else {
            try? transfer.handle.close()
            try? FileManager.default.removeItem(at: transfer.url)
            incomingFile = nil
            send(stream: .control,
                 payload: SessionCodec.encode(.fileAck(transferID: transferID, accepted: false, message: "Out-of-order or oversized chunk")),
                 on: current)
            ui {
                $0.fileTransferStatus = "Transfer failed: out-of-order chunk"
                $0.fileTransferProgress = nil
            }
            showFileToast(kind: .error, title: "Transfer Failed", detail: transfer.name, progress: nil)
            return
        }
        do {
            try transfer.handle.write(contentsOf: Data(data))
            transfer.receivedBytes = nextTotal
            if transfer.totalBytes > 0 {
                let fraction = min(1.0, Double(nextTotal) / Double(transfer.totalBytes))
                let pct = min(100, Int((fraction * 100).rounded()))
                if pct >= transfer.lastReportedPct + 5 || nextTotal >= transfer.totalBytes {
                    transfer.lastReportedPct = pct
                    let name = transfer.name
                    ui {
                        $0.fileTransferStatus = "Receiving \(name) (\(pct)%)"
                        $0.fileTransferProgress = fraction
                    }
                    showFileToast(kind: .progress, title: "Receiving from Mac (\(pct)%)", detail: name, progress: fraction)
                }
            }
            incomingFile = transfer
        } catch {
            try? transfer.handle.close()
            try? FileManager.default.removeItem(at: transfer.url)
            incomingFile = nil
            send(stream: .control,
                 payload: SessionCodec.encode(.fileAck(transferID: transferID, accepted: false, message: "Write failed on iPad")),
                 on: current)
            ui {
                $0.fileTransferStatus = "Write failed: \(error.localizedDescription)"
                $0.fileTransferProgress = nil
            }
            showFileToast(kind: .error, title: "Transfer Failed", detail: error.localizedDescription, progress: nil)
        }
    }

    private func handleFileEnd(transferID: UInt32, cancelled: Bool, on current: NWConnection) {
        guard let transfer = incomingFile, transfer.id == transferID else { return }
        incomingFile = nil
        try? transfer.handle.close()
        if cancelled || transfer.receivedBytes != transfer.totalBytes {
            try? FileManager.default.removeItem(at: transfer.url)
            let reason = cancelled ? "Transfer cancelled" : "Incomplete transfer"
            ui {
                $0.fileTransferStatus = reason
                $0.fileTransferProgress = nil
            }
            if !cancelled {
                send(stream: .control,
                     payload: SessionCodec.encode(.fileAck(transferID: transferID, accepted: false, message: reason)),
                     on: current)
            }
            showFileToast(kind: .error, title: cancelled ? "Transfer Cancelled" : "Transfer Incomplete", detail: transfer.name, progress: nil)
            return
        }
        let savedName = transfer.name
        let savedURL = transfer.url
        send(stream: .control,
             payload: SessionCodec.encode(.fileAck(transferID: transferID, accepted: true, message: "Saved \(savedName)")),
             on: current)
        ui {
            $0.fileTransferStatus = "Received \(savedName)"
            $0.fileTransferProgress = nil
            $0.lastReceivedFileURL = savedURL
        }
        showFileToast(kind: .success, title: "Received from Mac", detail: savedName, progress: nil, url: savedURL)
        ClientLog.write("file transfer: received \(savedName) (\(transfer.receivedBytes) bytes)")
    }

    private func acceptHostHello(_ host: Hello, on current: NWConnection) throws {
        guard host.protocolVersion == SessionConstants.protocolVersion else {
            throw WireError.invalidValue("Mac protocol \(host.protocolVersion)")
        }
        peerHello = host
        ui { $0.macName = host.deviceName }
        let notifySession = onMacSession
        let macFingerprint = trustedPeer?.fingerprint ?? ""
        DispatchQueue.main.async { notifySession?(macFingerprint) }
        // Tell the host what to start: audio directions, and whether
        // video is wanted right now.
        send(stream: .control, payload: SessionCodec.encode(.audioRoute(speaker: audioRoute.speaker,
                                                                         microphone: audioRoute.microphone)),
             on: current)
        if cameraState.enabled {
            send(stream: .control, payload: SessionCodec.encode(.cameraState(enabled: true, centerStage: cameraState.centerStage)),
                 on: current)
        }
        if !videoActive {
            send(stream: .control, payload: SessionCodec.encode(.videoActive(false)), on: current)
        }
        if let reportedBrightness {
            send(stream: .control, payload: SessionCodec.encode(.brightness(reportedBrightness)), on: current)
        }
        if let reportedBattery {
            send(stream: .control,
                 payload: SessionCodec.encode(.batteryStatus(level: reportedBattery.level, charging: reportedBattery.charging)),
                 on: current)
        }
        if let bioKey = BiometricAuthKey.publicKey() {
            send(stream: .control, payload: SessionCodec.encode(.biometricPublicKey(bioKey)), on: current)
        }
        if let peer = trustedPeer { trust.rename(peer.identityKey, to: host.deviceName); refreshPairedMacs() }
    }

    private func present(annexB: [UInt8], codec: VideoCodecKind, timestamp: UInt64, on current: NWConnection) {
        if FrameSampling.traceEnabled { ClientLog.write("frame trace client received \(timestamp)") }
        let parsed = SampleBuffers.scanAnnexB(annexB, codec: codec)
        if parsed.isKeyframe {
            let sets = parsed.parameterSets
            if format == nil || sets != formatSets {
                do {
                    format = try SampleBuffers.formatDescription(codec: codec, parameterSets: sets)
                    formatSets = sets
                } catch {
                    format = nil
                    NSLog("WiredDisplay: bad keyframe: \(error)")
                    if decodeFailures.failed(at: ProcessInfo.processInfo.systemUptime) {
                        ClientLog.write("keyframes keep failing; asking the Mac for a simpler format")
                        send(stream: .control, payload: SessionCodec.encode(.decodeFailed), on: current)
                    }
                }
            }
        }
        if renderer.takeSwitch() {
            // Renderer switched (D-040): start the new path at a keyframe.
            renderer.flush(removingImage: false)
            format = nil
            if !parsed.isKeyframe {
                Self.traceUndecoded(timestamp, .decodeRejected)
                requestKeyframe(on: current)
                return
            }
            format = try? SampleBuffers.formatDescription(codec: codec, parameterSets: parsed.parameterSets)
        }
        if renderer.isFailed {
            // Repeated failures while video is active = this iPad cannot decode the format (D-031):
            // ask the Mac to step down (no 4:4:4, then 8-bit).
            ClientLog.write("renderer failed: \(renderer.failureDescription ?? "no error")")
            if videoActive, decodeFailures.failed(at: ProcessInfo.processInfo.systemUptime) {
                ClientLog.write("decode keeps failing; asking the Mac for a simpler format")
                send(stream: .control, payload: SessionCodec.encode(.decodeFailed), on: current)
            }
        }
        if renderer.needsFlush {
            // The flag only clears after a flush; without one video froze for
            // good (review finding 4). Resume at the next keyframe.
            NSLog("WiredDisplay: renderer needs flush; flushing")
            renderer.flush(removingImage: false)
            if !parsed.isKeyframe { format = nil }
        }
        // Frames were dropped because the decoder fell behind: resume at a keyframe.
        // Transient stalls (Wi-Fi jitter, foregrounding, brief backlog) do not indicate
        // an unsupported format, so never report `.decodeFailed` for them.
        let backlog = renderer.takeBacklogEvents()
        if backlog.keyframeWanted { requestKeyframe(on: current) }
        if backlog.stalls > 0 {
            DevMetrics.shared?.event("decode-backlog-stall", ["stalls": backlog.stalls])
            DevTrace.shared?.event("decode_limit", reason: "backlog_stall", fields: ["stalls": backlog.stalls])
            ClientLog.write("decoder behind the stream (\(backlog.stalls) stall(s)); frames dropped until a keyframe")
        }
        guard let format else {
            Self.traceUndecoded(timestamp, .decodeRejected)
            requestKeyframe(on: current)
            countFrame(shown: false)
            return
        }
        do {
            let time = CMTime(value: CMTimeValue(timestamp), timescale: 1_000_000_000)
            let sample = try SampleBuffers.sampleBuffer(fromAnnexB: annexB, parsed: parsed, format: format, presentationTime: time)
            if FrameSampling.isSampled(timestamp), let offset = clockOffset {
                let hostNow = Int64(bitPattern: clock_gettime_nsec_np(CLOCK_UPTIME_RAW)) &+ offset
                let transit = Double(hostNow &- Int64(bitPattern: timestamp)) / 1e6
                CMSetAttachment(sample, key: "WiredDisplayTransitMS" as CFString,
                                value: NSNumber(value: transit), attachmentMode: kCMAttachmentMode_ShouldNotPropagate)
            }
            renderer.enqueue(sample)
            if let offset = clockOffset {
                // Mac sent it -> iPad hands it to the display layer (transport,
                // decryption, parsing); excludes encode and the final vsync.
                let local = Int64(bitPattern: clock_gettime_nsec_np(CLOCK_UPTIME_RAW)) &+ offset
                let ms = Double(local &- Int64(bitPattern: timestamp)) / 1_000_000
                DevMetrics.shared?.sample("rx.sent_to_enqueue_ms", ms)
                transitSamples.append(ms)
                hudTransitSamples.append(ms)
            }
            countFrame(shown: true)
            if let report = presentMeter.tick(bytes: annexB.count) {
                var line = "video presented: \(report)"
                if !transitSamples.isEmpty {
                    let sorted = transitSamples.sorted()
                    let spreadMs: Double = {
                        guard let lo = offsetSamples.min(), let hi = offsetSamples.max() else { return 0 }
                        return Double(hi &- lo) / 1_000_000
                    }()
                    line += String(format: ", sent->enqueued p50 %.1f p95 %.1f ms (offset spread %.1f ms)",
                                   sorted[sorted.count / 2], sorted[sorted.count * 95 / 100], spreadMs)
                    transitSamples.removeAll(keepingCapacity: true)
                }
                ClientLog.write(line)
            }
        } catch {
            Self.traceUndecoded(timestamp, .decodeFailed)
            requestKeyframe(on: current)
            countFrame(shown: false)
        }
    }

    /// Closes the DevTrace record of a frame that never reached the decoder.
    private static func traceUndecoded(_ timestamp: UInt64, _ reason: TraceFrame.Drop) {
        DevTrace.shared?.fill(.client, wts: TraceFrame.nanos(timestamp), finish: true) { $0.drop = reason }
    }

    /// Frame counters & live HUD stats, published at most once a second
    /// instead of one main-actor hop per video frame (audit B-11).
    private var framesShown = 0, framesDropped = 0, shownInWindow = 0
    private var hudTransitSamples: [Double] = []
    private var countersPublished: TimeInterval = 0

    /// Dev metrics for one received video frame; on `queue`.
    private var lastVideoSequence: UInt64?
    private var lastVideoArrival: UInt64 = 0
    private func noteVideoReceived(_ header: FrameHeader, bytes: Int, metrics: DevMetrics) {
        let now = DevMetrics.now()
        metrics.count("rx.video_frames")
        metrics.count("rx.video_bytes", bytes)
        if header.flags.contains(.keyframe) { metrics.count("rx.video_keyframes") }
        // The Mac numbers frames as it writes them, so a gap should never happen: nonzero is a transport bug.
        if let last = lastVideoSequence, header.sequence > last + 1 {
            metrics.count("rx.video_sequence_gap", Int(header.sequence - last - 1))
        }
        lastVideoSequence = header.sequence
        if lastVideoArrival > 0, now &- lastVideoArrival < 1_000_000_000 {
            metrics.sample("rx.arrival_interval_ms", from: lastVideoArrival, to: now)
        }
        lastVideoArrival = now
        if DevMetrics.isFrameSampled(header.timestampNanos) {
            var fields: [String: Any] = ["stage": "rx", "bytes": bytes, "seq": header.sequence,
                                         "keyframe": header.flags.contains(.keyframe), "rx_local_ns": now]
            if let onHost = metrics.onPeerClock(now) {
                fields["sent_to_rx_ms"] = Double(onHost &- Int64(bitPattern: header.timestampNanos)) / 1e6
            }
            metrics.frame(hostTimestampNanos: header.timestampNanos, fields)
        }
    }

    private func countFrame(shown: Bool) {
        if shown { framesShown += 1; shownInWindow += 1 } else { framesDropped += 1 }
        let now = ProcessInfo.processInfo.systemUptime
        let elapsed = now - countersPublished
        guard elapsed >= 1 else { return }
        let fps = countersPublished > 0 ? Int((Double(shownInWindow) / elapsed).rounded()) : shownInWindow
        let latency: Double? = hudTransitSamples.isEmpty ? nil : hudTransitSamples.sorted()[hudTransitSamples.count / 2]
        countersPublished = now
        shownInWindow = 0
        hudTransitSamples.removeAll(keepingCapacity: true)
        let (shownTotal, droppedTotal) = (framesShown, framesDropped)
        ui {
            $0.framesShown = shownTotal
            $0.framesDropped = droppedTotal
            $0.liveFPS = fps
            if let latency, latency >= 0, latency < 500 { $0.liveLatencyMs = latency }
        }
    }

    private func requestKeyframe(on current: NWConnection) {
        let now = ProcessInfo.processInfo.systemUptime
        guard now - lastKeyframeRequestUptime > 0.5 else { return }
        DevMetrics.shared?.count("rx.keyframe_requests")
        lastKeyframeRequestUptime = now
        send(stream: .control, payload: SessionCodec.encode(.requestKeyframe), on: current)
    }

    /// On `queue`: one camera keyframe request per backoff interval (250 ms, doubling to 2 s).
    private func requestCameraKeyframeThrottled() {
        let now = DispatchTime.now().uptimeNanoseconds
        guard now &- lastCameraKeyframeRequest >= cameraKeyframeBackoff else { return }
        lastCameraKeyframeRequest = now
        cameraKeyframeBackoff = min(cameraKeyframeBackoff * 2, 2_000_000_000)
        onCameraKeyframeRequest?()
    }

    private func send(stream: StreamType, payload: [UInt8], keyframe: Bool = false, timestampNanos: UInt64? = nil, on current: NWConnection) {
        guard let wire = try? framer.frame(stream, payload: payload, keyframe: keyframe, timestampNanos: timestampNanos) else { return }
        outstandingSends += 1
        current.send(content: Data(wire), completion: .contentProcessed { [weak self] error in
            // Already delivered on `self.queue` (via `incoming.start(queue: queue)`).
            guard let self, self.connection === current else { return }
            self.outstandingSends -= 1
            if let error { self.endConnection(reason: "send: \(error)", sendBye: false) }
        })
    }

    private func ui(_ update: @escaping @MainActor (ConnectionModel) -> Void) {
        let model = model
        Task { @MainActor in update(model) }
    }
}

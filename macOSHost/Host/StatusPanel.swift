import AppKit
import SwiftUI
import UniformTypeIdentifiers
@preconcurrency import UserNotifications
import WDHostCore
import WDTransport

// The menu bar panel (popover): the daily controls on a few cards. Full
// configuration lives in the Settings window (SettingsWindow.swift). Pure views
// over a snapshot, so it can be rendered without a session (`--render-panel`).

struct PanelSnapshot {
    struct Paired: Identifiable, Equatable {
        var id: String { key }
        var name: String
        var model: String?
        var key: String
        /// Full identity fingerprint, used to forget this device (CL-002).
        var fingerprint: String = ""
        /// "iPad Air 13-inch (M2) · Key 0d7238ca"; the key alone when the
        /// model was never read (paired before it was recorded).
        var detail: String { [model, "Key \(key)"].compactMap { $0 }.joined(separator: " · ") }
    }

    enum ConnectionVisualState: Equatable {
        case connected, waiting, disconnected
    }

    var stateText = "Waiting for the iPad"
    /// The state for copied diagnostics: a fixed label, with no pairing code,
    /// device name or error text (CR-056).
    var diagnosticStateText = "Waiting for the iPad"
    var stateColor: Color = .orange
    var connectionVisual: ConnectionVisualState = .waiting
    var connectedFor: String?
    /// Other iPads streaming at the same time (D-041).
    var otherIPads: [String] = []
    var looksLike: String?
    var displaySpace: VirtualDisplayController.Space?
    var canChangeDisplaySpace = false
    var displaySpaceError = false
    var isExtendedDisplay = false
    var displayPosition: DisplayPosition?
    var displayPlacement: DisplayPlacement?
    var isMirroringMainDisplay = false
    var canMirrorMainDisplay = false
    var mirrorOptimizeTarget: VirtualDisplayController.MirrorOptimize = .mac
    var mainDisplaySize: CGSize?
    var virtualDisplaySize: CGSize?
    var iPadBatteryLevel: Int?
    var iPadBatteryCharging = false
    var iPadProductType: String?
    var transportLabel: String?
    var transportDetail: String?
    var liveFPS: Double = 0
    var liveEncodeP50Ms: Double = 0
    var liveRTTMs: Double?
    var liveBitrateMbps: Int?
    var videoDropped = 0
    var fileTransferStatus: String?
    var fileTransferProgress: Double?
    var lastReceivedFileURL: URL?
    var pixels: String?
    var encoding: String?
    var liveTelemetry: String?
    var limitNote: String?
    var canResetDecodeLimits = false
    var brightness: Float?
    var quality: QualityPreset?
    /// Streaming over Wi-Fi with a 4:4:4 preset, which is sent as 4:2:0 there.
    var qualityLimitedByWiFi = false
    var inputEnabled = false
    var macHotCornersEnabled = false
    var accessibility = false
    var screenRecording = false
    var speaker = false
    var microphone = false
    var audioDriver = AudioDriverSetup(installed: false, loaded: false, matchesBundled: nil)
    var audioBackend: AudioDriverBackend = .hal
    var audioExtensionBundled = false
    var audioExtensionInApplications = true
    var audioExtensionStatus: AudioExtensionStatus = .notInstalled
    var audioExtensionActiveSession = false
    var audioBackendSwitchNote: String?
    var microphonePermission = true
    var macOutputIsIPad = false
    var effectiveAudioDriverLoaded: Bool {
        audioBackend == .driverKit ? audioExtensionStatus.isReady : audioDriver.loaded
    }
    var effectiveAudioDriverReady: Bool {
        AudioDriverKitPresentation.isEffectiveAudioDriverReady(
            activeBackend: audioBackend,
            halStatus: audioDriver.status,
            driverKitStatus: audioExtensionStatus
        )
    }
    var macSoundActive: Bool {
        AudioStreamStatus.macSoundActive(
            iPadSpeakerEnabled: speaker,
            driverLoaded: effectiveAudioDriverLoaded,
            microphonePermission: microphonePermission,
            macOutputIsIPad: macOutputIsIPad
        )
    }
    var iPadMicrophoneActive: Bool {
        AudioStreamStatus.iPadMicrophoneActive(
            iPadMicrophoneEnabled: microphone,
            driverLoaded: effectiveAudioDriverLoaded
        )
    }
    var cameraEnabled = false
    var cameraCenterStage = true
    var cameraAvailability: CameraBridge.Availability = .notInstalled
    var cameraFPS = 0
    var cameraError: String?
    var cameraConnected = false
    var cameraExtensionBundled = false
    var cameraExtensionEnabledInSystem = false
    var cameraExtensionStatus: String?
    var autoSwitchAudio = true
    var matchRefresh = true
    var localCursor = true
    var proBitrate = false
    var usbSuperSpeed = false
    var displayP3 = false
    var hideIPadControlsButton = false
    var clipboardSyncEnabled = ClipboardSyncDefault.newInstall
    var autoSwitchMicrophone = true
    var bothSpeakers = false
    var bothSpeakersDelayMs: Double = 45
    var bothSpeakersBalance: Double = 1.0
    var bothSpeakersPlacement: SpeakerPlacement = .standard
    var bothSpeakersFollowDisplay = false
    var paired: [Paired] = []
    var connectionCode: String?
    var touchID = TouchIDSetup(sudoModule: false, lockScreenPlugin: false, installedKey: nil, iPadKey: nil)
    /// Admin Touch ID is paused after repeated requests (HostFleet's loop guard).
    var adminTouchIDPaused = false
    var pamAllowWiFi = false
    var pamEnrolledKeyFingerprint: String?
    var localAuthAutofillEnabled = false
    var localAuthAutofillStatus: LocalAuthAutofill.Status = .disabled
    var localAuthHasPassword = false
    var sshAgentEnabled = false
    var sshAgentListening = false
    var sshAgentFingerprint: String?
    var openAtLogin = false
    var keepDisplayAwake = true
    var keepMacAwake = false
    var transportMode: TransportMode = .usbOnly
    var autoUpgradeDirectWiFi = true
    var loginNeedsApproval = false
    var version = "0.0"
    var updateCheckEnabled = true
    /// False for a development build, which has no version to compare.
    var updateCanCheck = true
    var updateState: UpdateChecker.State = .idle
    var updateLastCheck: Date?
}

extension PanelSnapshot {
    /// The audio driver or permissions are not ready for what is turned on (the setup steps).
    var audioNeedsSetup: Bool {
        !effectiveAudioDriverReady || !microphonePermission || (speaker && !macOutputIsIPad)
    }

    /// True only when Audio actually needs attention (driver broken or outdated, installed
    /// without microphone permission, or Mac Sound on iPad turned on). No warning for a Mac
    /// whose user skips the optional iPad audio. Shared by the panel and Settings (B05b-04).
    var audioNeedsAttention: Bool {
        if effectiveAudioDriverReady {
            return !microphonePermission || (speaker && !macOutputIsIPad)
        }
        switch audioDriver.status {
        case .notLoaded, .outdated:
            return true
        case .installed:
            return !microphonePermission || (speaker && !macOutputIsIPad)
        case .notInstalled:
            return speaker
        }
    }
}

/// Icons and battery glyphs used by both the panel and Settings (B05b-04).
@MainActor
enum PanelVisuals {
    private static var statusIcons: [String: NSImage] = [:]

    /// The connection-state app icon, read from the bundle once (B05b-07).
    static func statusIcon(for visual: PanelSnapshot.ConnectionVisualState) -> NSImage {
        let name: String = switch visual {
        case .connected: "StatusIcon-Connected"
        case .waiting: "StatusIcon-Waiting"
        case .disconnected: "StatusIcon-NoConnection"
        }
        if let cached = statusIcons[name] { return cached }
        if let url = Bundle.main.url(forResource: name, withExtension: "png"), let image = NSImage(contentsOf: url) {
            statusIcons[name] = image
            return image
        }
        return NSApp?.applicationIconImage ?? NSImage(named: NSImage.applicationIconName) ?? NSImage()
    }

    static func batterySymbol(level: Int, charging: Bool) -> String {
        if charging { return "battery.100percent.bolt" }
        switch level {
        case ..<15: return "battery.0percent"
        case ..<35: return "battery.25percent"
        case ..<65: return "battery.50percent"
        case ..<90: return "battery.75percent"
        default: return "battery.100percent"
        }
    }

    static func batteryColor(level: Int, charging: Bool) -> Color {
        if charging { return .green }
        return level <= 20 ? .orange : .primary.opacity(0.8)
    }
}

struct PanelActions {
    var setDisplaySpace: (VirtualDisplayController.Space) -> Void = { _ in }
    var setDisplayPosition: (DisplayPosition) -> Void = { _ in }
    var setDisplayPlacement: (DisplayPlacement) -> Void = { _ in }
    var setMirrorMainDisplay: (Bool, VirtualDisplayController.MirrorOptimize) -> Void = { _, _ in }
    var sendFileToiPad: () -> Void = {}
    var revealReceivedFile: (URL) -> Void = { _ in }
    var openDownloadsFolder: () -> Void = {}
    var copyDiagnostics: () -> Void = {}
    var sharePerformanceReport: (@escaping @MainActor (Result<URL?, Error>) -> Void) -> Void = { _ in }
    var setBrightness: (Float) -> Void = { _ in }
    var setQuality: (QualityPreset) -> Void = { _ in }
    var resetDecodeLimits: () -> Void = {}
    var setInput: (Bool) -> Void = { _ in }
    var setMacHotCorners: (Bool) -> Void = { _ in }
    var setOpenAtLogin: (Bool) -> Void = { _ in }
    var setAutoSwitchAudio: (Bool) -> Void = { _ in }
    var setMatchRefresh: (Bool) -> Void = { _ in }
    var setProBitrate: (Bool) -> Void = { _ in }
    var setDisplayP3: (Bool) -> Void = { _ in }
    var setHideIPadControlsButton: (Bool) -> Void = { _ in }
    var setKeepDisplayAwake: (Bool) -> Void = { _ in }
    var setKeepMacAwake: (Bool) -> Void = { _ in }
    var setTransportMode: (TransportMode) -> Void = { _ in }
    var setAutoUpgradeDirectWiFi: (Bool) -> Void = { _ in }
    var setLocalCursor: (Bool) -> Void = { _ in }
    var setClipboardSync: (Bool) -> Void = { _ in }
    var setAutoSwitchMicrophone: (Bool) -> Void = { _ in }
    var setBothSpeakers: (Bool) -> Void = { _ in }
    var setBothSpeakersDelayMs: (Double) -> Void = { _ in }
    var setBothSpeakersBalance: (Double) -> Void = { _ in }
    var setBothSpeakersPlacement: (SpeakerPlacement) -> Void = { _ in }
    var setBothSpeakersFollowDisplay: (Bool) -> Void = { _ in }
    var playStereoTest: () -> Void = {}
    var allowMicrophone: () -> Void = {}
    var switchOutputToIPad: () -> Void = {}
    var setCamera: (Bool, Bool) -> Void = { _, _ in }
    var installCameraExtension: () -> Void = {}
    var uninstallCameraExtension: () -> Void = {}
    var recheckCameraExtension: () -> Void = {}
    var openDisplaySettings: () -> Void = {}
    var openSoundSettings: () -> Void = {}
    var installAudioDriver: () -> Void = {}
    var uninstallAudioDriver: () -> Void = {}
    var uninstallClassicHALConfirmed: (AudioMigrationGuide) -> Void = { _ in }
    var recheckAudioDriver: () -> Void = {}
    var setAudioBackend: (AudioDriverBackend) -> Void = { _ in }
    var enableAudioDriverKit: () -> Void = {}
    var disableAudioDriverKit: () -> Void = {}
    var openDriverExtensionsSettings: () -> Void = {}
    var recheckAudioDriverKit: () -> Void = {}
    var openAccessibility: () -> Void = {}
    var openScreenRecording: () -> Void = {}
    var forgetPaired: () -> Void = {}
    var forgetPeer: (String) -> Void = { _ in }
    var setPamAllowWiFi: (Bool) -> Void = { _ in }
    var setLocalAuthAutofill: (Bool) -> Void = { _ in }
    var setLocalAuthPassword: () -> Void = {}
    var clearLocalAuthPassword: () -> Void = {}
    var setSSHAgent: (Bool) -> Void = { _ in }
    var copySSHPublicKey: () -> Void = {}
    var copySSHAuthSock: () -> Void = {}
    var recheckTouchIDHealth: () -> Void = {}
    var installTouchID: () -> Void = {}
    var uninstallTouchID: () -> Void = {}
    var openSetupAssistant: () -> Void = {}
    var setUpdateCheck: (Bool) -> Void = { _ in }
    var checkForUpdates: () -> Void = {}
    var installUpdate: () -> Void = {}
    var cancelUpdate: () -> Void = {}
    var openUpdate: () -> Void = {}
    var skipUpdate: () -> Void = {}
    var showLog: () -> Void = {}
    var openSettings: () -> Void = {}
    var openSettingsSection: (SettingsSection) -> Void = { _ in }
    var relaunchHost: () -> Void = {}
    var quit: () -> Void = {}
}

@MainActor
final class PanelModel: ObservableObject {
    enum Tab: String, CaseIterable, Identifiable {
        case display, input, audio, camera, files, security, general
        var id: String { rawValue }
        var symbol: String {
            switch self {
            case .display: return "display"
            case .input: return "keyboard"
            case .audio: return "speaker.wave.2"
            case .camera: return "video"
            case .files: return "paperplane"
            case .security: return "touchid"
            case .general: return "gearshape"
            }
        }
        var title: String {
            switch self {
            case .display: return "Display"
            case .input: return "Input"
            case .audio: return "Audio"
            case .camera: return "Camera"
            case .files: return "Files"
            case .security: return "Touch ID & Security"
            case .general: return "General"
            }
        }
    }

    @Published var snapshot = PanelSnapshot()
    @Published var tab: Tab = .display
    /// Clamps popover height to the active screen's visible frame so `ViewThatFits` switches
    /// to a scrollable region instead of clipping in `Larger` display space or small screens.
    @Published var maxPopoverHeight: CGFloat?
    var actions = PanelActions()
}

struct StatusPanelView: View {
    @ObservedObject var model: PanelModel
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var s: PanelSnapshot { model.snapshot }

    var body: some View {
        quickPopover
    }

    /// Compact Control-Center-style menu bar panel: only the essential daily controls.
    /// Full configuration lives in the native macOS Settings window (`SettingsWindow.swift`).
    private var quickPopover: some View {
        VStack(spacing: 8) {
            header

            if s.looksLike != nil || s.quality != nil || s.brightness != nil {
                Card {
                    if let looksLike = s.looksLike {
                        InfoLine(symbol: "rectangle.on.rectangle", title: "Looks like \(looksLike)", detail: s.pixels)
                        NativeSegmented(
                            segments: VirtualDisplayController.Space.allCases.map { .title($0.title) },
                            selection: Binding(
                                get: { s.displaySpace.flatMap { VirtualDisplayController.Space.allCases.firstIndex(of: $0) } ?? -1 },
                                set: { index in
                                    let spaces = VirtualDisplayController.Space.allCases
                                    guard spaces.indices.contains(index) else { return }
                                    model.actions.setDisplaySpace(spaces[index])
                                }),
                            controlSize: .regular, fontSize: 10, isEnabled: s.canChangeDisplaySpace
                        )
                        .frame(maxWidth: .infinity)
                    }
                    if let quality = s.quality {
                        if s.looksLike != nil { CardDivider() }
                        HStack {
                            Text("Quality").font(.system(size: 11, weight: .semibold))
                            Spacer()
                            if let enc = s.encoding {
                                Text(enc).font(.system(size: 10.5)).foregroundStyle(Color.caption)
                            }
                        }
                        NativeSegmented(
                            segments: QualityPreset.allCases.map { .title($0.shortTitle) },
                            selection: Binding(
                                get: { QualityPreset.allCases.firstIndex(of: quality) ?? 0 },
                                set: { index in
                                    guard QualityPreset.allCases.indices.contains(index) else { return }
                                    model.actions.setQuality(QualityPreset.allCases[index])
                                }),
                            controlSize: .regular, fontSize: 11, isEnabled: true
                        )
                        .frame(maxWidth: .infinity)
                    }
                    if let brightness = s.brightness {
                        if s.looksLike != nil || s.quality != nil { CardDivider() }
                        HStack(spacing: 8) {
                            Image(systemName: "sun.max.fill")
                                .font(.system(size: 11))
                                .foregroundStyle(Color.caption)
                            NativeSlider(
                                value: Binding(
                                    get: { Double(brightness) },
                                    set: { model.snapshot.brightness = Float($0); model.actions.setBrightness(Float($0)) })
                            )
                            .accessibilityLabel("iPad brightness")
                            Text("\(Int((brightness * 100).rounded()))%")
                                .font(.system(size: 11)).foregroundStyle(Color.caption).monospacedDigit()
                                .frame(width: 32, alignment: .trailing)
                        }
                    }
                }
            }

            Card {
                if !s.accessibility {
                    HStack(spacing: 8) {
                        Image(systemName: "hand.point.up.left")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(.orange)
                        VStack(alignment: .leading, spacing: 1) {
                            Text("Touch, Pencil & Keyboard")
                                .font(.system(size: 11.5, weight: .semibold))
                            Text("Needs Accessibility permission")
                                .font(.system(size: 10.5))
                                .foregroundStyle(Color.caption)
                        }
                        Spacer()
                        Button("Allow…", action: model.actions.openAccessibility)
                            .buttonStyle(.borderedProminent)
                            .controlSize(.mini)
                    }
                } else {
                    ToggleLine(
                        title: "Touch, Pencil & Keyboard",
                        detail: "Control Mac from the iPad screen",
                        isOn: Binding(get: { s.inputEnabled },
                                      set: { model.snapshot.inputEnabled = $0; model.actions.setInput($0) })
                    )
                }
                CardDivider()
                if s.audioNeedsAttention {
                    HStack(spacing: 8) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(.orange)
                        VStack(alignment: .leading, spacing: 1) {
                            Text("Audio needs setup")
                                .font(.system(size: 11.5, weight: .semibold))
                            Text("3 quick steps in Audio Settings")
                                .font(.system(size: 10.5))
                                .foregroundStyle(Color.caption)
                        }
                        Spacer()
                        Button("Fix…") { model.actions.openSettingsSection(.audio) }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.mini)
                    }
                } else if s.audioDriver.status == .notInstalled {
                    HStack(spacing: 8) {
                        Image(systemName: "hifispeaker.2")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(Color.caption)
                        VStack(alignment: .leading, spacing: 1) {
                            Text("iPad Audio")
                                .font(.system(size: 11.5, weight: .medium))
                            Text("Optional · Set up in Audio Settings")
                                .font(.system(size: 10.5))
                                .foregroundStyle(Color.caption)
                        }
                        Spacer()
                        Button("Set Up…") { model.actions.openSettingsSection(.audio) }
                            .buttonStyle(.bordered)
                            .controlSize(.mini)
                    }
                } else {
                    ToggleLine(
                        title: "Play on Mac speakers too",
                        detail: s.speaker ? "Both Mac & iPad speakers together" : "Turn on Mac Sound on iPad first",
                        isOn: Binding(get: { s.bothSpeakers },
                                      set: { model.snapshot.bothSpeakers = $0; model.actions.setBothSpeakers($0) })
                    )
                }
                CardDivider()
                if s.cameraAvailability == .notInstalled {
                    HStack(spacing: 8) {
                        Image(systemName: "camera.aperture")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(Color.caption)
                        VStack(alignment: .leading, spacing: 1) {
                            Text("WiredDisplay Camera")
                                .font(.system(size: 11.5, weight: .medium))
                            Text("Optional · Install in Camera Settings")
                                .font(.system(size: 10.5))
                                .foregroundStyle(Color.caption)
                        }
                        Spacer()
                        Button("Set Up…") { model.actions.openSettingsSection(.camera) }
                            .buttonStyle(.bordered)
                            .controlSize(.mini)
                    }
                } else {
                    ToggleLine(
                        title: "Use iPad as Mac Camera",
                        detail: !s.cameraConnected
                            ? "Connect an iPad to use webcam"
                            : (s.cameraEnabled && s.cameraFPS > 0
                                ? "Streaming at \(s.cameraFPS) fps"
                                : "Use iPad webcam in Zoom, Meet, or FaceTime"),
                        isOn: Binding(get: { s.cameraEnabled },
                                      set: { model.snapshot.cameraEnabled = $0; model.actions.setCamera($0, s.cameraCenterStage) })
                    )
                    .disabled(!s.cameraConnected)
                    .opacity(s.cameraConnected ? 1 : 0.55)
                }
                CardDivider()
                VStack(alignment: .leading, spacing: 5) {
                    Text("Connection").font(.system(size: 11, weight: .semibold))
                    NativeSegmented(
                        segments: TransportMode.allCases.map { mode in
                            switch mode {
                            case .usbOnly: return .title("USB-C")
                            case .automatic: return .title("Auto")
                            case .wifiOnly: return .title("Wi-Fi")
                            }
                        },
                        selection: Binding(
                            get: { TransportMode.allCases.firstIndex(of: s.transportMode) ?? 0 },
                            set: { index in
                                guard TransportMode.allCases.indices.contains(index) else { return }
                                let next = TransportMode.allCases[index]
                                model.snapshot.transportMode = next
                                model.actions.setTransportMode(next)
                            }),
                        controlSize: .regular, fontSize: 11, isEnabled: true
                    )
                    .frame(maxWidth: .infinity)
                }
            }

            footer
        }
        .padding(10)
        .frame(width: 320)
        .frame(maxHeight: model.maxPopoverHeight)
    }

    // MARK: header and footer

    private var header: some View {
        HStack(spacing: 12) {
            Image(nsImage: PanelVisuals.statusIcon(for: s.connectionVisual))
                .resizable()
                .interpolation(.high)
                .frame(width: 44, height: 44)
                .animation(reduceMotion ? nil : .easeInOut(duration: 0.25), value: s.connectionVisual)
            VStack(alignment: .leading, spacing: 2) {
                Text("WiredDisplay").font(.system(size: 13.5, weight: .semibold))
                HStack(spacing: 6) {
                    Circle().fill(s.stateColor).frame(width: 7, height: 7)
                    Text(s.stateText)
                        .font(.system(size: 12))
                        .foregroundStyle(Color.caption)
                        .lineLimit(1)
                        .minimumScaleFactor(0.88)
                }
                if let connectedFor = s.connectedFor {
                    Text(connectedFor).font(.system(size: 11)).foregroundStyle(Color.caption)
                    .fixedSize(horizontal: false, vertical: true)
                }
                if !s.otherIPads.isEmpty {
                    Text("Also: " + s.otherIPads.joined(separator: ", ") + " · settings apply to all")
                        .font(.system(size: 11)).foregroundStyle(Color.caption)
                    .fixedSize(horizontal: false, vertical: true).lineLimit(1)
                }
            }
            Spacer(minLength: 0)
            if let level = s.iPadBatteryLevel {
                HStack(spacing: 4) {
                    Image(systemName: PanelVisuals.batterySymbol(level: level, charging: s.iPadBatteryCharging))
                        .font(.system(size: 13))
                        .foregroundStyle(PanelVisuals.batteryColor(level: level, charging: s.iPadBatteryCharging))
                    Text("\(level)%")
                        .font(.system(size: 11, weight: .medium))
                        .monospacedDigit()
                        .foregroundStyle(Color.caption)
                }
                .help(s.iPadBatteryCharging ? "iPad battery \(level)% (Charging)" : "iPad battery \(level)%")
                .accessibilityLabel(s.iPadBatteryCharging ? "iPad battery \(level) percent, charging" : "iPad battery \(level) percent")
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 9)
        .modifier(HeaderStatusGlass(visual: s.connectionVisual))
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.3), value: s.connectionVisual)
    }

    private var footer: some View {
        HStack(spacing: 8) {
            FooterButton(title: "Settings…", symbol: "gearshape", action: model.actions.openSettings)
            FooterButton(title: "Quit", symbol: "power", action: model.actions.quit)
        }
    }

    static func audioDriverTitle(_ status: AudioDriverSetup.Status) -> String {
        switch status {
        case .notInstalled: return "Not installed"
        case .notLoaded: return "Installed, not active yet"
        case .outdated: return "Update available"
        case .installed: return "Installed"
        }
    }

    static func audioDriverBadge(_ status: AudioDriverSetup.Status) -> String {
        switch status {
        case .notInstalled: return "Off"
        case .notLoaded: return "Inactive"
        case .outdated: return "Update"
        case .installed: return "Active"
        }
    }

    static func audioDriverNote(_ status: AudioDriverSetup.Status) -> String? {
        switch status {
        case .notLoaded: return "macOS has not loaded the driver. Install / Repair restarts Core Audio, or restart the Mac."
        case .outdated: return "The installed driver is not the one that comes with this app. Update to install this app's version."
        case .notInstalled, .installed: return nil
        }
    }

    private func transportDetail(_ mode: TransportMode) -> String {
        switch mode {
        case .usbOnly: return "Streams strictly over a USB-C cable."
        case .automatic: return "Prefers USB-C when plugged in; falls back to encrypted local Wi-Fi."
        case .wifiOnly: return "Streams over encrypted local Wi-Fi (Bonjour)."
        }
    }
}

// MARK: building blocks

extension Color {
    /// Secondary text on the section cards: measured at least 4.5:1 in light and dark.
    static let caption = Color.primary.opacity(0.82)
    /// WCAG AA destructive text on bordered buttons (4.81:1 light, 4.94:1 dark).
    static let destructiveText = Color(nsColor: NSColor(name: nil) { appearance in
        switch appearance.bestMatch(from: [.aqua, .darkAqua]) {
        case .darkAqua?: return NSColor(red: 1.0, green: 0.412, blue: 0.380, alpha: 1)    // #ff6961
        default:         return NSColor(red: 0.784, green: 0.118, blue: 0.118, alpha: 1) // #c81e1e
        }
    })
}

private struct Card<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 7) { content }
            .padding(.horizontal, 11).padding(.vertical, 9)
            .frame(maxWidth: .infinity, alignment: .leading)
            .groupBox()
    }
}

private struct CardDivider: View {
    var body: some View { Divider().opacity(0.6) }
}

private struct InfoLine: View {
    let symbol: String
    let title: String
    let detail: String?

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Image(systemName: symbol).foregroundStyle(.secondary).frame(width: 18)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(size: 12))
                if let detail { Text(detail).font(.system(size: 10.5)).foregroundStyle(Color.caption).fixedSize(horizontal: false, vertical: true) }
            }
            Spacer(minLength: 0)
        }
    }
}

private struct ToggleLine: View {
    let title: String
    let detail: String
    @Binding var isOn: Bool

    var body: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(size: 12))
                Text(detail).font(.system(size: 10.5)).foregroundStyle(Color.caption)
                    .fixedSize(horizontal: false, vertical: true) // always wraps, never truncates
            }
            Spacer(minLength: 8)
            // Laid out at the switch's own size; the lens room around it is
            // drawn outside that frame (frames do not clip) (user report: the
            // negative padding truncated the text beside it).
            // SwiftUI's own switch at the regular size: the size that gets
            // the macOS 27 glass lens while pressed (self-check: an NSSwitch
            // hosted in SwiftUI toggled without ever showing the lens).
            KitSwitch(label: title, isOn: $isOn)
        }
    }
}

private struct FooterButton: View {
    let title: String
    let symbol: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Label(title, systemImage: symbol).frame(maxWidth: .infinity)
        }
        .buttonStyle(.bordered)
        .controlSize(.large)
    }
}

extension QualityPreset {
    var symbol: String {
        switch self {
        case .balanced: return "circle.lefthalf.filled"
        case .pro: return "bolt.fill" // lowest latency
        case .ultra: return "square.grid.3x3.fill" // every pixel keeps its own colour sample
        }
    }
    var shortTitle: String { title }
    var formatTitle: String {
        switch self {
        case .balanced: return "Hybrid · 10-bit"
        case .pro: return "4:2:0 · 10-bit"
        case .ultra: return "4:4:4 · 10-bit"
        }
    }
}

// MARK: macOS 27 kit surfaces

/// macOS 27 kit "Toggles - Switches" (medium): 54 x 24 track, a 32 x 20
/// white knob; while pressed the knob becomes a 50 x 31 Liquid Glass lens
/// that overflows the track and follows the finger. Supports Full Keyboard
/// Access, Reduce Motion, Reduce Transparency, and Increase Contrast.
private struct KitSwitch: View {
    /// The spoken name of the switch (CL-023).
    var label: String = ""
    @Binding var isOn: Bool
    @State private var pressed = false
    @State private var dragX: CGFloat? // knob centre while dragging
    @FocusState private var isFocused: Bool
    @Environment(\.isEnabled) private var enabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast

    private let track = CGSize(width: 54, height: 24)
    private let knob = CGSize(width: 32, height: 20)
    private let lens = CGSize(width: 50, height: 31)

    var body: some View {
        let restX = isOn ? track.width - 2 - knob.width / 2 : 2 + knob.width / 2
        let x = min(max(dragX ?? restX, knob.width / 2), track.width - knob.width / 2)
        let showLens = pressed && !reduceMotion && !reduceTransparency
        ZStack(alignment: .leading) {
            Capsule()
                .fill(isOn ? Color(nsColor: .controlAccentColor) : Color.primary.opacity(contrast == .increased ? 0.18 : 0.1))
                // The off track needs a 3:1 edge against the panel (WCAG 1.4.11).
                .overlay(Capsule().strokeBorder(Color.primary.opacity(isOn ? (contrast == .increased ? 0.35 : 0) : (contrast == .increased ? 0.75 : 0.5)), lineWidth: 1))
                .frame(width: track.width, height: track.height)
            knobView(showLens: showLens)
                .frame(width: showLens ? lens.width : knob.width, height: showLens ? lens.height : knob.height)
                .position(x: x, y: track.height / 2)
        }
        .frame(width: track.width, height: track.height)
        .overlay {
            if isFocused {
                Capsule()
                    .strokeBorder(Color(nsColor: .keyboardFocusIndicatorColor), lineWidth: 2)
                    .padding(-3)
            }
        }
        .opacity(enabled ? 1 : 0.5)
        .contentShape(Rectangle())
        .focusable(enabled, interactions: .activate)
        .focusEffectDisabled()
        .focused($isFocused)
        .onKeyPress(.space) {
            guard enabled else { return .ignored }
            withAnimation(reduceMotion ? nil : .spring(response: 0.25, dampingFraction: 0.75)) { isOn.toggle() }
            return .handled
        }
        .onKeyPress(.return) {
            guard enabled else { return .ignored }
            withAnimation(reduceMotion ? nil : .spring(response: 0.25, dampingFraction: 0.75)) { isOn.toggle() }
            return .handled
        }
        .gesture(DragGesture(minimumDistance: 0)
            .onChanged { value in
                guard enabled else { return }
                withAnimation(reduceMotion ? nil : .spring(response: 0.25, dampingFraction: 0.7)) { pressed = true }
                if abs(value.translation.width) > 2 { dragX = restX + value.translation.width }
            }
            .onEnded { value in
                guard enabled else { return }
                let moved = abs(value.translation.width) > 2
                let newValue = moved ? (restX + value.translation.width) > track.width / 2 : !isOn
                withAnimation(reduceMotion ? nil : .spring(response: 0.3, dampingFraction: 0.75)) {
                    pressed = false
                    dragX = nil
                    if newValue != isOn { isOn = newValue }
                }
            })
        .accessibilityElement()
        .accessibilityLabel(label)
        .accessibilityAddTraits(.isToggle)
        .accessibilityValue(isOn ? "On" : "Off")
        .accessibilityAction { if enabled { isOn.toggle() } } // a disabled switch stays as it is (CL-023)
    }

    @ViewBuilder private func knobView(showLens: Bool) -> some View {
        if showLens, #available(macOS 26.0, *) {
            Color.clear.glassEffect(.clear.interactive(), in: Capsule())
        } else {
            Capsule().fill(Color.white).shadow(color: .black.opacity(0.12), radius: 2, y: 1)
        }
    }
}

private extension View {
    /// A section: a frosted, lighter layer on the clear glass panel (user
    /// request, like the system display menu's top section), 12 pt corners.
    func groupBox() -> some View { modifier(SectionBackground()) }
}

private struct HeaderStatusGlass: ViewModifier {
    let visual: PanelSnapshot.ConnectionVisualState
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast

    private var tintColor: Color {
        switch visual {
        case .connected:
            return Color(red: 0.44, green: 0.78, blue: 0.16)   // matches lime-green Connected icon
        case .waiting:
            return Color(red: 0.96, green: 0.62, blue: 0.08)   // matches warm amber Waiting icon
        case .disconnected:
            return Color(red: 0.24, green: 0.38, blue: 0.46)   // matches slate-teal No Connection icon
        }
    }

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)
        let isDark = colorScheme == .dark
        let tintOpacity: Double = {
            switch visual {
            case .connected: return isDark ? 0.24 : 0.17
            case .waiting: return isDark ? 0.24 : 0.17
            case .disconnected: return isDark ? 0.24 : 0.13
            }
        }()

        if #available(macOS 26.0, *), !reduceTransparency {
            content
                .glassEffect(.regular.tint(tintColor.opacity(tintOpacity)), in: shape)
                .overlay(
                    shape.strokeBorder(
                        LinearGradient(
                            colors: [
                                Color.white.opacity(contrast == .increased ? 0.55 : (isDark ? 0.24 : 0.65)),
                                tintColor.opacity(contrast == .increased ? 0.50 : 0.28)
                            ],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        ),
                        lineWidth: contrast == .increased ? 1 : 0.5
                    )
                )
        } else {
            let baseOpacity: Double = reduceTransparency ? 1.0 : (contrast == .increased ? 0.92 : 0.72)
            content.background {
                ZStack {
                    shape.fill(Color(nsColor: .windowBackgroundColor).opacity(baseOpacity))
                    shape.fill(tintColor.opacity(reduceTransparency ? 0.14 : tintOpacity))
                }
                .overlay(
                    shape.strokeBorder(
                        (contrast == .increased ? Color.primary : tintColor).opacity(contrast == .increased ? 0.45 : 0.30),
                        lineWidth: contrast == .increased ? 1 : 0.5
                    )
                )
            }
        }
    }
}

private struct SectionBackground: ViewModifier {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        let fillOpacity: Double = reduceTransparency ? 1.0 : (contrast == .increased ? 0.92 : 0.75)
        let borderOpacity: Double = contrast == .increased
            ? (colorScheme == .dark ? 0.42 : 0.55)
            : (colorScheme == .dark ? 0.12 : 0.6)
        content.background {
            shape.fill(Color(nsColor: .windowBackgroundColor).opacity(fillOpacity))
                .overlay(shape.strokeBorder(
                    (contrast == .increased ? Color.primary : Color.white).opacity(borderOpacity),
                    lineWidth: contrast == .increased ? 1 : 0.5
                ))
        }
    }
}

/// Native macOS Notification Center presenter for Quick File Send completion & errors.
@MainActor
final class FileTransferNotifier: NSObject, UNUserNotificationCenterDelegate {
    private nonisolated static let receivedCategoryID = "WD_FILE_RECEIVED"
    private nonisolated static let revealActionID = "WD_REVEAL_FILE"
    private var configured = false

    private var isAppBundle: Bool {
        Bundle.main.bundleURL.pathExtension == "app" && Bundle.main.bundleIdentifier != nil
    }

    func prepare() {
        guard isAppBundle, !configured else { return }
        configured = true
        let center = UNUserNotificationCenter.current()
        center.delegate = self
        let reveal = UNNotificationAction(identifier: Self.revealActionID, title: "Reveal in Finder", options: [.foreground])
        let category = UNNotificationCategory(identifier: Self.receivedCategoryID, actions: [reveal], intentIdentifiers: [], options: [])
        center.setNotificationCategories([category])
    }

    func notify(title: String, detail: String?, progress: Double?, url: URL?) {
        // Live progress is shown inside the Files tab; only post native Notification Center banners on completion/error.
        guard progress == nil, isAppBundle else { return }
        prepare()
        let center = UNUserNotificationCenter.current()
        let cleanTitle = title.replacingOccurrences(of: " ✓", with: "")
        let bodyText = detail ?? (url != nil ? "Saved to Downloads/WiredDisplay" : "")
        let filePath = url?.path
        let categoryID = Self.receivedCategoryID
        center.requestAuthorization(options: [.alert, .sound]) { granted, _ in
            guard granted else { return }
            let content = UNMutableNotificationContent()
            content.title = cleanTitle
            content.body = bodyText
            content.sound = .default
            if let filePath {
                content.userInfo = ["filePath": filePath]
                content.categoryIdentifier = categoryID
            }
            let req = UNNotificationRequest(identifier: "wd-file-\(UUID().uuidString)", content: content, trigger: nil)
            UNUserNotificationCenter.current().add(req)
        }
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        completionHandler([.banner, .sound])
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        if let path = response.notification.request.content.userInfo["filePath"] as? String {
            let url = URL(fileURLWithPath: path)
            DispatchQueue.main.async {
                NSWorkspace.shared.activateFileViewerSelecting([url])
            }
        }
        completionHandler()
    }
}

/// Interactive desk arrangement map for Dual-Speaker Acoustic Placement (Settings › Audio & Panel).
/// Mirrors the visual language of Display Arrangement with hardware-detected Mac artwork
/// (iMac, Mac mini, MacBook, Mac Studio, Mac Pro) and a draggable/clickable iPad tile.
struct AcousticPlacementMap: View {
    @Binding var placement: SpeakerPlacement
    @Binding var followDisplay: Bool
    var displayPosition: DisplayPosition?
    var iPadProductType: String? = nil
    var canTest: Bool
    var onPlayTest: () -> Void
    var compact: Bool = true

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var dragPoint: CGPoint?

    private static let spatialSlots: [SpeakerPlacement] = [.aboveMac, .leftOfMac, .rightOfMac, .belowMac]
    private static let macFamily: MacHardwareFamily = MacHardwareFamily.detect()
    private static let deviceModelCodeTagClass = UTTagClass(rawValue: "com.apple.device-model-code")
    /// Always use AppKit's `NSImage.computerName`, which resolves the exact real hardware icon
    /// for the current Mac without risking an unmapped CoreTypes UTI falling back to a blank document icon.
    private static let realMacIcon: NSImage? = NSImage(named: NSImage.computerName)

    private func realIPadIcon() -> NSImage? {
        if let code = iPadProductType, !code.isEmpty,
           let uti = UTType(tag: code, tagClass: Self.deviceModelCodeTagClass, conformingTo: nil),
           !uti.isDynamic {
            return NSWorkspace.shared.icon(for: uti)
        }
        if let generic = UTType("com.apple.ipad"), !generic.isDynamic {
            return NSWorkspace.shared.icon(for: generic)
        }
        return nil
    }

    private var mapH: CGFloat { compact ? 182 : 272 }
    private var macTileW: CGFloat { compact ? 96 : 148 }
    private var macTileH: CGFloat { compact ? 56 : 84 }
    private var iPadW: CGFloat { compact ? 78 : 114 }
    private var iPadH: CGFloat { compact ? 54 : 78 }

    private func slotCenter(_ slot: SpeakerPlacement, size: CGSize) -> CGPoint {
        let cx = size.width / 2
        let cy = size.height / 2
        let gap: CGFloat = compact ? 8 : 12
        let dx = macTileW / 2 + iPadW / 2 + gap
        let dy = macTileH / 2 + iPadH / 2 + gap
        let padX = iPadW / 2 + 10
        let padY = iPadH / 2 + 10
        switch slot {
        case .aboveMac:  return CGPoint(x: cx, y: max(padY, cy - dy))
        case .belowMac:  return CGPoint(x: cx, y: min(size.height - padY, cy + dy))
        case .leftOfMac: return CGPoint(x: max(padX, cx - dx), y: cy)
        case .rightOfMac: return CGPoint(x: min(size.width - padX, cx + dx), y: cy)
        case .standard:  return CGPoint(x: min(size.width - padX, cx + dx), y: cy)
        }
    }

    private func nearestSlot(to point: CGPoint, size: CGSize) -> SpeakerPlacement {
        Self.spatialSlots.min { a, b in
            let pa = slotCenter(a, size: size)
            let pb = slotCenter(b, size: size)
            return hypot(pa.x - point.x, pa.y - point.y) < hypot(pb.x - point.x, pb.y - point.y)
        } ?? .aboveMac
    }

    private var macRoleBadge: (text: String, tint: Color) {
        switch placement {
        case .standard:   return ("L+R", .secondary)
        case .aboveMac:   return ("Bass-Mid", .orange)
        case .belowMac:   return ("Warm Depth", .orange)
        case .leftOfMac:  return ("Right (R)", .accentColor)
        case .rightOfMac: return ("Left (L)", .accentColor)
        }
    }

    private var iPadRoleBadge: String {
        switch placement {
        case .standard:   return "L+R"
        case .aboveMac:   return "Wide Stereo"
        case .belowMac:   return "Wide Stereo"
        case .leftOfMac:  return "Left (L)"
        case .rightOfMac: return "Right (R)"
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: compact ? 6 : 10) {
            HStack(spacing: 6) {
                VStack(alignment: .leading, spacing: 1) {
                    Text("Acoustic Placement")
                        .font(.system(size: compact ? 11.5 : 13, weight: compact ? .semibold : .medium))
                    if !compact {
                        Text("Drag or click around your \(Self.macFamily.displayName) to match where your iPad sits.")
                            .font(.system(size: 11.5))
                            .foregroundStyle(.secondary)
                    }
                }
                Spacer(minLength: 6)
                Button {
                    withAnimation(reduceMotion ? nil : .spring(response: 0.25, dampingFraction: 0.8)) {
                        followDisplay.toggle()
                    }
                } label: {
                    Label(followDisplay ? "Following" : "Follow Display",
                          systemImage: followDisplay ? "display.2" : "rectangle.on.rectangle")
                }
                .buttonStyle(.bordered)
                .tint(followDisplay ? .accentColor : nil)
                .controlSize(compact ? .mini : .small)
                .help("Automatically match acoustic placement to your Extended Display arrangement")

                Button {
                    onPlayTest()
                } label: {
                    Label("Test", systemImage: "speaker.wave.2")
                }
                .buttonStyle(.bordered)
                .controlSize(compact ? .mini : .small)
                .disabled(!canTest)
                .help("Play a friendly chime on Mac, then iPad Left & Right, then both speakers together")

                Button {
                    withAnimation(reduceMotion ? nil : .spring(response: 0.25, dampingFraction: 0.8)) {
                        followDisplay = false
                        placement = .standard
                    }
                } label: {
                    Label("Standard", systemImage: (!followDisplay && placement == .standard) ? "checkmark" : "arrow.counterclockwise")
                }
                .buttonStyle(.bordered)
                .controlSize(compact ? .mini : .small)
                .disabled(!followDisplay && placement == .standard)
                .help("Reset to identical stereo on both speakers")
            }

            GeometryReader { geo in
                let size = geo.size
                let macCenter = CGPoint(x: size.width / 2, y: size.height / 2)
                let hoveredSlot = dragPoint.map { nearestSlot(to: $0, size: size) }

                ZStack {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(Color.primary.opacity(colorScheme == .dark ? 0.05 : 0.035))
                        .overlay(
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .strokeBorder(Color.primary.opacity(colorScheme == .dark ? 0.12 : 0.08), lineWidth: 1)
                        )

                    // Subtle clickable side zones (only prominent when hovered during drag or in Standard mode)
                    ForEach(Self.spatialSlots, id: \.self) { slot in
                        let center = slotCenter(slot, size: size)
                        let isOccupied = placement == slot && dragPoint == nil
                        let isHovered = hoveredSlot == slot
                        if !isOccupied {
                            Button {
                                withAnimation(reduceMotion ? nil : .spring(response: 0.25, dampingFraction: 0.82)) {
                                    placement = slot
                                }
                            } label: {
                                Text(slot.title)
                                    .font(.system(size: compact ? 9.5 : 11, weight: .medium))
                                    .foregroundStyle(isHovered ? Color.accentColor : Color.secondary.opacity(dragPoint != nil || placement == .standard ? 0.85 : 0.55))
                                    .frame(width: iPadW, height: iPadH)
                                    .background(
                                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                                            .fill(isHovered ? Color.accentColor.opacity(0.14) : Color.clear)
                                    )
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                                            .strokeBorder(
                                                isHovered ? Color.accentColor : Color.primary.opacity(dragPoint != nil || placement == .standard ? 0.16 : 0.07),
                                                style: StrokeStyle(lineWidth: isHovered ? 1.5 : 1, dash: [4, 4])
                                            )
                                    )
                            }
                            .buttonStyle(.plain)
                            .position(center)
                        }
                    }

                    // Detected Mac hardware illustration centered in the stage
                    macDeviceArtwork
                        .position(macCenter)
                        .zIndex(1)

                    // Draggable iPad tile matching DisplayArrangementView aesthetics
                    if placement != .standard {
                        let activeCenter = dragPoint ?? slotCenter(placement, size: size)
                        iPadDeviceArtwork(isDragging: dragPoint != nil)
                            .position(activeCenter)
                            .zIndex(2)
                            .gesture(
                                DragGesture(minimumDistance: 2, coordinateSpace: .named("acousticDeskMap"))
                                    .onChanged { value in
                                        dragPoint = CGPoint(
                                            x: min(max(value.location.x, iPadW / 2 + 6), size.width - iPadW / 2 - 6),
                                            y: min(max(value.location.y, iPadH / 2 + 6), size.height - iPadH / 2 - 6)
                                        )
                                    }
                                    .onEnded { value in
                                        let target = nearestSlot(to: value.location, size: size)
                                        withAnimation(reduceMotion ? nil : .spring(response: 0.25, dampingFraction: 0.82)) {
                                            placement = target
                                            dragPoint = nil
                                        }
                                    }
                            )
                            .animation(reduceMotion || dragPoint != nil ? nil : .spring(response: 0.25, dampingFraction: 0.82), value: placement)
                    }
                }
                .coordinateSpace(name: "acousticDeskMap")
            }
            .frame(height: mapH)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Acoustic Placement around \(Self.macFamily.displayName)")
            .accessibilityValue(followDisplay ? "Following Display, \(placement.title)" : placement.title)
            .accessibilityHint("Drag or adjust to place the iPad above, below, left, or right of your Mac.")
            .accessibilityAdjustableAction { direction in
                let all = SpeakerPlacement.allCases
                guard let idx = all.firstIndex(of: placement) else { return }
                let nextIdx = direction == .increment ? (idx + 1) % all.count : (idx + all.count - 1) % all.count
                followDisplay = false
                placement = all[nextIdx]
            }

            Text(captionText)
                .font(.system(size: compact ? 10.5 : 11.5))
                .foregroundStyle(Color.caption)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder
    private var macDeviceArtwork: some View {
        VStack(spacing: compact ? 2 : 3) {
            if let icon = Self.realMacIcon {
                Image(nsImage: icon)
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: .fit)
                    .frame(width: compact ? 48 : 72, height: compact ? 36 : 58)
                    .shadow(color: Color.black.opacity(0.18), radius: 5, y: 2)
            } else {
                Image(systemName: Self.macFamily.sfSymbol)
                    .font(.system(size: compact ? 24 : 34, weight: .medium))
                    .foregroundStyle(.primary.opacity(0.85))
            }
            HStack(spacing: 4) {
                Text(Self.macFamily.displayName)
                    .font(.system(size: compact ? 9.5 : 11, weight: .semibold))
                    .foregroundStyle(.primary)
                Text(macRoleBadge.text)
                    .font(.system(size: compact ? 8 : 9.5, weight: .semibold))
                    .foregroundStyle(macRoleBadge.tint)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 1)
                    .background(Capsule().fill(macRoleBadge.tint.opacity(0.14)))
            }
        }
        .frame(width: macTileW, height: macTileH)
    }

    private func iPadDeviceArtwork(isDragging: Bool) -> some View {
        let cardShape = RoundedRectangle(cornerRadius: compact ? 8 : 11, style: .continuous)
        return VStack(spacing: compact ? 2 : 3) {
            if let icon = realIPadIcon() {
                Image(nsImage: icon)
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: .fit)
                    .frame(width: compact ? 36 : 52, height: compact ? 32 : 48)
                    .shadow(color: Color.black.opacity(isDragging ? 0.28 : 0.16), radius: isDragging ? 7 : 4, y: 2)
            } else {
                Image(systemName: "ipad.landscape")
                    .font(.system(size: compact ? 22 : 32, weight: .medium))
                    .foregroundStyle(.primary.opacity(0.85))
            }
            HStack(spacing: 4) {
                Text("iPad")
                    .font(.system(size: compact ? 9.5 : 11, weight: .semibold))
                    .foregroundStyle(.primary)
                Text(iPadRoleBadge)
                    .font(.system(size: compact ? 7.5 : 9, weight: .semibold))
                    .foregroundStyle(Color.accentColor)
                    .padding(.horizontal, compact ? 4.5 : 5.5)
                    .padding(.vertical, 1)
                    .background(Capsule().fill(Color.accentColor.opacity(0.14)))
            }
        }
        .frame(width: iPadW, height: iPadH)
        .background(
            cardShape.fill(
                Color.accentColor.opacity(isDragging ? 0.14 : (colorScheme == .dark ? 0.08 : 0.06))
            )
        )
        .overlay(
            cardShape.strokeBorder(
                isDragging ? Color.accentColor : Color.accentColor.opacity(colorScheme == .dark ? 0.45 : 0.35),
                lineWidth: isDragging ? 1.8 : 1
            )
        )
        .shadow(color: Color.black.opacity(isDragging ? 0.22 : 0.08), radius: isDragging ? 7 : 3, y: isDragging ? 3 : 1)
        .contentShape(cardShape)
    }

    private var captionText: String {
        if followDisplay {
            if let pos = displayPosition {
                return "Following Extended Display (\(pos.title)): \(placement.detail)"
            }
            return "Follow Display is on (single-screen mode uses your manual placement until another display is connected)."
        }
        return placement == .standard
            ? "Tap Above, Below, Left, or Right to place your iPad around your \(Self.macFamily.displayName) (or turn on Follow Display)."
            : placement.detail
    }
}

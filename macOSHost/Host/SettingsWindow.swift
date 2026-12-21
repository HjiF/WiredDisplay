import AppKit
import SwiftUI
import WDHostCore
import WDTransport

/// Sections in the full native macOS Settings window.
enum SettingsSection: String, CaseIterable, Identifiable, Hashable {
    case overview
    case display
    case audio
    case input
    case camera
    case security
    case files
    case general
    case about
    case whatsNew

    var id: String { rawValue }

    var title: String {
        switch self {
        case .overview: return "Overview"
        case .display: return "Display"
        case .audio: return "Audio"
        case .input: return "Input"
        case .camera: return "Camera"
        case .security: return "Biometrics & Security"
        case .files: return "Files"
        case .general: return "General"
        case .about: return "About"
        case .whatsNew: return "What's New"
        }
    }

    var symbol: String {
        switch self {
        case .overview: return "gauge.with.dots.needle.33percent"
        case .display: return "display"
        case .audio: return "speaker.wave.2"
        case .input: return "keyboard"
        case .camera: return "video"
        case .security: return "lock.shield"
        case .files: return "paperplane"
        case .general: return "gearshape"
        case .about: return "info.circle"
        case .whatsNew: return "sparkles"
        }
    }

    var searchKeywords: String {
        switch self {
        case .overview: return "overview status live fps rtt bitrate latency diagnostics readiness"
        case .display: return "display resolution larger default more most space quality balanced pro ultra 200 bitrate p3 wide color promotion 120hz brightness arrangement"
        case .audio: return "audio sound speaker microphone both speakers acoustic placement mac mini sync delay headphones driver quarantine"
        case .input: return "input touch apple pencil keyboard local cursor clipboard accessibility"
        case .camera: return "camera webcam center stage virtual extension"
        case .security: return "biometrics touch id face id security sudo lock screen pam ssh agent autofill password"
        case .files: return "files transfer send downloads finder"
        case .general: return "general connection usb wifi auto login startup sleep awake paired devices quit"
        case .about: return "about version update check automatic github license gpl setup assistant"
        case .whatsNew: return "what's new whats new changelog release notes changes highlights testflight"
        }
    }
}

/// Full native macOS Settings window (Vorssaint / macOS System Settings style):
/// searchable sidebar, Back/Forward history, soft-tinted icon rows, and spacious grouped cards.
@MainActor
final class SettingsWindowController: NSObject, NSWindowDelegate {
    private let model: PanelModel
    private let state = SettingsWindowState()
    private var window: NSWindow?
    var onOpen: (() -> Void)?
    var onClose: (() -> Void)?
    var onFocus: (() -> Void)?

    var isVisible: Bool { window?.isVisible == true }

    init(model: PanelModel) {
        self.model = model
    }

    func show(section: SettingsSection? = nil) {
        if let section { state.navigate(to: section) }
        ensureMainMenu()
        if let existing = window {
            NSApp.setActivationPolicy(.regular)
            existing.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            onOpen?()
            return
        }

        let hosting = NSHostingController(rootView: SettingsWindowView(model: model, state: state))
        let win = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 880, height: 640),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        win.title = "WiredDisplay Settings"
        win.toolbarStyle = .unified
        win.minSize = NSSize(width: 760, height: 540)
        win.contentViewController = hosting
        win.isReleasedWhenClosed = false
        win.delegate = self
        win.setFrameAutosaveName("WiredDisplaySettingsWindow")
        if !win.setFrameUsingName("WiredDisplaySettingsWindow") {
            win.center()
        }

        self.window = win
        NSApp.setActivationPolicy(.regular)
        win.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        onOpen?()
    }

    func close() {
        window?.close()
    }

    func windowDidBecomeKey(_ notification: Notification) {
        onFocus?()
    }

    func windowWillClose(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        onClose?()
    }

    /// Installs a minimal standard macOS menu bar so ⌘, (Settings), ⌘W (Close), ⌘Q (Quit),
    /// and Edit shortcuts (⌘C/⌘V/⌘X/⌘A in Search) work whenever the Settings window is active.
    private func ensureMainMenu() {
        guard NSApp.mainMenu == nil else { return }
        let mainMenu = NSMenu()

        let appItem = NSMenuItem()
        let appMenu = NSMenu()
        let settingsItem = NSMenuItem(title: "Settings…", action: #selector(openSettingsMenuAction), keyEquivalent: ",")
        settingsItem.target = self
        appMenu.addItem(settingsItem)
        appMenu.addItem(.separator())
        let quitItem = NSMenuItem(title: "Quit WiredDisplay", action: #selector(quitMenuAction), keyEquivalent: "q")
        quitItem.target = self
        appMenu.addItem(quitItem)
        appItem.submenu = appMenu
        mainMenu.addItem(appItem)

        let fileItem = NSMenuItem()
        let fileMenu = NSMenu(title: "File")
        fileMenu.addItem(withTitle: "Close Window", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        fileItem.submenu = fileMenu
        mainMenu.addItem(fileItem)

        let editItem = NSMenuItem()
        let editMenu = NSMenu(title: "Edit")
        editMenu.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        editMenu.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        editMenu.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        editMenu.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editItem.submenu = editMenu
        mainMenu.addItem(editItem)

        NSApp.mainMenu = mainMenu
    }

    @objc private func openSettingsMenuAction() {
        show()
    }

    @objc private func quitMenuAction() {
        model.actions.quit()
    }
}

@MainActor
final class SettingsWindowState: ObservableObject {
    @Published var selection: SettingsSection = .overview
    @Published var searchText: String = ""
    @Published private(set) var backStack: [SettingsSection] = []
    @Published private(set) var forwardStack: [SettingsSection] = []

    var canGoBack: Bool { !backStack.isEmpty }
    var canGoForward: Bool { !forwardStack.isEmpty }

    func navigate(to next: SettingsSection) {
        guard next != selection else { return }
        backStack.append(selection)
        forwardStack.removeAll()
        selection = next
    }

    func goBack() {
        guard let prev = backStack.popLast() else { return }
        forwardStack.append(selection)
        selection = prev
    }

    func goForward() {
        guard let next = forwardStack.popLast() else { return }
        backStack.append(selection)
        selection = next
    }
}

// MARK: - Reusable Vorssaint-Style Settings Primitives

private struct SettingsCard<Content: View>: View {
    var title: String? = nil
    var footer: String? = nil
    @ViewBuilder var content: () -> Content
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let title {
                Text(title)
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(.primary)
            }
            content()
            if let footer {
                Text(footer)
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 2)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Color.primary.opacity(contrast == .increased ? 0.06 : 0.035))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(Color.primary.opacity(contrast == .increased ? 0.28 : 0.0), lineWidth: 1)
        )
    }
}

/// Restrained macOS icon badge: neutral monochrome by default so toggles and primary CTAs
/// hold the accent color (`antislop-ui` R-29 & Apple HIG `liquid-glass.md`).
private struct SettingsIconBadge: View {
    let symbol: String
    var tint: Color? = nil

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(tint.map { $0.opacity(0.14) } ?? Color.primary.opacity(0.065))
                .frame(width: 28, height: 28)
            Image(systemName: symbol)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(tint ?? Color.secondary)
        }
    }
}

private struct SettingsRow<Trailing: View>: View {
    let symbol: String
    var tint: Color? = nil
    let title: String
    var subtitle: String? = nil
    @ViewBuilder var trailing: () -> Trailing

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            SettingsIconBadge(symbol: symbol, tint: tint)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 13, weight: .medium))
                    .fixedSize(horizontal: false, vertical: true)
                if let subtitle, !subtitle.isEmpty {
                    Text(subtitle)
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 12)
            trailing()
                .fixedSize()
        }
        .padding(.vertical, 2)
    }
}

private struct SettingsDivider: View {
    var body: some View {
        Divider()
            .opacity(0.55)
            .padding(.leading, 40)
    }
}

// MARK: - Main Settings Window View

struct SettingsWindowView: View {
    @ObservedObject var model: PanelModel
    @ObservedObject var state: SettingsWindowState
    var initialScrollToDriverKit: Bool = false
    var initialExpandAudioMigration: Bool = false
    @Environment(\.colorScheme) private var colorScheme
    @State private var copiedSSHKey = false
    @State private var copiedSSHSock = false
    @State private var copiedDiagnostics = false
    @State private var exportingReport = false
    @State private var reportStatusText: String?
    @State private var reportStatusIsError = false
    @State private var showAudioMigrationGuide = false
    @State private var showAudioDriverAdvanced = false
    @State private var showClassicDriverAdvanced = false
    @State private var audioMigrationGuide = AudioMigrationGuide()
    @State private var confirmHALRemoval = false

    private var s: PanelSnapshot { model.snapshot }
    private func matchesSearch(_ section: SettingsSection) -> Bool {
        let q = state.searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return true }
        return section.title.lowercased().contains(q) || section.searchKeywords.contains(q)
    }

    var body: some View {
        NavigationSplitView {
            sidebar
                .navigationSplitViewColumnWidth(min: 215, ideal: 234, max: 268)
        } detail: {
            ScrollViewReader { scrollProxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        Text(state.selection.title)
                            .font(.system(size: 20, weight: .bold))
                            .padding(.bottom, 2)

                        detailContent
                    }
                    .frame(maxWidth: 640, alignment: .leading)
                    .padding(.horizontal, 28)
                    .padding(.vertical, 22)
                    .frame(maxWidth: .infinity, alignment: .topLeading)
                }
                .onAppear {
                    if initialExpandAudioMigration {
                        showAudioMigrationGuide = true
                    }
                    if initialScrollToDriverKit {
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) {
                            scrollProxy.scrollTo("driverKitAudioCard", anchor: .top)
                        }
                    }
                }
            }
            .background(colorScheme == .dark ? Color(nsColor: .windowBackgroundColor) : Color(nsColor: .textBackgroundColor))
            .navigationTitle("WiredDisplay Settings")
            .toolbar {
                ToolbarItemGroup(placement: .navigation) {
                    Button(action: { state.goBack() }) {
                        Image(systemName: "chevron.left")
                    }
                    .disabled(!state.canGoBack)
                    .help("Back")

                    Button(action: { state.goForward() }) {
                        Image(systemName: "chevron.right")
                    }
                    .disabled(!state.canGoForward)
                    .help("Forward")
                }

                ToolbarItemGroup(placement: .primaryAction) {
                    // Only show compact status in toolbar on non-Overview panes (avoids duplication with Overview Hero).
                    if state.selection != .overview, let battery = s.iPadBatteryLevel {
                        HStack(spacing: 5) {
                            Image(systemName: PanelVisuals.batterySymbol(level: battery, charging: s.iPadBatteryCharging))
                                .foregroundStyle(PanelVisuals.batteryColor(level: battery, charging: s.iPadBatteryCharging))
                            Text("\(battery)%")
                                .font(.system(size: 12, weight: .medium))
                                .monospacedDigit()
                        }
                        .padding(.horizontal, 4)
                    }
                    Button(action: model.actions.openSetupAssistant) {
                        Label("Setup Assistant", systemImage: "wand.and.stars")
                    }
                    .help("Open Setup Assistant")
                    Button(action: model.actions.showLog) {
                        Label("Show Log", systemImage: "doc.text.magnifyingglass")
                    }
                    .help("Open Host Log in Console")
                }
            }
        }
        .frame(minWidth: 760, minHeight: 540)
    }

    // MARK: Native macOS Sidebar (Liquid Glass + keyboard navigation + built-in search)

    private var sidebar: some View {
        List(selection: Binding<SettingsSection?>(
            get: { state.selection },
            set: { if let next = $0 { state.navigate(to: next) } }
        )) {
            sidebarGroup("Essentials", items: [.overview, .general])
            sidebarGroup("Display & Audio", items: [.display, .audio])
            sidebarGroup("Input & Camera", items: [.input, .camera])
            sidebarGroup("Security & Files", items: [.security, .files])
            sidebarGroup("App", items: [.about, .whatsNew])
        }
        .listStyle(.sidebar)
        .searchable(text: $state.searchText, placement: .sidebar, prompt: "Search settings")
    }

    @ViewBuilder
    private func sidebarGroup(_ title: String, items: [SettingsSection]) -> some View {
        let filtered = items.filter(matchesSearch)
        if !filtered.isEmpty {
            Section {
                ForEach(filtered) { section in
                    HStack(spacing: 6) {
                        Label(section.title, systemImage: section.symbol)
                        Spacer(minLength: 4)
                        if section == .audio && s.audioNeedsAttention {
                            Circle()
                                .fill(Color.orange)
                                .frame(width: 6.5, height: 6.5)
                        } else if section == .about, case .available = s.updateState {
                            Circle()
                                .fill(Color.accentColor)
                                .frame(width: 6.5, height: 6.5)
                        }
                    }
                    .tag(section)
                }
            } header: {
                Text(title)
            }
            .collapsible(false)
        }
    }

    // MARK: Detail Router

    @ViewBuilder
    private var detailContent: some View {
        switch state.selection {
        case .overview: overviewPane
        case .display: displayPane
        case .audio: audioPane
        case .input: inputPane
        case .camera: cameraPane
        case .security: securityPane
        case .files: filesPane
        case .general: generalPane
        case .about: aboutPane
        case .whatsNew: whatsNewPane
        }
    }

    // MARK: 1. Overview

    private var overviewPane: some View {
        VStack(alignment: .leading, spacing: 14) {
            SettingsCard {
                HStack(spacing: 14) {
                    Image(nsImage: PanelVisuals.statusIcon(for: s.connectionVisual))
                        .resizable()
                        .interpolation(.high)
                        .frame(width: 48, height: 48)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(s.stateText)
                            .font(.system(size: 15, weight: .semibold))
                            .lineLimit(1)
                            .truncationMode(.tail)
                        Text(overviewSubtitle)
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.tail)
                        if let connectedFor = s.connectedFor {
                            Text(connectedFor)
                                .font(.system(size: 11.5))
                                .foregroundStyle(.tertiary)
                                .lineLimit(1)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    if let battery = s.iPadBatteryLevel {
                        VStack(alignment: .trailing, spacing: 2) {
                            Label("\(battery)%", systemImage: PanelVisuals.batterySymbol(level: battery, charging: s.iPadBatteryCharging))
                                .font(.system(size: 14, weight: .semibold).monospacedDigit())
                                .foregroundStyle(PanelVisuals.batteryColor(level: battery, charging: s.iPadBatteryCharging))
                            Text(s.iPadBatteryCharging ? "Charging" : "iPad Battery")
                                .font(.system(size: 11))
                                .foregroundStyle(.secondary)
                        }
                        .fixedSize()
                    }
                }
            }

            if s.connectionVisual == .connected {
                SettingsCard(title: "Live Performance") {
                    VStack(spacing: 12) {
                        HStack(alignment: .top, spacing: 0) {
                            metricCell(label: "Frame Rate",
                                       value: s.liveFPS > 0 ? String(format: "%.1f fps", s.liveFPS) : "—",
                                       sub: s.encoding,
                                       prominent: true)
                            Divider().frame(height: 44).opacity(0.45)
                            metricCell(label: "Transport",
                                       value: s.transportLabel ?? "USB-C",
                                       sub: s.transportDetail,
                                       prominent: true)
                            Divider().frame(height: 44).opacity(0.45)
                            metricCell(label: "Encode",
                                       value: s.liveEncodeP50Ms > 0 ? String(format: "%.1f ms", s.liveEncodeP50Ms) : "—",
                                       sub: "p50 GPU + HEVC")
                        }
                        Divider().opacity(0.45)
                        HStack(alignment: .top, spacing: 0) {
                            metricCell(label: "Control RTT",
                                       value: s.liveRTTMs.map { String(format: "%.1f ms", $0) } ?? "—",
                                       sub: "Input latency")
                            Divider().frame(height: 40).opacity(0.45)
                            metricCell(label: "Bitrate",
                                       value: s.liveBitrateMbps.map { "\($0) Mb/s" } ?? "—",
                                       sub: s.proBitrate ? "Pro 200 Mb/s" : "Auto")
                            Divider().frame(height: 40).opacity(0.45)
                            metricCell(label: "Frame Drops",
                                       value: "\(s.videoDropped)",
                                       sub: s.videoDropped == 0 ? "Clean stream" : "Drops detected")
                        }
                    }
                    .padding(.vertical, 2)
                }
            }

            SettingsCard(title: "System Readiness") {
                readinessRow(symbol: "record.circle", title: "Screen Recording", ok: s.screenRecording,
                             okText: "Granted", failText: "Required to stream your Mac display",
                             button: "Open Settings…", action: model.actions.openScreenRecording)
                SettingsDivider()
                readinessRow(symbol: "hand.tap", title: "Accessibility", ok: s.accessibility,
                             okText: "Granted", failText: "Needed for touch, Pencil & keyboard input",
                             button: "Open Settings…", action: model.actions.openAccessibility)
                SettingsDivider()
                readinessRow(symbol: "hifispeaker.2", title: "Audio Driver", ok: s.effectiveAudioDriverReady,
                             okText: s.audioBackend == .driverKit ? "Active (“iPad Speaker (DriverKit)”)" : "Active (“iPad Speaker”)",
                             failText: s.audioDriver.status == .notLoaded ? "Installed, not active yet" : "Optional, send Mac sound to iPad",
                             button: "Configure", optional: s.audioDriver.status != .notLoaded, action: { state.navigate(to: .audio) })
                SettingsDivider()
                readinessRow(symbol: "camera.aperture", title: "WiredDisplay Camera", ok: cameraIsNativeReady,
                             okText: "Active (Native Extension)", failText: "Optional — use iPad as a Mac webcam",
                             button: "Configure", optional: true, action: { state.navigate(to: .camera) })
                SettingsDivider()
                readinessRow(symbol: "lock.shield", title: "Touch ID & Face ID", ok: s.touchID.status == .installed,
                             okText: "Installed & Active", failText: "Optional — approve sudo & Lock Screen on iPad",
                             button: "Configure", optional: true, action: { state.navigate(to: .security) })
            }

            SettingsCard {
                VStack(alignment: .leading, spacing: 10) {
                    SettingsRow(symbol: "stethoscope", title: "Diagnostics & Setup",
                                subtitle: "Share a sanitized performance report (.zip) with frame timing metrics, copy a quick summary, or re-run Setup Assistant.") {
                        EmptyView()
                    }
                    HStack(spacing: 8) {
                        Button {
                            exportingReport = true
                            reportStatusText = nil
                            reportStatusIsError = false
                            model.actions.sharePerformanceReport { result in
                                exportingReport = false
                                switch result {
                                case .success(let url?):
                                    reportStatusText = "Saved \(url.lastPathComponent) — revealed in Finder"
                                    reportStatusIsError = false
                                    DispatchQueue.main.asyncAfter(deadline: .now() + 5) {
                                        if reportStatusText?.contains(url.lastPathComponent) == true {
                                            reportStatusText = nil
                                        }
                                    }
                                case .success(nil):
                                    break
                                case .failure(let error):
                                    reportStatusText = error.localizedDescription
                                    reportStatusIsError = true
                                }
                            }
                        } label: {
                            Label(exportingReport ? "Exporting…" : "Share Report…", systemImage: "square.and.arrow.up")
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.regular)
                        .disabled(exportingReport)

                        Button(copiedDiagnostics ? "Copied" : "Copy Diagnostics") {
                            model.actions.copyDiagnostics()
                            copiedDiagnostics = true
                            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { copiedDiagnostics = false }
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.regular)

                        Button("Setup Assistant…", action: model.actions.openSetupAssistant)
                            .buttonStyle(.bordered)
                            .controlSize(.regular)
                    }
                    .padding(.leading, 40)

                    if let status = reportStatusText {
                        Text(status)
                            .font(.system(size: 11.5))
                            .foregroundStyle(reportStatusIsError ? Color.red : Color.secondary)
                            .padding(.leading, 40)
                    }
                }
            }
        }
    }

    private var overviewSubtitle: String {
        if let looks = s.looksLike, let px = s.pixels {
            return "Looks like \(looks) · \(px)"
        }
        return "Plug in your iPad over USB-C or connect over encrypted local Wi-Fi."
    }

    private func metricCell(label: String, value: String, sub: String?, prominent: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label)
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
            Text(value)
                .font(.system(size: prominent ? 17 : 14.5, weight: .semibold).monospacedDigit())
                .lineLimit(1)
            if let sub, !sub.isEmpty {
                Text(sub)
                    .font(.system(size: 10.5))
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 10)
    }

    private func readinessRow(symbol: String, title: String, ok: Bool, okText: String, failText: String,
                              button: String, optional: Bool = false, action: @escaping () -> Void) -> some View {
        SettingsRow(symbol: symbol, tint: ok ? nil : (optional ? nil : .orange), title: title, subtitle: ok ? okText : failText) {
            if ok {
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 15))
                    .foregroundStyle(.green)
            } else if optional {
                Button(button, action: action)
                    .buttonStyle(.bordered)
                    .controlSize(.small)
            } else {
                Button(button, action: action)
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
            }
        }
    }

    // MARK: 2. Display

    private var displayPane: some View {
        VStack(alignment: .leading, spacing: 14) {
            SettingsCard(title: "Resolution & Arrangement") {
                if let looks = s.looksLike {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack(alignment: .firstTextBaseline) {
                            Text("Display Space")
                                .font(.system(size: 13, weight: .medium))
                            Spacer()
                            Text("Looks like \(looks)\(s.pixels.map { " · \($0)" } ?? "")")
                                .font(.system(size: 11.5))
                                .foregroundStyle(.secondary)
                                .monospacedDigit()
                        }

                        DisplaySpaceVisualPicker(
                            selection: Binding(
                                get: { s.displaySpace ?? .native },
                                set: { model.actions.setDisplaySpace($0) }
                            ),
                            isEnabled: s.canChangeDisplaySpace
                        )
                    }
                    if s.canMirrorMainDisplay {
                        SettingsDivider()
                        SettingsRow(symbol: "rectangle.on.rectangle", title: "Mirror Main Display",
                                    subtitle: "Show the same picture on your Mac and iPad instead of extending.") {
                            Toggle("Mirror Main Display", isOn: Binding(
                                get: { s.isMirroringMainDisplay },
                                set: { enabled in
                                    model.snapshot.isMirroringMainDisplay = enabled
                                    model.actions.setMirrorMainDisplay(enabled, s.mirrorOptimizeTarget)
                                }
                            ))
                            .labelsHidden()
                            .toggleStyle(.switch)
                        }
                        if s.isMirroringMainDisplay {
                            SettingsRow(symbol: "aspectratio", title: "Optimize Mirror Scaling for",
                                        subtitle: "iPad fills the full 4:3 iPad screen; Mac keeps your main monitor's native ratio.") {
                                Picker("Optimize Mirror Scaling for", selection: Binding(
                                    get: { s.mirrorOptimizeTarget },
                                    set: { target in
                                        model.snapshot.mirrorOptimizeTarget = target
                                        model.actions.setMirrorMainDisplay(true, target)
                                    }
                                )) {
                                    ForEach(VirtualDisplayController.MirrorOptimize.allCases, id: \.self) { opt in
                                        Text(opt.title).tag(opt)
                                    }
                                }
                                .pickerStyle(.segmented)
                                .labelsHidden()
                                .frame(width: 140)
                            }
                        }
                    }
                    if s.isExtendedDisplay || s.isMirroringMainDisplay {
                        SettingsDivider()
                        DisplayArrangementView(
                            placement: s.displayPlacement ?? .centered(s.displayPosition ?? .right),
                            mainSize: s.mainDisplaySize ?? CGSize(width: 2560, height: 1440),
                            virtualSize: s.virtualDisplaySize ?? CGSize(width: 1366, height: 1024),
                            isMirroring: s.isMirroringMainDisplay,
                            onChange: { placement in
                                model.snapshot.displayPlacement = placement
                                model.snapshot.displayPosition = placement.edge
                                model.actions.setDisplayPlacement(placement)
                            }
                        )
                    }
                } else {
                    SettingsRow(symbol: "display", title: "No iPad Connected",
                                subtitle: "Connect an iPad to configure Display Space and arrangement.") { EmptyView() }
                }
                SettingsDivider()
                SettingsRow(symbol: "eye.slash", title: "Hide Floating Controls Button on iPad",
                            subtitle: "Hides the floating circle on the iPad while connected for a completely clean screen. Tap with 4 fingers on the iPad to open Controls anytime.") {
                    Toggle("Hide Floating Controls Button on iPad", isOn: Binding(
                        get: { s.hideIPadControlsButton },
                        set: { model.snapshot.hideIPadControlsButton = $0; model.actions.setHideIPadControlsButton($0) }
                    ))
                    .labelsHidden()
                    .toggleStyle(.switch)
                }
                SettingsDivider()
                SettingsRow(symbol: "slider.horizontal.3", title: "macOS Display Settings",
                            subtitle: "Fine-tune arrangement, Night Shift, or color profiles in System Settings.") {
                    Button("Open Displays…", action: model.actions.openDisplaySettings)
                        .buttonStyle(.bordered)
                }
            }

            SettingsCard(title: "Picture Quality & Color") {
                if let quality = s.quality {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack(alignment: .firstTextBaseline) {
                            Text("Quality Preset")
                                .font(.system(size: 13, weight: .medium))
                            Spacer()
                            if let enc = s.encoding {
                                Text(enc)
                                    .font(.system(size: 11.5))
                                    .foregroundStyle(.secondary)
                            }
                        }

                        QualityPresetVisualPicker(
                            selection: Binding(
                                get: { quality },
                                set: { model.actions.setQuality($0) }
                            )
                        )
                    }
                    SettingsDivider()
                }

                SettingsRow(symbol: "bolt.horizontal", title: "Pro Bitrate (200 Mb/s)",
                            subtitle: s.usbSuperSpeed
                                ? "Active on USB 3 / Thunderbolt for maximum clarity in fast motion."
                                : "Applies automatically when connected over USB 3 / Thunderbolt (≥ 5 Gb/s).") {
                    Toggle("Pro Bitrate (200 Mb/s)", isOn: Binding(
                        get: { s.proBitrate },
                        set: { model.snapshot.proBitrate = $0; model.actions.setProBitrate($0) }
                    ))
                    .labelsHidden()
                    .toggleStyle(.switch)
                }

                SettingsDivider()

                SettingsRow(symbol: "paintpalette", title: "Wide Color (Display P3)",
                            subtitle: "Matches your iPad’s Display P3 color gamut for photo & video work.") {
                    Toggle("Wide Color (Display P3)", isOn: Binding(
                        get: { s.displayP3 },
                        set: { model.snapshot.displayP3 = $0; model.actions.setDisplayP3($0) }
                    ))
                    .labelsHidden()
                    .toggleStyle(.switch)
                }

                SettingsDivider()

                SettingsRow(symbol: "gauge.with.dots.needle.67percent", title: "Match iPad Refresh Rate (ProMotion)",
                            subtitle: "Streams up to 120 Hz on ProMotion iPad Pro models.") {
                    Toggle("Match iPad Refresh Rate (ProMotion)", isOn: Binding(
                        get: { s.matchRefresh },
                        set: { model.snapshot.matchRefresh = $0; model.actions.setMatchRefresh($0) }
                    ))
                    .labelsHidden()
                    .toggleStyle(.switch)
                }

                if s.displaySpaceError {
                    SettingsDivider()
                    SettingsRow(symbol: "exclamationmark.triangle.fill", tint: .orange,
                                title: "Display Space Notice",
                                subtitle: "macOS did not accept the requested HiDPI space on this display. Try another size.") {
                        EmptyView()
                    }
                }
                if s.qualityLimitedByWiFi {
                    SettingsDivider()
                    SettingsRow(symbol: "wifi.exclamationmark", tint: .orange,
                                title: "Wi-Fi Chroma Limit",
                                subtitle: "4:4:4 presets use 4:2:0 over Wi-Fi. Plug in USB-C for full 4:4:4.") {
                        EmptyView()
                    }
                }
                if let limit = s.limitNote {
                    SettingsDivider()
                    SettingsRow(symbol: "exclamationmark.circle", tint: .orange,
                                title: "Active Decode Limit", subtitle: limit) {
                        EmptyView()
                    }
                }
                if s.canResetDecodeLimits {
                    SettingsDivider()
                    SettingsRow(symbol: "arrow.counterclockwise", title: "Session Decode Limits",
                                subtitle: "Clear temporary quality or frame-rate limits from earlier stalls.") {
                        Button("Reset", action: model.actions.resetDecodeLimits)
                            .buttonStyle(.bordered)
                    }
                }
            }

            if let brightness = s.brightness {
                SettingsCard(title: "iPad Brightness") {
                    HStack(spacing: 12) {
                        SettingsIconBadge(symbol: "sun.max")
                        Slider(value: Binding(
                            get: { Double(brightness) },
                            set: { model.snapshot.brightness = Float($0); model.actions.setBrightness(Float($0)) }
                        ), in: 0...1)
                        Text("\(Int((brightness * 100).rounded()))%")
                            .font(.system(size: 12.5, weight: .medium).monospacedDigit())
                            .foregroundStyle(.secondary)
                            .frame(width: 38, alignment: .trailing)
                    }
                }
            }
        }
    }

    // MARK: 3. Audio

    private var audioPane: some View {
        VStack(alignment: .leading, spacing: 14) {
            if s.audioNeedsSetup {
                SettingsCard(title: "Quick Audio Setup (3 Steps)") {
                    audioStepRow(
                        step: 1,
                        done: s.effectiveAudioDriverReady,
                        title: s.effectiveAudioDriverReady ? "Audio driver ready" : "Install the Audio Driver",
                        detail: s.audioDriver.status == .notLoaded
                            ? "Driver isn’t active yet. Click Repair to reload macOS audio."
                            : "Adds “iPad Speaker” and “iPad Microphone” to macOS Sound settings.",
                        button: s.audioDriver.status == .notLoaded ? "Repair Driver…" : "Install Driver…",
                        action: model.actions.installAudioDriver
                    )
                    SettingsDivider()
                    audioStepRow(
                        step: 2,
                        done: s.microphonePermission,
                        title: s.microphonePermission ? "Mac Microphone permission allowed" : "Allow Mac Microphone Permission",
                        detail: "macOS requires Mac Microphone permission to route Mac sound to your iPad. Your display works without it, and your iPad microphone stays off unless you turn it on.",
                        button: "Allow Microphone…",
                        action: model.actions.allowMicrophone
                    )
                    SettingsDivider()
                    audioStepRow(
                        step: 3,
                        done: s.speaker && s.macOutputIsIPad,
                        title: (s.speaker && s.macOutputIsIPad)
                            ? (s.bothSpeakers ? "Playing on Mac and iPad" : "Playing Mac sound on iPad")
                            : (s.speaker ? "Switch Mac output to “iPad Speaker”" : "Turn on “Mac Sound on iPad” on your iPad"),
                        detail: (s.speaker && s.macOutputIsIPad)
                            ? (s.bothSpeakers ? "Sound is playing on both your Mac and iPad." : "Mac sound is playing on your iPad.")
                            : (s.speaker
                                ? "Sound is currently on your Mac. One click sends Mac sound to your iPad."
                                : "Sound is currently on your Mac. On your iPad, open Controls › Audio and turn on Mac Sound on iPad."),
                        button: (s.speaker && !s.macOutputIsIPad) ? "Switch to iPad Speaker" : nil,
                        action: (s.speaker && !s.macOutputIsIPad) ? model.actions.switchOutputToIPad : nil
                    )
                }
            }

            SettingsCard(title: "iPad Audio Stream",
                         footer: "Turn Mac Sound or iPad Microphone on/off from the WiredDisplay app on your iPad (Controls › Audio).") {
                SettingsRow(
                    symbol: "speaker.wave.2",
                    title: "Mac Sound on iPad",
                    subtitle: s.macSoundActive
                        ? "Playing Mac sound on your iPad (“iPad Speaker”)"
                        : "Sound is on your Mac. Turn on in iPad Controls › Audio."
                ) {
                    statusPill(on: s.macSoundActive, onLabel: "iPad", offLabel: "Mac")
                }
                SettingsDivider()
                SettingsRow(
                    symbol: "mic",
                    title: "iPad Microphone",
                    subtitle: s.iPadMicrophoneActive
                        ? "Using your iPad as Mac input (“iPad Microphone”)"
                        : "Off. Separate from Mac Microphone permission."
                ) {
                    statusPill(on: s.iPadMicrophoneActive, onLabel: "On", offLabel: "Off")
                }
            }

            SettingsCard(title: "Both Speakers (Mac + iPad Acoustic Stage)") {
                SettingsRow(symbol: "hifispeaker.2", title: "Play on Mac Speakers Too",
                            subtitle: s.microphone
                                ? "Paused while the iPad microphone is active to prevent echo."
                                : "Combines Mac and iPad speakers with hardware-tuned placement DSP.") {
                    Toggle("Play on Mac Speakers Too", isOn: Binding(
                        get: { s.bothSpeakers },
                        set: { model.snapshot.bothSpeakers = $0; model.actions.setBothSpeakers($0) }
                    ))
                    .labelsHidden()
                    .toggleStyle(.switch)
                }

                if s.bothSpeakers {
                    SettingsDivider()
                    AcousticPlacementMap(
                        placement: Binding(
                            get: { s.bothSpeakersPlacement },
                            set: {
                                model.snapshot.bothSpeakersFollowDisplay = false
                                model.snapshot.bothSpeakersPlacement = $0
                                model.actions.setBothSpeakersPlacement($0)
                            }
                        ),
                        followDisplay: Binding(
                            get: { s.bothSpeakersFollowDisplay },
                            set: {
                                model.snapshot.bothSpeakersFollowDisplay = $0
                                model.actions.setBothSpeakersFollowDisplay($0)
                            }
                        ),
                        displayPosition: s.displayPosition,
                        iPadProductType: s.iPadProductType,
                        canTest: s.speaker,
                        onPlayTest: model.actions.playStereoTest,
                        compact: false
                    )
                    .padding(.vertical, 4)

                    SettingsDivider()

                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text("Sync Delay").font(.system(size: 13, weight: .medium))
                            Spacer()
                            Button("USB 45 ms") {
                                let ms = AcousticStageDSP.recommendedSyncDelayMs(isWiFi: false)
                                model.snapshot.bothSpeakersDelayMs = ms
                                model.actions.setBothSpeakersDelayMs(ms)
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.regular)
                            Button("Wi-Fi 65 ms") {
                                let ms = AcousticStageDSP.recommendedSyncDelayMs(isWiFi: true)
                                model.snapshot.bothSpeakersDelayMs = ms
                                model.actions.setBothSpeakersDelayMs(ms)
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.regular)
                            Text("\(Int(s.bothSpeakersDelayMs.rounded())) ms")
                                .font(.system(size: 12).monospacedDigit())
                                .foregroundStyle(.secondary)
                                .frame(width: 42, alignment: .trailing)
                        }
                        Slider(value: Binding(
                            get: { s.bothSpeakersDelayMs },
                            set: { model.snapshot.bothSpeakersDelayMs = $0; model.actions.setBothSpeakersDelayMs($0) }
                        ), in: 0...HostController.maxBothSpeakersDelayMs, step: 1)
                    }

                    SettingsDivider()

                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text("Mac Speaker Level").font(.system(size: 13, weight: .medium))
                            Spacer()
                            Text("\(Int((s.bothSpeakersBalance * 100).rounded()))%")
                                .font(.system(size: 12).monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                        Slider(value: Binding(
                            get: { s.bothSpeakersBalance },
                            set: { value in
                                // Same limit and 5 % steps as the host stores (B05b-04).
                                let stepped = (value / 0.05).rounded() * 0.05
                                model.snapshot.bothSpeakersBalance = stepped
                                model.actions.setBothSpeakersBalance(stepped)
                            }
                        ), in: 0...HostController.maxBothSpeakersBalance)
                    }
                }
            }

            SettingsCard(title: "Headphones & Audio Driver") {
                SettingsRow(symbol: "airpodspro", title: "Switch to Headphones Automatically",
                            subtitle: "Moves sound to AirPods or wired headphones when connected, and back to iPad when removed.") {
                    Toggle("Switch to Headphones Automatically", isOn: Binding(
                        get: { s.autoSwitchAudio },
                        set: { model.snapshot.autoSwitchAudio = $0; model.actions.setAutoSwitchAudio($0) }
                    ))
                    .labelsHidden()
                    .toggleStyle(.switch)
                }
                if s.autoSwitchAudio {
                    SettingsDivider()
                    SettingsRow(symbol: "mic.badge.plus", title: "Use Headphone Microphone Too",
                                subtitle: "Turn off to keep the iPad microphone and preserve full AirPods stereo quality.") {
                        Toggle("Use Headphone Microphone Too", isOn: Binding(
                            get: { s.autoSwitchMicrophone },
                            set: { model.snapshot.autoSwitchMicrophone = $0; model.actions.setAutoSwitchMicrophone($0) }
                        ))
                        .labelsHidden()
                        .toggleStyle(.switch)
                    }
                }
                SettingsDivider()
                classicAudioDriverSection
            }
            if s.audioExtensionBundled || s.audioExtensionStatus != .notInstalled {
                driverKitAudioSettingsCard
                    .id("driverKitAudioCard")
            }
        }
    }

    private var classicAudioDriverSection: some View {
        let newActive = s.audioBackend == .driverKit && s.audioExtensionStatus.isReady
        let classicInUse = s.audioDriver.status == .installed && !newActive
        let classicStandby = s.audioDriver.status == .installed && newActive
        return VStack(alignment: .leading, spacing: 10) {
            SettingsRow(
                symbol: "waveform",
                tint: classicInUse ? .green : (classicStandby ? .secondary : .orange),
                title: "Classic Audio Driver",
                subtitle: classicStandby ? "Installed · not in use" : audioDriverLabel
            ) {
                if s.audioDriver.status != .installed {
                    Button(s.audioDriver.status == .outdated ? "Update…" : "Install / Repair…",
                           action: model.actions.installAudioDriver)
                        .buttonStyle(.borderedProminent)
                        .controlSize(.regular)
                } else {
                    statusPill(on: classicInUse, onLabel: "Active", offLabel: "Installed")
                }
            }
            DisclosureGroup("Advanced", isExpanded: $showClassicDriverAdvanced) {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 8) {
                        Spacer()
                        Button("Sound Settings…", action: model.actions.openSoundSettings)
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                        Button("Re-check", action: model.actions.recheckAudioDriver)
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                        if s.audioDriver.status == .installed {
                            Button("Reinstall…", action: model.actions.installAudioDriver)
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                        }
                        if s.audioDriver.status != .notInstalled && !s.audioExtensionBundled {
                            Button("Uninstall…", role: .destructive, action: model.actions.uninstallAudioDriver)
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                        }
                    }
                    if s.audioDriver.status != .notInstalled && s.audioExtensionBundled {
                        Text("To remove Classic audio, use Switch & Remove Classic Driver below.")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(.top, 8)
            }
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(.secondary)
            .padding(.leading, 40)
        }
    }

    private var driverKitAudioSettingsCard: some View {
        let p = AudioDriverKitPresentation.make(
            status: s.audioExtensionStatus,
            activeBackend: s.audioBackend,
            isBundledInApp: s.audioExtensionBundled,
            isInApplicationsFolder: s.audioExtensionInApplications,
            microphoneAllowed: s.microphonePermission,
            activeAudioSession: s.audioExtensionActiveSession
        )
        return SettingsCard(title: "New Audio Driver (Optional)") {
            VStack(alignment: .leading, spacing: 10) {
                SettingsRow(
                    symbol: p.isReady ? "waveform.circle.fill" : "waveform.circle",
                    tint: p.isReady ? .green : (p.isAttention ? .orange : .secondary),
                    title: p.title,
                    subtitle: p.detail
                ) {
                    if let actionTitle = p.primaryActionTitle {
                        Button(actionTitle) {
                            switch p.primaryAction {
                            case .enableDriverKit: model.actions.enableAudioDriverKit()
                            case .useDriverKit: model.actions.setAudioBackend(.driverKit)
                            case .openSystemSettings: model.actions.openDriverExtensionsSettings()
                            case .recheck: model.actions.recheckAudioDriverKit()
                            case .none: break
                            }
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.regular)
                        .disabled(p.primaryAction == .useDriverKit && !p.canSelectDriverKit)
                    } else {
                        statusPill(on: p.isReady, onLabel: p.badge, offLabel: p.badge)
                    }
                }
                if let locationNotice = p.locationNotice {
                    Label {
                        Text(locationNotice)
                            .font(.system(size: 11.5))
                            .foregroundStyle(.secondary)
                    } icon: {
                        Image(systemName: "folder.badge.questionmark").foregroundStyle(.orange)
                    }
                    .padding(.leading, 40)
                }
                if let micNotice = p.microphoneNotice {
                    Label {
                        Text(micNotice)
                            .font(.system(size: 11.5))
                            .foregroundStyle(.secondary)
                    } icon: {
                        Image(systemName: "mic.slash").foregroundStyle(.orange)
                    }
                    .padding(.leading, 40)
                }
                if let switchNote = s.audioBackendSwitchNote, !switchNote.isEmpty {
                    Label {
                        Text(switchNote)
                            .font(.system(size: 11.5))
                            .foregroundStyle(.secondary)
                    } icon: {
                        Image(systemName: "info.circle").foregroundStyle(.secondary)
                    }
                    .padding(.leading, 40)
                }
                if p.isReady && s.audioDriver.status != .notInstalled {
                    SettingsDivider()
                    halMigrationDisclosure
                }
                SettingsDivider()
                DisclosureGroup("Advanced", isExpanded: $showAudioDriverAdvanced) {
                    VStack(alignment: .leading, spacing: 10) {
                        if p.isReady {
                            HStack(alignment: .center, spacing: 12) {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("Active Driver")
                                        .font(.system(size: 12.5, weight: .medium))
                                    Text("Classic uses the Core Audio plug-in; New uses Apple DriverKit.")
                                        .font(.system(size: 11))
                                        .foregroundStyle(.secondary)
                                }
                                Spacer(minLength: 8)
                                Picker("Active Driver", selection: Binding(
                                    get: { s.audioBackend },
                                    set: { model.actions.setAudioBackend($0) }
                                )) {
                                    Text("Classic").tag(AudioDriverBackend.hal)
                                    Text("New (Optional)").tag(AudioDriverBackend.driverKit)
                                }
                                .labelsHidden()
                                .pickerStyle(.segmented)
                                .frame(width: 210)
                                .disabled(!p.canSelectDriverKit)
                            }
                        }
                        if let manualPath = p.manualSettingsPath {
                            Text("Manual path: \(manualPath)")
                                .font(.system(size: 11))
                                .foregroundStyle(.secondary)
                        }
                        HStack(spacing: 8) {
                            Spacer()
                            Button("Re-check", action: model.actions.recheckAudioDriverKit)
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                            if p.canDeactivate {
                                Button("Disable…", role: .destructive, action: model.actions.disableAudioDriverKit)
                                    .buttonStyle(.bordered)
                                    .controlSize(.small)
                            }
                        }
                    }
                    .padding(.top, 8)
                }
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(.secondary)
                .padding(.leading, 40)
            }
        }
        .alert(AudioMigrationGuide.halRemovalConfirmationTitle, isPresented: $confirmHALRemoval) {
            Button("Keep Both (Cancel)", role: .cancel) {}
            Button("Remove Classic Driver…", role: .destructive) {
                model.actions.uninstallClassicHALConfirmed(audioMigrationGuide)
            }
        } message: {
            Text(AudioMigrationGuide.halRemovalConfirmationMessage)
        }
    }

    private var halMigrationDisclosure: some View {
        let eval = audioMigrationGuide.evaluate(
            halInstalled: s.audioDriver.status != .notInstalled,
            driverKitStatus: s.audioExtensionStatus,
            activeBackend: s.audioBackend,
            activeAudioSession: s.audioExtensionActiveSession
        )
        let step1Done = eval.step1DriverKitReady && s.audioBackend == .driverKit
        let currentStep: Int = {
            if !step1Done { return 1 }
            if !eval.step2PlaybackVerified { return 2 }
            if !eval.step3MicrophoneDone { return 3 }
            return 4
        }()
        return VStack(alignment: .leading, spacing: 10) {
            SettingsRow(
                symbol: "arrow.triangle.2.circlepath",
                tint: .accentColor,
                title: "Switch & Remove Classic Driver",
                subtitle: "Step-by-step check before removing the Classic audio driver."
            ) {
                Button(showAudioMigrationGuide ? "Hide Guide" : "Open Guide") {
                    showAudioMigrationGuide.toggle()
                }
                .buttonStyle(.bordered)
                .controlSize(.regular)
            }
            if showAudioMigrationGuide {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Step \(currentStep) of 4")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.secondary)

                    if step1Done {
                        completedMigrationStepRow("Using New audio driver")
                    } else {
                        activeMigrationStepRow(
                            step: 1,
                            title: "Switch to New audio driver",
                            detail: "Route Mac sound through the new driver before testing."
                        ) {
                            Button("Use New Driver") {
                                model.actions.setAudioBackend(.driverKit)
                            }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.small)
                        }
                    }

                    if currentStep > 2 {
                        completedMigrationStepRow("iPad Speaker tested")
                    } else if currentStep == 2 {
                        activeMigrationStepRow(
                            step: 2,
                            title: "Test iPad Speaker",
                            detail: "Play audio on your Mac and confirm it comes through your iPad cleanly."
                        ) {
                            Button("Sound Works") {
                                audioMigrationGuide.playbackVerified = true
                            }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.small)
                        }
                    }

                    if currentStep > 3 {
                        completedMigrationStepRow(
                            eval.step3MicrophoneSkipped ? "iPad Microphone skipped" : "iPad Microphone tested"
                        )
                    } else if currentStep == 3 {
                        activeMigrationStepRow(
                            step: 3,
                            title: "Test iPad Microphone (Optional)",
                            detail: "Test in a call or recording app, or skip if you do not use the iPad microphone."
                        ) {
                            HStack(spacing: 6) {
                                Button("Skip") {
                                    audioMigrationGuide.microphone = .skipped
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                                Button("Mic Works") {
                                    audioMigrationGuide.microphone = .verified
                                }
                                .buttonStyle(.borderedProminent)
                                .controlSize(.small)
                            }
                        }
                    }

                    if currentStep == 4 {
                        activeMigrationStepRow(
                            step: 4,
                            title: "Remove Classic driver (Optional)",
                            detail: AudioMigrationGuide.coexistenceNote
                        ) {
                            HStack(spacing: 6) {
                                Button("Keep Both") {
                                    showAudioMigrationGuide = false
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                                Button("Remove Classic…", role: .destructive) {
                                    audioMigrationGuide.coexistenceAcknowledged = true
                                    confirmHALRemoval = true
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                                .disabled(s.audioExtensionActiveSession)
                            }
                        }
                        if s.audioExtensionActiveSession {
                            Text("Pause active audio or calls before removing the Classic driver.")
                                .font(.system(size: 11))
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                .padding(.leading, 40)
            }
        }
    }

    private func completedMigrationStepRow(_ title: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: 12.5))
                .foregroundStyle(.green)
            Text(title)
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
            Spacer(minLength: 0)
        }
    }

    private func activeMigrationStepRow<Trailing: View>(
        step: Int,
        title: String,
        detail: String,
        @ViewBuilder trailing: () -> Trailing
    ) -> some View {
        HStack(alignment: .center, spacing: 10) {
            Image(systemName: "\(step).circle.fill")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(Color.accentColor)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 12.5, weight: .semibold))
                Text(detail)
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 10)
            trailing()
        }
    }

    private var audioDriverLabel: String {
        switch s.audioDriver.status {
        case .installed: return "Installed & active in Core Audio."
        case .notLoaded: return "Installed, not active yet — click Install / Repair."
        case .outdated: return "Update available to match this version."
        case .notInstalled: return "Not installed."
        }
    }

    private func audioStepRow(step: Int, done: Bool, title: String, detail: String,
                              button: String?, action: (() -> Void)?) -> some View {
        HStack(alignment: .center, spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill((done ? Color.green : Color.orange).opacity(0.14))
                    .frame(width: 28, height: 28)
                Image(systemName: done ? "checkmark.circle.fill" : "\(step).circle.fill")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(done ? .green : .orange)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(done ? .secondary : .primary)
                if !done {
                    Text(detail)
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 8)
            if !done, let button, let action {
                Button(button, action: action)
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                    .fixedSize()
            }
        }
        .padding(.vertical, 2)
    }

    // MARK: 4. Input

    private var inputPane: some View {
        VStack(alignment: .leading, spacing: 14) {
            SettingsCard(title: "Touch, Apple Pencil & Keyboard") {
                SettingsRow(symbol: "hand.point.up.left", title: "Allow iPad Input",
                            subtitle: "Control your Mac with touch, Apple Pencil, and Magic Keyboard.") {
                    Toggle("Allow iPad Input", isOn: Binding(
                        get: { s.inputEnabled },
                        set: { model.snapshot.inputEnabled = $0; model.actions.setInput($0) }
                    ))
                    .labelsHidden()
                    .toggleStyle(.switch)
                }
                if !s.accessibility {
                    SettingsDivider()
                    SettingsRow(symbol: "exclamationmark.triangle", tint: .orange, title: "Accessibility Permission Missing",
                                subtitle: "macOS requires Accessibility access before iPad touches can click or type.") {
                        Button("Open Accessibility…", action: model.actions.openAccessibility)
                            .buttonStyle(.borderedProminent)
                            .controlSize(.regular)
                    }
                }
            }

            SettingsCard(title: "Cursor & Clipboard") {
                SettingsRow(symbol: "cursorarrow", title: "Low-Latency Local Cursor",
                            subtitle: "Draws the cursor locally on the iPad for instant tracking.") {
                    Toggle("Low-Latency Local Cursor", isOn: Binding(
                        get: { s.localCursor },
                        set: { model.snapshot.localCursor = $0; model.actions.setLocalCursor($0) }
                    ))
                    .labelsHidden()
                    .toggleStyle(.switch)
                }
                SettingsDivider()
                SettingsRow(symbol: "rectangle.inset.filled.and.cursorarrow", title: "Mac Hot Corners (Optional)",
                            subtitle: "Trigger Mac Hot Corners with an iPad mouse or trackpad in fullscreen. Works best with Guided Access so iPadOS edge gestures don't interfere.") {
                    Toggle("Mac Hot Corners (Optional)", isOn: Binding(
                        get: { s.macHotCornersEnabled },
                        set: { model.snapshot.macHotCornersEnabled = $0; model.actions.setMacHotCorners($0) }
                    ))
                    .labelsHidden()
                    .toggleStyle(.switch)
                }
                SettingsDivider()
                SettingsRow(symbol: "doc.on.clipboard", title: "2-Way Shared Clipboard",
                            subtitle: "Syncs copied text between Mac and iPad (automatically skips password managers).") {
                    Toggle("2-Way Shared Clipboard", isOn: Binding(
                        get: { s.clipboardSyncEnabled },
                        set: { model.snapshot.clipboardSyncEnabled = $0; model.actions.setClipboardSync($0) }
                    ))
                    .labelsHidden()
                    .toggleStyle(.switch)
                }
            }
        }
    }

    // MARK: 5. Camera

    private var cameraIsNativeReady: Bool {
        // Any ready camera counts; the device name is not a contract (B05b-06).
        if case .ready = s.cameraAvailability { return true }
        return false
    }

    private var cameraPane: some View {
        VStack(alignment: .leading, spacing: 14) {
            SettingsCard(title: "iPad Virtual Webcam") {
                SettingsRow(symbol: "video", title: "Use iPad as Mac Camera",
                            subtitle: !cameraIsNativeReady
                                ? "Install WiredDisplay Camera below first."
                                : (s.cameraEnabled && s.cameraFPS > 0
                                    ? "Streaming at \(s.cameraFPS) fps."
                                    : "Use your iPad camera in Zoom, Meet, or FaceTime via WiredDisplay Camera.")) {
                    Toggle("Use iPad as Mac Camera", isOn: Binding(
                        get: { s.cameraEnabled },
                        set: { model.snapshot.cameraEnabled = $0; model.actions.setCamera($0, s.cameraCenterStage) }
                    ))
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .disabled(!s.cameraConnected || !cameraIsNativeReady)
                }
                SettingsDivider()
                SettingsRow(symbol: "person.crop.rectangle", title: "Center Stage",
                            subtitle: "Automatically keeps you framed while moving.") {
                    Toggle("Center Stage", isOn: Binding(
                        get: { s.cameraCenterStage },
                        set: { model.snapshot.cameraCenterStage = $0; model.actions.setCamera(s.cameraEnabled, $0) }
                    ))
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .disabled(!s.cameraEnabled)
                }
                if let err = s.cameraError {
                    SettingsDivider()
                    Text(err).font(.system(size: 11.5)).foregroundStyle(.orange)
                }
            }

            SettingsCard(title: "WiredDisplay Camera Extension (Native)") {
                VStack(alignment: .leading, spacing: 10) {
                    let needsRelaunch = !cameraIsNativeReady && s.cameraExtensionEnabledInSystem
                    SettingsRow(symbol: "camera.aperture",
                                tint: cameraIsNativeReady ? .green : .orange,
                                title: "WiredDisplay Camera",
                                subtitle: cameraIsNativeReady
                                    ? "Active native macOS Camera Extension."
                                    : (needsRelaunch
                                        ? "Enabled in macOS. Relaunch WiredDisplayHost to reconnect to the updated camera extension."
                                        : (s.cameraExtensionStatus ?? "Install the built-in macOS Camera Extension so apps see “WiredDisplay Camera” natively."))) {
                        statusPill(
                            on: cameraIsNativeReady,
                            onLabel: "Active",
                            offLabel: needsRelaunch ? "Relaunch Needed" : "Not Installed"
                        )
                    }
                    HStack(spacing: 8) {
                        if needsRelaunch {
                            Button("Relaunch Host", action: model.actions.relaunchHost)
                                .buttonStyle(.borderedProminent)
                                .controlSize(.regular)
                        } else if !cameraIsNativeReady {
                            Button("Install Camera Extension", action: model.actions.installCameraExtension)
                                .buttonStyle(.borderedProminent)
                                .controlSize(.regular)
                                .disabled(!s.cameraExtensionBundled)
                        } else {
                            Button("Reinstall", action: model.actions.installCameraExtension)
                                .buttonStyle(.bordered)
                                .controlSize(.regular)
                                .disabled(!s.cameraExtensionBundled)
                        }
                        Button("Re-check", action: model.actions.recheckCameraExtension)
                            .buttonStyle(.bordered)
                            .controlSize(.regular)
                        Spacer()
                        if cameraIsNativeReady || s.cameraExtensionEnabledInSystem {
                            Button("Uninstall", role: .destructive, action: model.actions.uninstallCameraExtension)
                                .buttonStyle(.bordered)
                                .controlSize(.regular)
                        }
                    }
                    .padding(.leading, 40)
                }
            }
        }
    }

    // MARK: 6. Touch ID & Security

    private var securityPane: some View {
        VStack(alignment: .leading, spacing: 14) {
            SettingsCard(title: "iPad Touch ID & Face ID for macOS") {
                VStack(alignment: .leading, spacing: 10) {
                    SettingsRow(symbol: "touchid",
                                tint: s.touchID.status == .installed ? .green : (s.touchID.status == .notInstalled ? nil : .orange),
                                title: "Biometric Auth Module",
                                subtitle: touchIDStatusText + (s.pamEnrolledKeyFingerprint.map { " · Key \($0)" } ?? "")) {
                        statusPill(
                            on: s.touchID.status == .installed,
                            onLabel: "Active",
                            offLabel: s.touchID.status == .notInstalled ? "Not Installed" : "Needs Repair"
                        )
                        .fixedSize()
                    }
                    HStack(spacing: 8) {
                        if s.touchID.status != .installed {
                            Button(s.touchID.status == .notInstalled ? "Install…" : "Install / Repair…",
                                   action: model.actions.installTouchID)
                                .buttonStyle(.borderedProminent)
                                .controlSize(.regular)
                        } else {
                            Button("Reinstall…", action: model.actions.installTouchID)
                                .buttonStyle(.bordered)
                                .controlSize(.regular)
                        }
                        Button("Re-check", action: model.actions.recheckTouchIDHealth)
                            .buttonStyle(.bordered)
                            .controlSize(.regular)
                        Spacer()
                        if s.touchID.status != .notInstalled {
                            Button("Uninstall…", role: .destructive, action: model.actions.uninstallTouchID)
                                .buttonStyle(.bordered)
                                .controlSize(.regular)
                        }
                    }
                    .padding(.leading, 40)
                }
                if s.adminTouchIDPaused {
                    SettingsDivider()
                    SettingsRow(symbol: "pause.circle.fill", tint: .orange,
                                title: "Admin Prompts Temporarily Paused",
                                subtitle: "Paused briefly after repeated admin requests. Use your Mac password or wait a moment.") {
                        EmptyView()
                    }
                }
                if s.touchID.sudoModule || s.touchID.lockScreenPlugin { // B05b-08: only with Touch ID installed
                SettingsDivider()
                SettingsRow(symbol: "wifi", title: "Allow Approvals Over Encrypted Wi-Fi",
                            subtitle: s.pamAllowWiFi
                                ? "Works over both USB-C and encrypted local Wi-Fi."
                                : "Requires a USB-C cable for sudo, Lock Screen, and admin dialogs.") {
                    Toggle("Allow Approvals Over Encrypted Wi-Fi", isOn: Binding(
                        get: { s.pamAllowWiFi },
                        set: { model.snapshot.pamAllowWiFi = $0; model.actions.setPamAllowWiFi($0) }
                    ))
                    .labelsHidden()
                    .toggleStyle(.switch)
                }
                }
            }

            SettingsCard(title: "Privacy, Settings & Passwords Autofill (Opt-In)") {
                SettingsRow(symbol: "key.viewfinder", title: "Auto-Fill Apple Password Sheets",
                            subtitle: "Unlock Privacy & Security, Users & Groups, Apple Passwords, and Safari Passwords with iPad Touch ID.") {
                    Toggle("Auto-Fill Apple Password Sheets", isOn: Binding(
                        get: { s.localAuthAutofillEnabled },
                        set: { model.snapshot.localAuthAutofillEnabled = $0; model.actions.setLocalAuthAutofill($0) }
                    ))
                    .labelsHidden()
                    .toggleStyle(.switch)
                }
                if s.localAuthAutofillEnabled {
                    if s.localAuthAutofillStatus == .passwordExpired {
                        SettingsDivider()
                        SettingsRow(symbol: "exclamationmark.triangle.fill", tint: .orange,
                                    title: "Autofill Paused — Mac Password Changed",
                                    subtitle: "Your stored password no longer matches macOS. Update it to resume autofill.") {
                            Button("Update Password…", action: model.actions.setLocalAuthPassword)
                                .buttonStyle(.borderedProminent)
                                .controlSize(.regular)
                        }
                    } else if s.localAuthAutofillStatus == .needsAccessibility {
                        SettingsDivider()
                        SettingsRow(symbol: "hand.raised.fill", tint: .orange,
                                    title: "Accessibility Permission Required",
                                    subtitle: "Grant Accessibility permission so WiredDisplay can detect Apple password sheets.") {
                            Button("Open Accessibility…", action: model.actions.openAccessibility)
                                .buttonStyle(.borderedProminent)
                                .controlSize(.regular)
                        }
                    }
                    SettingsDivider()
                    SettingsRow(symbol: "lock", title: "Stored Mac Password",
                                subtitle: s.localAuthHasPassword
                                    ? (s.localAuthAutofillStatus == .passwordExpired ? "Outdated — update your Mac password." : "Saved in Keychain (gated by live iPad Secure Enclave).")
                                    : "Not set yet.") {
                        HStack(spacing: 8) {
                            Button(s.localAuthHasPassword ? "Update…" : "Set Password…", action: model.actions.setLocalAuthPassword)
                                .buttonStyle(.bordered)
                                .controlSize(.regular)
                            if s.localAuthHasPassword {
                                Button("Clear", role: .destructive, action: model.actions.clearLocalAuthPassword)
                                    .buttonStyle(.bordered)
                                    .controlSize(.regular)
                            }
                        }
                    }
                }
            }

            SettingsCard(title: "Touch ID SSH Agent") {
                SettingsRow(symbol: "terminal", title: "Enable Touch ID SSH Agent",
                            subtitle: "Approve ssh, git push, and git commit -S directly on your iPad.") {
                    Toggle("Enable Touch ID SSH Agent", isOn: Binding(
                        get: { s.sshAgentEnabled },
                        set: { model.snapshot.sshAgentEnabled = $0; model.actions.setSSHAgent($0) }
                    ))
                    .labelsHidden()
                    .toggleStyle(.switch)
                }
                if s.sshAgentEnabled {
                    SettingsDivider()
                    VStack(alignment: .leading, spacing: 10) {
                        SettingsRow(symbol: "doc.on.doc",
                                    tint: s.sshAgentListening ? .green : .orange,
                                    title: "SSH Credentials",
                                    subtitle: (s.sshAgentListening ? "Agent listening" : "Agent starting…")
                                        + (s.sshAgentFingerprint.map { " · \($0)" } ?? "")) {
                            statusPill(on: s.sshAgentListening, onLabel: "Listening", offLabel: "Stopped")
                        }
                        HStack(spacing: 8) {
                            Button(copiedSSHKey ? "Copied Key" : "Copy Public Key") {
                                model.actions.copySSHPublicKey()
                                copiedSSHKey = true
                                DispatchQueue.main.asyncAfter(deadline: .now() + 2) { copiedSSHKey = false }
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.regular)
                            Button(copiedSSHSock ? "Copied Sock" : "Copy SSH_AUTH_SOCK") {
                                model.actions.copySSHAuthSock()
                                copiedSSHSock = true
                                DispatchQueue.main.asyncAfter(deadline: .now() + 2) { copiedSSHSock = false }
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.regular)
                        }
                        .padding(.leading, 40)
                    }
                }
            }
        }
    }

    private var touchIDStatusText: String {
        switch s.touchID.status {
        case .installed: return "Installed & active"
        case .notInstalled: return "Not installed"
        case .partial: return "Needs repair"
        case .keyChanged: return "iPad key changed"
        }
    }

    // MARK: 7. Files

    private var filesPane: some View {
        VStack(alignment: .leading, spacing: 14) {
            SettingsCard(title: "Quick File Transfer") {
                SettingsRow(symbol: "paperplane", title: "Send File to iPad",
                            subtitle: s.fileTransferStatus ?? "Transfer files directly over the encrypted USB-C or local Wi-Fi link.") {
                    HStack(spacing: 8) {
                        Button("Send File…", action: model.actions.sendFileToiPad)
                            .buttonStyle(.borderedProminent)
                            .disabled(s.connectionVisual != .connected)
                        Button("Downloads", action: model.actions.openDownloadsFolder)
                            .buttonStyle(.bordered)
                    }
                }
                if let progress = s.fileTransferProgress {
                    ProgressView(value: progress)
                }
                if let url = s.lastReceivedFileURL {
                    SettingsDivider()
                    SettingsRow(symbol: "doc", title: url.lastPathComponent, subtitle: "Last received file from iPad") {
                        Button("Reveal in Finder") { model.actions.revealReceivedFile(url) }
                            .buttonStyle(.bordered)
                            .controlSize(.regular)
                    }
                }
            }
        }
    }

    // MARK: 8. General

    private var generalPane: some View {
        VStack(alignment: .leading, spacing: 14) {
            SettingsCard(title: "Startup & Power") {
                SettingsRow(symbol: "macwindow.on.rectangle",
                            tint: s.loginNeedsApproval ? .orange : nil,
                            title: "Launch at Login",
                            subtitle: s.loginNeedsApproval
                                ? "Needs approval in System Settings › General › Login Items & Extensions."
                                : "Opens automatically in the menu bar every time you turn on your Mac.") {
                    Toggle("Launch at Login", isOn: Binding(
                        get: { s.openAtLogin },
                        set: { model.snapshot.openAtLogin = $0; model.actions.setOpenAtLogin($0) }
                    ))
                    .labelsHidden()
                    .toggleStyle(.switch)
                }
                SettingsDivider()
                SettingsRow(symbol: "sun.horizon", title: "Keep Display Awake While Streaming",
                            subtitle: "Prevents your Mac screen from dimming during an active session.") {
                    Toggle("Keep Display Awake While Streaming", isOn: Binding(
                        get: { s.keepDisplayAwake },
                        set: { model.snapshot.keepDisplayAwake = $0; model.actions.setKeepDisplayAwake($0) }
                    ))
                    .labelsHidden()
                    .toggleStyle(.switch)
                }
                SettingsDivider()
                SettingsRow(symbol: "moon.zzz", title: "Keep Mac Awake While Streaming",
                            subtitle: "Prevents idle sleep while your iPad is connected.") {
                    Toggle("Keep Mac Awake While Streaming", isOn: Binding(
                        get: { s.keepMacAwake },
                        set: { model.snapshot.keepMacAwake = $0; model.actions.setKeepMacAwake($0) }
                    ))
                    .labelsHidden()
                    .toggleStyle(.switch)
                }
            }

            SettingsCard(title: "Connection & Paired Devices") {
                VStack(alignment: .leading, spacing: 10) {
                    SettingsRow(symbol: "cable.connector", title: "Transport Mode",
                                subtitle: "Choose how WiredDisplay connects your Mac and iPad.") {
                        EmptyView()
                    }
                    TransportModeVisualPicker(selection: Binding(
                        get: { s.transportMode },
                        set: { model.snapshot.transportMode = $0; model.actions.setTransportMode($0) }
                    ))
                }
                if s.transportMode.allowsWiFi {
                    SettingsDivider()
                    SettingsRow(symbol: "wifi.circle", title: "Auto-upgrade to Direct Wi-Fi",
                                subtitle: "Switch from router Wi-Fi to peer-to-peer AWDL when available. Turn off on stable 5/6 GHz routers if AWDL causes drops.") {
                        Toggle("Auto-upgrade to Direct Wi-Fi", isOn: Binding(
                            get: { s.autoUpgradeDirectWiFi },
                            set: { model.snapshot.autoUpgradeDirectWiFi = $0; model.actions.setAutoUpgradeDirectWiFi($0) }
                        ))
                        .labelsHidden()
                        .toggleStyle(.switch)
                    }
                }
                if let code = s.connectionCode {
                    SettingsDivider()
                    SettingsRow(symbol: "lock.shield", title: "Security Code (SAS)",
                                subtitle: "Verify this code matches the iPad when pairing.") {
                        Text(code).font(.system(size: 13, weight: .semibold).monospaced())
                    }
                }
                SettingsDivider()
                if s.paired.isEmpty {
                    SettingsRow(symbol: "ipad.landscape", title: "Paired Devices",
                                subtitle: "No paired devices yet. Plug in an iPad over USB-C to pair.") { EmptyView() }
                } else {
                    ForEach(s.paired) { device in
                        SettingsRow(symbol: "ipad.landscape", title: device.name, subtitle: device.detail) {
                            Button("Forget…", role: .destructive) { model.actions.forgetPeer(device.fingerprint) }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                                .disabled(device.fingerprint.isEmpty)
                        }
                    }
                    HStack {
                        Spacer()
                        Button("Forget All Paired Devices…", role: .destructive, action: model.actions.forgetPaired)
                            .buttonStyle(.bordered)
                            .controlSize(.regular)
                    }
                }
            }

            SettingsCard(title: "Application") {
                SettingsRow(symbol: "power", tint: .red, title: "WiredDisplay Host",
                            subtitle: "Quit the menu bar host and end any active display session.") {
                    Button("Quit WiredDisplay", role: .destructive, action: model.actions.quit)
                        .buttonStyle(.bordered)
                        .controlSize(.regular)
                }
            }
        }
    }

    // MARK: 9. About

    private var aboutPane: some View {
        VStack(alignment: .leading, spacing: 16) {
            SettingsCard {
                VStack(spacing: 12) {
                    Image(nsImage: NSApp?.applicationIconImage ?? PanelVisuals.statusIcon(for: .connected))
                        .resizable()
                        .interpolation(.high)
                        .frame(width: 68, height: 68)
                        .clipShape(RoundedRectangle(cornerRadius: 15, style: .continuous))

                    VStack(spacing: 3) {
                        Text("WiredDisplay")
                            .font(.system(size: 18, weight: .bold))
                        Text("Version \(s.version)")
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                    }

                    Text("Turn your iPad into a fast USB-C or encrypted Wi-Fi Retina display for your Mac.")
                        .font(.system(size: 12.5))
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: 420)
                        .padding(.top, 2)

                    HStack(spacing: 12) {
                        Button("Setup Assistant", action: model.actions.openSetupAssistant)
                            .buttonStyle(.bordered)
                            .controlSize(.regular)
                        Button("View on GitHub") {
                            if let url = URL(string: "https://github.com/sibawono/WiredDisplay") {
                                NSWorkspace.shared.open(url)
                            }
                        }
                        .buttonStyle(.plain)
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(Color.accentColor)
                        .padding(.horizontal, 4)
                    }
                    .padding(.top, 4)

                    Text("© 2026 WiredDisplay · GPL-3.0")
                        .font(.system(size: 11))
                        .foregroundStyle(.tertiary)
                        .padding(.top, 2)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 10)
            }

            VStack(alignment: .leading, spacing: 6) {
                SettingsCard(title: "Updates") {
                    switch s.updateState {
                    case .available(let release):
                        VStack(alignment: .leading, spacing: 10) {
                            SettingsRow(symbol: "arrow.down.circle.fill", tint: .accentColor,
                                        title: "WiredDisplay \(release.version) is available",
                                        subtitle: "Ready to install. You have \(s.version).") {
                                EmptyView()
                            }
                            HStack(spacing: 8) {
                                if release.dmgURL != nil {
                                    Button("Download & Install", action: model.actions.installUpdate)
                                        .buttonStyle(.borderedProminent)
                                        .controlSize(.regular)
                                } else {
                                    Button("Download…", action: model.actions.openUpdate)
                                        .buttonStyle(.borderedProminent)
                                        .controlSize(.regular)
                                }
                                Button("Skip", action: model.actions.skipUpdate)
                                    .buttonStyle(.bordered)
                                    .controlSize(.regular)
                            }
                            .padding(.leading, 40)
                        }
                        SettingsDivider()
                    case .downloading(let release, let progress):
                        VStack(alignment: .leading, spacing: 8) {
                            SettingsRow(symbol: "arrow.down.circle", tint: .accentColor,
                                        title: "Downloading WiredDisplay \(release.version)…",
                                        subtitle: "\(Int(progress * 100))% downloaded") {
                                Button("Cancel", action: model.actions.cancelUpdate)
                                    .buttonStyle(.bordered)
                                    .controlSize(.small)
                            }
                            ProgressView(value: progress)
                                .padding(.leading, 40)
                        }
                        SettingsDivider()
                    case .installing(let release, let status):
                        SettingsRow(symbol: "arrow.triangle.2.circlepath.circle", tint: .accentColor,
                                    title: "Updating to WiredDisplay \(release.version)",
                                    subtitle: status) {
                            ProgressView().controlSize(.small)
                        }
                        SettingsDivider()
                    default:
                        EmptyView()
                    }

                    HStack {
                        Text("Check for updates automatically")
                            .font(.system(size: 13, weight: .medium))
                        Spacer()
                        Toggle("Check for updates automatically", isOn: Binding(
                            get: { s.updateCheckEnabled },
                            set: { model.snapshot.updateCheckEnabled = $0; model.actions.setUpdateCheck($0) }
                        ))
                        .labelsHidden()
                        .toggleStyle(.switch)
                    }
                    .padding(.vertical, 2)

                    Divider().opacity(0.55)

                    VStack(alignment: .leading, spacing: 10) {
                        HStack(spacing: 8) {
                            switch s.updateState {
                            case .checking:
                                ProgressView().controlSize(.small)
                                Text("Checking GitHub for updates…")
                                    .font(.system(size: 13))
                                    .foregroundStyle(.secondary)
                            case .upToDate:
                                Image(systemName: "checkmark.circle.fill")
                                    .font(.system(size: 14))
                                    .foregroundStyle(.green)
                                Text("You're on the latest version.")
                                    .font(.system(size: 13))
                            case .available(let release):
                                Image(systemName: "arrow.down.circle.fill")
                                    .font(.system(size: 14))
                                    .foregroundStyle(Color.accentColor)
                                Text("Version \(release.version) is ready to install.")
                                    .font(.system(size: 13))
                            case .downloading(_, let progress):
                                ProgressView().controlSize(.small)
                                Text("Downloading update (\(Int(progress * 100))%)…")
                                    .font(.system(size: 13))
                                    .foregroundStyle(.secondary)
                            case .installing(_, let status):
                                ProgressView().controlSize(.small)
                                Text(status)
                                    .font(.system(size: 13))
                                    .foregroundStyle(.secondary)
                            case .failed(let reason):
                                Image(systemName: "exclamationmark.triangle.fill")
                                    .font(.system(size: 14))
                                    .foregroundStyle(.orange)
                                Text(reason)
                                    .font(.system(size: 13))
                                    .foregroundStyle(.secondary)
                            case .idle:
                                Image(systemName: "clock")
                                    .font(.system(size: 14))
                                    .foregroundStyle(.secondary)
                                Text(s.updateCanCheck ? "Not checked yet." : "Development builds are not checked.")
                                    .font(.system(size: 13))
                                    .foregroundStyle(.secondary)
                            }
                        }

                        if case .available = s.updateState {
                            EmptyView()
                        } else {
                            HStack(spacing: 8) {
                                Button("Check now", action: model.actions.checkForUpdates)
                                    .buttonStyle(.bordered)
                                    .controlSize(.regular)
                                    .disabled(!s.updateCanCheck || isUpdateBusy(s.updateState))
                                if case .failed = s.updateState {
                                    Button("Open Releases…", action: model.actions.openUpdate)
                                        .buttonStyle(.bordered)
                                        .controlSize(.regular)
                                }
                            }
                        }
                    }
                    .padding(.vertical, 2)
                }

                if let last = s.updateLastCheck {
                    Text("Last checked: \(last.formatted(date: .numeric, time: .shortened))")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.tertiary)
                        .padding(.leading, 4)
                }
            }
        }
    }

    // MARK: 10. What's New

    private var whatsNewPane: some View {
        VStack(alignment: .leading, spacing: 14) {
            SettingsCard(title: "Version \(s.version)") {
                ForEach(Array(Self.whatsNewItems.enumerated()), id: \.element.id) { index, item in
                    if index > 0 { SettingsDivider() }
                    SettingsRow(symbol: item.symbol, title: item.title, subtitle: item.detail) {
                        EmptyView()
                    }
                }
            }

            SettingsCard {
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("iPad App & Full Changelog")
                            .font(.system(size: 13, weight: .medium))
                        Text("iPad updates are delivered through TestFlight.")
                            .font(.system(size: 11.5))
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("iPad TestFlight") {
                        if let url = URL(string: "https://testflight.apple.com/join/Jv2ZT4GU") {
                            NSWorkspace.shared.open(url)
                        }
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.regular)
                    Button("Release Notes…", action: model.actions.openUpdate)
                        .buttonStyle(.bordered)
                        .controlSize(.regular)
                }
            }
        }
    }

    private struct WhatsNewItem: Identifiable {
        let id: String
        let symbol: String
        let title: String
        let detail: String
    }

    /// Keep in sync with `WhatsNewSheet` in iPad `ClientUI.swift` on every release.
    private static let whatsNewItems: [WhatsNewItem] = [
        WhatsNewItem(
            id: "display",
            symbol: "rectangle.on.rectangle",
            title: "Arrange or Mirror Your Display",
            detail: "In Display settings on your Mac, drag the iPad to match your desk or turn on Mirror Main Display."
        ),
        WhatsNewItem(
            id: "motion",
            symbol: "sparkles.rectangle.stack",
            title: "Smoother Motion",
            detail: "Scrolling is smoother over USB-C at 60 Hz. The iPad clears the previous picture when you disconnect."
        ),
        WhatsNewItem(
            id: "audio",
            symbol: "speaker.wave.2",
            title: "Position Your Speakers",
            detail: "When you use both speakers, move the iPad in Audio settings to match where it sits on your desk."
        ),
        WhatsNewItem(
            id: "privacy",
            symbol: "checkmark.shield",
            title: "More Private Connections",
            detail: "Your iPad uses a changing identifier for Wi-Fi discovery. Your Mac marks files received from the iPad as downloads."
        )
    ]

    // MARK: Helpers

    private func isUpdateBusy(_ state: UpdateChecker.State) -> Bool {
        switch state {
        case .checking, .downloading, .installing: return true
        default: return false
        }
    }

    private func statusPill(on: Bool, onLabel: String, offLabel: String) -> some View {
        HStack(spacing: 5) {
            Circle().fill(on ? Color.green : Color.secondary.opacity(0.45)).frame(width: 7, height: 7)
            Text(on ? onLabel : offLabel)
                .fontWeight(.medium)
                .lineLimit(1)
        }
        .font(.system(size: 11.5))
        .padding(.horizontal, 9)
        .padding(.vertical, 3.5)
        .background(Capsule().fill(on ? Color.green.opacity(0.14) : Color.primary.opacity(0.06)))
        .fixedSize()
    }
}

/// Visual 4-card Display Space selector modeled after macOS System Settings › Displays
/// and Vorssaint's Appearance cards: each tile previews the relative UI scale on the iPad
/// with smooth spring & hover animations (respects Reduce Motion).
/// Interactive macOS-style Display Arrangement canvas: drag the iPad smoothly
/// around all four edges of the Mac display with live flush snapping and center detent.
private struct DisplayArrangementView: View {
    let placement: DisplayPlacement
    let mainSize: CGSize
    let virtualSize: CGSize
    let isMirroring: Bool
    let onChange: (DisplayPlacement) -> Void

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var dragPlacement: DisplayPlacement?
    @State private var dragStartOrigin: CGPoint?
    @State private var lockedOriginOffset: CGPoint?

    private var activePlacement: DisplayPlacement {
        dragPlacement ?? placement
    }

    private var mainBounds: CGRect {
        CGRect(origin: .zero, size: CGSize(width: max(640, mainSize.width), height: max(480, mainSize.height)))
    }

    private var safeVirtualSize: CGSize {
        CGSize(width: max(480, virtualSize.width), height: max(360, virtualSize.height))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Display Arrangement")
                        .font(.system(size: 13, weight: .medium))
                    Text(isMirroring
                         ? "iPad is mirroring your main Mac display."
                         : "Drag the iPad around your Mac to set where the cursor crosses.")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 8)
                if !isMirroring && !activePlacement.isCentered {
                    Button("Center") {
                        let centered = DisplayPlacement.centered(activePlacement.edge)
                        dragPlacement = nil
                        onChange(centered)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
                Text(isMirroring ? "Mirroring" : activePlacement.edge.title)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(
                        Capsule()
                            .fill(Color.primary.opacity(colorScheme == .dark ? 0.10 : 0.06))
                    )
            }

            GeometryReader { geo in
                let pad: CGFloat = 16
                let availW = max(160, geo.size.width - pad * 2)
                let availH = max(140, geo.size.height - pad * 2)
                // Single consistent worst-case scale so horizontal and vertical drags never
                // overflow the canvas or jump in scale when crossing corners.
                let spanW = (mainBounds.width + safeVirtualSize.width) * 1.08
                let spanH = (mainBounds.height + safeVirtualSize.height) * 1.08
                let scale = min(availW / spanW, availH / spanH)

                let mainW = mainBounds.width * scale
                let mainH = mainBounds.height * scale
                let virtW = isMirroring ? mainW * 0.78 : safeVirtualSize.width * scale
                let virtH = isMirroring ? mainH * 0.78 : safeVirtualSize.height * scale

                let virtOriginCG = activePlacement.origin(for: safeVirtualSize, relativeTo: mainBounds)
                let virtRectCG = CGRect(origin: virtOriginCG, size: safeVirtualSize)
                let combinedCG = isMirroring ? mainBounds : mainBounds.union(virtRectCG)

                // Center the combined arrangement cleanly inside the canvas; lock offset during drag
                // so the Mac tile stays stationary under the pointer while crossing edges.
                let canvasCenterX = geo.size.width / 2
                let canvasCenterY = geo.size.height / 2
                let computedOffset = CGPoint(
                    x: canvasCenterX - combinedCG.midX * scale,
                    y: canvasCenterY - combinedCG.midY * scale
                )
                let originOffset = lockedOriginOffset ?? computedOffset

                let mainCenter = CGPoint(
                    x: originOffset.x + mainBounds.midX * scale,
                    y: originOffset.y + mainBounds.midY * scale
                )
                // In mirror mode, offset the smaller iPad tile slightly so both Mac (with menu bar)
                // and iPad remain clearly recognizable as a mirrored stack.
                let virtCenter: CGPoint = isMirroring
                    ? CGPoint(x: mainCenter.x + 12, y: mainCenter.y + 12)
                    : CGPoint(
                        x: originOffset.x + virtRectCG.midX * scale,
                        y: originOffset.y + virtRectCG.midY * scale
                    )

                ZStack {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(Color.primary.opacity(colorScheme == .dark ? 0.05 : 0.035))
                        .overlay(
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .strokeBorder(Color.primary.opacity(colorScheme == .dark ? 0.12 : 0.08), lineWidth: 1)
                        )

                    // Subtle center alignment guide while dragging near center
                    if dragPlacement != nil && activePlacement.isCentered && !isMirroring {
                        if activePlacement.edge == .left || activePlacement.edge == .right {
                            Path { p in
                                p.move(to: CGPoint(x: pad, y: mainCenter.y))
                                p.addLine(to: CGPoint(x: geo.size.width - pad, y: mainCenter.y))
                            }
                            .stroke(Color.accentColor.opacity(0.45), style: StrokeStyle(lineWidth: 1, dash: [4, 4]))
                        } else {
                            Path { p in
                                p.move(to: CGPoint(x: mainCenter.x, y: pad))
                                p.addLine(to: CGPoint(x: mainCenter.x, y: geo.size.height - pad))
                            }
                            .stroke(Color.accentColor.opacity(0.45), style: StrokeStyle(lineWidth: 1, dash: [4, 4]))
                        }
                    }

                    // Main Mac display tile (with top menu bar strip)
                    displayTile(
                        width: mainW,
                        height: mainH,
                        label: "Mac",
                        isMain: true,
                        isSelected: false
                    )
                    .position(mainCenter)
                    .zIndex(isMirroring ? 0 : 1)

                    // Draggable iPad display tile
                    displayTile(
                        width: virtW,
                        height: virtH,
                        label: "iPad",
                        isMain: false,
                        isSelected: dragPlacement != nil || isMirroring
                    )
                    .position(virtCenter)
                    .zIndex(2)
                    .gesture(
                        DragGesture(minimumDistance: 2, coordinateSpace: .named("arrangementCanvas"))
                            .onChanged { value in
                                guard !isMirroring, scale > 0 else { return }
                                if dragStartOrigin == nil {
                                    dragStartOrigin = placement.origin(for: safeVirtualSize, relativeTo: mainBounds)
                                    lockedOriginOffset = computedOffset
                                }
                                let start = dragStartOrigin ?? .zero
                                let proposed = CGPoint(
                                    x: start.x + value.translation.width / scale,
                                    y: start.y + value.translation.height / scale
                                )
                                dragPlacement = DisplayPlacement.snap(
                                    proposedOrigin: proposed,
                                    displaySize: safeVirtualSize,
                                    relativeTo: mainBounds
                                )
                            }
                            .onEnded { _ in
                                defer {
                                    dragStartOrigin = nil
                                    dragPlacement = nil
                                    lockedOriginOffset = nil
                                }
                                guard !isMirroring, let final = dragPlacement else { return }
                                onChange(final)
                            }
                    )
                    .animation(reduceMotion || dragPlacement != nil ? nil : .spring(response: 0.24, dampingFraction: 0.85), value: activePlacement)
                    .animation(reduceMotion ? nil : .spring(response: 0.24, dampingFraction: 0.85), value: isMirroring)
                }
                .coordinateSpace(name: "arrangementCanvas")
            }
            .frame(height: 236)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Display Arrangement")
            .accessibilityValue(isMirroring
                                ? "Mirroring Main Display"
                                : "iPad \(activePlacement.edge.title) of Mac, \(activePlacement.isCentered ? "centered" : "\(Int((activePlacement.alignment * 100).rounded())) percent along edge")")
            .accessibilityHint("Drag to move the iPad around your Mac, or adjust to cycle edges.")
            .accessibilityAdjustableAction { direction in
                guard !isMirroring else { return }
                let all = DisplayPosition.allCases
                guard let idx = all.firstIndex(of: activePlacement.edge) else { return }
                let nextIdx = direction == .increment ? (idx + 1) % all.count : (idx + all.count - 1) % all.count
                onChange(.centered(all[nextIdx]))
            }
        }
        .padding(.vertical, 4)
    }

    private func displayTile(width: CGFloat, height: CGFloat, label: String, isMain: Bool, isSelected: Bool) -> some View {
        let radius: CGFloat = isMain ? 7 : 6
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        return ZStack(alignment: .top) {
            // Crisp macOS-style coastal sunset/horizon wallpaper gradient
            LinearGradient(
                colors: isMain
                    ? [
                        Color(red: 0.27, green: 0.43, blue: 0.67),
                        Color(red: 0.78, green: 0.54, blue: 0.42),
                        Color(red: 0.24, green: 0.30, blue: 0.42)
                    ]
                    : [
                        Color(red: 0.24, green: 0.41, blue: 0.66),
                        Color(red: 0.72, green: 0.50, blue: 0.40),
                        Color(red: 0.22, green: 0.28, blue: 0.40)
                    ],
                startPoint: .top,
                endPoint: .bottom
            )

            // Top menu bar strip on the main Mac display (macOS System Settings cue)
            if isMain {
                Rectangle()
                    .fill(Color.white.opacity(0.76))
                    .frame(height: max(5, min(9, height * 0.08)))
            }

            VStack {
                Spacer()
                Text(label)
                    .font(.system(size: isMain ? 11 : 10, weight: .semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Capsule().fill(Color.black.opacity(0.36)))
                    .padding(.bottom, 6)
            }
        }
        .frame(width: width, height: height)
        .clipShape(shape)
        .overlay(
            shape.strokeBorder(
                isSelected ? Color.accentColor : Color.white.opacity(colorScheme == .dark ? 0.28 : 0.65),
                lineWidth: isSelected ? 2 : 1
            )
        )
        .shadow(color: Color.black.opacity(isSelected ? 0.24 : 0.14), radius: isSelected ? 8 : 5, y: 2)
    }
}

private struct DisplaySpaceVisualPicker: View {
    @Binding var selection: VirtualDisplayController.Space
    var isEnabled: Bool
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hovered: VirtualDisplayController.Space?
    @State private var pulse = false

    private func playPulse() {
        guard !reduceMotion else { return }
        withAnimation(.easeInOut(duration: 0.9).repeatCount(3, autoreverses: true)) { pulse.toggle() }
    }

    private struct Spec {
        let space: VirtualDisplayController.Space
        let caption: String
        let windowScale: CGFloat
        let lineCount: Int
        let symbol: String
        let headline: String
        let description: String
    }

    private static let specs: [Spec] = [
        Spec(space: .largest, caption: "Largest Text", windowScale: 0.94, lineCount: 2,
             symbol: "textformat.size",
             headline: "Largest Text · Maximum legibility",
             description: "Enlarges macOS text and controls (~0.75×) for effortless reading on compact iPads, while encoding fewer pixels for lower latency."),
        Spec(space: .larger, caption: "Larger Text", windowScale: 0.84, lineCount: 2,
             symbol: "textformat.size.larger",
             headline: "Larger Text · Easier to read",
             description: "Scales macOS text and controls larger (~0.86×), aligning 1:1 with physical pixels when iPadOS Display Zoom is set to More Space."),
        Spec(space: .native, caption: "Default", windowScale: 0.72, lineCount: 3,
             symbol: "sparkles.rectangle.stack",
             headline: "Default · Native 1:1 Retina",
             description: "Matches your iPad’s native Retina pixel density 1:1 for the sharpest possible text, icons, and fine UI details."),
        Spec(space: .more, caption: "More Space", windowScale: 0.60, lineCount: 4,
             symbol: "rectangle.split.2x1",
             headline: "More Space · Expanded workspace",
             description: "Fits more windows, toolbars, and timelines on screen using area-filtered downscaling so smaller text remains crisp."),
        Spec(space: .most, caption: "Most Space", windowScale: 0.50, lineCount: 5,
             symbol: "square.grid.2x2",
             headline: "Most Space · Maximum desktop area",
             description: "Provides the largest virtual desktop area for side-by-side windows, wide timelines, and multi-pane coding layouts."),
    ]

    private var selectedSpec: Spec {
        Self.specs.first(where: { $0.space == selection }) ?? Self.specs[2]
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                ForEach(Self.specs, id: \.space) { spec in
                    let isSelected = selection == spec.space
                    let isHovered = hovered == spec.space
                    let active = isSelected || isHovered
                    Button {
                        withAnimation(reduceMotion ? nil : .spring(response: 0.30, dampingFraction: 0.76)) {
                            selection = spec.space
                        }
                    } label: {
                        VStack(spacing: 7) {
                            ZStack {
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .fill(
                                        LinearGradient(
                                            colors: colorScheme == .dark
                                                ? [Color(red: 0.16, green: 0.21, blue: 0.30), Color(red: 0.11, green: 0.14, blue: 0.20)]
                                                : [Color(red: 0.82, green: 0.89, blue: 0.98), Color(red: 0.91, green: 0.94, blue: 0.99)],
                                            startPoint: .topLeading,
                                            endPoint: .bottomTrailing
                                        )
                                    )

                                VStack(spacing: 0) {
                                    Rectangle()
                                        .fill(Color.primary.opacity(colorScheme == .dark ? 0.24 : 0.12))
                                        .frame(height: 6)

                                    Spacer(minLength: 4)

                                    // Scaled mini macOS window with gentle live scale & cursor pulse on selected/hovered card
                                    VStack(alignment: .leading, spacing: max(2.2, 4.2 * spec.windowScale)) {
                                        HStack(spacing: 2.5) {
                                            Circle().fill(Color.red.opacity(0.85)).frame(width: 4, height: 4)
                                            Circle().fill(Color.yellow.opacity(0.85)).frame(width: 4, height: 4)
                                            Circle().fill(Color.green.opacity(0.85)).frame(width: 4, height: 4)
                                            Spacer()
                                        }
                                        ForEach(0..<spec.lineCount, id: \.self) { idx in
                                            let baseW = idx == 0 ? 28 * spec.windowScale : (idx.isMultiple(of: 2) ? 42 * spec.windowScale : 34 * spec.windowScale)
                                            let animW = (!reduceMotion && active && idx == spec.lineCount - 1) ? (pulse ? baseW : baseW * 0.65) : baseW
                                            RoundedRectangle(cornerRadius: 1.5, style: .continuous)
                                                .fill(idx == 0 && isSelected ? Color.accentColor.opacity(0.65) : Color.primary.opacity(idx == 0 ? 0.36 : 0.18))
                                                .frame(width: animW, height: max(2.2, 4.6 * spec.windowScale))
                                        }
                                    }
                                    .padding(5)
                                    .frame(width: 60 * spec.windowScale, alignment: .leading)
                                    .background(
                                        RoundedRectangle(cornerRadius: 5, style: .continuous)
                                            .fill(colorScheme == .dark ? Color(nsColor: .windowBackgroundColor) : Color.white)
                                            .shadow(color: .black.opacity(active ? 0.20 : 0.12), radius: active ? 4 : 2, y: active ? 2 : 1)
                                    )
                                    .scaleEffect(!reduceMotion && active ? 1.04 : 1.0)
                                    .offset(y: !reduceMotion && active ? -1 : 0)

                                    Spacer(minLength: 4)

                                    Capsule(style: .continuous)
                                        .fill(Color.primary.opacity(colorScheme == .dark ? 0.28 : 0.16))
                                        .frame(width: 36 * spec.windowScale + 14, height: 4)
                                        .padding(.bottom, 4)
                                }
                            }
                            .frame(height: 80)
                            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .strokeBorder(
                                        isSelected ? Color.accentColor : Color.primary.opacity(isHovered ? 0.28 : 0.14),
                                        lineWidth: isSelected ? 2 : 1
                                    )
                            )

                            Text(spec.space.title)
                                .font(.system(size: 11.5, weight: isSelected ? .semibold : .regular))
                                .lineLimit(1)
                                .minimumScaleFactor(0.85)
                                .foregroundStyle(isSelected ? Color.accentColor : .primary)
                        }
                        .padding(6)
                        .frame(maxWidth: .infinity)
                        .background(
                            RoundedRectangle(cornerRadius: 11, style: .continuous)
                                .fill(isSelected ? Color.accentColor.opacity(0.08) : (isHovered ? Color.primary.opacity(0.04) : Color.clear))
                        )
                        .contentShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
                    }
                    .buttonStyle(.plain)
                    .onHover { over in
                        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.18)) {
                            hovered = over ? spec.space : (hovered == spec.space ? nil : hovered)
                        }
                    }
                    .disabled(!isEnabled)
                    .opacity(isEnabled ? 1 : 0.5)
                }
            }

            SettingsSelectionSummaryBox(
                symbol: selectedSpec.symbol,
                headline: selectedSpec.headline,
                description: selectedSpec.description
            )
            .id(selection)
        }
        // A short pulse when shown or changed, not a loop that redraws (and, on the
        // iPad display, is captured and encoded) for as long as the pane is open (B05b-07).
        .onAppear { playPulse() }
        .onChange(of: selection) { _, _ in playPulse() }
    }
}

/// Visual 3-card Quality Preset selector (`Balanced`, `Pro`, `Ultra`) with smooth live preview
/// animations showing hybrid motion, high-refresh fluid motion, and 4:4:4 RGB subpixel clarity.
private struct QualityPresetVisualPicker: View {
    @Binding var selection: QualityPreset
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hovered: QualityPreset?
    @State private var animateWave = false

    private func playWave() {
        guard !reduceMotion else { return }
        withAnimation(.easeInOut(duration: 0.75).repeatCount(3, autoreverses: true)) { animateWave.toggle() }
    }

    private func subtitle(for preset: QualityPreset) -> String {
        switch preset {
        case .balanced: return "Hybrid · 10-bit"
        case .pro: return "4:2:0 · 10-bit"
        case .ultra: return "4:4:4 · 10-bit"
        }
    }

    private func symbol(for preset: QualityPreset) -> String {
        switch preset {
        case .balanced: return "dial.medium"
        case .pro: return "bolt.fill"
        case .ultra: return "sparkles"
        }
    }

    private func headline(for preset: QualityPreset) -> String {
        switch preset {
        case .balanced: return "Balanced · Hybrid 4:2:0 + 4:4:4 (Recommended)"
        case .pro: return "Pro · Lowest Latency & 120 Hz Fast Motion"
        case .ultra: return "Ultra · Full 4:4:4 RGB Chroma Every Frame"
        }
    }

    private func detail(for preset: QualityPreset) -> String {
        switch preset {
        case .balanced:
            return "Uses fast 10-bit 4:2:0 while scrolling or playing video, then automatically sharpens to crisp 4:4:4 text when the screen settles. Best all-round preset for everyday work."
        case .pro:
            return "Runs the lowest-latency 10-bit 4:2:0 pipeline to maximize frame rate (up to 120 Hz on ProMotion iPad Pro) with smooth motion. Ideal for video playback, timelines, and fast movement."
        case .ultra:
            return "Encodes full 10-bit 4:4:4 chroma on every frame with zero color subsampling, keeping small colored text, code syntax, and thin UI hairlines razor sharp. Uses more GPU & bandwidth."
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                ForEach(QualityPreset.allCases, id: \.self) { preset in
                    let isSelected = selection == preset
                    let isHovered = hovered == preset
                    let active = isSelected || isHovered
                    Button {
                        withAnimation(reduceMotion ? nil : .spring(response: 0.30, dampingFraction: 0.76)) {
                            selection = preset
                        }
                    } label: {
                        VStack(spacing: 7) {
                            ZStack {
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .fill(colorScheme == .dark ? Color(red: 0.12, green: 0.14, blue: 0.18) : Color.white)

                                presetPreviewArtwork(for: preset, active: active)
                                    .padding(8)
                            }
                            .frame(height: 76)
                            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .strokeBorder(
                                        isSelected ? Color.accentColor : Color.primary.opacity(isHovered ? 0.28 : 0.14),
                                        lineWidth: isSelected ? 2 : 1
                                    )
                            )

                            VStack(spacing: 1.5) {
                                Text(preset.title)
                                    .font(.system(size: 12, weight: isSelected ? .semibold : .medium))
                                    .foregroundStyle(isSelected ? Color.accentColor : .primary)
                                Text(subtitle(for: preset))
                                    .font(.system(size: 10.5))
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .padding(6)
                        .frame(maxWidth: .infinity)
                        .background(
                            RoundedRectangle(cornerRadius: 11, style: .continuous)
                                .fill(isSelected ? Color.accentColor.opacity(0.08) : (isHovered ? Color.primary.opacity(0.04) : Color.clear))
                        )
                        .contentShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
                    }
                    .buttonStyle(.plain)
                    .onHover { over in
                        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.18)) {
                            hovered = over ? preset : (hovered == preset ? nil : hovered)
                        }
                    }
                }
            }

            SettingsSelectionSummaryBox(
                symbol: symbol(for: selection),
                headline: headline(for: selection),
                description: detail(for: selection)
            )
            .id(selection)
        }
        // A short wave when shown or changed, not an endless loop (B05b-07).
        .onAppear { playWave() }
        .onChange(of: selection) { _, _ in playWave() }
    }

    @ViewBuilder
    private func presetPreviewArtwork(for preset: QualityPreset, active: Bool) -> some View {
        let moving = !reduceMotion && active && animateWave
        switch preset {
        case .balanced:
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("Aa")
                        .font(.system(size: 18, weight: .semibold, design: .rounded))
                        .foregroundStyle(.primary)
                    RoundedRectangle(cornerRadius: 1.5)
                        .fill(Color.primary.opacity(0.22))
                        .frame(width: 28, height: 3)
                }
                Divider().frame(height: 36).opacity(0.35)
                VStack(alignment: .leading, spacing: 4) {
                    Capsule().fill(Color.accentColor.opacity(0.75))
                        .frame(width: moving ? 38 : 26, height: 4)
                    Capsule().fill(Color.accentColor.opacity(0.45))
                        .frame(width: moving ? 22 : 34, height: 4)
                    Capsule().fill(Color.accentColor.opacity(0.25))
                        .frame(width: moving ? 30 : 18, height: 4)
                }
            }
        case .pro:
            VStack(spacing: 6) {
                HStack(spacing: 4) {
                    ForEach(0..<4, id: \.self) { idx in
                        let phaseOffset: CGFloat = moving ? (idx.isMultiple(of: 2) ? -3 : 3) : 0
                        RoundedRectangle(cornerRadius: 3, style: .continuous)
                            .fill(Color.accentColor.opacity(0.25 + Double(idx) * 0.22))
                            .frame(width: 14, height: 22)
                            .offset(y: phaseOffset)
                    }
                }
                Text("Fast Motion")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.secondary)
            }
        case .ultra:
            VStack(spacing: 6) {
                HStack(spacing: 3) {
                    Text("Aa")
                        .font(.system(size: 18, weight: .bold, design: .rounded))
                        .foregroundStyle(Color(red: 0.90, green: 0.24, blue: 0.24))
                    Text("4:4:4")
                        .font(.system(size: 11, weight: .semibold, design: .monospaced))
                        .foregroundStyle(.primary)
                }
                .scaleEffect(moving ? 1.04 : 1.0)
                HStack(spacing: 3) {
                    RoundedRectangle(cornerRadius: 2).fill(Color.red.opacity(moving ? 1.0 : 0.72)).frame(width: 14, height: 5)
                    RoundedRectangle(cornerRadius: 2).fill(Color.green.opacity(moving ? 0.72 : 1.0)).frame(width: 14, height: 5)
                    RoundedRectangle(cornerRadius: 2).fill(Color.blue.opacity(moving ? 1.0 : 0.72)).frame(width: 14, height: 5)
                }
            }
        }
    }
}

/// Subtle inset explanation bar placed under visual card pickers to describe the currently selected option.
private struct SettingsSelectionSummaryBox: View {
    let symbol: String
    let headline: String
    let description: String
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: symbol)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(Color.accentColor)
                .frame(width: 22, height: 22)
                .background(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(Color.accentColor.opacity(colorScheme == .dark ? 0.16 : 0.10))
                )
                .padding(.top, 1)

            VStack(alignment: .leading, spacing: 2.5) {
                Text(headline)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.primary)
                Text(description)
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 11)
        .padding(.vertical, 9)
        .background(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(Color.primary.opacity(colorScheme == .dark ? 0.055 : 0.032))
                .overlay(
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .strokeBorder(Color.primary.opacity(colorScheme == .dark ? 0.10 : 0.07), lineWidth: 0.5)
                )
        )
        .transition(.opacity)
    }
}

private struct TransportModeVisualPicker: View {
    @Binding var selection: TransportMode
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hovered: TransportMode?

    private struct Option: Identifiable {
        let mode: TransportMode
        let title: String
        let subtitle: String
        let symbol: String
        var id: TransportMode { mode }
    }

    private let options: [Option] = [
        Option(mode: .usbOnly, title: "USB-C", subtitle: "Wired · Lowest latency", symbol: "cable.connector"),
        Option(mode: .automatic, title: "Auto", subtitle: "USB-C + Wi-Fi failover", symbol: "arrow.triangle.branch"),
        Option(mode: .wifiOnly, title: "Wi-Fi", subtitle: "Encrypted local Wi-Fi", symbol: "wifi"),
    ]

    var body: some View {
        HStack(spacing: 10) {
            ForEach(options) { option in
                let isSelected = selection == option.mode
                let isHovered = hovered == option.mode
                Button {
                    withAnimation(reduceMotion ? nil : .spring(response: 0.28, dampingFraction: 0.78)) {
                        selection = option.mode
                    }
                } label: {
                    VStack(spacing: 6) {
                        ZStack {
                            RoundedRectangle(cornerRadius: 9, style: .continuous)
                                .fill(isSelected
                                      ? Color.accentColor.opacity(colorScheme == .dark ? 0.24 : 0.14)
                                      : Color.primary.opacity(colorScheme == .dark ? 0.08 : 0.05))
                                .frame(width: 40, height: 40)
                            Image(systemName: option.symbol)
                                .font(.system(size: 18, weight: .semibold))
                                .foregroundStyle(isSelected ? Color.accentColor : Color.primary.opacity(0.78))
                        }
                        Text(option.title)
                            .font(.system(size: 13, weight: isSelected ? .semibold : .medium))
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                        Text(option.subtitle)
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 12)
                    .padding(.horizontal, 8)
                    .background(
                        RoundedRectangle(cornerRadius: 11, style: .continuous)
                            .fill(isSelected
                                  ? Color.accentColor.opacity(colorScheme == .dark ? 0.14 : 0.08)
                                  : Color.primary.opacity(isHovered ? (colorScheme == .dark ? 0.075 : 0.045) : (colorScheme == .dark ? 0.04 : 0.025)))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 11, style: .continuous)
                            .strokeBorder(
                                isSelected
                                    ? Color.accentColor
                                    : Color.primary.opacity(isHovered ? 0.22 : (colorScheme == .dark ? 0.12 : 0.09)),
                                lineWidth: isSelected ? 1.75 : 0.75
                            )
                    )
                    .contentShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
                }
                .buttonStyle(.plain)
                .onHover { inside in
                    hovered = inside ? option.mode : (hovered == option.mode ? nil : hovered)
                }
            }
        }
    }
}

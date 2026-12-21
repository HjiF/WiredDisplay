import AppKit
import SwiftUI
import WDHostCore

/// Native macOS translucent backdrop for the left editorial column.
private struct WindowMaterialBackground: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = .windowBackground
        view.blendingMode = .behindWindow
        view.state = .active
        return view
    }
    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {}
}

/// Semantic palette for the split-screen macOS 27 Setup Assistant (WCAG AA in Light & Dark).
private enum SetupPalette {
    private static func adaptive(dark: NSColor, light: NSColor) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            switch appearance.bestMatch(from: [.aqua, .darkAqua]) {
            case .darkAqua?: return dark
            default:         return light
            }
        })
    }

    static let leftCanvas = adaptive(
        dark: NSColor(red: 0.115, green: 0.12, blue: 0.135, alpha: 0.92),
        light: NSColor(white: 1.0, alpha: 0.94)
    )
    static let cardSurface = adaptive(
        dark: NSColor(red: 0.175, green: 0.18, blue: 0.20, alpha: 0.96),
        light: NSColor(white: 1.0, alpha: 0.97)
    )
    static let subtleSurface = adaptive(
        dark: NSColor(white: 1.0, alpha: 0.06),
        light: NSColor(red: 0.955, green: 0.96, blue: 0.975, alpha: 1)
    )
    static let border = adaptive(
        dark: NSColor(white: 1.0, alpha: 0.10),
        light: NSColor(white: 0.0, alpha: 0.08)
    )
    static let strongBorder = adaptive(
        dark: NSColor(white: 1.0, alpha: 0.16),
        light: NSColor(white: 0.0, alpha: 0.12)
    )
    static let shadow = adaptive(
        dark: NSColor(white: 0.0, alpha: 0.42),
        light: NSColor(red: 0.05, green: 0.09, blue: 0.20, alpha: 0.12)
    )
    static let placeholderBar = adaptive(
        dark: NSColor(white: 1.0, alpha: 0.12),
        light: NSColor(white: 0.0, alpha: 0.08)
    )
    static let ok = adaptive(
        dark: NSColor(red: 0.30, green: 0.86, blue: 0.48, alpha: 1),
        light: NSColor(red: 0.08, green: 0.54, blue: 0.23, alpha: 1)
    )
    static let warn = adaptive(
        dark: NSColor(red: 1.0, green: 0.74, blue: 0.30, alpha: 1),
        light: NSColor(red: 0.60, green: 0.33, blue: 0.0, alpha: 1)
    )
    static let warnFill = adaptive(
        dark: NSColor(red: 1.0, green: 0.70, blue: 0.25, alpha: 0.15),
        light: NSColor(red: 0.96, green: 0.68, blue: 0.16, alpha: 0.14)
    )
    static let dotInactive = adaptive(
        dark: NSColor(white: 1.0, alpha: 0.20),
        light: NSColor(white: 0.0, alpha: 0.16)
    )
}

struct SetupActions {
    var allowScreenRecording: () -> Void = {}
    var relaunchHost: () -> Void = {}
    var openSettings: () -> Void = {}
    var finish: () -> Void = {}
}

@MainActor
final class SetupAssistantModel: ObservableObject {
    @Published var readiness: FirstRunReadiness
    @Published var openedScreenSettingsOnce = false
    var actions = SetupActions()

    var activeStep: FirstRunStep { readiness.activeStep }

    init(readiness: FirstRunReadiness) {
        self.readiness = readiness
    }
}

/// Shows the 2-step first-run Setup Assistant in its own native macOS window
/// and polls live host readiness (`CGPreflightScreenCaptureAccess`, first frame sent,
/// and 6-digit pairing code confirmation).
@MainActor
final class SetupAssistantWindow: NSObject, NSWindowDelegate {
    static let seenVersionKey = "setupAssistant.seenVersion"
    static var seenVersion: Int { UserDefaults.standard.integer(forKey: seenVersionKey) }

    private var window: NSWindow?
    private var timer: Timer?
    private var model: SetupAssistantModel?

    var isOpen: Bool { window != nil }

    func show(readiness: @escaping @MainActor () -> FirstRunReadiness, actions: SetupActions) {
        if let window {
            NSApp.activate(ignoringOtherApps: true)
            window.makeKeyAndOrderFront(nil)
            return
        }
        let model = SetupAssistantModel(readiness: readiness())
        var actions = actions
        actions.finish = { [weak self] in self?.window?.performClose(nil) }
        model.actions = actions
        let window = Self.makeWindow(model: model)
        window.delegate = self
        self.window = window
        self.model = model
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak model] _ in
            MainActor.assumeIsolated {
                guard let model else { return }
                let fresh = readiness()
                if fresh != model.readiness { model.readiness = fresh }
            }
        }
        NSApp.activate(ignoringOtherApps: true)
        window.center()
        window.makeKeyAndOrderFront(nil)
    }

    static func makeWindow(model: SetupAssistantModel) -> NSWindow {
        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: SetupAssistantView.size),
            styleMask: [.titled, .closable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.title = "WiredDisplay Setup"
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.isOpaque = false
        window.backgroundColor = .clear
        window.isMovableByWindowBackground = true
        window.isReleasedWhenClosed = false
        let hosting = NSHostingView(rootView: SetupAssistantView(model: model))
        hosting.safeAreaRegions = []
        hosting.sizingOptions = []
        window.contentView = hosting
        return window
    }

    func windowWillClose(_ notification: Notification) {
        UserDefaults.standard.set(SetupAssistantLaunch.currentVersion, forKey: Self.seenVersionKey)
        timer?.invalidate()
        timer = nil
        window = nil
        model = nil
    }
}

// MARK: - Split-Screen Setup Assistant View

struct SetupAssistantView: View {
    static let size = CGSize(width: 860, height: 540)
    @ObservedObject var model: SetupAssistantModel
    @State private var showTroubleshooting = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    private var r: FirstRunReadiness { model.readiness }

    /// Exact app name macOS displays in System Settings › Privacy & Security › Screen Recording.
    private var systemSettingsAppName: String {
        if let display = Bundle.main.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String, !display.isEmpty {
            return display
        }
        if let name = Bundle.main.object(forInfoDictionaryKey: "CFBundleName") as? String, !name.isEmpty {
            return name
        }
        return "WiredDisplayHost"
    }

    private var stepIndex: Int {
        switch model.activeStep {
        case .screenAccess: return 0
        case .connectIPad:  return 1
        case .done:         return 2
        }
    }

    var body: some View {
        ZStack {
            if !reduceTransparency {
                WindowMaterialBackground()
            }
            SetupPalette.leftCanvas

            HStack(spacing: 0) {
                leftEditorialPane
                    .frame(width: 396)
                    .frame(maxHeight: .infinity)

                rightStagePane
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .padding(.top, 10)
                    .padding(.trailing, 10)
                    .padding(.bottom, 10)
            }
        }
        .frame(width: Self.size.width, height: Self.size.height)
    }

    // MARK: Left Column — Brand, Editorial Body Copy, Actions, Progress

    private var leftEditorialPane: some View {
        VStack(alignment: .leading, spacing: 0) {
            // Top brand lockup (clears macOS traffic lights cleanly)
            HStack(spacing: 8) {
                if let icon = NSApp.applicationIconImage {
                    Image(nsImage: icon)
                        .resizable()
                        .interpolation(.high)
                        .frame(width: 20, height: 20)
                        .accessibilityHidden(true)
                }
                Text("WiredDisplay")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.primary.opacity(0.85))
                Spacer()
            }
            .padding(.top, 42)
            .padding(.horizontal, 36)

            if r.needsApplicationsBanner {
                applicationsBanner
                    .padding(.top, 16)
                    .padding(.horizontal, 36)
            }

            // Top-anchored editorial headline
            leftStepHeadline
                .padding(.top, r.needsApplicationsBanner ? 20 : 32)
                .padding(.horizontal, 36)
                .animation(reduceMotion ? nil : .easeInOut(duration: 0.22), value: model.activeStep)

            // Generous architectural whitespace separating headline from details & actions
            Spacer(minLength: 24)

            // Bottom-anchored body copy & Liquid Glass Capsule buttons
            leftStepBodyAndActions
                .padding(.horizontal, 36)
                .animation(reduceMotion ? nil : .easeInOut(duration: 0.22), value: model.activeStep)

            // Bottom 2-step progress indicator with animated checklist icon on completion
            HStack(spacing: 10) {
                HStack(spacing: 8) {
                    ForEach(0..<2, id: \.self) { index in
                        let isComplete = model.activeStep == .done || index < stepIndex
                        let isActive = model.activeStep != .done && index == stepIndex
                        ZStack {
                            if isComplete {
                                Image(systemName: "checkmark.circle.fill")
                                    .font(.system(size: 14, weight: .semibold))
                                    .foregroundStyle(SetupPalette.ok)
                                    .symbolEffect(.bounce, value: isComplete)
                                    .transition(reduceMotion ? .opacity : .scale(scale: 0.4).combined(with: .opacity))
                            } else {
                                Capsule()
                                    .fill(isActive ? Color.accentColor : SetupPalette.dotInactive)
                                    .frame(width: isActive ? 18 : 7, height: 7)
                                    .transition(.opacity)
                            }
                        }
                        .frame(height: 14)
                        .animation(reduceMotion ? nil : .spring(response: 0.38, dampingFraction: 0.72), value: isComplete)
                    }
                }
                Spacer()
                Text(stepFooterLabel)
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(.secondary)
            }
            .padding(.top, 24)
            .padding(.horizontal, 36)
            .padding(.bottom, 26)
        }
    }

    private var stepFooterLabel: String {
        switch model.activeStep {
        case .screenAccess: return "Screen Access"
        case .connectIPad:  return "Connect iPad"
        case .done:         return "All set"
        }
    }

    private var applicationsBanner: some View {
        HStack(alignment: .top, spacing: 9) {
            Image(systemName: "folder.badge.plus")
                .font(.system(size: 13.5, weight: .medium))
                .symbolRenderingMode(.hierarchical)
                .foregroundStyle(SetupPalette.warn)
                .padding(.top, 1)
                .accessibilityHidden(true)
            Text("Move WiredDisplay to Applications, then open it from there.")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(.primary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .fill(SetupPalette.warnFill)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .strokeBorder(SetupPalette.warn.opacity(0.24), lineWidth: 1)
        )
    }

    @ViewBuilder
    private var leftStepHeadline: some View {
        switch model.activeStep {
        case .screenAccess:
            VStack(alignment: .leading, spacing: 8) {
                Text("Step 1 of 2")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(Color.accentColor)
                Text("Allow Screen Recording")
                    .font(.system(size: 26, weight: .bold))
                    .tracking(-0.5)
                    .foregroundStyle(.primary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        case .connectIPad:
            VStack(alignment: .leading, spacing: 8) {
                Text("Step 2 of 2")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(Color.accentColor)
                Text(r.pairingCode != nil
                     ? (r.pairingDeviceName.map { "Pair with \($0)" } ?? "Confirm on your iPad")
                     : "Connect your iPad")
                    .font(.system(size: 26, weight: .bold))
                    .tracking(-0.5)
                    .foregroundStyle(.primary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        case .done:
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 6) {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(SetupPalette.ok)
                        .symbolEffect(.bounce, value: model.activeStep == .done)
                    Text("Connected")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(SetupPalette.ok)
                }
                Text(FirstRunCopy.macDoneTitle)
                    .font(.system(size: 25, weight: .bold))
                    .tracking(-0.45)
                    .foregroundStyle(.primary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    @ViewBuilder
    private var leftStepBodyAndActions: some View {
        switch model.activeStep {
        case .screenAccess:
            VStack(alignment: .leading, spacing: 16) {
                Text("macOS needs Screen Recording permission so WiredDisplay can extend your Mac desktop to your iPad.")
                    .font(.system(size: 13.5))
                    .lineSpacing(3.5)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                VStack(alignment: .leading, spacing: 9) {
                    detailPoint(number: "1", text: "Open Screen Recording in System Settings.")
                    detailPoint(number: "2", text: "Turn on \(systemSettingsAppName) in the list.")
                    detailPoint(number: "3", text: "Click Quit & Reopen if macOS asks.")
                }

                HStack(spacing: 10) {
                    Button("Open Screen Recording…") {
                        model.openedScreenSettingsOnce = true
                        model.actions.allowScreenRecording()
                    }
                    .buttonStyle(SetupGlassButtonStyle(prominent: true))
                    .keyboardShortcut(.defaultAction)

                    if model.openedScreenSettingsOnce {
                        Button("Reopen App", action: model.actions.relaunchHost)
                            .buttonStyle(SetupGlassButtonStyle(prominent: false))
                    }
                }
                .padding(.top, 4)
            }

        case .connectIPad:
            if let code = r.pairingCode, !code.isEmpty {
                VStack(alignment: .leading, spacing: 14) {
                    Text("Check that the 6-digit code shown on the right matches your iPad, then tap Pair on your iPad.")
                        .font(.system(size: 13.5))
                        .lineSpacing(3.5)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)

                    Text("You only need to pair once over USB-C. Future connections start automatically.")
                        .font(.system(size: 12))
                        .lineSpacing(2.5)
                        .foregroundStyle(.secondary.opacity(0.85))
                }
            } else {
                VStack(alignment: .leading, spacing: 16) {
                    Text("Use a data cable between your Mac and iPad, then open WiredDisplay on your iPad. Charging-only cables will not work.")
                        .font(.system(size: 13.5))
                        .lineSpacing(3.5)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)

                    VStack(alignment: .leading, spacing: 9) {
                        detailPoint(number: "1", text: "Plug a USB-C data cable into both devices.")
                        detailPoint(number: "2", text: "Open WiredDisplay on your iPad and tap Pair.")
                    }

                    if showTroubleshooting {
                        VStack(alignment: .leading, spacing: 5) {
                            Text("Check that your cable supports data transfer.")
                            Text("Unlock your iPad and keep WiredDisplay open on screen.")
                            Text("Try reconnecting the cable or using another Mac port.")
                        }
                        .font(.system(size: 11.5))
                        .lineSpacing(2)
                        .foregroundStyle(.secondary)
                        .padding(12)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .fill(SetupPalette.subtleSurface)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .strokeBorder(SetupPalette.border, lineWidth: 1)
                        )
                    }

                    Button(showTroubleshooting ? "Hide Help" : "Not connecting?") {
                        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.18)) {
                            showTroubleshooting.toggle()
                        }
                    }
                    .buttonStyle(SetupGlassButtonStyle(prominent: false))
                    .padding(.top, 2)
                }
            }

        case .done:
            VStack(alignment: .leading, spacing: 16) {
                Text(FirstRunCopy.macDoneBody)
                    .font(.system(size: 13.5))
                    .lineSpacing(3.5)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                Text("WiredDisplay stays in your top menu bar so you can adjust Display Space, Sound, Input, or Wi-Fi anytime. If macOS hides the menu bar icon, open WiredDisplay from Applications or Spotlight to open Settings.")
                    .font(.system(size: 12))
                    .lineSpacing(2.5)
                    .foregroundStyle(.secondary.opacity(0.88))
                    .fixedSize(horizontal: false, vertical: true)

                HStack(spacing: 10) {
                    Button("Done", action: model.actions.finish)
                        .buttonStyle(SetupGlassButtonStyle(prominent: true))
                        .keyboardShortcut(.defaultAction)

                    Button("Open Settings") {
                        model.actions.finish()
                        model.actions.openSettings()
                    }
                    .buttonStyle(SetupGlassButtonStyle(prominent: false))
                }
                .padding(.top, 4)
            }
        }
    }

    private func detailPoint(number: String, text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(number)
                .font(.system(size: 10.5, weight: .semibold).monospacedDigit())
                .foregroundStyle(.secondary)
                .frame(width: 18, height: 18)
                .background(SetupPalette.subtleSurface, in: Circle())
                .overlay(Circle().strokeBorder(SetupPalette.border, lineWidth: 1))
                .accessibilityHidden(true)
            Text(text)
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(.primary.opacity(0.86))
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    // MARK: Right Column — Animated "What to Do" & Live Status Stage

    private var rightStagePane: some View {
        let shape = RoundedRectangle(cornerRadius: 22, style: .continuous)
        return ZStack {
            // Rich, calm studio backdrop (shifts from deep ocean blue to emerald when connected)
            LinearGradient(
                colors: model.activeStep == .done
                    ? [
                        Color(red: 0.05, green: 0.24, blue: 0.22),
                        Color(red: 0.07, green: 0.36, blue: 0.28),
                        Color(red: 0.05, green: 0.18, blue: 0.24)
                    ]
                    : [
                        Color(red: 0.07, green: 0.14, blue: 0.32),
                        Color(red: 0.09, green: 0.26, blue: 0.56),
                        Color(red: 0.06, green: 0.12, blue: 0.24)
                    ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )

            // Soft sculpted light bloom behind the focal demo card
            RadialGradient(
                colors: [
                    (model.activeStep == .done
                        ? Color(red: 0.26, green: 0.86, blue: 0.54)
                        : Color(red: 0.30, green: 0.64, blue: 1.0)).opacity(0.32),
                    Color.clear
                ],
                center: UnitPoint(x: 0.5, y: 0.44),
                startRadius: 10,
                endRadius: 240
            )

            VStack(spacing: 0) {
                // Live Status Pill anchored cleanly at top
                HStack {
                    liveStatusPill
                    Spacer()
                }
                .padding(.top, 20)
                .padding(.horizontal, 22)

                Spacer(minLength: 12)

                // Animated What-to-Do Visual Centerpiece
                rightStageVisual
                    .padding(.horizontal, 24)
                    .animation(reduceMotion ? nil : .easeInOut(duration: 0.25), value: model.activeStep)

                Spacer(minLength: 12)

                // Quiet contextual caption at bottom of stage
                Text(rightStageCaption)
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(.white.opacity(0.74))
                    .padding(.bottom, 22)
            }
        }
        .clipShape(shape)
        .overlay(shape.strokeBorder(.white.opacity(0.14), lineWidth: 1))
        .shadow(color: SetupPalette.shadow, radius: 18, y: 6)
    }

    private var liveStatusPill: some View {
        HStack(spacing: 8) {
            switch model.activeStep {
            case .screenAccess:
                Circle()
                    .fill(Color(red: 1.0, green: 0.76, blue: 0.26))
                    .frame(width: 7.5, height: 7.5)
                Text("Waiting for permission")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.white)
            case .connectIPad:
                if r.pairingCode != nil {
                    Image(systemName: "lock.shield.fill")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(Color(red: 0.55, green: 0.82, blue: 1.0))
                    Text("Confirm code on iPad")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.white)
                } else {
                    ProgressView()
                        .controlSize(.mini)
                        .colorScheme(.dark)
                    Text("Waiting for your iPad…")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.white)
                }
            case .done:
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(Color(red: 0.34, green: 0.90, blue: 0.52))
                    .symbolEffect(.bounce, value: model.activeStep == .done)
                Text("Connected") // any transport may finish setup (CR-055)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.white)
            }
        }
        .padding(.horizontal, 13)
        .padding(.vertical, 7)
        .background(.ultraThinMaterial, in: Capsule())
        .environment(\.colorScheme, .dark)
        .overlay(Capsule().strokeBorder(.white.opacity(0.20), lineWidth: 0.75))
    }

    private var rightStageCaption: String {
        switch model.activeStep {
        case .screenAccess:
            return "System Settings  ›  Privacy & Security  ›  Screen Recording"
        case .connectIPad:
            return r.pairingCode != nil
                ? "Encrypted local pairing over USB-C"
                : "Direct USB-C connection"
        case .done:
            return "Your iPad is now receiving your Mac screen"
        }
    }

    @ViewBuilder
    private var rightStageVisual: some View {
        switch model.activeStep {
        case .screenAccess:
            AnimatedScreenRecordingDemo(appName: systemSettingsAppName, reduceMotion: reduceMotion)
        case .connectIPad:
            if let code = r.pairingCode, !code.isEmpty {
                PairingCodeStageCard(code: code, deviceName: r.pairingDeviceName)
            } else {
                AnimatedCableConnectDemo(connected: false, reduceMotion: reduceMotion)
            }
        case .done:
            AnimatedCableConnectDemo(connected: true, reduceMotion: reduceMotion)
        }
    }
}

// MARK: - Animated Right-Stage Demos

/// Demonstrates toggling WiredDisplay ON inside macOS System Settings › Screen Recording
/// with a subtle, informative state cue.
private struct AnimatedScreenRecordingDemo: View {
    let appName: String
    let reduceMotion: Bool
    @State private var toggleOn = true

    var body: some View {
        VStack(spacing: 14) {
            VStack(spacing: 0) {
                // macOS window header bar
                HStack(spacing: 6) {
                    Circle().fill(Color.red.opacity(0.78)).frame(width: 7, height: 7)
                    Circle().fill(Color.orange.opacity(0.78)).frame(width: 7, height: 7)
                    Circle().fill(Color.green.opacity(0.78)).frame(width: 7, height: 7)
                    Spacer()
                    Text("Screen Recording")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.primary.opacity(0.72))
                    Spacer()
                    Color.clear.frame(width: 28, height: 7)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .background(SetupPalette.subtleSurface)

                Divider().opacity(0.5)

                VStack(spacing: 8) {
                    mutedRow(width: 104)

                    // Focal WiredDisplay row with subtle animated live toggle
                    HStack(spacing: 12) {
                        if let icon = NSApp.applicationIconImage {
                            Image(nsImage: icon)
                                .resizable()
                                .interpolation(.high)
                                .frame(width: 28, height: 28)
                        }
                        VStack(alignment: .leading, spacing: 1.5) {
                            Text(appName)
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundStyle(.primary)
                            HStack(spacing: 4) {
                                if toggleOn {
                                    Image(systemName: "checkmark.circle.fill")
                                        .font(.system(size: 10, weight: .semibold))
                                        .foregroundStyle(Color.accentColor)
                                }
                                Text(toggleOn ? "Allowed" : "Turn on this switch")
                                    .font(.system(size: 11, weight: .medium))
                                    .foregroundStyle(toggleOn ? Color.accentColor : .secondary)
                            }
                        }
                        Spacer()

                        // Subtle animated macOS toggle switch with soft focus ring when OFF
                        ZStack(alignment: toggleOn ? .trailing : .leading) {
                            Capsule()
                                .fill(toggleOn ? Color.accentColor : Color.secondary.opacity(0.30))
                                .frame(width: 36, height: 21)
                            Circle()
                                .fill(.white)
                                .frame(width: 17, height: 17)
                                .shadow(color: .black.opacity(0.18), radius: 2, y: 1)
                                .padding(.horizontal, 2)
                        }
                        .overlay(
                            Capsule()
                                .strokeBorder(Color.accentColor.opacity(toggleOn ? 0.0 : 0.55), lineWidth: 2)
                                .padding(-3)
                        )
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 10)
                    .background(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .fill(SetupPalette.subtleSurface)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .strokeBorder(
                                toggleOn ? Color.accentColor.opacity(0.42) : SetupPalette.border,
                                lineWidth: 1.2
                            )
                    )

                    mutedRow(width: 82)
                }
                .padding(14)
            }
            .frame(maxWidth: 344)
            .background(SetupPalette.cardSurface, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(.white.opacity(0.22), lineWidth: 1))
            .shadow(color: .black.opacity(0.26), radius: 22, y: 10)

            // Informative cue synced with the subtle animation
            Text(toggleOn
                 ? "Switch \(appName) on, then click Quit & Reopen if macOS asks."
                 : "Find \(appName) in Privacy & Security › Screen Recording.")
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(.white.opacity(0.84))
                .multilineTextAlignment(.center)
                .frame(maxWidth: 330)
                .animation(reduceMotion ? nil : .easeInOut(duration: 0.35), value: toggleOn)
        }
        .accessibilityHidden(true)
        .task {
            guard !reduceMotion else { toggleOn = true; return }
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(2.8))
                withAnimation(.easeInOut(duration: 0.55)) { toggleOn = false }
                try? await Task.sleep(for: .seconds(1.6))
                withAnimation(.easeInOut(duration: 0.55)) { toggleOn = true }
            }
        }
    }

    private func mutedRow(width: CGFloat) -> some View {
        HStack(spacing: 12) {
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(SetupPalette.placeholderBar)
                .frame(width: 24, height: 24)
            Capsule()
                .fill(SetupPalette.placeholderBar)
                .frame(width: width, height: 8)
            Spacer()
            Capsule()
                .fill(SetupPalette.placeholderBar)
                .frame(width: 32, height: 18)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 5)
    }
}

/// Demonstrates Mac extending its desktop to iPad over USB-C with a subtle, informative
/// connection status cue (stops motion once connected).
private struct AnimatedCableConnectDemo: View {
    let connected: Bool
    let reduceMotion: Bool
    @State private var signalPhase: CGFloat = 0
    @State private var breathing = false

    var body: some View {
        VStack(spacing: 20) {
            HStack(alignment: .bottom, spacing: 0) {
                // Mac Studio Display
                VStack(spacing: 8) {
                    VStack(spacing: 0) {
                        ZStack(alignment: .top) {
                            LinearGradient(
                                colors: [
                                    Color(red: 0.14, green: 0.34, blue: 0.74),
                                    Color(red: 0.20, green: 0.58, blue: 0.86)
                                ],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            )
                            HStack(spacing: 3) {
                                Circle().fill(.white.opacity(0.85)).frame(width: 3.5, height: 3.5)
                                Spacer()
                                Capsule().fill(.white.opacity(0.70)).frame(width: 14, height: 3)
                            }
                            .padding(.horizontal, 6)
                            .frame(height: 10)
                            .background(.black.opacity(0.24))

                            RoundedRectangle(cornerRadius: 4, style: .continuous)
                                .fill(.white.opacity(0.90))
                                .frame(width: 82, height: 46)
                                .overlay(alignment: .topLeading) {
                                    HStack(spacing: 2.5) {
                                        Circle().fill(Color.red.opacity(0.85)).frame(width: 3.5, height: 3.5)
                                        Circle().fill(Color.orange.opacity(0.85)).frame(width: 3.5, height: 3.5)
                                        Circle().fill(Color.green.opacity(0.85)).frame(width: 3.5, height: 3.5)
                                    }
                                    .padding(5)
                                }
                                .shadow(color: .black.opacity(0.22), radius: 5, y: 2)
                                .padding(.top, 20)

                            VStack {
                                Spacer()
                                Capsule()
                                    .fill(.white.opacity(0.38))
                                    .frame(width: 50, height: 5)
                                    .padding(.bottom, 4)
                            }
                        }
                        .frame(width: 148, height: 96)
                        .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                        .padding(4.5)
                        .background(Color(red: 0.08, green: 0.09, blue: 0.11), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 11, style: .continuous).strokeBorder(.white.opacity(0.18), lineWidth: 1))
                        .shadow(color: .black.opacity(0.32), radius: 14, y: 6)

                        Rectangle()
                            .fill(.white.opacity(0.35))
                            .frame(width: 24, height: 10)
                        Capsule()
                            .fill(.white.opacity(0.40))
                            .frame(width: 56, height: 3.5)
                    }
                    Text("Mac")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.88))
                }

                // Continuous edge-to-edge USB-C cable with subtle diffused sweep when waiting
                ZStack {
                    Rectangle()
                        .fill(connected ? Color(red: 0.34, green: 0.90, blue: 0.52).opacity(0.75) : .white.opacity(0.30))
                        .frame(width: 82, height: 2)

                    if !connected && !reduceMotion {
                        Capsule()
                            .fill(.white.opacity(0.55))
                            .frame(width: 20, height: 2.5)
                            .blur(radius: 1.2)
                            .offset(x: -30 + signalPhase * 60)
                    }

                    HStack(spacing: 4) {
                        Image(systemName: connected ? "checkmark" : "cable.connector.horizontal")
                            .font(.system(size: 9.5, weight: .bold))
                            .foregroundStyle(connected ? Color(red: 0.34, green: 0.90, blue: 0.52) : .white.opacity(0.92))
                        Text("USB-C")
                            .font(.system(size: 9.5, weight: .semibold))
                            .foregroundStyle(.white.opacity(0.95))
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3.5)
                    .background(.ultraThinMaterial, in: Capsule())
                    .environment(\.colorScheme, .dark)
                    .overlay(Capsule().strokeBorder(.white.opacity(0.22), lineWidth: 0.75))
                }
                .padding(.bottom, 58)

                // iPad Landscape Display (smaller than Mac, upright app icon, calm breathing border while waiting)
                VStack(spacing: 8) {
                    ZStack {
                        LinearGradient(
                            colors: connected
                                ? [
                                    Color(red: 0.14, green: 0.62, blue: 0.46),
                                    Color(red: 0.18, green: 0.72, blue: 0.56)
                                ]
                                : [
                                    Color(red: 0.18, green: 0.54, blue: 0.86),
                                    Color(red: 0.12, green: 0.34, blue: 0.74)
                                ],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )

                        RoundedRectangle(cornerRadius: 4.5, style: .continuous)
                            .fill(.white.opacity(0.90))
                            .frame(width: 60, height: 36)
                            .overlay {
                                if let icon = NSApp.applicationIconImage {
                                    Image(nsImage: icon)
                                        .resizable()
                                        .interpolation(.high)
                                        .frame(width: 20, height: 20)
                                }
                            }
                            .shadow(color: .black.opacity(0.20), radius: 5, y: 2)
                    }
                    .frame(width: 108, height: 78)
                    .clipShape(RoundedRectangle(cornerRadius: 6.5, style: .continuous))
                    .padding(4.5)
                    .background(Color(red: 0.08, green: 0.09, blue: 0.11), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 11, style: .continuous)
                            .strokeBorder(
                                connected
                                    ? Color(red: 0.34, green: 0.90, blue: 0.52).opacity(0.85)
                                    : .white.opacity(breathing ? 0.55 : 0.24),
                                lineWidth: 1.5
                            )
                    )
                    .shadow(color: .black.opacity(0.32), radius: 14, y: 6)
                    .padding(.bottom, 13.5)

                    Text("iPad")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(.white)
                }
            }

            // Informative per-device live readiness strip with checklist icon on ready/connected
            HStack(spacing: 16) {
                deviceReadinessTag(
                    label: "Mac",
                    status: connected ? "Sending screen" : "Ready",
                    completed: true,
                    dotColor: Color(red: 0.34, green: 0.90, blue: 0.52)
                )
                Circle()
                    .fill(.white.opacity(0.28))
                    .frame(width: 3, height: 3)
                deviceReadinessTag(
                    label: "iPad",
                    status: connected ? "Connected" : "Waiting for USB-C",
                    completed: connected,
                    dotColor: connected
                        ? Color(red: 0.34, green: 0.90, blue: 0.52)
                        : Color(red: 1.0, green: 0.76, blue: 0.26)
                )
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .background(.ultraThinMaterial, in: Capsule())
            .environment(\.colorScheme, .dark)
            .overlay(Capsule().strokeBorder(.white.opacity(0.16), lineWidth: 0.75))
        }
        .accessibilityHidden(true)
        .task {
            guard !connected && !reduceMotion else { return }
            withAnimation(.easeInOut(duration: 2.8).repeatForever(autoreverses: false)) {
                signalPhase = 1
            }
            withAnimation(.easeInOut(duration: 2.4).repeatForever(autoreverses: true)) {
                breathing = true
            }
        }
    }

    private func deviceReadinessTag(label: String, status: String, completed: Bool, dotColor: Color) -> some View {
        HStack(spacing: 6) {
            if completed {
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(dotColor)
                    .symbolEffect(.bounce, value: completed)
                    .transition(reduceMotion ? .opacity : .scale(scale: 0.5).combined(with: .opacity))
            } else {
                Circle()
                    .fill(dotColor)
                    .frame(width: 6.5, height: 6.5)
                    .transition(.opacity)
            }
            Text(label)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.white)
            Text(status)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.white.opacity(0.76))
        }
        .animation(reduceMotion ? nil : .spring(response: 0.38, dampingFraction: 0.72), value: completed)
    }
}

/// Centered 6-digit pairing verification card inside the right stage.
private struct PairingCodeStageCard: View {
    let code: String
    let deviceName: String?

    var body: some View {
        let groups = code.split(separator: " ").map(String.init)
        VStack(spacing: 18) {
            ZStack {
                Circle()
                    .fill(.white.opacity(0.14))
                    .frame(width: 52, height: 52)
                Image(systemName: "lock.shield.fill")
                    .font(.system(size: 24, weight: .medium))
                    .symbolRenderingMode(.hierarchical)
                    .foregroundStyle(.white)
            }

            HStack(spacing: 14) {
                ForEach(Array(groups.enumerated()), id: \.offset) { _, group in
                    HStack(spacing: 8) {
                        ForEach(Array(group.enumerated()), id: \.offset) { _, ch in
                            Text(String(ch))
                                .font(.system(size: 36, weight: .bold, design: .rounded).monospacedDigit())
                                .foregroundStyle(.white)
                        }
                    }
                    .padding(.horizontal, 22)
                    .padding(.vertical, 14)
                    .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                    .environment(\.colorScheme, .dark)
                    .overlay(
                        RoundedRectangle(cornerRadius: 16, style: .continuous)
                            .strokeBorder(.white.opacity(0.28), lineWidth: 1.2)
                    )
                }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Pairing code \(code)")

            if let deviceName, !deviceName.isEmpty {
                Text("Pairing with \(deviceName)")
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(.white.opacity(0.85))
            }
        }
    }
}

/// Pure macOS 26/27 Liquid Glass capsule button style.
private struct SetupGlassButtonStyle: ButtonStyle {
    var prominent: Bool
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast

    func makeBody(configuration: Configuration) -> some View {
        let shape = Capsule()
        let label = configuration.label
            .font(.system(size: 13.5, weight: prominent ? .semibold : .medium))
            .foregroundStyle(prominent ? Color.white : Color.primary)
            .padding(.horizontal, prominent ? 22 : 16)
            .frame(minHeight: 36)
            .contentShape(shape)

        Group {
            if #available(macOS 26.0, *), !reduceTransparency {
                if prominent {
                    label
                        .glassEffect(.regular.tint(Color.accentColor).interactive(), in: shape)
                } else {
                    label
                        .glassEffect(.regular.interactive(), in: shape)
                }
            } else {
                label
                    .background(
                        shape.fill(prominent ? Color.accentColor : SetupPalette.cardSurface)
                            .shadow(color: SetupPalette.shadow, radius: 6, y: 2)
                    )
                    .overlay(
                        shape.strokeBorder(
                            prominent ? Color.white.opacity(0.18)
                                : SetupPalette.strongBorder.opacity(contrast == .increased ? 1.5 : 1.0),
                            lineWidth: 1
                        )
                    )
            }
        }
        .scaleEffect(configuration.isPressed ? 0.97 : 1.0)
        .opacity(configuration.isPressed ? 0.92 : 1.0)
        .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

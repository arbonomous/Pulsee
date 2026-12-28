import AppKit
import SwiftUI

final class PulseeAppDelegate: NSObject, NSApplicationDelegate {
    weak var coordinator: PulseeCoordinator?

    func applicationDidFinishLaunching(_ notification: Notification) {
        if Thread.isMainThread {
            MainActor.assumeIsolated {
                Self.applyBundledDockIcon()
            }
        }
    }

    @MainActor
    static func applyBundledDockIcon() {
        let iconURL = Bundle.main.url(forResource: "AppIcon", withExtension: "png")
            ?? Bundle.main.url(forResource: "AppIcon", withExtension: "icns")
        if let iconURL, let image = NSImage(contentsOf: iconURL) {
            NSApplication.shared.applicationIconImage = image
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        // Keep Pulsee alive in the menu bar when the main window is closed.
        false
    }

    func applicationWillTerminate(_ notification: Notification) {
        if let coordinator, Thread.isMainThread {
            MainActor.assumeIsolated {
                coordinator.shutdown()
            }
        }
    }
}

@main
struct PulseeApp: App {
    @NSApplicationDelegateAdaptor(PulseeAppDelegate.self) private var appDelegate
    @StateObject private var coordinator = PulseeCoordinator()

    var body: some Scene {
        Window("Pulsee", id: "main") {
            MainWindowView()
                .environmentObject(coordinator)
                .environmentObject(coordinator.hardwareProfiler)
                .environmentObject(coordinator.permissionManager)
                .environmentObject(coordinator.modelManager)
                .environmentObject(coordinator.updateManager)
                .environmentObject(coordinator.calendarManager)
                .frame(minWidth: 920, minHeight: 580)
                .onAppear {
                    appDelegate.coordinator = coordinator
                    PulseeAppDelegate.applyBundledDockIcon()
                }
        }
        .defaultSize(width: 1120, height: 720)
        .commands {
            CommandMenu("Navigate") {
                Button("Ask Pulsee") {
                    coordinator.openAskPulsee()
                }
                .keyboardShortcut("k", modifiers: .command)

                Divider()

                Button("Live / Notes") {
                    coordinator.selectedMainTab = .live
                }
                .keyboardShortcut("1", modifiers: .command)

                Button("Timeline") {
                    coordinator.selectedMainTab = .timeline
                }
                .keyboardShortcut("2", modifiers: .command)

                Button("Tasks") {
                    coordinator.selectedMainTab = .tasks
                }
                .keyboardShortcut("3", modifiers: .command)

                Button("Ask Pulsee") {
                    coordinator.selectedMainTab = .ask
                }
                .keyboardShortcut("4", modifiers: .command)
            }
        }

        Window("Quick Scratchpad", id: "scratchpad") {
            QuickScratchpadWindowView()
                .environmentObject(coordinator)
                .frame(minWidth: 360, minHeight: 220)
        }
        .defaultSize(width: 420, height: 260)

        Settings {
            SettingsView()
                .environmentObject(coordinator)
                .environmentObject(coordinator.hardwareProfiler)
                .environmentObject(coordinator.permissionManager)
                .environmentObject(coordinator.modelManager)
                .environmentObject(coordinator.updateManager)
                .environmentObject(coordinator.calendarManager)
        }

        MenuBarExtra {
            MenuBarPopoverView()
                .environmentObject(coordinator)
                .environmentObject(coordinator.hardwareProfiler)
                .environmentObject(coordinator.permissionManager)
                .environmentObject(coordinator.modelManager)
                .environmentObject(coordinator.updateManager)
                .environmentObject(coordinator.calendarManager)
        } label: {
            Image(nsImage: PulseeTheme.menuBarImage(state: menuBarIconState))
        }
        .menuBarExtraStyle(.window)
    }

    private var menuBarIconState: MenuBarIconState {
        if coordinator.isAudioCapturing {
            return .recording
        }
        if coordinator.detectedMeeting != nil {
            return .callDetected
        }
        if coordinator.isScreenTracking {
            return .watching
        }
        return .paused
    }
}

// MARK: - macOS 13 & 14+ Safe Settings Button

struct OpenSettingsButton<Label: View>: View {
    let label: () -> Label

    init(@ViewBuilder label: @escaping () -> Label) {
        self.label = label
    }

    var body: some View {
        if #available(macOS 14.0, *) {
            SettingsLink {
                label()
            }
        } else {
            Button {
                NSApp.activate(ignoringOtherApps: true)
                NSApp.sendAction(Selector(("showSettingsWindow:")), to: nil, from: nil)
            } label: {
                label()
            }
        }
    }
}

// MARK: - Menu Bar Daily Mini-Dashboard

struct MenuBarPopoverView: View {
    @EnvironmentObject private var coordinator: PulseeCoordinator
    @EnvironmentObject private var hardwareProfiler: HardwareProfiler
    @EnvironmentObject private var updateManager: UpdateManager
    @EnvironmentObject private var calendarManager: CalendarManager
    @Environment(\.openWindow) private var openWindow

    @State private var scratchpadDraft = ""

    private var topActiveTasks: [TaskItem] {
        let doing = coordinator.tasks(in: .doing)
        let needToDo = coordinator.tasks(in: .needToDo)
        return Array((doing + needToDo).prefix(4))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            // Prismatic Header Card
            HStack(spacing: 9) {
                PulseeBrandIconView(size: 26)
                VStack(alignment: .leading, spacing: 0) {
                    Text("Pulsee")
                        .font(.headline.weight(.bold))
                    Text("On-Device")
                        .font(.caption2)
                        .foregroundColor(.secondary)
                }
                Spacer()
                HStack(spacing: 5) {
                    Circle()
                        .fill(statusDotColor)
                        .frame(width: 6.5, height: 6.5)
                    Text(statusBadgeText)
                        .font(.caption2.monospacedDigit().weight(.semibold))
                        .foregroundColor(statusDotColor)
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 3.5)
                .background(statusDotColor.opacity(0.14))
                .clipShape(Capsule())
                .overlay(
                    Capsule()
                        .stroke(statusDotColor.opacity(0.28), lineWidth: 0.75)
                )
            }
            .padding(9)
            .background(
                LinearGradient(
                    colors: [
                        PulseeTheme.brandIndigo.opacity(0.10),
                        PulseeTheme.brandRose.opacity(0.08),
                        PulseeTheme.brandCyan.opacity(0.08)
                    ],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
            )
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .stroke(PulseeTheme.brandIndigo.opacity(0.18), lineWidth: 0.75)
            )

            if let meeting = coordinator.detectedMeeting, !coordinator.isAudioCapturing {
                HStack(spacing: 8) {
                    Image(systemName: "mic.circle.fill")
                        .foregroundColor(PulseeTheme.brandRose)
                    Text("Call in \(meeting.providerName)")
                        .font(.caption.weight(.semibold))
                    Spacer()
                    Button {
                        coordinator.acceptDetectedMeeting()
                    } label: {
                        Text("Record")
                            .font(.caption2.weight(.semibold))
                            .foregroundColor(.white)
                            .padding(.horizontal, 9)
                            .padding(.vertical, 3.5)
                            .background(PulseeTheme.recordGradient)
                            .clipShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    Button("Dismiss") {
                        coordinator.dismissDetectedMeeting()
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
                }
                .padding(8)
                .background(
                    LinearGradient(
                        colors: [PulseeTheme.brandRose.opacity(0.12), PulseeTheme.brandAmber.opacity(0.12)],
                        startPoint: .leading,
                        endPoint: .trailing
                    )
                )
                .cornerRadius(9)
            }

            if hardwareProfiler.snapshot.throttleState != .normal {
                HStack(spacing: 6) {
                    Image(systemName: hardwareProfiler.snapshot.throttleState.isPaused ? "pause.circle.fill" : "leaf.fill")
                        .foregroundColor(hardwareProfiler.snapshot.throttleState.isPaused ? PulseeTheme.brandRose : PulseeTheme.brandAmber)
                    Text(hardwareProfiler.snapshot.throttleState.label)
                        .font(.caption2)
                        .lineLimit(2)
                }
                .padding(6)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(PulseeTheme.brandAmber.opacity(0.12))
                .cornerRadius(7)
            }

            // Decoupled Audio & Screen Controls
            VStack(spacing: 8) {
                Button {
                    coordinator.toggleAudioCapture()
                } label: {
                    HStack(spacing: 7) {
                        Image(systemName: coordinator.isAudioCapturing ? "stop.circle.fill" : "mic.fill")
                            .font(.subheadline.weight(.semibold))
                        Text(coordinator.isAudioCapturing ? "Stop Audio (\(formattedDuration(coordinator.captureElapsedSeconds)))" : "Record Audio")
                            .font(.subheadline.weight(.semibold))
                        Spacer()
                    }
                    .foregroundColor(.white)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8.5)
                    .frame(maxWidth: .infinity)
                    .background {
                        if coordinator.isAudioCapturing {
                            Color.red
                        } else {
                            PulseeTheme.recordGradient
                        }
                    }
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .shadow(
                        color: (coordinator.isAudioCapturing ? Color.red : PulseeTheme.brandCoral).opacity(0.28),
                        radius: 4,
                        y: 1.5
                    )
                }
                .buttonStyle(.plain)

                HStack(spacing: 6) {
                    let screenColor: Color = coordinator.isScreenTracking
                        ? PulseeTheme.brandEmerald
                        : (coordinator.screenTrackingPausedUntil != nil ? PulseeTheme.brandAmber : PulseeTheme.slateMuted)
                    Button {
                        coordinator.toggleScreenTracking()
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: coordinator.isScreenTracking ? "eye.fill" : "eye.slash")
                            Text(coordinator.isScreenTracking ? "Watching Screen" : (coordinator.screenTrackingPausedUntil != nil ? "Paused" : "Watch Screen"))
                                .font(.caption.weight(.semibold))
                        }
                        .foregroundColor(screenColor)
                        .padding(.vertical, 6)
                        .frame(maxWidth: .infinity)
                        .background(screenColor.opacity(coordinator.isScreenTracking ? 0.14 : 0.10))
                        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .stroke(screenColor.opacity(0.32), lineWidth: 1)
                        )
                    }
                    .buttonStyle(.plain)

                    Menu {
                        Button("Pause 15 min") { coordinator.pauseScreenTracking(minutes: 15) }
                        Button("Pause 1 hour") { coordinator.pauseScreenTracking(minutes: 60) }
                        Divider()
                        Button("Turn Off") { coordinator.stopScreenTracking() }
                    } label: {
                        Image(systemName: "pause.circle")
                            .foregroundColor(PulseeTheme.brandAmber)
                    }
                    .menuStyle(.borderedButton)
                    .frame(width: 34)
                    .help("Temporarily pause screen tracking")
                }
            }

            if coordinator.isAudioCapturing {
                VStack(spacing: 6) {
                    PulseAudioVisualizerRow(label: "Me", level: coordinator.micLevel, color: PulseeTheme.speakerMe)
                    PulseAudioVisualizerRow(label: "Them", level: coordinator.systemAudioLevel, color: PulseeTheme.speakerThem)
                }
                .padding(8)
                .background(
                    LinearGradient(
                        colors: [PulseeTheme.speakerMe.opacity(0.08), PulseeTheme.speakerThem.opacity(0.08)],
                        startPoint: .leading,
                        endPoint: .trailing
                    )
                )
                .cornerRadius(8)
            }

            if coordinator.isScreenTracking, let ctx = coordinator.latestScreenContext {
                HStack(spacing: 6) {
                    Circle()
                        .fill(PulseeTheme.brandEmerald)
                        .frame(width: 5.5, height: 5.5)
                    Image(systemName: ctx.extractionSource.systemImage)
                        .font(.caption2)
                        .foregroundColor(PulseeTheme.brandEmerald)
                    Text("Watching: \(ctx.appName) — \(ctx.windowTitle)")
                        .font(.caption2)
                        .foregroundColor(.secondary)
                        .lineLimit(1)
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .background(PulseeTheme.brandEmerald.opacity(0.08))
                .cornerRadius(7)
            }

            // Up Next Calendar Card
            if let meeting = calendarManager.upcomingMeeting {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 6) {
                        Image(systemName: "calendar")
                            .font(.caption.weight(.semibold))
                            .foregroundColor(PulseeTheme.brandViolet)
                        Text(meeting.isInProgress() ? "Happening Now" : "Up Next")
                            .font(.caption2.weight(.bold))
                            .foregroundColor(meeting.isInProgress() ? PulseeTheme.brandEmerald : PulseeTheme.brandViolet)
                        Spacer()
                        if meeting.isInProgress() {
                            Text("Live")
                                .font(.caption2.monospacedDigit().weight(.semibold))
                                .foregroundColor(PulseeTheme.brandEmerald)
                        } else {
                            Text(meeting.startDate, style: .relative)
                                .font(.caption2.monospacedDigit().weight(.medium))
                                .foregroundColor(.secondary)
                        }
                    }

                    Text(meeting.title)
                        .font(.caption.weight(.semibold))
                        .lineLimit(1)

                    HStack(spacing: 6) {
                        Text(meeting.timeRangeLabel)
                            .font(.caption2.monospacedDigit())
                            .foregroundColor(.secondary)
                        Spacer()
                        if let videoURL = meeting.videoURL {
                            Link("Join", destination: videoURL)
                                .font(.caption2.weight(.semibold))
                                .foregroundColor(PulseeTheme.brandCyan)
                        }
                        if !coordinator.isAudioCapturing {
                            Button {
                                let title = CalendarManager.formattedSessionTitle(for: meeting)
                                Task { await coordinator.startAudioCapture(title: title) }
                            } label: {
                                Text("Record")
                                    .font(.caption2.weight(.semibold))
                                    .foregroundColor(.white)
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 2.5)
                                    .background(PulseeTheme.recordGradient)
                                    .clipShape(Capsule())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                .padding(9)
                .background(PulseeTheme.brandViolet.opacity(0.09))
                .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .stroke(PulseeTheme.brandViolet.opacity(0.24), lineWidth: 1)
                )
            }

            // Active Tasks Quick Check-Off
            if !topActiveTasks.isEmpty {
                Divider()
                VStack(alignment: .leading, spacing: 5) {
                    HStack {
                        Text("Active Tasks")
                            .font(.caption.weight(.semibold))
                            .foregroundColor(PulseeTheme.brandIndigo)
                        Spacer()
                        Button("View Board") {
                            coordinator.selectedMainTab = .tasks
                            openWindow(id: "main")
                            NSApp.activate(ignoringOtherApps: true)
                        }
                        .font(.caption2.weight(.semibold))
                        .foregroundColor(PulseeTheme.brandIndigo)
                        .buttonStyle(.plain)
                    }

                    ForEach(topActiveTasks) { item in
                        let bucketColor = PulseeTheme.bucketColor(for: item.bucket)
                        HStack(spacing: 7) {
                            Button {
                                coordinator.toggleTaskDone(item)
                            } label: {
                                Circle()
                                    .fill(bucketColor.opacity(0.18))
                                    .frame(width: 14, height: 14)
                                    .overlay(
                                        Circle()
                                            .stroke(bucketColor, lineWidth: 1.5)
                                    )
                            }
                            .buttonStyle(.plain)
                            Text(item.title)
                                .font(.caption)
                                .lineLimit(1)
                            Spacer()
                            Text(item.bucket.displayName)
                                .font(.caption2.weight(.semibold))
                                .foregroundColor(bucketColor)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 1)
                                .background(bucketColor.opacity(0.12))
                                .clipShape(Capsule())
                        }
                    }
                }
            }

            Divider()

            // Quick Scratchpad
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("Quick Scratchpad")
                        .font(.caption.weight(.semibold))
                        .foregroundColor(.secondary)
                    Spacer()
                    Button {
                        openWindow(id: "scratchpad")
                        NSApp.activate(ignoringOtherApps: true)
                    } label: {
                        Image(systemName: "arrow.up.left.and.arrow.down.right")
                            .font(.caption)
                            .foregroundColor(PulseeTheme.brandIndigo)
                    }
                    .buttonStyle(.borderless)
                    .help("Open floating scratchpad window")
                }

                TextField("Jot a quick note or TODO: item…", text: $scratchpadDraft)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit {
                        submitScratchpad()
                    }

                HStack {
                    Spacer()
                    Button {
                        submitScratchpad()
                    } label: {
                        Text("Save Note")
                            .font(.caption.weight(.semibold))
                            .foregroundColor(scratchpadDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? .secondary : .white)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 4)
                            .background {
                                if scratchpadDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                                    PulseeTheme.subtleFill
                                } else {
                                    PulseeTheme.indigoVioletGradient
                                }
                            }
                            .clipShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .disabled(scratchpadDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }

            Divider()

            // Navigation Actions
            VStack(alignment: .leading, spacing: 2) {
                MenuActionRow(title: "Open Pulsee", systemImage: "macwindow", iconColor: PulseeTheme.brandIndigo) {
                    openWindow(id: "main")
                    NSApp.activate(ignoringOtherApps: true)
                }
                MenuActionRow(title: "Open Timeline", systemImage: "timeline.selection", iconColor: PulseeTheme.brandCyan) {
                    coordinator.selectedMainTab = .timeline
                    openWindow(id: "main")
                    NSApp.activate(ignoringOtherApps: true)
                }
                MenuActionRow(title: "Ask Pulsee", systemImage: "sparkles", iconColor: PulseeTheme.brandViolet) {
                    coordinator.openAskPulsee()
                    openWindow(id: "main")
                    NSApp.activate(ignoringOtherApps: true)
                }
                MenuActionRow(
                    title: coordinator.isRunningRollup ? "Running Rollup…" : "Run Rollup Now",
                    systemImage: "arrow.triangle.2.circlepath.circle",
                    iconColor: PulseeTheme.brandAmber
                ) {
                    Task { await coordinator.runRollupNow(force: true) }
                }
                .disabled(coordinator.isRunningRollup)

                updateMenuRow

                OpenSettingsButton {
                    HStack(spacing: 8) {
                        Image(systemName: "gearshape")
                            .foregroundColor(PulseeTheme.brandViolet)
                            .frame(width: 16)
                        Text("Settings…")
                        Spacer()
                    }
                    .contentShape(Rectangle())
                    .padding(.vertical, 5)
                    .padding(.horizontal, 6)
                }
                .buttonStyle(.plain)

                Divider()
                    .padding(.vertical, 2)

                MenuActionRow(title: "Quit Pulsee", systemImage: "power", iconColor: PulseeTheme.brandRose) {
                    coordinator.shutdown()
                    NSApp.terminate(nil)
                }
            }
        }
        .padding(14)
        .frame(width: 344)
        .tint(PulseeTheme.brandIndigo)
    }

    private var statusDotColor: Color {
        if coordinator.isAudioCapturing { return PulseeTheme.brandRose }
        if coordinator.isScreenTracking { return PulseeTheme.brandEmerald }
        if coordinator.screenTrackingPausedUntil != nil { return PulseeTheme.brandAmber }
        return PulseeTheme.slateMuted
    }

    private var statusBadgeText: String {
        if coordinator.isAudioCapturing {
            return formattedDuration(coordinator.captureElapsedSeconds)
        }
        if coordinator.isScreenTracking {
            return "Watching"
        }
        if coordinator.screenTrackingPausedUntil != nil {
            return "Paused"
        }
        return hardwareProfiler.activeTier.displayName
    }

    @ViewBuilder
    private var updateMenuRow: some View {
        switch updateManager.state {
        case .updateAvailable(let info):
            MenuActionRow(
                title: "Install Update (\(info.commitsBehind) new)",
                systemImage: "arrow.down.circle.fill",
                iconColor: PulseeTheme.brandEmerald
            ) {
                openWindow(id: "main")
                NSApp.activate(ignoringOtherApps: true)
                coordinator.installAppUpdate()
            }
        case .updating(let stage):
            MenuActionRow(title: stage, systemImage: "arrow.triangle.2.circlepath", iconColor: PulseeTheme.brandEmerald) {}
                .disabled(true)
        case .checking:
            MenuActionRow(title: "Checking for Updates…", systemImage: "arrow.triangle.2.circlepath", iconColor: PulseeTheme.brandCyan) {}
                .disabled(true)
        default:
            MenuActionRow(title: "Check for Updates", systemImage: "arrow.triangle.2.circlepath", iconColor: PulseeTheme.brandEmerald) {
                openWindow(id: "main")
                NSApp.activate(ignoringOtherApps: true)
                coordinator.checkForAppUpdates()
            }
        }
    }

    private func submitScratchpad() {
        coordinator.saveScratchpadNote(scratchpadDraft)
        scratchpadDraft = ""
    }

    private func formattedDuration(_ totalSeconds: Int) -> String {
        let mins = totalSeconds / 60
        let secs = totalSeconds % 60
        return String(format: "%02d:%02d", mins, secs)
    }
}

private struct MenuActionRow: View {
    let title: String
    let systemImage: String
    var iconColor: Color = PulseeTheme.brandIndigo
    let action: () -> Void

    @State private var isHovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: systemImage)
                    .foregroundColor(iconColor)
                    .frame(width: 16)
                Text(title)
                    .foregroundColor(.primary)
                Spacer()
            }
            .contentShape(Rectangle())
            .padding(.vertical, 5)
            .padding(.horizontal, 6)
            .background(isHovering ? iconColor.opacity(0.11) : Color.clear)
            .cornerRadius(7)
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            isHovering = hovering
        }
    }
}

// MARK: - Standalone Quick Scratchpad Window

struct QuickScratchpadWindowView: View {
    @EnvironmentObject private var coordinator: PulseeCoordinator
    @State private var draft = ""
    @State private var savedFlash = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                VibrantIconBadge(
                    systemImage: "square.and.pencil",
                    gradient: PulseeTheme.indigoVioletGradient,
                    size: 24
                )
                Text("Quick Scratchpad")
                    .font(.headline)
                Spacer()
                if savedFlash {
                    Label("Saved locally", systemImage: "checkmark.circle.fill")
                        .font(.caption.weight(.medium))
                        .foregroundColor(PulseeTheme.brandEmerald)
                }
            }

            HStack(spacing: 6) {
                quickChip("+ TODO", color: PulseeTheme.brandIndigo) { insertPrefix("TODO: ") }
                quickChip("+ Decision", color: PulseeTheme.brandEmerald) { insertPrefix("Decision: ") }
                quickChip("+ Follow-up", color: PulseeTheme.brandCoral) { insertPrefix("Follow-up: ") }
                Spacer()
            }

            TextEditor(text: $draft)
                .font(.body)
                .padding(4)
                .overlay(
                    RoundedRectangle(cornerRadius: 8)
                        .stroke(PulseeTheme.brandIndigo.opacity(0.24), lineWidth: 1)
                )

            HStack {
                Spacer()
                Button("Save Note") {
                    coordinator.saveScratchpadNote(draft)
                    draft = ""
                    savedFlash = true
                    DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
                        savedFlash = false
                    }
                }
                .keyboardShortcut(.return, modifiers: .command)
                .buttonStyle(.borderedProminent)
                .tint(PulseeTheme.brandIndigo)
                .disabled(draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(16)
        .tint(PulseeTheme.brandIndigo)
    }

    private func quickChip(_ title: String, color: Color, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.caption2.weight(.semibold))
                .foregroundColor(color)
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(color.opacity(0.12))
                .clipShape(Capsule())
        }
        .buttonStyle(.plain)
    }

    private func insertPrefix(_ prefix: String) {
        if draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            draft = prefix
        } else if !draft.hasPrefix(prefix) {
            draft = "\(prefix)\(draft)"
        }
    }
}

import AppKit
import SwiftUI

final class PulseeAppDelegate: NSObject, NSApplicationDelegate {
    weak var coordinator: PulseeCoordinator?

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
                .frame(minWidth: 920, minHeight: 580)
                .onAppear {
                    appDelegate.coordinator = coordinator
                }
        }
        .defaultSize(width: 1120, height: 720)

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
        }

        MenuBarExtra {
            MenuBarPopoverView()
                .environmentObject(coordinator)
                .environmentObject(coordinator.hardwareProfiler)
                .environmentObject(coordinator.permissionManager)
                .environmentObject(coordinator.modelManager)
                .environmentObject(coordinator.updateManager)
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
    @Environment(\.openWindow) private var openWindow

    @State private var scratchpadDraft = ""

    private var topActiveTasks: [TaskItem] {
        let doing = coordinator.tasks(in: .doing)
        let needToDo = coordinator.tasks(in: .needToDo)
        return Array((doing + needToDo).prefix(4))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            // Header
            HStack(spacing: 8) {
                PulseeBrandIconView(size: 22)
                Text("Pulsee")
                    .font(.headline.weight(.semibold))
                Spacer()
                HStack(spacing: 5) {
                    Circle()
                        .fill(statusDotColor)
                        .frame(width: 6, height: 6)
                    Text(statusBadgeText)
                        .font(.caption2.monospacedDigit().weight(.medium))
                }
                .padding(.horizontal, 7)
                .padding(.vertical, 3)
                .background(PulseeTheme.subtleFill)
                .clipShape(Capsule())
            }

            if let meeting = coordinator.detectedMeeting, !coordinator.isAudioCapturing {
                HStack(spacing: 8) {
                    Image(systemName: "mic.circle.fill")
                        .foregroundColor(PulseeTheme.brandCoral)
                    Text("Call in \(meeting.providerName)")
                        .font(.caption.weight(.semibold))
                    Spacer()
                    Button("Record") {
                        coordinator.acceptDetectedMeeting()
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(PulseeTheme.brandCoral)
                    .controlSize(.mini)
                    Button("Dismiss") {
                        coordinator.dismissDetectedMeeting()
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
                }
                .padding(8)
                .background(PulseeTheme.brandAmber.opacity(0.14))
                .cornerRadius(8)
            }

            if hardwareProfiler.snapshot.throttleState != .normal {
                HStack(spacing: 6) {
                    Image(systemName: hardwareProfiler.snapshot.throttleState.isPaused ? "pause.circle.fill" : "leaf.fill")
                        .foregroundColor(hardwareProfiler.snapshot.throttleState.isPaused ? .orange : PulseeTheme.brandAmber)
                    Text(hardwareProfiler.snapshot.throttleState.label)
                        .font(.caption2)
                        .lineLimit(2)
                }
                .padding(6)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(PulseeTheme.brandAmber.opacity(0.11))
                .cornerRadius(6)
            }

            // Decoupled Audio & Screen Controls
            VStack(spacing: 8) {
                Button {
                    coordinator.toggleAudioCapture()
                } label: {
                    HStack {
                        Image(systemName: coordinator.isAudioCapturing ? "stop.circle.fill" : "mic.fill")
                        Text(coordinator.isAudioCapturing ? "Stop Audio (\(formattedDuration(coordinator.captureElapsedSeconds)))" : "Record Audio")
                            .fontWeight(.semibold)
                        Spacer()
                    }
                    .frame(maxWidth: .infinity)
                }
                .controlSize(.large)
                .buttonStyle(.borderedProminent)
                .tint(coordinator.isAudioCapturing ? .red : PulseeTheme.brandCoral)

                HStack(spacing: 6) {
                    Button {
                        coordinator.toggleScreenTracking()
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: coordinator.isScreenTracking ? "eye" : "eye.slash")
                            Text(coordinator.isScreenTracking ? "Watching Screen" : (coordinator.screenTrackingPausedUntil != nil ? "Paused" : "Watch Screen"))
                                .font(.caption.weight(.medium))
                        }
                        .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    .tint(coordinator.isScreenTracking ? .green : nil)

                    Menu {
                        Button("Pause 15 min") { coordinator.pauseScreenTracking(minutes: 15) }
                        Button("Pause 1 hour") { coordinator.pauseScreenTracking(minutes: 60) }
                        Divider()
                        Button("Turn Off") { coordinator.stopScreenTracking() }
                    } label: {
                        Image(systemName: "pause.circle")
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
                .background(PulseeTheme.subtleFill)
                .cornerRadius(8)
            }

            if coordinator.isScreenTracking, let ctx = coordinator.latestScreenContext {
                HStack(spacing: 6) {
                    Image(systemName: ctx.extractionSource.systemImage)
                        .font(.caption2)
                        .foregroundColor(.secondary)
                    Text("Now watching: \(ctx.appName) — \(ctx.windowTitle)")
                        .font(.caption2)
                        .foregroundColor(.secondary)
                        .lineLimit(1)
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 6)
                .padding(.vertical, 4)
                .background(Color.secondary.opacity(0.07))
                .cornerRadius(6)
            }

            // Active Tasks Quick Check-Off
            if !topActiveTasks.isEmpty {
                Divider()
                VStack(alignment: .leading, spacing: 5) {
                    HStack {
                        Text("Active Tasks")
                            .font(.caption.weight(.semibold))
                            .foregroundColor(.secondary)
                        Spacer()
                        Button("View Board") {
                            coordinator.selectedMainTab = .tasks
                            openWindow(id: "main")
                            NSApp.activate(ignoringOtherApps: true)
                        }
                        .font(.caption2)
                        .buttonStyle(.borderless)
                    }

                    ForEach(topActiveTasks) { item in
                        HStack(spacing: 6) {
                            Button {
                                coordinator.toggleTaskDone(item)
                            } label: {
                                Image(systemName: "circle")
                                    .font(.caption)
                                    .foregroundColor(.secondary)
                            }
                            .buttonStyle(.plain)
                            Text(item.title)
                                .font(.caption)
                                .lineLimit(1)
                            Spacer()
                            Text(item.bucket.displayName)
                                .font(.caption2)
                                .foregroundColor(.secondary)
                        }
                    }
                }
            }

            Divider()

            // Quick Scratchpad
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("Quick Scratchpad")
                        .font(.caption)
                        .foregroundColor(.secondary)
                    Spacer()
                    Button {
                        openWindow(id: "scratchpad")
                        NSApp.activate(ignoringOtherApps: true)
                    } label: {
                        Image(systemName: "arrow.up.left.and.arrow.down.right")
                            .font(.caption)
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
                    Button("Save Note") {
                        submitScratchpad()
                    }
                    .disabled(scratchpadDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    .controlSize(.small)
                }
            }

            Divider()

            // Navigation Actions
            VStack(alignment: .leading, spacing: 4) {
                MenuActionRow(title: "Open Pulsee", systemImage: "macwindow") {
                    openWindow(id: "main")
                    NSApp.activate(ignoringOtherApps: true)
                }
                MenuActionRow(title: "Open Timeline", systemImage: "timeline.selection") {
                    coordinator.selectedMainTab = .timeline
                    openWindow(id: "main")
                    NSApp.activate(ignoringOtherApps: true)
                }
                MenuActionRow(
                    title: coordinator.isRunningRollup ? "Running Rollup…" : "Run Rollup Now",
                    systemImage: "sparkles"
                ) {
                    Task { await coordinator.runRollupNow(force: true) }
                }
                .disabled(coordinator.isRunningRollup)

                updateMenuRow

                OpenSettingsButton {
                    HStack(spacing: 8) {
                        Image(systemName: "gearshape")
                            .frame(width: 16)
                        Text("Settings…")
                        Spacer()
                    }
                    .contentShape(Rectangle())
                    .padding(.vertical, 4)
                    .padding(.horizontal, 6)
                }
                .buttonStyle(.plain)

                Divider()

                MenuActionRow(title: "Quit Pulsee", systemImage: "power") {
                    coordinator.shutdown()
                    NSApp.terminate(nil)
                }
            }
        }
        .padding(14)
        .frame(width: 340)
    }

    private var statusDotColor: Color {
        if coordinator.isAudioCapturing { return .red }
        if coordinator.isScreenTracking { return .green }
        if coordinator.screenTrackingPausedUntil != nil { return .orange }
        return .secondary.opacity(0.5)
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
                systemImage: "arrow.down.circle.fill"
            ) {
                openWindow(id: "main")
                NSApp.activate(ignoringOtherApps: true)
                coordinator.installAppUpdate()
            }
        case .updating(let stage):
            MenuActionRow(title: stage, systemImage: "arrow.triangle.2.circlepath") {}
                .disabled(true)
        case .checking:
            MenuActionRow(title: "Checking for Updates…", systemImage: "arrow.triangle.2.circlepath") {}
                .disabled(true)
        default:
            MenuActionRow(title: "Check for Updates", systemImage: "arrow.triangle.2.circlepath") {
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
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: systemImage)
                    .frame(width: 16)
                Text(title)
                Spacer()
            }
            .contentShape(Rectangle())
            .padding(.vertical, 4)
            .padding(.horizontal, 6)
        }
        .buttonStyle(.plain)
    }
}

struct AudioMeterRow: View {
    let label: String
    let level: Float
    let color: Color

    var body: some View {
        HStack(spacing: 8) {
            Text(label)
                .font(.caption.weight(.medium))
                .frame(width: 36, alignment: .leading)
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.secondary.opacity(0.2))
                    Capsule()
                        .fill(color)
                        .frame(width: max(2, geo.size.width * CGFloat(max(0, min(1, level)))))
                }
            }
            .frame(height: 6)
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
            HStack {
                Label("Quick Scratchpad", systemImage: "square.and.pencil")
                    .font(.headline)
                Spacer()
                if savedFlash {
                    Text("Saved locally")
                        .font(.caption)
                        .foregroundColor(.green)
                }
            }

            Text("Tip: Start lines with `TODO:` or `- [ ]` to queue Need to Do items automatically.")
                .font(.caption)
                .foregroundColor(.secondary)

            TextEditor(text: $draft)
                .font(.body)
                .padding(4)
                .overlay(
                    RoundedRectangle(cornerRadius: 6)
                        .stroke(Color.secondary.opacity(0.25), lineWidth: 1)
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
                .disabled(draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(16)
    }
}

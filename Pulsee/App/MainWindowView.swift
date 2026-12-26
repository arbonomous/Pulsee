import AppKit
import SwiftUI

struct MainWindowView: View {
    @EnvironmentObject private var coordinator: PulseeCoordinator
    @EnvironmentObject private var hardwareProfiler: HardwareProfiler
    @EnvironmentObject private var permissionManager: PermissionManager
    @EnvironmentObject private var modelManager: ModelManager
    @EnvironmentObject private var updateManager: UpdateManager
    @State private var dismissedUpdateCommit: String?

    var body: some View {
        Group {
            if !coordinator.hasCompletedOnboarding {
                OnboardingView()
            } else {
                mainWorkspace
            }
        }
    }

    private var mainWorkspace: some View {
        VStack(spacing: 0) {
            // Top Status & Action Banners
            if case .updating(let stage) = updateManager.state {
                UpdateProgressBannerView(stage: stage)
            } else if case .updateAvailable(let info) = updateManager.state,
                      dismissedUpdateCommit != info.latestFullCommit {
                UpdateAvailableBannerView(
                    info: info,
                    onInstall: { coordinator.installAppUpdate() },
                    onDismiss: { dismissedUpdateCommit = info.latestFullCommit }
                )
            } else if case .failed(let msg) = updateManager.state {
                StatusMessageBanner(message: "Update: \(msg)") {
                    updateManager.clearError()
                }
            }

            if let meeting = coordinator.detectedMeeting, !coordinator.isAudioCapturing {
                DetectedMeetingBannerView(
                    meeting: meeting,
                    onRecord: { coordinator.acceptDetectedMeeting() },
                    onDismiss: { coordinator.dismissDetectedMeeting() }
                )
            }

            if !modelManager.areSelectedModelsReady {
                OnboardingBannerView()
            }

            if hardwareProfiler.snapshot.throttleState != .normal {
                ThrottleWarningBanner(state: hardwareProfiler.snapshot.throttleState)
            }

            if let message = coordinator.statusBannerMessage {
                StatusMessageBanner(message: message) {
                    coordinator.statusBannerMessage = nil
                }
            }

            // Tab Header Bar with Decoupled Screen Tracking & Audio Controls
            HStack(spacing: 10) {
                Picker("Section", selection: $coordinator.selectedMainTab) {
                    ForEach(MainTab.allCases) { tab in
                        Label(tab.rawValue, systemImage: tab.systemImage)
                            .tag(tab)
                    }
                }
                .pickerStyle(.segmented)
                .frame(maxWidth: 380)

                Spacer()

                screenTrackingMenuButton
                audioCaptureButton
                updateHeaderButton

                OpenSettingsButton {
                    Image(systemName: "gearshape")
                }
                .help("Open Pulsee Settings")
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .background(Color(NSColor.windowBackgroundColor))

            Divider()

            // Main Content or Global FTS5 Search Results
            if !coordinator.searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                SearchResultsListView()
            } else {
                switch coordinator.selectedMainTab {
                case .live:
                    LiveAndNotesView()
                case .timeline:
                    TimelineView()
                case .tasks:
                    TasksBoardView()
                }
            }
        }
        .searchable(
            text: $coordinator.searchQuery,
            placement: .toolbar,
            prompt: "Search transcripts, screen OCR, notes, tasks (FTS5)"
        )
        .onChange(of: coordinator.searchQuery) { newQuery in
            coordinator.updateSearch(query: newQuery)
        }
        .toolbar {
            ToolbarItemGroup(placement: .automatic) {
                Button {
                    coordinator.copyStandupSummary()
                } label: {
                    Label("Copy Standup", systemImage: "doc.on.clipboard")
                }
                .help("Copy Did / Doing / Need to Do summary to clipboard")

                Button {
                    coordinator.exportSelectedDayMarkdown()
                } label: {
                    Label("Export Markdown", systemImage: "square.and.arrow.up")
                }
                .help("Export activity timeline and tasks as Markdown")
            }
        }
    }

    private var screenTrackingMenuButton: some View {
        let isPaused = coordinator.screenTrackingPausedUntil != nil
        let labelTitle: String
        let iconName: String
        let tintColor: Color

        if coordinator.isScreenTracking {
            labelTitle = "Watching"
            iconName = "eye"
            tintColor = .green
        } else if isPaused {
            labelTitle = "Paused"
            iconName = "pause.circle"
            tintColor = .orange
        } else {
            labelTitle = "Screen Off"
            iconName = "eye.slash"
            tintColor = .secondary
        }

        return Menu {
            if coordinator.isScreenTracking {
                Button("Pause 15 minutes") {
                    coordinator.pauseScreenTracking(minutes: 15)
                }
                Button("Pause 1 hour") {
                    coordinator.pauseScreenTracking(minutes: 60)
                }
                Divider()
                Button("Turn Screen Tracking Off") {
                    coordinator.stopScreenTracking()
                }
            } else {
                Button("Start Watching Screen") {
                    coordinator.resumeScreenTracking()
                }
                if isPaused {
                    Button("Turn Screen Tracking Off") {
                        coordinator.stopScreenTracking()
                    }
                }
            }
        } label: {
            HStack(spacing: 5) {
                Image(systemName: iconName)
                Text(labelTitle)
            }
            .foregroundColor(tintColor)
        }
        .menuStyle(.borderedButton)
        .fixedSize()
        .help("Passive screen tracking controls (independent of microphone recording)")
    }

    private var audioCaptureButton: some View {
        Button {
            coordinator.toggleAudioCapture()
        } label: {
            if coordinator.isAudioCapturing {
                Label("Stop · \(formattedDuration(coordinator.captureElapsedSeconds))", systemImage: "stop.circle.fill")
            } else {
                Label("Record Audio", systemImage: "mic.fill")
            }
        }
        .buttonStyle(.borderedProminent)
        .tint(coordinator.isAudioCapturing ? .red : .accentColor)
        .help("Toggle dual-track microphone (\"Me\") and meeting audio (\"Them\") recording")
    }

    @ViewBuilder
    private var updateHeaderButton: some View {
        switch updateManager.state {
        case .updateAvailable(let info):
            Button {
                coordinator.installAppUpdate()
            } label: {
                Label("Update (\(info.commitsBehind))", systemImage: "arrow.down.circle.fill")
            }
            .buttonStyle(.borderedProminent)
            .tint(.green)
            .help("Pull latest changes, rebuild Pulsee, and relaunch")

        case .checking:
            Button {} label: {
                HStack(spacing: 6) {
                    ProgressView().scaleEffect(0.55)
                    Text("Checking…")
                }
            }
            .buttonStyle(.bordered)
            .disabled(true)

        case .updating:
            Button {} label: {
                HStack(spacing: 6) {
                    ProgressView().scaleEffect(0.55)
                    Text("Updating…")
                }
            }
            .buttonStyle(.bordered)
            .disabled(true)

        default:
            Button {
                coordinator.checkForAppUpdates()
            } label: {
                Image(systemName: "arrow.triangle.2.circlepath")
            }
            .buttonStyle(.bordered)
            .help("Check GitHub for the latest Pulsee build and update in place")
        }
    }

    private func formattedDuration(_ totalSeconds: Int) -> String {
        let mins = totalSeconds / 60
        let secs = totalSeconds % 60
        return String(format: "%02d:%02d", mins, secs)
    }
}

// MARK: - Banners

private struct DetectedMeetingBannerView: View {
    let meeting: DetectedMeeting
    let onRecord: () -> Void
    let onDismiss: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "mic.circle.fill")
                .font(.title3)
                .foregroundColor(.green)
            Text("Call detected in \(meeting.providerName) — record \"Me\" + \"Them\" locally?")
                .font(.caption.weight(.medium))
            Spacer()
            Button("Record") {
                onRecord()
            }
            .buttonStyle(.borderedProminent)
            .tint(.green)
            .controlSize(.small)
            Button("Dismiss") {
                onDismiss()
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 7)
        .background(Color.green.opacity(0.14))
    }
}

private struct UpdateProgressBannerView: View {
    let stage: String

    var body: some View {
        HStack(spacing: 10) {
            ProgressView().scaleEffect(0.65)
            Text(stage)
                .font(.caption.weight(.medium))
            Spacer()
            OpenSettingsButton {
                Text("View Log")
            }
            .controlSize(.small)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .background(Color.accentColor.opacity(0.12))
    }
}

private struct UpdateAvailableBannerView: View {
    let info: UpdateInfo
    let onInstall: () -> Void
    let onDismiss: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "arrow.down.circle.fill")
                .font(.title3)
                .foregroundColor(.green)

            VStack(alignment: .leading, spacing: 2) {
                Text("Update available (\(info.commitsBehind) new commit\(info.commitsBehind == 1 ? "" : "s"))")
                    .font(.subheadline.weight(.semibold))
                if let latest = info.commits.first {
                    Text("\(latest.shortHash) · \(latest.subject)")
                        .font(.caption)
                        .foregroundColor(.secondary)
                        .lineLimit(1)
                } else {
                    Text("\(info.currentShortCommit) → \(info.latestShortCommit)")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
            }

            Spacer()

            if info.canInstallLocally {
                Button("Update & Relaunch") {
                    onInstall()
                }
                .buttonStyle(.borderedProminent)
                .tint(.green)
                .controlSize(.small)
            } else {
                OpenSettingsButton {
                    Text("Open Settings")
                }
                .controlSize(.small)
            }

            Button {
                onDismiss()
            } label: {
                Image(systemName: "xmark")
                    .font(.caption2)
            }
            .buttonStyle(.borderless)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(Color.green.opacity(0.12))
    }
}

private struct OnboardingBannerView: View {
    @EnvironmentObject private var hardwareProfiler: HardwareProfiler
    @EnvironmentObject private var modelManager: ModelManager

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "arrow.down.circle.fill")
                .font(.title3)
                .foregroundColor(.accentColor)

            VStack(alignment: .leading, spacing: 2) {
                Text("Download Local Models for \(hardwareProfiler.activeTier.displayName) Tier")
                    .font(.subheadline.weight(.semibold))
                Text("Detected \(String(format: "%.0f", hardwareProfiler.snapshot.totalRAMGB)) GB RAM · \(hardwareProfiler.snapshot.architecture.displayName). Models are downloaded once to ~/Library/Application Support/Pulsee/Models/.")
                    .font(.caption)
                    .foregroundColor(.secondary)
            }

            Spacer()

            Button("Download Recommended") {
                modelManager.downloadTier(hardwareProfiler.activeTier)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.small)

            OpenSettingsButton {
                Text("Manage Models")
            }
            .controlSize(.small)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(Color.accentColor.opacity(0.1))
    }
}

private struct ThrottleWarningBanner: View {
    let state: PowerThrottleState

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: state.isPaused ? "exclamationmark.triangle.fill" : "leaf.fill")
                .foregroundColor(state.isPaused ? .orange : .yellow)
            Text(state.label)
                .font(.caption.weight(.medium))
            Spacer()
            Text(state.isPaused
                 ? "Background capture & rollups paused."
                 : "Fast heuristic rollups active; local LLM waits for AC power or manual click.")
                .font(.caption)
                .foregroundColor(.secondary)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 6)
        .background((state.isPaused ? Color.orange : Color.yellow).opacity(0.14))
    }
}

private struct StatusMessageBanner: View {
    let message: String
    let onDismiss: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "info.circle")
                .foregroundColor(.secondary)
            Text(message)
                .font(.caption)
                .lineLimit(2)
            Spacer()
            Button {
                onDismiss()
            } label: {
                Image(systemName: "xmark")
                    .font(.caption2)
            }
            .buttonStyle(.borderless)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 6)
        .background(Color.secondary.opacity(0.1))
    }
}

// MARK: - macOS 13.0 Safe Empty State

struct EmptyStateView: View {
    let systemImage: String
    let title: String
    let message: String

    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: systemImage)
                .font(.system(size: 36))
                .foregroundColor(.secondary.opacity(0.7))
            Text(title)
                .font(.headline)
            Text(message)
                .font(.subheadline)
                .foregroundColor(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 360)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(24)
    }
}

// MARK: - Tab 1: Live / Notes with Collapsible Sessions Sidebar

private enum LiveFeedSegment: String, CaseIterable, Identifiable {
    case transcript
    case screen

    var id: String { rawValue }
}

private struct LiveAndNotesView: View {
    @EnvironmentObject private var coordinator: PulseeCoordinator
    @EnvironmentObject private var permissionManager: PermissionManager
    @State private var scratchpadDraft = ""
    @State private var selectedFeed: LiveFeedSegment = .transcript
    @State private var showSessionsSidebar = true

    private var isViewingHistory: Bool {
        coordinator.selectedSessionId != nil
    }

    private var displayedTranscripts: [TranscriptChunk] {
        isViewingHistory ? coordinator.viewedSessionTranscripts : coordinator.liveTranscripts
    }

    private var displayedScreenEvents: [ScreenEvent] {
        isViewingHistory ? coordinator.viewedSessionScreenEvents : coordinator.recentScreenEvents
    }

    private var displayedScratchpad: [ScratchpadNote] {
        isViewingHistory ? coordinator.viewedSessionScratchpad : coordinator.scratchpadNotes
    }

    private var displayedNotesMarkdown: String {
        isViewingHistory ? coordinator.viewedSessionNotesMarkdown : coordinator.streamingNotesMarkdown
    }

    var body: some View {
        HSplitView {
            // Optional Left Sidebar: Past Sessions History
            if showSessionsSidebar {
                SessionsSidebarView()
                    .frame(minWidth: 185, idealWidth: 210, maxWidth: 260)
            }

            // Center Pane: Transcripts / Screen Activity Feed
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 8) {
                    Button {
                        withAnimation(.easeInOut(duration: 0.15)) {
                            showSessionsSidebar.toggle()
                        }
                    } label: {
                        Image(systemName: "sidebar.left")
                    }
                    .buttonStyle(.borderless)
                    .help("Toggle Sessions sidebar")

                    VStack(alignment: .leading, spacing: 2) {
                        if let viewed = coordinator.selectedSession {
                            HStack(spacing: 6) {
                                Text(viewed.title)
                                    .font(.headline)
                                    .lineLimit(1)
                                Button("Back to Live") {
                                    Task { await coordinator.selectSession(nil) }
                                }
                                .controlSize(.mini)
                            }
                            Text(viewed.startedAt, style: .date)
                                .font(.caption2)
                                .foregroundColor(.secondary)
                        } else {
                            Text("Live Feed")
                                .font(.headline)
                            HStack(spacing: 8) {
                                Text("Mic: \(coordinator.activeMicName)")
                                if let backend = coordinator.activeSystemAudioBackend {
                                    Text("· System: \(backend.rawValue)")
                                }
                            }
                            .font(.caption2)
                            .foregroundColor(.secondary)
                        }
                    }

                    Spacer()
                }
                .padding(12)

                if !isViewingHistory && coordinator.isAudioCapturing {
                    HStack(spacing: 16) {
                        AudioMeterRow(label: "Me", level: coordinator.micLevel, color: .accentColor)
                        AudioMeterRow(label: "Them", level: coordinator.systemAudioLevel, color: .green)
                    }
                    .padding(.horizontal, 12)
                    .padding(.bottom, 8)
                }

                // Screen Awareness Status & Permission Callout (Live view)
                if !isViewingHistory && (coordinator.isScreenTracking || coordinator.latestScreenContext != nil || coordinator.screenPermissionsMissing) {
                    VStack(alignment: .leading, spacing: 6) {
                        if coordinator.screenPermissionsMissing {
                            HStack(alignment: .top, spacing: 8) {
                                Image(systemName: "exclamationmark.shield.fill")
                                    .foregroundColor(.orange)
                                    .font(.caption)
                                VStack(alignment: .leading, spacing: 4) {
                                    Text("Accessibility or Screen Recording permission is required to read email & page text (app switches are still logged).")
                                        .font(.caption2)
                                        .foregroundColor(.primary)
                                    HStack(spacing: 6) {
                                        Button("Accessibility") {
                                            Task { await permissionManager.requestAccess(for: .accessibility) }
                                        }
                                        .controlSize(.mini)
                                        Button("Screen Recording") {
                                            Task { await permissionManager.requestAccess(for: .screenRecording) }
                                        }
                                        .controlSize(.mini)
                                        OpenSettingsButton {
                                            Text("Permissions…")
                                        }
                                        .controlSize(.mini)
                                    }
                                }
                                Spacer(minLength: 0)
                            }
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .background(Color.orange.opacity(0.12))
                        } else if let diag = coordinator.screenObserverDiagnosticMessage {
                            HStack(spacing: 6) {
                                Image(systemName: "exclamationmark.triangle")
                                    .font(.caption2)
                                    .foregroundColor(.orange)
                                Text(diag)
                                    .font(.caption2)
                                    .foregroundColor(.secondary)
                                    .lineLimit(2)
                                Spacer(minLength: 0)
                            }
                            .padding(.horizontal, 12)
                            .padding(.vertical, 5)
                            .background(Color.orange.opacity(0.08))
                        }

                        if let ctx = coordinator.latestScreenContext {
                            Button {
                                selectedFeed = .screen
                            } label: {
                                HStack(spacing: 6) {
                                    Image(systemName: ctx.extractionSource.systemImage)
                                        .font(.caption2)
                                    Text("\(ctx.appName) — \(ctx.windowTitle)")
                                        .font(.caption2)
                                        .lineLimit(1)
                                    Spacer()
                                    Text(ctx.extractionSource.displayName)
                                        .font(.caption2)
                                        .foregroundColor(.secondary)
                                }
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 5)
                            .background(Color.secondary.opacity(0.08))
                        } else if coordinator.isScreenTracking {
                            HStack(spacing: 6) {
                                Image(systemName: "eye")
                                    .font(.caption2)
                                    .foregroundColor(.secondary)
                                Text("Screen watcher active — switch to another app (e.g. Mail, Chrome) to capture context")
                                    .font(.caption2)
                                    .foregroundColor(.secondary)
                                    .lineLimit(1)
                                Spacer(minLength: 0)
                            }
                            .padding(.horizontal, 12)
                            .padding(.vertical, 5)
                            .background(Color.secondary.opacity(0.06))
                        }
                    }
                }

                // Feed Switcher: Transcript vs Screen Activity
                HStack {
                    Picker("Feed", selection: $selectedFeed) {
                        Text("Transcript (\(displayedTranscripts.count))").tag(LiveFeedSegment.transcript)
                        Text("Screen Activity (\(displayedScreenEvents.count))").tag(LiveFeedSegment.screen)
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)

                Divider()

                if selectedFeed == .screen {
                    if displayedScreenEvents.isEmpty {
                        EmptyStateView(
                            systemImage: "macwindow",
                            title: isViewingHistory
                                ? "No screen activity recorded in this session"
                                : (coordinator.isScreenTracking ? "Waiting for app switch…" : "Screen tracking is off"),
                            message: isViewingHistory
                                ? "Switch back to Live to see passive daily screen context."
                                : "Toggle Watching on in the top bar and switch to Mail, Chrome, Xcode, or another app."
                        )
                    } else {
                        ScrollView {
                            LazyVStack(alignment: .leading, spacing: 8) {
                                ForEach(displayedScreenEvents) { event in
                                    ScreenEventRowView(event: event)
                                }
                            }
                            .padding(12)
                        }
                    }
                } else {
                    if displayedTranscripts.isEmpty {
                        EmptyStateView(
                            systemImage: "waveform",
                            title: isViewingHistory
                                ? "No transcript in this session"
                                : (coordinator.isAudioCapturing ? "Listening locally…" : "No live transcript yet"),
                            message: isViewingHistory
                                ? "Select another session from the sidebar or switch back to Live."
                                : "Click Record Audio to transcribe microphone (\"Me\") and meeting audio (\"Them\") on-device. Passive screen tracking runs separately."
                        )
                    } else {
                        ScrollViewReader { proxy in
                            ScrollView {
                                LazyVStack(alignment: .leading, spacing: 10) {
                                    ForEach(displayedTranscripts) { chunk in
                                        TranscriptRowView(chunk: chunk)
                                            .id(chunk.id)
                                    }
                                }
                                .padding(12)
                            }
                            .onChange(of: displayedTranscripts.count) { _ in
                                if !isViewingHistory, let lastId = displayedTranscripts.last?.id {
                                    withAnimation {
                                        proxy.scrollTo(lastId, anchor: .bottom)
                                    }
                                }
                            }
                        }
                    }
                }
            }
            .frame(minWidth: 340)

            // Right Pane: Scratchpad + AI Meeting Notes
            VStack(alignment: .leading, spacing: 0) {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Scratchpad")
                        .font(.headline)

                    HStack(spacing: 8) {
                        TextField("Add note, decision, or TODO: follow-up…", text: $scratchpadDraft)
                            .textFieldStyle(.roundedBorder)
                            .onSubmit {
                                coordinator.saveScratchpadNote(scratchpadDraft)
                                scratchpadDraft = ""
                            }
                        Button("Add") {
                            coordinator.saveScratchpadNote(scratchpadDraft)
                            scratchpadDraft = ""
                        }
                        .disabled(scratchpadDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }

                    if !displayedScratchpad.isEmpty {
                        ScrollView {
                            LazyVStack(alignment: .leading, spacing: 6) {
                                ForEach(displayedScratchpad.prefix(15)) { note in
                                    HStack(alignment: .top, spacing: 8) {
                                        Text(note.createdAt, style: .time)
                                            .font(.caption2.monospacedDigit())
                                            .foregroundColor(.secondary)
                                        Text(note.content)
                                            .font(.caption)
                                            .textSelection(.enabled)
                                        Spacer()
                                    }
                                    .padding(6)
                                    .background(Color.secondary.opacity(0.06))
                                    .cornerRadius(6)
                                }
                            }
                        }
                        .frame(maxHeight: 140)
                    }
                }
                .padding(12)

                Divider()

                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text(isViewingHistory ? "Session Notes" : "Structured Meeting Notes")
                            .font(.headline)
                        Spacer()
                        Button {
                            Task { await coordinator.generateMeetingNotes() }
                        } label: {
                            if coordinator.isSynthesizingNotes {
                                HStack(spacing: 6) {
                                    ProgressView().scaleEffect(0.6)
                                    Text("Synthesizing…")
                                }
                            } else {
                                Label("Generate Notes", systemImage: "sparkles")
                            }
                        }
                        .disabled(coordinator.isSynthesizingNotes)
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                    }

                    if displayedNotesMarkdown.isEmpty {
                        EmptyStateView(
                            systemImage: "note.text",
                            title: "Ready to synthesize",
                            message: "Click Generate Notes to summarize this session using your local GGUF model."
                        )
                    } else {
                        ScrollView {
                            Text(displayedNotesMarkdown)
                                .font(.body)
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(10)
                                .background(Color(NSColor.textBackgroundColor))
                                .cornerRadius(8)
                        }
                    }
                }
                .padding(12)
            }
            .frame(minWidth: 320)
        }
    }
}

private struct SessionsSidebarView: View {
    @EnvironmentObject private var coordinator: PulseeCoordinator

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("Sessions")
                    .font(.caption.weight(.semibold))
                    .foregroundColor(.secondary)
                Spacer()
                Text("\(coordinator.sessions.count)")
                    .font(.caption2.monospacedDigit())
                    .foregroundColor(.secondary)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)

            Divider()

            ScrollView {
                LazyVStack(alignment: .leading, spacing: 4) {
                    // Live / Today row
                    Button {
                        Task { await coordinator.selectSession(nil) }
                    } label: {
                        HStack(spacing: 6) {
                            Circle()
                                .fill(coordinator.isAudioCapturing ? Color.red : (coordinator.isScreenTracking ? Color.green : Color.secondary.opacity(0.4)))
                                .frame(width: 7, height: 7)
                            Text("Live / Today")
                                .font(.caption.weight(.semibold))
                            Spacer()
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 6)
                        .background(coordinator.selectedSessionId == nil ? Color.accentColor.opacity(0.16) : Color.clear)
                        .cornerRadius(6)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)

                    if coordinator.sessions.isEmpty {
                        Text("Recorded calls & voice notes will appear here.")
                            .font(.caption2)
                            .foregroundColor(.secondary)
                            .padding(8)
                    } else {
                        ForEach(coordinator.sessions) { session in
                            Button {
                                Task { await coordinator.selectSession(session) }
                            } label: {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(session.title)
                                        .font(.caption.weight(.medium))
                                        .lineLimit(1)
                                    HStack(spacing: 4) {
                                        Text(session.startedAt, style: .date)
                                        Text("·")
                                        Text(session.startedAt, style: .time)
                                    }
                                    .font(.caption2.monospacedDigit())
                                    .foregroundColor(.secondary)
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 6)
                                .background(coordinator.selectedSessionId == session.id ? Color.accentColor.opacity(0.16) : Color.clear)
                                .cornerRadius(6)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .contextMenu {
                                Button("Delete Session", role: .destructive) {
                                    coordinator.deleteSession(session)
                                }
                            }
                        }
                    }
                }
                .padding(8)
            }
        }
        .background(Color(NSColor.controlBackgroundColor).opacity(0.45))
    }
}

private struct TranscriptRowView: View {
    let chunk: TranscriptChunk

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Text(chunk.speaker.displayName)
                .font(.caption.weight(.semibold))
                .foregroundColor(chunk.speaker == .me ? .accentColor : .green)
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background((chunk.speaker == .me ? Color.accentColor : Color.green).opacity(0.12))
                .clipShape(Capsule())
                .frame(width: 54)

            VStack(alignment: .leading, spacing: 2) {
                Text(chunk.text)
                    .font(.body)
                    .textSelection(.enabled)
                Text(chunk.startedAt, style: .time)
                    .font(.caption2.monospacedDigit())
                    .foregroundColor(.secondary)
            }
            Spacer()
        }
    }
}

private struct ScreenEventRowView: View {
    @EnvironmentObject private var coordinator: PulseeCoordinator
    let event: ScreenEvent

    private var badgeColor: Color {
        switch event.extractionSource {
        case .accessibility: return .green
        case .visionOCR: return .blue
        case .windowMetadata: return .orange
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: event.extractionSource.systemImage)
                    .font(.caption2)
                    .foregroundColor(badgeColor)
                Text(event.appName)
                    .font(.caption.weight(.semibold))
                Text("— \(event.windowTitle)")
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .lineLimit(1)
                Spacer()
                Text(event.extractionSource.displayName)
                    .font(.caption2.weight(.medium))
                    .foregroundColor(badgeColor)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 1)
                    .background(badgeColor.opacity(0.12))
                    .clipShape(Capsule())
                Text(event.capturedAt, style: .time)
                    .font(.caption2.monospacedDigit())
                    .foregroundColor(.secondary)

                Menu {
                    Button {
                        coordinator.ignoreApp(bundleId: event.appBundleId, appName: event.appName, purgeExisting: false)
                    } label: {
                        Label("Ignore \"\(event.appName)\"", systemImage: "hand.raised")
                    }
                    Button(role: .destructive) {
                        coordinator.ignoreApp(bundleId: event.appBundleId, appName: event.appName, purgeExisting: true)
                    } label: {
                        Label("Ignore & Delete Past Entries", systemImage: "trash")
                    }
                } label: {
                    Image(systemName: "ellipsis.circle")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
                .menuStyle(.borderlessButton)
                .frame(width: 20)
            }

            Text(event.extractedText)
                .font(.caption)
                .foregroundColor(.secondary)
                .lineLimit(3)
                .textSelection(.enabled)
        }
        .padding(10)
        .background(Color(NSColor.controlBackgroundColor))
        .cornerRadius(8)
        .overlay(
            RoundedRectangle(cornerRadius: 8)
                .stroke(Color.secondary.opacity(0.14), lineWidth: 1)
        )
    }
}

// MARK: - Tab 2: Timeline (Expandable Activity Cards)

private struct TimelineView: View {
    @EnvironmentObject private var coordinator: PulseeCoordinator

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                DatePicker(
                    "Day",
                    selection: $coordinator.selectedTimelineDate,
                    displayedComponents: .date
                )
                .labelsHidden()
                .onChange(of: coordinator.selectedTimelineDate) { _ in
                    Task { await coordinator.reloadActivityCards() }
                }

                Spacer()

                if let last = coordinator.lastRollupTime {
                    Text("Last rollup: \(last, style: .relative) ago")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }

                Button {
                    Task { await coordinator.runRollupNow(force: true) }
                } label: {
                    if coordinator.isRunningRollup {
                        HStack(spacing: 6) {
                            ProgressView().scaleEffect(0.6)
                            Text("Synthesizing…")
                        }
                    } else {
                        Label("Run Rollup Now", systemImage: "sparkles")
                    }
                }
                .disabled(coordinator.isRunningRollup)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)

            Divider()

            if coordinator.activityCards.isEmpty {
                let pendingMessage: String = {
                    if !coordinator.recentScreenEvents.isEmpty || !coordinator.liveTranscripts.isEmpty {
                        return "\(coordinator.recentScreenEvents.count) screen event(s) and \(coordinator.liveTranscripts.count) transcript(s) captured. Click Run Rollup Now to synthesize Activity Cards immediately."
                    }
                    return "Watch your screen or record a call, then click Run Rollup Now to synthesize Activity Cards locally."
                }()
                EmptyStateView(
                    systemImage: "timeline.selection",
                    title: "No activity cards for this day",
                    message: pendingMessage
                )
            } else {
                ScrollView {
                    LazyVStack(spacing: 12) {
                        ForEach(coordinator.activityCards) { card in
                            ActivityCardRowView(card: card)
                        }
                    }
                    .padding(16)
                }
            }
        }
    }
}

private struct ActivityCardRowView: View {
    @EnvironmentObject private var coordinator: PulseeCoordinator
    let card: ActivityCard
    @State private var isExpanded = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Button {
                    withAnimation(.easeInOut(duration: 0.15)) {
                        isExpanded.toggle()
                    }
                    if isExpanded {
                        Task { await coordinator.loadEvidence(for: card) }
                    }
                } label: {
                    Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                        .font(.caption.weight(.semibold))
                        .foregroundColor(.secondary)
                        .frame(width: 14)
                }
                .buttonStyle(.plain)

                Label(card.category.displayName, systemImage: card.category.systemImage)
                    .font(.caption.weight(.medium))
                    .foregroundColor(.accentColor)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(Color.accentColor.opacity(0.12))
                    .clipShape(Capsule())

                Text(card.primaryApp)
                    .font(.caption)
                    .foregroundColor(.secondary)

                Spacer()

                HStack(spacing: 4) {
                    Text(card.startedAt, style: .time)
                    Text("–")
                    Text(card.endedAt, style: .time)
                }
                .font(.caption.monospacedDigit())
                .foregroundColor(.secondary)

                Menu {
                    Button {
                        coordinator.ignoreApp(bundleId: "", appName: card.primaryApp, purgeExisting: true)
                    } label: {
                        Label("Ignore \"\(card.primaryApp)\" & Remove Cards", systemImage: "hand.raised")
                    }
                    Divider()
                    Button(role: .destructive) {
                        coordinator.deleteActivityCard(card)
                    } label: {
                        Label("Delete Card", systemImage: "trash")
                    }
                } label: {
                    Image(systemName: "ellipsis.circle")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
                .menuStyle(.borderlessButton)
                .frame(width: 22)
            }

            Text(card.title)
                .font(.headline)

            Text(card.summary)
                .font(.subheadline)
                .foregroundColor(.secondary)
                .textSelection(.enabled)

            if isExpanded {
                Divider()
                evidenceSection
            } else {
                HStack {
                    Text("\(card.sourceCount) signal(s) · Click arrow to inspect")
                        .font(.caption2)
                        .foregroundColor(.secondary)
                    Spacer()
                }
            }
        }
        .padding(14)
        .background(Color(NSColor.controlBackgroundColor))
        .cornerRadius(10)
        .overlay(
            RoundedRectangle(cornerRadius: 10)
                .stroke(Color.secondary.opacity(0.15), lineWidth: 1)
        )
    }

    @ViewBuilder
    private var evidenceSection: some View {
        if let evidence = coordinator.cardEvidenceById[card.id] {
            if evidence.screenEvents.isEmpty && evidence.transcripts.isEmpty {
                Text("No underlying screen snippets or transcripts found for this time window.")
                    .font(.caption2)
                    .foregroundColor(.secondary)
            } else {
                VStack(alignment: .leading, spacing: 8) {
                    if !evidence.screenEvents.isEmpty {
                        Text("Screen Context (\(evidence.screenEvents.count))")
                            .font(.caption.weight(.semibold))
                        ForEach(evidence.screenEvents.prefix(6)) { event in
                            VStack(alignment: .leading, spacing: 2) {
                                HStack {
                                    Text(event.windowTitle)
                                        .font(.caption2.weight(.medium))
                                        .lineLimit(1)
                                    Spacer()
                                    Text(event.capturedAt, style: .time)
                                        .font(.caption2.monospacedDigit())
                                        .foregroundColor(.secondary)
                                }
                                Text(event.extractedText)
                                    .font(.caption2)
                                    .foregroundColor(.secondary)
                                    .lineLimit(2)
                                    .textSelection(.enabled)
                            }
                            .padding(6)
                            .background(Color.secondary.opacity(0.06))
                            .cornerRadius(6)
                        }
                    }

                    if !evidence.transcripts.isEmpty {
                        Text("Transcript Snippets (\(evidence.transcripts.count))")
                            .font(.caption.weight(.semibold))
                        ForEach(evidence.transcripts.prefix(6)) { chunk in
                            HStack(alignment: .top, spacing: 6) {
                                Text(chunk.speaker.displayName)
                                    .font(.caption2.weight(.semibold))
                                    .foregroundColor(chunk.speaker == .me ? .accentColor : .green)
                                Text(chunk.text)
                                    .font(.caption2)
                                    .textSelection(.enabled)
                                Spacer()
                            }
                            .padding(6)
                            .background(Color.secondary.opacity(0.06))
                            .cornerRadius(6)
                        }
                    }
                }
            }
        } else {
            HStack(spacing: 6) {
                ProgressView().scaleEffect(0.55)
                Text("Loading evidence…")
                    .font(.caption2)
                    .foregroundColor(.secondary)
            }
        }
    }
}

// MARK: - Tab 3: Interactive Tasks (Did / Doing / Need to Do)

private struct TasksBoardView: View {
    @EnvironmentObject private var coordinator: PulseeCoordinator
    @State private var newTaskTitle = ""
    @State private var newTaskBucket: TaskBucket = .needToDo

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                TextField("Add a manual task…", text: $newTaskTitle)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit {
                        submitTask()
                    }

                Picker("Column", selection: $newTaskBucket) {
                    ForEach(TaskBucket.allCases) { bucket in
                        Text(bucket.displayName).tag(bucket)
                    }
                }
                .frame(width: 130)

                Button("Add Task") {
                    submitTask()
                }
                .buttonStyle(.borderedProminent)
                .disabled(newTaskTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

                Divider()
                    .frame(height: 18)

                Picker("Did Filter", selection: $coordinator.taskDateFilter) {
                    ForEach(TaskDateFilter.allCases) { filter in
                        Text(filter.rawValue).tag(filter)
                    }
                }
                .pickerStyle(.segmented)
                .frame(width: 118)
                .help("Filter completed (Did) tasks to Today or All history")
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)

            Divider()

            HStack(alignment: .top, spacing: 12) {
                ForEach(TaskBucket.allCases) { bucket in
                    TaskColumnView(bucket: bucket, items: coordinator.filteredTasks(in: bucket))
                }
            }
            .padding(16)
        }
    }

    private func submitTask() {
        coordinator.addManualTask(title: newTaskTitle, bucket: newTaskBucket)
        newTaskTitle = ""
    }
}

private struct TaskColumnView: View {
    @EnvironmentObject private var coordinator: PulseeCoordinator
    let bucket: TaskBucket
    let items: [TaskItem]

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label(bucket.displayName, systemImage: bucket.systemImage)
                    .font(.headline)
                Spacer()
                Text("\(items.count)")
                    .font(.caption.monospacedDigit())
                    .foregroundColor(.secondary)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Color.secondary.opacity(0.15))
                    .clipShape(Capsule())
            }

            if items.isEmpty {
                Text(bucket == .did && coordinator.taskDateFilter == .today ? "No items completed today" : "No items")
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .frame(maxWidth: .infinity, minHeight: 80)
                    .background(Color.secondary.opacity(0.05))
                    .cornerRadius(8)
            } else {
                ScrollView {
                    LazyVStack(spacing: 8) {
                        ForEach(items) { item in
                            TaskCardView(item: item)
                        }
                    }
                }
            }
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(12)
        .background(Color(NSColor.controlBackgroundColor).opacity(0.6))
        .cornerRadius(10)
    }
}

private struct TaskCardView: View {
    @EnvironmentObject private var coordinator: PulseeCoordinator
    let item: TaskItem
    @State private var isEditing = false
    @State private var draftTitle = ""
    @State private var draftDetails = ""
    @State private var draftPriority: TaskPriority = .medium

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if isEditing {
                VStack(alignment: .leading, spacing: 6) {
                    TextField("Task title", text: $draftTitle)
                        .textFieldStyle(.roundedBorder)
                    TextField("Details (optional)", text: $draftDetails)
                        .textFieldStyle(.roundedBorder)
                    HStack {
                        Picker("Priority", selection: $draftPriority) {
                            ForEach(TaskPriority.allCases, id: \.self) { p in
                                Text(p.displayName).tag(p)
                            }
                        }
                        .frame(width: 110)
                        Spacer()
                        Button("Cancel") {
                            isEditing = false
                        }
                        .controlSize(.small)
                        Button("Save") {
                            coordinator.updateTask(item, title: draftTitle, details: draftDetails, priority: draftPriority)
                            isEditing = false
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                        .disabled(draftTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                }
            } else {
                HStack(alignment: .top, spacing: 8) {
                    Button {
                        coordinator.toggleTaskDone(item)
                    } label: {
                        Image(systemName: item.bucket == .did ? "checkmark.circle.fill" : "circle")
                            .foregroundColor(item.bucket == .did ? .green : .secondary)
                    }
                    .buttonStyle(.plain)
                    .help(item.bucket == .did ? "Reopen task" : "Mark as Did")

                    VStack(alignment: .leading, spacing: 2) {
                        Text(item.title)
                            .font(.subheadline.weight(.medium))
                            .strikethrough(item.bucket == .did, color: .secondary)
                            .foregroundColor(item.bucket == .did ? .secondary : .primary)
                            .textSelection(.enabled)
                        if !item.details.isEmpty {
                            Text(item.details)
                                .font(.caption)
                                .foregroundColor(.secondary)
                                .textSelection(.enabled)
                        }
                    }

                    Spacer(minLength: 4)
                    priorityBadge
                }

                HStack(spacing: 6) {
                    if item.bucket == .needToDo {
                        Button {
                            coordinator.moveTask(item, to: .doing)
                        } label: {
                            Label("Start", systemImage: "arrow.right")
                                .font(.caption2)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.mini)
                    }

                    Button {
                        draftTitle = item.title
                        draftDetails = item.details
                        draftPriority = item.priority
                        isEditing = true
                    } label: {
                        Image(systemName: "pencil")
                            .font(.caption2)
                    }
                    .buttonStyle(.borderless)
                    .help("Edit task")

                    Menu {
                        ForEach(TaskBucket.allCases) { target in
                            if target != item.bucket {
                                Button("Move to \(target.displayName)") {
                                    coordinator.moveTask(item, to: target)
                                }
                            }
                        }
                        Divider()
                        Button("Delete", role: .destructive) {
                            coordinator.deleteTask(item)
                        }
                    } label: {
                        Image(systemName: "ellipsis.circle")
                            .font(.caption)
                    }
                    .menuStyle(.borderlessButton)
                    .frame(width: 22)

                    Spacer()

                    if let sourceLabel = sourceBadgeLabel {
                        Button {
                            coordinator.openTaskSource(item)
                        } label: {
                            HStack(spacing: 2) {
                                Image(systemName: "link")
                                Text(sourceLabel)
                                    .lineLimit(1)
                            }
                            .font(.caption2)
                            .foregroundColor(.accentColor)
                        }
                        .buttonStyle(.plain)
                        .help("Jump to originating session or app")
                    } else {
                        Text(item.sourceType == .manual ? "Manual" : "Auto")
                            .font(.caption2)
                            .foregroundColor(.secondary)
                    }
                }
            }
        }
        .padding(10)
        .background(Color(NSColor.textBackgroundColor))
        .cornerRadius(8)
        .overlay(
            RoundedRectangle(cornerRadius: 8)
                .stroke(Color.secondary.opacity(0.15), lineWidth: 1)
        )
    }

    private var sourceBadgeLabel: String? {
        guard let ref = item.sourceRefId, !ref.isEmpty else { return nil }
        if ref.hasPrefix("session:") {
            return "Meeting"
        }
        if ref.hasPrefix("app:") {
            return String(ref.dropFirst(4))
        }
        return nil
    }

    private var priorityBadge: some View {
        let color: Color = {
            switch item.priority {
            case .high: return .red
            case .medium: return .orange
            case .low: return .secondary
            }
        }()
        return Text(item.priority.displayName)
            .font(.caption2)
            .foregroundColor(color)
            .padding(.horizontal, 5)
            .padding(.vertical, 1)
            .background(color.opacity(0.12))
            .clipShape(Capsule())
    }
}

// MARK: - FTS5 Search Results

private struct SearchResultsListView: View {
    @EnvironmentObject private var coordinator: PulseeCoordinator

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("Search Results (\(coordinator.searchResults.count))")
                    .font(.headline)
                Spacer()
                Button("Clear") {
                    coordinator.searchQuery = ""
                }
                .controlSize(.small)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)

            Divider()

            if coordinator.searchResults.isEmpty {
                EmptyStateView(
                    systemImage: "magnifyingglass",
                    title: "No matches found",
                    message: "Try another keyword across transcripts, screen OCR, scratchpad notes, activity cards, or tasks."
                )
            } else {
                List(coordinator.searchResults) { result in
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text(result.sourceDisplayName)
                                .font(.caption2.weight(.semibold))
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Color.accentColor.opacity(0.12))
                                .clipShape(Capsule())
                            Text(result.title)
                                .font(.subheadline.weight(.medium))
                            Spacer()
                            Text(result.speakerOrApp)
                                .font(.caption)
                                .foregroundColor(.secondary)
                            Text(result.occurredAt, style: .date)
                                .font(.caption2)
                                .foregroundColor(.secondary)
                        }
                        Text(result.snippet)
                            .font(.caption)
                            .foregroundColor(.secondary)
                            .textSelection(.enabled)
                    }
                    .padding(.vertical, 4)
                }
            }
        }
    }
}

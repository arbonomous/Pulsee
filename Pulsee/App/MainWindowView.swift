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
        .tint(PulseeTheme.brandAmber)
    }

    private var mainWorkspace: some View {
        NavigationSplitView {
            sidebarContent
                .navigationSplitViewColumnWidth(min: 205, ideal: 225, max: 270)
        } detail: {
            detailContent
        }
        .searchable(
            text: $coordinator.searchQuery,
            placement: .toolbar,
            prompt: "Search transcripts, emails, notes, tasks"
        )
        .onChange(of: coordinator.searchQuery) { newQuery in
            coordinator.updateSearch(query: newQuery)
        }
        .toolbar {
            ToolbarItemGroup(placement: .automatic) {
                toolbarScreenMenu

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
                .tint(coordinator.isAudioCapturing ? .red : PulseeTheme.brandCoral)
                .help("Toggle dual-track microphone (\"Me\") and meeting audio (\"Them\") recording")

                toolbarUpdateButton

                Button {
                    coordinator.copyStandupSummary()
                } label: {
                    Image(systemName: "doc.on.clipboard")
                }
                .help("Copy Did / Doing / Need to Do summary")

                Button {
                    coordinator.exportSelectedDayMarkdown()
                } label: {
                    Image(systemName: "square.and.arrow.up")
                }
                .help("Export activity timeline & tasks as Markdown")

                OpenSettingsButton {
                    Image(systemName: "gearshape")
                }
                .help("Open Pulsee Settings")
            }
        }
    }

    // MARK: - Translucent Native Sidebar

    private var sidebarContent: some View {
        VStack(alignment: .leading, spacing: 0) {
            // Brand Header
            HStack(spacing: 10) {
                PulseeBrandIconView(size: 28)

                VStack(alignment: .leading, spacing: 1) {
                    Text("Pulsee")
                        .font(.headline.weight(.semibold))
                    Text("On-Device")
                        .font(.caption2)
                        .foregroundColor(.secondary)
                }

                Spacer()

                Text(hardwareProfiler.activeTier.displayName)
                    .font(.caption2.weight(.medium))
                    .foregroundColor(PulseeTheme.brandAmber)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(PulseeTheme.brandAmber.opacity(0.14))
                    .clipShape(Capsule())
            }
            .padding(.horizontal, 14)
            .padding(.top, 12)
            .padding(.bottom, 10)

            Divider()
                .opacity(0.5)

            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    // Workspace Navigation
                    VStack(alignment: .leading, spacing: 3) {
                        Text("WORKSPACE")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundColor(.secondary)
                            .padding(.horizontal, 10)
                            .padding(.bottom, 2)

                        sidebarNavRow(
                            tab: .live,
                            badgeCount: coordinator.isAudioCapturing ? coordinator.liveTranscripts.count : nil,
                            badgeColor: .red
                        )
                        sidebarNavRow(
                            tab: .timeline,
                            badgeCount: coordinator.activityCards.isEmpty ? nil : coordinator.activityCards.count,
                            badgeColor: PulseeTheme.brandAmber
                        )
                        sidebarNavRow(
                            tab: .tasks,
                            badgeCount: openTaskCount > 0 ? openTaskCount : nil,
                            badgeColor: PulseeTheme.brandCoral
                        )
                    }

                    // Sessions History
                    VStack(alignment: .leading, spacing: 3) {
                        HStack {
                            Text("SESSIONS")
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundColor(.secondary)
                            Spacer()
                            if !coordinator.sessions.isEmpty {
                                Text("\(coordinator.sessions.count)")
                                    .font(.caption2.monospacedDigit())
                                    .foregroundColor(.secondary)
                            }
                        }
                        .padding(.horizontal, 10)
                        .padding(.bottom, 2)

                        Button {
                            coordinator.selectedMainTab = .live
                            Task { await coordinator.selectSession(nil) }
                        } label: {
                            HStack(spacing: 8) {
                                Circle()
                                    .fill(liveDotColor)
                                    .frame(width: 7, height: 7)
                                Text("Live / Today")
                                    .font(.subheadline.weight(.medium))
                                Spacer()
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(
                                coordinator.selectedMainTab == .live && coordinator.selectedSessionId == nil
                                    ? PulseeTheme.brandAmber.opacity(0.16)
                                    : Color.clear
                            )
                            .cornerRadius(7)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)

                        if coordinator.sessions.isEmpty {
                            Text("Recorded calls & voice notes appear here.")
                                .font(.caption2)
                                .foregroundColor(.secondary)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 4)
                        } else {
                            ForEach(coordinator.sessions) { session in
                                let isSelected = coordinator.selectedMainTab == .live && coordinator.selectedSessionId == session.id
                                Button {
                                    coordinator.selectedMainTab = .live
                                    Task { await coordinator.selectSession(session) }
                                } label: {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(session.title)
                                            .font(.caption.weight(isSelected ? .semibold : .medium))
                                            .foregroundColor(isSelected ? .primary : .primary.opacity(0.88))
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
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 5)
                                    .background(isSelected ? PulseeTheme.brandAmber.opacity(0.16) : Color.clear)
                                    .cornerRadius(7)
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
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 12)
            }

            Divider()
                .opacity(0.5)

            // Bottom Screen Status Card
            sidebarScreenStatusFooter
                .padding(10)
        }
    }

    private func sidebarNavRow(tab: MainTab, badgeCount: Int?, badgeColor: Color) -> some View {
        let isActive = coordinator.selectedMainTab == tab
            && (tab != .live || coordinator.selectedSessionId == nil)
        return Button {
            coordinator.selectedMainTab = tab
            if tab != .live {
                coordinator.searchQuery = ""
            }
        } label: {
            HStack(spacing: 9) {
                Image(systemName: tab.systemImage)
                    .font(.subheadline)
                    .foregroundColor(isActive ? PulseeTheme.brandCoral : .secondary)
                    .frame(width: 18)
                Text(tab.rawValue)
                    .font(.subheadline.weight(isActive ? .semibold : .regular))
                    .foregroundColor(isActive ? .primary : .primary.opacity(0.88))
                Spacer()
                if let count = badgeCount {
                    Text("\(count)")
                        .font(.caption2.monospacedDigit().weight(.medium))
                        .foregroundColor(isActive ? badgeColor : .secondary)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1)
                        .background(isActive ? badgeColor.opacity(0.16) : PulseeTheme.subtleFill)
                        .clipShape(Capsule())
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(isActive ? PulseeTheme.brandAmber.opacity(0.15) : Color.clear)
            .cornerRadius(7)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private var sidebarScreenStatusFooter: some View {
        let isPaused = coordinator.screenTrackingPausedUntil != nil
        let statusColor: Color = coordinator.isScreenTracking ? .green : (isPaused ? PulseeTheme.brandAmber : .secondary)
        let title = coordinator.isScreenTracking ? "Watching Screen" : (isPaused ? "Tracking Paused" : "Screen Off")
        let subtitle: String = {
            if coordinator.isScreenTracking, let ctx = coordinator.latestScreenContext {
                return ctx.appName
            }
            if isPaused { return "Privacy pause active" }
            return "Click to configure"
        }()

        return Menu {
            if coordinator.isScreenTracking {
                Button("Pause 15 minutes") { coordinator.pauseScreenTracking(minutes: 15) }
                Button("Pause 1 hour") { coordinator.pauseScreenTracking(minutes: 60) }
                Divider()
                Button("Turn Screen Tracking Off") { coordinator.stopScreenTracking() }
            } else {
                Button("Start Watching Screen") { coordinator.resumeScreenTracking() }
                if isPaused {
                    Button("Turn Screen Tracking Off") { coordinator.stopScreenTracking() }
                }
            }
        } label: {
            HStack(spacing: 8) {
                Circle()
                    .fill(statusColor)
                    .frame(width: 8, height: 8)
                VStack(alignment: .leading, spacing: 1) {
                    Text(title)
                        .font(.caption.weight(.semibold))
                        .foregroundColor(.primary)
                    Text(subtitle)
                        .font(.caption2)
                        .foregroundColor(.secondary)
                        .lineLimit(1)
                }
                Spacer()
                Image(systemName: "chevron.up.chevron.down")
                    .font(.caption2)
                    .foregroundColor(.secondary)
            }
            .padding(8)
            .background(PulseeTheme.subtleFill)
            .cornerRadius(8)
            .overlay(
                RoundedRectangle(cornerRadius: 8)
                    .stroke(PulseeTheme.hairline, lineWidth: 1)
            )
            .contentShape(Rectangle())
        }
        .menuStyle(.borderlessButton)
    }

    // MARK: - Main Detail Content

    private var detailContent: some View {
        VStack(spacing: 0) {
            // Contextual Action Banners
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
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - Unified Toolbar Helpers

    private var toolbarScreenMenu: some View {
        let isPaused = coordinator.screenTrackingPausedUntil != nil
        let labelTitle = coordinator.isScreenTracking ? "Watching" : (isPaused ? "Paused" : "Screen Off")
        let iconName = coordinator.isScreenTracking ? "eye" : (isPaused ? "pause.circle" : "eye.slash")
        let tintColor: Color = coordinator.isScreenTracking ? .green : (isPaused ? PulseeTheme.brandAmber : .secondary)

        return Menu {
            if coordinator.isScreenTracking {
                Button("Pause 15 minutes") { coordinator.pauseScreenTracking(minutes: 15) }
                Button("Pause 1 hour") { coordinator.pauseScreenTracking(minutes: 60) }
                Divider()
                Button("Turn Screen Tracking Off") { coordinator.stopScreenTracking() }
            } else {
                Button("Start Watching Screen") { coordinator.resumeScreenTracking() }
                if isPaused {
                    Button("Turn Screen Tracking Off") { coordinator.stopScreenTracking() }
                }
            }
        } label: {
            Label(labelTitle, systemImage: iconName)
                .foregroundColor(tintColor)
        }
        .help("Passive screen tracking controls")
    }

    @ViewBuilder
    private var toolbarUpdateButton: some View {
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
            ProgressView().scaleEffect(0.55)
                .help("Checking GitHub for updates…")

        case .updating:
            ProgressView().scaleEffect(0.55)
                .help("Updating Pulsee…")

        default:
            Button {
                coordinator.checkForAppUpdates()
            } label: {
                Image(systemName: "arrow.triangle.2.circlepath")
            }
            .help("Check GitHub for the latest Pulsee build")
        }
    }

    private var openTaskCount: Int {
        coordinator.tasks(in: .doing).count + coordinator.tasks(in: .needToDo).count
    }

    private var liveDotColor: Color {
        if coordinator.isAudioCapturing { return .red }
        if coordinator.isScreenTracking { return .green }
        if coordinator.screenTrackingPausedUntil != nil { return PulseeTheme.brandAmber }
        return .secondary.opacity(0.4)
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
            PulseeBrandIconView(size: 20)
            Text("Call detected in \(meeting.providerName) — record \"Me\" + \"Them\" locally?")
                .font(.caption.weight(.medium))
            Spacer()
            Button("Record") {
                onRecord()
            }
            .buttonStyle(.borderedProminent)
            .tint(PulseeTheme.brandCoral)
            .controlSize(.small)
            Button("Dismiss") {
                onDismiss()
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .background(PulseeTheme.brandAmber.opacity(0.14))
    }
}

private struct UpdateProgressBannerView: View {
    let stage: String

    var body: some View {
        HStack(spacing: 10) {
            ProgressView().scaleEffect(0.6)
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
        .background(PulseeTheme.brandAmber.opacity(0.12))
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
        .padding(.vertical, 9)
        .background(Color.green.opacity(0.11))
    }
}

private struct OnboardingBannerView: View {
    @EnvironmentObject private var hardwareProfiler: HardwareProfiler
    @EnvironmentObject private var modelManager: ModelManager

    var body: some View {
        HStack(spacing: 12) {
            PulseeBrandIconView(size: 22)

            VStack(alignment: .leading, spacing: 2) {
                Text("Download Local Models for \(hardwareProfiler.activeTier.displayName) Tier")
                    .font(.subheadline.weight(.semibold))
                Text("Detected \(String(format: "%.0f", hardwareProfiler.snapshot.totalRAMGB)) GB RAM · \(hardwareProfiler.snapshot.architecture.displayName). Stored locally in Application Support.")
                    .font(.caption)
                    .foregroundColor(.secondary)
            }

            Spacer()

            Button("Download Recommended") {
                modelManager.downloadTier(hardwareProfiler.activeTier)
            }
            .buttonStyle(.borderedProminent)
            .tint(PulseeTheme.brandCoral)
            .controlSize(.small)

            OpenSettingsButton {
                Text("Manage Models")
            }
            .controlSize(.small)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 9)
        .background(PulseeTheme.brandAmber.opacity(0.10))
    }
}

private struct ThrottleWarningBanner: View {
    let state: PowerThrottleState

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: state.isPaused ? "exclamationmark.triangle.fill" : "leaf.fill")
                .foregroundColor(state.isPaused ? .orange : PulseeTheme.brandAmber)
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
        .background((state.isPaused ? Color.orange : PulseeTheme.brandAmber).opacity(0.11))
    }
}

private struct StatusMessageBanner: View {
    let message: String
    let onDismiss: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "info.circle")
                .foregroundColor(PulseeTheme.brandAmber)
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
        .background(PulseeTheme.subtleFill)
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
                .font(.system(size: 32, weight: .light))
                .foregroundColor(PulseeTheme.brandAmber.opacity(0.72))
            Text(title)
                .font(.headline)
            Text(message)
                .font(.subheadline)
                .foregroundColor(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 340)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(28)
    }
}

// MARK: - Tab 1: Live / Notes (2-Pane Refined Craft Workspace)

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
            // Left Pane: Live Transcript / Screen Activity
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 2) {
                        if let viewed = coordinator.selectedSession {
                            HStack(spacing: 8) {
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
                            HStack(spacing: 6) {
                                Text("Mic: \(coordinator.activeMicName)")
                                if let backend = coordinator.activeSystemAudioBackend {
                                    Text("· \(backend.rawValue)")
                                }
                            }
                            .font(.caption2)
                            .foregroundColor(.secondary)
                        }
                    }

                    Spacer()

                    Picker("Feed", selection: $selectedFeed) {
                        Text("Transcript (\(displayedTranscripts.count))").tag(LiveFeedSegment.transcript)
                        Text("Screen (\(displayedScreenEvents.count))").tag(LiveFeedSegment.screen)
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .frame(width: 210)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 12)

                if !isViewingHistory && coordinator.isAudioCapturing {
                    HStack(spacing: 18) {
                        PulseAudioVisualizerRow(label: "Me", level: coordinator.micLevel, color: PulseeTheme.speakerMe)
                        PulseAudioVisualizerRow(label: "Them", level: coordinator.systemAudioLevel, color: PulseeTheme.speakerThem)
                    }
                    .padding(.horizontal, 16)
                    .padding(.bottom, 10)
                }

                // Screen Awareness Status Strip
                if !isViewingHistory && (coordinator.isScreenTracking || coordinator.latestScreenContext != nil || coordinator.screenPermissionsMissing) {
                    VStack(alignment: .leading, spacing: 4) {
                        if coordinator.screenPermissionsMissing {
                            HStack(alignment: .top, spacing: 8) {
                                Image(systemName: "exclamationmark.shield.fill")
                                    .foregroundColor(.orange)
                                    .font(.caption)
                                VStack(alignment: .leading, spacing: 4) {
                                    Text("Grant Accessibility or Screen Recording to read email & page text (app switches still log).")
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
                            .padding(.horizontal, 16)
                            .padding(.vertical, 7)
                            .background(Color.orange.opacity(0.11))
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
                            .padding(.horizontal, 16)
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
                                        .foregroundColor(PulseeTheme.brandAmber)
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
                            .padding(.horizontal, 16)
                            .padding(.vertical, 5)
                            .background(PulseeTheme.subtleFill)
                        } else if coordinator.isScreenTracking {
                            HStack(spacing: 6) {
                                Image(systemName: "eye")
                                    .font(.caption2)
                                    .foregroundColor(.green)
                                Text("Screen watcher active — switch to Mail, Chrome, or another app to capture context")
                                    .font(.caption2)
                                    .foregroundColor(.secondary)
                                    .lineLimit(1)
                                Spacer(minLength: 0)
                            }
                            .padding(.horizontal, 16)
                            .padding(.vertical, 5)
                            .background(PulseeTheme.subtleFill)
                        }
                    }
                }

                Divider()
                    .opacity(0.6)

                if selectedFeed == .screen {
                    if displayedScreenEvents.isEmpty {
                        EmptyStateView(
                            systemImage: "macwindow",
                            title: isViewingHistory
                                ? "No screen activity in this session"
                                : (coordinator.isScreenTracking ? "Waiting for app switch…" : "Screen tracking is off"),
                            message: isViewingHistory
                                ? "Return to Live / Today to see passive daily screen context."
                                : "Toggle Watching on and switch to Mail, Chrome, or Xcode to inspect captured context."
                        )
                    } else {
                        ScrollView {
                            LazyVStack(alignment: .leading, spacing: 10) {
                                ForEach(displayedScreenEvents) { event in
                                    ScreenEventRowView(event: event)
                                }
                            }
                            .padding(16)
                        }
                    }
                } else {
                    if displayedTranscripts.isEmpty {
                        EmptyStateView(
                            systemImage: "waveform",
                            title: isViewingHistory
                                ? "No transcript in this session"
                                : (coordinator.isAudioCapturing ? "Listening locally…" : "Ready to listen"),
                            message: isViewingHistory
                                ? "Choose another session in the sidebar or return to Live / Today."
                                : "Click Record Audio to transcribe microphone (\"Me\") and meeting audio (\"Them\") entirely on-device."
                        )
                    } else {
                        ScrollViewReader { proxy in
                            ScrollView {
                                LazyVStack(alignment: .leading, spacing: 12) {
                                    ForEach(displayedTranscripts) { chunk in
                                        TranscriptBubbleRowView(chunk: chunk)
                                            .id(chunk.id)
                                    }
                                }
                                .padding(16)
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
            .frame(minWidth: 360)

            // Right Pane: Scratchpad + Rendered Rich Markdown Notes
            VStack(alignment: .leading, spacing: 0) {
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Text("Scratchpad")
                            .font(.headline)
                        Spacer()
                        Text("Tip: TODO: or - [ ]")
                            .font(.caption2)
                            .foregroundColor(.secondary)
                    }

                    HStack(spacing: 8) {
                        TextField("Jot a note, decision, or TODO: follow-up…", text: $scratchpadDraft)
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
                                ForEach(displayedScratchpad.prefix(12)) { note in
                                    HStack(alignment: .top, spacing: 8) {
                                        Circle()
                                            .fill(PulseeTheme.brandAmber.opacity(0.65))
                                            .frame(width: 5, height: 5)
                                            .padding(.top, 5)
                                        Text(note.content)
                                            .font(.caption)
                                            .textSelection(.enabled)
                                        Spacer()
                                        Text(note.createdAt, style: .time)
                                            .font(.caption2.monospacedDigit())
                                            .foregroundColor(.secondary)
                                    }
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 6)
                                    .background(PulseeTheme.subtleFill)
                                    .cornerRadius(7)
                                }
                            }
                        }
                        .frame(maxHeight: 136)
                    }
                }
                .padding(16)

                Divider()
                    .opacity(0.6)

                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 8) {
                        Text(isViewingHistory ? "Session Notes" : "Structured Meeting Notes")
                            .font(.headline)
                        Spacer()
                        if !displayedNotesMarkdown.isEmpty {
                            Button {
                                NSPasteboard.general.clearContents()
                                NSPasteboard.general.setString(displayedNotesMarkdown, forType: .string)
                                coordinator.statusBannerMessage = "Copied meeting notes to clipboard."
                            } label: {
                                Label("Copy", systemImage: "doc.on.doc")
                            }
                            .controlSize(.small)
                        }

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
                        .tint(PulseeTheme.brandCoral)
                        .controlSize(.small)
                    }

                    if displayedNotesMarkdown.isEmpty {
                        EmptyStateView(
                            systemImage: "doc.richtext",
                            title: "Ready to synthesize",
                            message: "Click Generate Notes to render structured Summary, Decisions, Action Items, and Open Questions locally."
                        )
                    } else {
                        ScrollView {
                            RenderedMarkdownNotesView(markdown: displayedNotesMarkdown)
                                .padding(14)
                        }
                        .background(PulseeTheme.elevatedSurface)
                        .cornerRadius(10)
                        .overlay(
                            RoundedRectangle(cornerRadius: 10)
                                .stroke(PulseeTheme.hairline, lineWidth: 1)
                        )
                    }
                }
                .padding(16)
            }
            .frame(minWidth: 320)
        }
    }
}

private struct TranscriptBubbleRowView: View {
    let chunk: TranscriptChunk

    private var speakerColor: Color {
        chunk.speaker == .me ? PulseeTheme.speakerMe : PulseeTheme.speakerThem
    }

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Circle()
                        .fill(speakerColor)
                        .frame(width: 6, height: 6)
                    Text(chunk.speaker.displayName)
                        .font(.caption.weight(.semibold))
                        .foregroundColor(speakerColor)
                    Spacer()
                    Text(chunk.startedAt, style: .time)
                        .font(.caption2.monospacedDigit())
                        .foregroundColor(.secondary)
                }

                Text(chunk.text)
                    .font(.callout)
                    .foregroundColor(.primary)
                    .textSelection(.enabled)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            .background(speakerColor.opacity(chunk.speaker == .me ? 0.09 : 0.075))
            .cornerRadius(10)
            .overlay(
                RoundedRectangle(cornerRadius: 10)
                    .stroke(speakerColor.opacity(0.20), lineWidth: 1)
            )
        }
    }
}

private struct ScreenEventRowView: View {
    @EnvironmentObject private var coordinator: PulseeCoordinator
    let event: ScreenEvent
    @State private var isHovering = false

    private var badgeColor: Color {
        switch event.extractionSource {
        case .accessibility: return .green
        case .visionOCR: return PulseeTheme.speakerThem
        case .windowMetadata: return PulseeTheme.brandAmber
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
                .opacity(isHovering ? 1.0 : 0.35)
            }

            Text(event.extractedText)
                .font(.caption)
                .foregroundColor(.secondary)
                .lineLimit(3)
                .textSelection(.enabled)
        }
        .padding(11)
        .background(PulseeTheme.cardSurface)
        .cornerRadius(10)
        .overlay(
            RoundedRectangle(cornerRadius: 10)
                .stroke(PulseeTheme.hairline, lineWidth: 1)
        )
        .onHover { hovering in
            withAnimation(.easeInOut(duration: 0.12)) {
                isHovering = hovering
            }
        }
    }
}

// MARK: - Tab 2: Timeline (Vertical Rail + Category Tints + Duration Pills)

private struct TimelineView: View {
    @EnvironmentObject private var coordinator: PulseeCoordinator

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Text("Timeline")
                    .font(.headline)

                Spacer()

                Button("Today") {
                    coordinator.selectedTimelineDate = Date()
                }
                .controlSize(.small)
                .disabled(Calendar.current.isDateInToday(coordinator.selectedTimelineDate))

                DatePicker(
                    "Day",
                    selection: $coordinator.selectedTimelineDate,
                    displayedComponents: .date
                )
                .labelsHidden()
                .onChange(of: coordinator.selectedTimelineDate) { _ in
                    Task { await coordinator.reloadActivityCards() }
                }

                if let last = coordinator.lastRollupTime {
                    Text("Updated \(last, style: .relative) ago")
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
                .buttonStyle(.borderedProminent)
                .tint(PulseeTheme.brandCoral)
                .controlSize(.small)
                .disabled(coordinator.isRunningRollup)
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 12)

            Divider()
                .opacity(0.6)

            if coordinator.activityCards.isEmpty {
                let pendingMessage: String = {
                    if !coordinator.recentScreenEvents.isEmpty || !coordinator.liveTranscripts.isEmpty {
                        return "\(coordinator.recentScreenEvents.count) screen event(s) and \(coordinator.liveTranscripts.count) transcript(s) ready. Click Run Rollup Now to synthesize Activity Cards."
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
                    LazyVStack(spacing: 0) {
                        ForEach(Array(coordinator.activityCards.enumerated()), id: \.element.id) { idx, card in
                            TimelineRailEntryView(
                                card: card,
                                isLast: idx == coordinator.activityCards.count - 1
                            )
                        }
                    }
                    .padding(18)
                }
            }
        }
    }
}

private struct TimelineRailEntryView: View {
    let card: ActivityCard
    let isLast: Bool

    var body: some View {
        let tint = PulseeTheme.categoryColor(for: card.category)
        HStack(alignment: .top, spacing: 14) {
            // Time label
            Text(card.startedAt, style: .time)
                .font(.caption.monospacedDigit())
                .foregroundColor(.secondary)
                .frame(width: 62, alignment: .trailing)
                .padding(.top, 14)

            // Vertical rail & category node
            VStack(spacing: 0) {
                Circle()
                    .fill(tint)
                    .frame(width: 10, height: 10)
                    .overlay(
                        Circle()
                            .stroke(tint.opacity(0.28), lineWidth: 3)
                    )
                    .padding(.top, 16)

                if !isLast {
                    Rectangle()
                        .fill(PulseeTheme.hairline)
                        .frame(width: 1.5)
                        .frame(maxHeight: .infinity)
                        .padding(.top, 4)
                }
            }
            .frame(width: 16)

            // Card content
            ActivityCardRowView(card: card, accentColor: tint)
                .padding(.bottom, isLast ? 0 : 14)
        }
    }
}

private struct ActivityCardRowView: View {
    @EnvironmentObject private var coordinator: PulseeCoordinator
    let card: ActivityCard
    let accentColor: Color
    @State private var isExpanded = false
    @State private var isHovering = false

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
                    .font(.caption.weight(.semibold))
                    .foregroundColor(accentColor)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(accentColor.opacity(0.13))
                    .clipShape(Capsule())

                Text(card.primaryApp)
                    .font(.caption.weight(.medium))
                    .foregroundColor(.secondary)

                Spacer()

                Text(PulseeTheme.formatDuration(from: card.startedAt, to: card.endedAt))
                    .font(.caption2.monospacedDigit().weight(.medium))
                    .foregroundColor(.secondary)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background(PulseeTheme.subtleFill)
                    .clipShape(Capsule())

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
                .opacity(isHovering ? 1.0 : 0.35)
            }

            Text(card.title)
                .font(.headline)

            Text(card.summary)
                .font(.subheadline)
                .foregroundColor(.secondary)
                .textSelection(.enabled)

            if isExpanded {
                Divider()
                    .opacity(0.6)
                evidenceSection
            } else {
                HStack(spacing: 6) {
                    Text("\(card.sourceCount) signal(s)")
                    Text("·")
                    Text(card.endedAt, style: .time)
                    Text("· Click chevron for evidence")
                }
                .font(.caption2)
                .foregroundColor(.secondary.opacity(0.85))
            }
        }
        .padding(14)
        .background(PulseeTheme.cardSurface)
        .cornerRadius(12)
        .overlay(
            RoundedRectangle(cornerRadius: 12)
                .stroke(isHovering ? accentColor.opacity(0.32) : PulseeTheme.hairline, lineWidth: 1)
        )
        .onHover { hovering in
            withAnimation(.easeInOut(duration: 0.12)) {
                isHovering = hovering
            }
        }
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
                            .padding(7)
                            .background(PulseeTheme.subtleFill)
                            .cornerRadius(7)
                        }
                    }

                    if !evidence.transcripts.isEmpty {
                        Text("Transcript Snippets (\(evidence.transcripts.count))")
                            .font(.caption.weight(.semibold))
                        ForEach(evidence.transcripts.prefix(6)) { chunk in
                            HStack(alignment: .top, spacing: 6) {
                                Text(chunk.speaker.displayName)
                                    .font(.caption2.weight(.semibold))
                                    .foregroundColor(chunk.speaker == .me ? PulseeTheme.speakerMe : PulseeTheme.speakerThem)
                                Text(chunk.text)
                                    .font(.caption2)
                                    .textSelection(.enabled)
                                Spacer()
                            }
                            .padding(7)
                            .background(PulseeTheme.subtleFill)
                            .cornerRadius(7)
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

// MARK: - Tab 3: Calm Hover-Reveal Tasks Board (Did / Doing / Need to Do)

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
                .tint(PulseeTheme.brandCoral)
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
            .padding(.horizontal, 18)
            .padding(.vertical, 12)

            Divider()
                .opacity(0.6)

            HStack(alignment: .top, spacing: 14) {
                ForEach(TaskBucket.allCases) { bucket in
                    TaskColumnView(bucket: bucket, items: coordinator.filteredTasks(in: bucket))
                }
            }
            .padding(18)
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

    private var bucketTint: Color {
        switch bucket {
        case .did: return Color(red: 0.20, green: 0.70, blue: 0.48)
        case .doing: return PulseeTheme.brandAmber
        case .needToDo: return Color(red: 0.45, green: 0.53, blue: 0.62)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label(bucket.displayName, systemImage: bucket.systemImage)
                    .font(.subheadline.weight(.semibold))
                    .foregroundColor(bucketTint)
                Spacer()
                Text("\(items.count)")
                    .font(.caption.monospacedDigit().weight(.medium))
                    .foregroundColor(bucketTint)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background(bucketTint.opacity(0.14))
                    .clipShape(Capsule())
            }

            if items.isEmpty {
                Text(bucket == .did && coordinator.taskDateFilter == .today ? "No items completed today" : "No items")
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .frame(maxWidth: .infinity, minHeight: 84)
                    .background(PulseeTheme.subtleFill)
                    .cornerRadius(9)
            } else {
                ScrollView {
                    LazyVStack(spacing: 9) {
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
        .background(PulseeTheme.cardSurface.opacity(0.65))
        .cornerRadius(12)
        .overlay(
            RoundedRectangle(cornerRadius: 12)
                .stroke(PulseeTheme.hairline, lineWidth: 1)
        )
    }
}

private struct TaskCardView: View {
    @EnvironmentObject private var coordinator: PulseeCoordinator
    let item: TaskItem
    @State private var isEditing = false
    @State private var isHovering = false
    @State private var draftTitle = ""
    @State private var draftDetails = ""
    @State private var draftPriority: TaskPriority = .medium

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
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
                        .tint(PulseeTheme.brandCoral)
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
                    // Hover-revealed action controls keep cards calm and prevent layout jitter.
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
                    }
                    .opacity(isHovering ? 1.0 : 0.0)
                    .allowsHitTesting(isHovering)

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
                            .foregroundColor(PulseeTheme.brandAmber)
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
        .padding(11)
        .background(PulseeTheme.elevatedSurface)
        .cornerRadius(9)
        .overlay(
            RoundedRectangle(cornerRadius: 9)
                .stroke(isHovering ? PulseeTheme.brandAmber.opacity(0.32) : PulseeTheme.hairline, lineWidth: 1)
        )
        .onHover { hovering in
            withAnimation(.easeInOut(duration: 0.12)) {
                isHovering = hovering
            }
        }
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
            case .high: return PulseeTheme.brandCoral
            case .medium: return PulseeTheme.brandAmber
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
            .padding(.horizontal, 18)
            .padding(.vertical, 12)

            Divider()
                .opacity(0.6)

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
                                .foregroundColor(PulseeTheme.brandAmber)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(PulseeTheme.brandAmber.opacity(0.13))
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

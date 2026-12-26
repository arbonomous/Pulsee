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
        VStack(spacing: 0) {
            // Top Status & Onboarding Banners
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

            // Tab Header Bar
            HStack(spacing: 12) {
                Picker("Section", selection: $coordinator.selectedMainTab) {
                    ForEach(MainTab.allCases) { tab in
                        Label(tab.rawValue, systemImage: tab.systemImage)
                            .tag(tab)
                    }
                }
                .pickerStyle(.segmented)
                .frame(maxWidth: 420)

                Spacer()

                updateHeaderButton

                Button {
                    coordinator.toggleCapture()
                } label: {
                    Label(
                        coordinator.isCapturing ? "Stop Capture" : "Start Capture",
                        systemImage: coordinator.isCapturing ? "stop.circle.fill" : "record.circle"
                    )
                }
                .buttonStyle(.borderedProminent)
                .tint(coordinator.isCapturing ? .red : .accentColor)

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
                Label("Update", systemImage: "arrow.triangle.2.circlepath")
            }
            .buttonStyle(.bordered)
            .help("Check GitHub for the latest Pulsee build and update in place")
        }
    }
}

// MARK: - Banners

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
            Text(state.isPaused ? "Background capture & rollups paused." : "Background OCR & rollups throttled.")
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

// MARK: - Tab 1: Live / Notes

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

    var body: some View {
        HSplitView {
            // Left Pane: Live Dual-Track Transcript, Screen Activity & Capture Telemetry
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 2) {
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

                    Spacer()

                    Picker("Mode", selection: $coordinator.captureMode) {
                        ForEach(CaptureMode.allCases) { mode in
                            Text(mode.displayName).tag(mode)
                        }
                    }
                    .pickerStyle(.menu)
                    .frame(width: 168)
                    .disabled(coordinator.isCapturing)
                }
                .padding(12)

                if coordinator.isCapturing {
                    HStack(spacing: 16) {
                        AudioMeterRow(label: "Me", level: coordinator.micLevel, color: .accentColor)
                        AudioMeterRow(label: "Them", level: coordinator.systemAudioLevel, color: .green)
                    }
                    .padding(.horizontal, 12)
                    .padding(.bottom, 8)
                }

                // Screen Awareness Status & Permission Callout
                if coordinator.captureMode == .full || coordinator.latestScreenContext != nil || !coordinator.recentScreenEvents.isEmpty {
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
                        } else if coordinator.isCapturing && coordinator.captureMode == .full {
                            HStack(spacing: 6) {
                                Image(systemName: "macwindow")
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
                        Text("Transcript (\(coordinator.liveTranscripts.count))").tag(LiveFeedSegment.transcript)
                        Text("Screen Activity (\(coordinator.recentScreenEvents.count))").tag(LiveFeedSegment.screen)
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)

                Divider()

                if selectedFeed == .screen {
                    if coordinator.recentScreenEvents.isEmpty {
                        EmptyStateView(
                            systemImage: "macwindow",
                            title: coordinator.isCapturing ? "Waiting for app switch…" : "No screen activity logged yet",
                            message: "Switch to Mail, Chrome, Xcode, or another app while Audio + Screen capture is active to inspect captured context here."
                        )
                    } else {
                        ScrollView {
                            LazyVStack(alignment: .leading, spacing: 8) {
                                ForEach(coordinator.recentScreenEvents) { event in
                                    ScreenEventRowView(event: event)
                                }
                            }
                            .padding(12)
                        }
                    }
                } else {
                    if coordinator.liveTranscripts.isEmpty {
                        EmptyStateView(
                            systemImage: "waveform",
                            title: coordinator.isCapturing ? "Listening locally…" : "No live transcript yet",
                            message: "Start Capture to record dual-track microphone (\"Me\") and meeting audio (\"Them\") entirely on-device."
                        )
                    } else {
                        ScrollViewReader { proxy in
                            ScrollView {
                                LazyVStack(alignment: .leading, spacing: 10) {
                                    ForEach(coordinator.liveTranscripts) { chunk in
                                        TranscriptRowView(chunk: chunk)
                                            .id(chunk.id)
                                    }
                                }
                                .padding(12)
                            }
                            .onChange(of: coordinator.liveTranscripts.count) { _ in
                                if let lastId = coordinator.liveTranscripts.last?.id {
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

                    if !coordinator.scratchpadNotes.isEmpty {
                        ScrollView {
                            LazyVStack(alignment: .leading, spacing: 6) {
                                ForEach(coordinator.scratchpadNotes.prefix(15)) { note in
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
                        Text("Structured Meeting Notes")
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

                    if coordinator.streamingNotesMarkdown.isEmpty {
                        EmptyStateView(
                            systemImage: "note.text",
                            title: "Ready to synthesize",
                            message: "Click Generate Notes to summarize the current or latest session using your local GGUF model."
                        )
                    } else {
                        ScrollView {
                            Text(coordinator.streamingNotesMarkdown)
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
            .frame(minWidth: 360)
        }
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

// MARK: - Tab 2: Timeline (Activity Cards)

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
                        return "\(coordinator.recentScreenEvents.count) screen event(s) and \(coordinator.liveTranscripts.count) transcript(s) captured. Click Run Rollup Now to synthesize Activity Cards (automatic rollups pause in Low Power Mode)."
                    }
                    return "Capture audio or screen context, or click Run Rollup Now to synthesize Activity Cards locally."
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
    let card: ActivityCard

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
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
            }

            Text(card.title)
                .font(.headline)

            Text(card.summary)
                .font(.subheadline)
                .foregroundColor(.secondary)
                .textSelection(.enabled)

            HStack {
                Text("\(card.sourceCount) signal(s)")
                    .font(.caption2)
                    .foregroundColor(.secondary)
                Spacer()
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
}

// MARK: - Tab 3: Tasks (Did / Doing / Need to Do)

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
                .frame(width: 140)

                Button("Add Task") {
                    submitTask()
                }
                .buttonStyle(.borderedProminent)
                .disabled(newTaskTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)

            Divider()

            HStack(alignment: .top, spacing: 12) {
                ForEach(TaskBucket.allCases) { bucket in
                    TaskColumnView(bucket: bucket, items: coordinator.tasks(in: bucket))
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
                Text("No items")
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

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .top) {
                Text(item.title)
                    .font(.subheadline.weight(.medium))
                    .textSelection(.enabled)
                Spacer()
                priorityBadge
            }

            if !item.details.isEmpty {
                Text(item.details)
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .textSelection(.enabled)
            }

            HStack(spacing: 6) {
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

                Text(item.sourceType == .manual ? "Manual" : "Auto")
                    .font(.caption2)
                    .foregroundColor(.secondary)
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

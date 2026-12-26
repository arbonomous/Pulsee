import AppKit
import SwiftUI

struct MainWindowView: View {
    @EnvironmentObject private var coordinator: PulseeCoordinator
    @EnvironmentObject private var hardwareProfiler: HardwareProfiler
    @EnvironmentObject private var permissionManager: PermissionManager
    @EnvironmentObject private var modelManager: ModelManager
    @EnvironmentObject private var updateManager: UpdateManager
    @State private var dismissedUpdateCommit: String?
    @State private var showToolbarScreenPopover = false
    @State private var showSidebarScreenPopover = false

    var body: some View {
        Group {
            if !coordinator.hasCompletedOnboarding {
                OnboardingView()
            } else {
                mainWorkspace
            }
        }
        .tint(PulseeTheme.brandIndigo)
    }

    private var mainWorkspace: some View {
        NavigationSplitView {
            sidebarContent
                .navigationSplitViewColumnWidth(min: 215, ideal: 235, max: 280)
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
                toolbarScreenPill
                toolbarRecordPill
                toolbarUpdatePill

                ToolbarIconButton(
                    systemImage: "doc.on.clipboard",
                    hoverColor: PulseeTheme.brandIndigo,
                    tooltip: "Copy Standup Summary"
                ) {
                    coordinator.copyStandupSummary()
                }

                ToolbarIconButton(
                    systemImage: "square.and.arrow.up",
                    hoverColor: PulseeTheme.brandCyan,
                    tooltip: "Export Day as Markdown"
                ) {
                    coordinator.exportSelectedDayMarkdown()
                }

                OpenSettingsButton {
                    ToolbarIconGlyph(
                        systemImage: "gearshape",
                        hoverColor: PulseeTheme.brandViolet
                    )
                }
                .buttonStyle(.plain)
                .help("Settings")
            }
        }
    }

    // MARK: - Translucent Native Sidebar

    private var sidebarContent: some View {
        VStack(alignment: .leading, spacing: 0) {
            // Brand Header
            HStack(spacing: 10) {
                PulseeBrandIconView(size: 32)

                VStack(alignment: .leading, spacing: 1) {
                    Text("Pulsee")
                        .font(.headline.weight(.bold))
                    Text("Private · Local")
                        .font(.caption2.weight(.medium))
                        .foregroundColor(.secondary)
                }

                Spacer(minLength: 4)

                Text(hardwareProfiler.activeTier.displayName)
                    .font(.caption2.weight(.semibold))
                    .foregroundColor(.white)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2.5)
                    .background(PulseeTheme.indigoVioletGradient)
                    .clipShape(Capsule())
                    .shadow(color: PulseeTheme.brandIndigo.opacity(0.24), radius: 2, y: 1)
            }
            .padding(.horizontal, 14)
            .padding(.top, 12)
            .padding(.bottom, 10)

            Divider()
                .opacity(0.55)

            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    // Workspace Navigation
                    VStack(alignment: .leading, spacing: 4) {
                        Text("WORKSPACE")
                            .font(.system(size: 10, weight: .bold))
                            .tracking(0.5)
                            .foregroundColor(.secondary)
                            .padding(.horizontal, 10)
                            .padding(.bottom, 2)

                        sidebarNavRow(
                            tab: .live,
                            badgeCount: coordinator.isAudioCapturing ? coordinator.liveTranscripts.count : nil,
                            badgeColor: PulseeTheme.brandRose
                        )
                        sidebarNavRow(
                            tab: .timeline,
                            badgeCount: coordinator.activityCards.isEmpty ? nil : coordinator.activityCards.count,
                            badgeColor: PulseeTheme.brandCyan
                        )
                        sidebarNavRow(
                            tab: .tasks,
                            badgeCount: openTaskCount > 0 ? openTaskCount : nil,
                            badgeColor: PulseeTheme.brandIndigo
                        )
                    }

                    // Sessions History
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text("SESSIONS")
                                .font(.system(size: 10, weight: .bold))
                                .tracking(0.5)
                                .foregroundColor(.secondary)
                            Spacer()
                            if !coordinator.sessions.isEmpty {
                                Text("\(coordinator.sessions.count)")
                                    .font(.caption2.monospacedDigit().weight(.semibold))
                                    .foregroundColor(PulseeTheme.brandViolet)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 1)
                                    .background(PulseeTheme.brandViolet.opacity(0.12))
                                    .clipShape(Capsule())
                            }
                        }
                        .padding(.horizontal, 10)
                        .padding(.bottom, 2)

                        SidebarLiveTodayRow(
                            isSelected: coordinator.selectedMainTab == .live && coordinator.selectedSessionId == nil,
                            dotColor: liveDotColor,
                            statusLabel: coordinator.isAudioCapturing ? "Recording" : "Active"
                        ) {
                            coordinator.selectedMainTab = .live
                            Task { await coordinator.selectSession(nil) }
                        }

                        if coordinator.sessions.isEmpty {
                            Text("Recorded calls & voice notes appear here.")
                                .font(.caption2)
                                .foregroundColor(.secondary)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 4)
                        } else {
                            ForEach(coordinator.sessions) { session in
                                SidebarSessionRow(
                                    session: session,
                                    isSelected: coordinator.selectedMainTab == .live && coordinator.selectedSessionId == session.id,
                                    onSelect: {
                                        coordinator.selectedMainTab = .live
                                        Task { await coordinator.selectSession(session) }
                                    },
                                    onDelete: {
                                        coordinator.deleteSession(session)
                                    }
                                )
                            }
                        }
                    }
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 12)
            }

            Divider()
                .opacity(0.55)

            // Custom Multi-Line Screen Status Card (avoids NSPopUpButton collapse)
            sidebarScreenStatusFooter
                .padding(10)
        }
    }

    private func sidebarNavRow(tab: MainTab, badgeCount: Int?, badgeColor: Color) -> some View {
        let isActive = coordinator.selectedMainTab == tab
            && (tab != .live || coordinator.selectedSessionId == nil)
        let accent = PulseeTheme.tabAccent(for: tab)
        return SidebarNavRowButton(
            tab: tab,
            isActive: isActive,
            accent: accent,
            badgeCount: badgeCount,
            badgeColor: badgeColor
        ) {
            coordinator.selectedMainTab = tab
            if tab != .live {
                coordinator.searchQuery = ""
            }
        }
    }

    private var sidebarScreenStatusFooter: some View {
        let isPaused = coordinator.screenTrackingPausedUntil != nil
        let statusColor: Color = coordinator.isScreenTracking
            ? PulseeTheme.brandEmerald
            : (isPaused ? PulseeTheme.brandAmber : PulseeTheme.slateMuted)
        let title = coordinator.isScreenTracking
            ? "Watching Screen"
            : (isPaused ? "Tracking Paused" : "Screen Off")
        let subtitle: String = {
            if coordinator.isScreenTracking, let ctx = coordinator.latestScreenContext {
                return ctx.appName
            }
            if isPaused { return "Privacy pause active" }
            return "Click to enable"
        }()

        return Button {
            showSidebarScreenPopover.toggle()
        } label: {
            HStack(spacing: 10) {
                ZStack {
                    Circle()
                        .fill(statusColor.opacity(0.24))
                        .frame(width: 18, height: 18)
                    Circle()
                        .fill(statusColor)
                        .frame(width: 8, height: 8)
                }

                VStack(alignment: .leading, spacing: 1.5) {
                    Text(title)
                        .font(.caption.weight(.semibold))
                        .foregroundColor(.primary)
                        .lineLimit(1)
                    Text(subtitle)
                        .font(.caption2)
                        .foregroundColor(.secondary)
                        .lineLimit(1)
                }

                Spacer(minLength: 4)

                Image(systemName: "chevron.up.chevron.down")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundColor(statusColor)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 9)
            .background(statusColor.opacity(coordinator.isScreenTracking || isPaused ? 0.11 : 0.06))
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .stroke(statusColor.opacity(coordinator.isScreenTracking || isPaused ? 0.32 : 0.18), lineWidth: 1)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .popover(isPresented: $showSidebarScreenPopover, arrowEdge: .top) {
            ScreenTrackingPopoverContent(isPresented: $showSidebarScreenPopover)
                .environmentObject(coordinator)
        }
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

    // MARK: - Colorful Custom Toolbar Pills

    private var toolbarScreenPill: some View {
        let isPaused = coordinator.screenTrackingPausedUntil != nil
        let color: Color = coordinator.isScreenTracking
            ? PulseeTheme.brandEmerald
            : (isPaused ? PulseeTheme.brandAmber : PulseeTheme.slateMuted)
        let title = coordinator.isScreenTracking
            ? "Watching"
            : (isPaused ? "Paused" : "Screen Off")

        return Button {
            showToolbarScreenPopover.toggle()
        } label: {
            HStack(spacing: 5) {
                if isPaused {
                    Image(systemName: "pause.fill")
                        .font(.system(size: 8, weight: .bold))
                        .foregroundColor(color)
                } else {
                    Circle()
                        .fill(color)
                        .frame(width: 7, height: 7)
                }
                Text(title)
                    .font(.caption.weight(.semibold))
                    .foregroundColor(color)
                    .fixedSize()
                Image(systemName: "chevron.down")
                    .font(.system(size: 8, weight: .bold))
                    .foregroundColor(color.opacity(0.8))
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(color.opacity(coordinator.isScreenTracking || isPaused ? 0.14 : 0.10))
            .clipShape(Capsule())
            .overlay(
                Capsule()
                    .stroke(color.opacity(0.32), lineWidth: 1)
            )
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .help("Passive screen tracking controls")
        .popover(isPresented: $showToolbarScreenPopover, arrowEdge: .bottom) {
            ScreenTrackingPopoverContent(isPresented: $showToolbarScreenPopover)
                .environmentObject(coordinator)
        }
    }

    private var toolbarRecordPill: some View {
        Button {
            coordinator.toggleAudioCapture()
        } label: {
            HStack(spacing: 6) {
                Image(systemName: coordinator.isAudioCapturing ? "stop.circle.fill" : "mic.fill")
                    .font(.caption.weight(.semibold))
                if coordinator.isAudioCapturing {
                    Text("Stop · \(formattedDuration(coordinator.captureElapsedSeconds))")
                        .font(.caption.monospacedDigit().weight(.semibold))
                        .fixedSize()
                } else {
                    Text("Record Audio")
                        .font(.caption.weight(.semibold))
                        .fixedSize()
                }
            }
            .foregroundColor(.white)
            .padding(.horizontal, 12)
            .padding(.vertical, 5.5)
            .background {
                if coordinator.isAudioCapturing {
                    Color.red
                } else {
                    PulseeTheme.recordGradient
                }
            }
            .clipShape(Capsule())
            .shadow(
                color: (coordinator.isAudioCapturing ? Color.red : PulseeTheme.brandCoral).opacity(0.30),
                radius: 4,
                y: 1.5
            )
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .help("Toggle dual-track microphone (\"Me\") and meeting audio (\"Them\") recording")
    }

    @ViewBuilder
    private var toolbarUpdatePill: some View {
        switch updateManager.state {
        case .updateAvailable(let info):
            Button {
                coordinator.installAppUpdate()
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: "arrow.down.circle.fill")
                        .font(.caption.weight(.semibold))
                    Text("Update (\(info.commitsBehind))")
                        .font(.caption.weight(.semibold))
                        .fixedSize()
                }
                .foregroundColor(.white)
                .padding(.horizontal, 10)
                .padding(.vertical, 5.5)
                .background(PulseeTheme.emeraldTealGradient)
                .clipShape(Capsule())
                .shadow(color: PulseeTheme.brandEmerald.opacity(0.28), radius: 3, y: 1)
                .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .help("Pull latest changes, rebuild Pulsee, and relaunch")

        case .checking:
            HStack(spacing: 5) {
                ProgressView().scaleEffect(0.5)
                    .frame(width: 12, height: 12)
                Text("Checking…")
                    .font(.caption2.weight(.medium))
                    .foregroundColor(.secondary)
                    .fixedSize()
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(PulseeTheme.subtleFill)
            .clipShape(Capsule())
            .help("Checking GitHub for updates…")

        case .updating:
            HStack(spacing: 5) {
                ProgressView().scaleEffect(0.5)
                    .frame(width: 12, height: 12)
                Text("Updating…")
                    .font(.caption2.weight(.medium))
                    .foregroundColor(PulseeTheme.brandEmerald)
                    .fixedSize()
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(PulseeTheme.brandEmerald.opacity(0.12))
            .clipShape(Capsule())
            .help("Updating Pulsee…")

        default:
            ToolbarIconButton(
                systemImage: "arrow.triangle.2.circlepath",
                hoverColor: PulseeTheme.brandEmerald,
                tooltip: "Check GitHub for the latest Pulsee build"
            ) {
                coordinator.checkForAppUpdates()
            }
        }
    }

    private var openTaskCount: Int {
        coordinator.tasks(in: .doing).count + coordinator.tasks(in: .needToDo).count
    }

    private var liveDotColor: Color {
        if coordinator.isAudioCapturing { return PulseeTheme.brandRose }
        if coordinator.isScreenTracking { return PulseeTheme.brandEmerald }
        if coordinator.screenTrackingPausedUntil != nil { return PulseeTheme.brandAmber }
        return PulseeTheme.slateMuted.opacity(0.5)
    }

    private func formattedDuration(_ totalSeconds: Int) -> String {
        let mins = totalSeconds / 60
        let secs = totalSeconds % 60
        return String(format: "%02d:%02d", mins, secs)
    }
}

// MARK: - Sidebar & Toolbar Components

private struct SidebarNavRowButton: View {
    let tab: MainTab
    let isActive: Bool
    let accent: Color
    let badgeCount: Int?
    let badgeColor: Color
    let action: () -> Void

    @State private var isHovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                VibrantIconBadge(
                    systemImage: tab.systemImage,
                    gradient: PulseeTheme.tabGradient(for: tab),
                    size: 24
                )
                .opacity(isActive || isHovering ? 1.0 : 0.88)

                Text(tab.rawValue)
                    .font(.subheadline.weight(isActive ? .semibold : .medium))
                    .foregroundColor(isActive ? .primary : .primary.opacity(0.86))

                Spacer()

                if let count = badgeCount {
                    Text("\(count)")
                        .font(.caption2.monospacedDigit().weight(.semibold))
                        .foregroundColor(isActive ? .white : badgeColor)
                        .padding(.horizontal, 6.5)
                        .padding(.vertical, 2)
                        .background(isActive ? badgeColor : badgeColor.opacity(0.14))
                        .clipShape(Capsule())
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .background(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(isActive ? accent.opacity(0.14) : (isHovering ? PulseeTheme.subtleFill : Color.clear))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .stroke(isActive ? accent.opacity(0.28) : Color.clear, lineWidth: 1)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            withAnimation(.easeInOut(duration: 0.12)) {
                isHovering = hovering
            }
        }
    }
}

private struct SidebarLiveTodayRow: View {
    let isSelected: Bool
    let dotColor: Color
    let statusLabel: String
    let action: () -> Void

    @State private var isHovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 9) {
                ZStack {
                    Circle()
                        .fill(dotColor.opacity(0.24))
                        .frame(width: 16, height: 16)
                    Circle()
                        .fill(dotColor)
                        .frame(width: 7, height: 7)
                }

                Text("Live / Today")
                    .font(.subheadline.weight(isSelected ? .semibold : .medium))
                    .foregroundColor(.primary)

                Spacer()

                Text(statusLabel)
                    .font(.caption2.weight(.semibold))
                    .foregroundColor(dotColor)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 1.5)
                    .background(dotColor.opacity(0.13))
                    .clipShape(Capsule())
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 6)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(isSelected ? dotColor.opacity(0.13) : (isHovering ? PulseeTheme.subtleFill : Color.clear))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .stroke(isSelected ? dotColor.opacity(0.26) : Color.clear, lineWidth: 1)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            withAnimation(.easeInOut(duration: 0.12)) {
                isHovering = hovering
            }
        }
    }
}

private struct SidebarSessionRow: View {
    let session: CaptureSession
    let isSelected: Bool
    let onSelect: () -> Void
    let onDelete: () -> Void

    @State private var isHovering = false

    var body: some View {
        Button(action: onSelect) {
            HStack(alignment: .center, spacing: 8) {
                ZStack {
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(PulseeTheme.brandViolet.opacity(isSelected ? 0.24 : 0.13))
                        .frame(width: 22, height: 22)
                    Image(systemName: "mic.fill")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundColor(PulseeTheme.brandViolet)
                }

                VStack(alignment: .leading, spacing: 1.5) {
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
                    .lineLimit(1)
                }

                Spacer(minLength: 0)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5.5)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(isSelected ? PulseeTheme.brandViolet.opacity(0.14) : (isHovering ? PulseeTheme.subtleFill : Color.clear))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .stroke(isSelected ? PulseeTheme.brandViolet.opacity(0.28) : Color.clear, lineWidth: 1)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            withAnimation(.easeInOut(duration: 0.12)) {
                isHovering = hovering
            }
        }
        .contextMenu {
            Button("Delete Session", role: .destructive) {
                onDelete()
            }
        }
    }
}

private struct ScreenTrackingPopoverContent: View {
    @EnvironmentObject private var coordinator: PulseeCoordinator
    @Binding var isPresented: Bool

    var body: some View {
        let isPaused = coordinator.screenTrackingPausedUntil != nil
        let statusColor: Color = coordinator.isScreenTracking
            ? PulseeTheme.brandEmerald
            : (isPaused ? PulseeTheme.brandAmber : PulseeTheme.slateMuted)

        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Circle()
                    .fill(statusColor)
                    .frame(width: 8, height: 8)
                Text(coordinator.isScreenTracking ? "Watching Screen" : (isPaused ? "Tracking Paused" : "Screen Tracking Off"))
                    .font(.subheadline.weight(.semibold))
                Spacer()
            }

            if coordinator.isScreenTracking, let ctx = coordinator.latestScreenContext {
                HStack(spacing: 6) {
                    Image(systemName: ctx.extractionSource.systemImage)
                        .font(.caption2)
                        .foregroundColor(statusColor)
                    Text("Current: \(ctx.appName)")
                        .font(.caption)
                        .foregroundColor(.secondary)
                        .lineLimit(1)
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(statusColor.opacity(0.10))
                .cornerRadius(7)
            } else if isPaused {
                Text("Passive capture is paused temporarily for privacy.")
                    .font(.caption)
                    .foregroundColor(.secondary)
            } else {
                Text("Microphone stays off while passive screen tracking runs.")
                    .font(.caption)
                    .foregroundColor(.secondary)
            }

            Divider()

            VStack(spacing: 4) {
                if coordinator.isScreenTracking {
                    PopoverActionButton(title: "Pause 15 minutes", systemImage: "pause.circle", color: PulseeTheme.brandAmber) {
                        coordinator.pauseScreenTracking(minutes: 15)
                        isPresented = false
                    }
                    PopoverActionButton(title: "Pause 1 hour", systemImage: "clock", color: PulseeTheme.brandIndigo) {
                        coordinator.pauseScreenTracking(minutes: 60)
                        isPresented = false
                    }
                    Divider()
                        .padding(.vertical, 2)
                    PopoverActionButton(title: "Turn Screen Tracking Off", systemImage: "eye.slash", color: PulseeTheme.brandRose) {
                        coordinator.stopScreenTracking()
                        isPresented = false
                    }
                } else {
                    PopoverActionButton(title: "Start Watching Screen", systemImage: "eye.fill", color: PulseeTheme.brandEmerald) {
                        coordinator.resumeScreenTracking()
                        isPresented = false
                    }
                    if isPaused {
                        PopoverActionButton(title: "Turn Screen Tracking Off", systemImage: "eye.slash", color: PulseeTheme.brandRose) {
                            coordinator.stopScreenTracking()
                            isPresented = false
                        }
                    }
                }
            }
        }
        .padding(12)
        .frame(width: 240)
    }
}

private struct PopoverActionButton: View {
    let title: String
    let systemImage: String
    let color: Color
    let action: () -> Void

    @State private var isHovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: systemImage)
                    .font(.caption.weight(.semibold))
                    .foregroundColor(color)
                    .frame(width: 18)
                Text(title)
                    .font(.caption.weight(.medium))
                    .foregroundColor(.primary)
                Spacer()
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .background(isHovering ? color.opacity(0.12) : Color.clear)
            .cornerRadius(7)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            isHovering = hovering
        }
    }
}

private struct ToolbarIconGlyph: View {
    let systemImage: String
    let hoverColor: Color
    @State private var isHovering = false

    var body: some View {
        Image(systemName: systemImage)
            .font(.system(size: 13, weight: .medium))
            .foregroundColor(isHovering ? hoverColor : .primary.opacity(0.76))
            .frame(width: 26, height: 26)
            .background(
                Circle()
                    .fill(isHovering ? hoverColor.opacity(0.14) : PulseeTheme.subtleFill)
            )
            .contentShape(Circle())
            .onHover { hovering in
                withAnimation(.easeInOut(duration: 0.12)) {
                    isHovering = hovering
                }
            }
    }
}

private struct ToolbarIconButton: View {
    let systemImage: String
    let hoverColor: Color
    let tooltip: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            ToolbarIconGlyph(systemImage: systemImage, hoverColor: hoverColor)
        }
        .buttonStyle(.plain)
        .help(tooltip)
    }
}

// MARK: - Banners

private struct DetectedMeetingBannerView: View {
    let meeting: DetectedMeeting
    let onRecord: () -> Void
    let onDismiss: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            PulseeBrandIconView(size: 22)
            Text("Call detected in \(meeting.providerName) — record \"Me\" + \"Them\" locally?")
                .font(.caption.weight(.semibold))
            Spacer()
            Button {
                onRecord()
            } label: {
                Text("Record")
                    .font(.caption.weight(.semibold))
                    .foregroundColor(.white)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)
                    .background(PulseeTheme.recordGradient)
                    .clipShape(Capsule())
            }
            .buttonStyle(.plain)
            Button("Dismiss") {
                onDismiss()
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .background(
            LinearGradient(
                colors: [PulseeTheme.brandRose.opacity(0.12), PulseeTheme.brandAmber.opacity(0.12)],
                startPoint: .leading,
                endPoint: .trailing
            )
        )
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
        .background(PulseeTheme.brandIndigo.opacity(0.10))
    }
}

private struct UpdateAvailableBannerView: View {
    let info: UpdateInfo
    let onInstall: () -> Void
    let onDismiss: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            VibrantIconBadge(
                systemImage: "arrow.down.circle.fill",
                gradient: PulseeTheme.emeraldTealGradient,
                size: 26
            )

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
                Button {
                    onInstall()
                } label: {
                    Text("Update & Relaunch")
                        .font(.caption.weight(.semibold))
                        .foregroundColor(.white)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(PulseeTheme.emeraldTealGradient)
                        .clipShape(Capsule())
                }
                .buttonStyle(.plain)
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
        .background(PulseeTheme.brandEmerald.opacity(0.11))
    }
}

private struct OnboardingBannerView: View {
    @EnvironmentObject private var hardwareProfiler: HardwareProfiler
    @EnvironmentObject private var modelManager: ModelManager

    var body: some View {
        HStack(spacing: 12) {
            PulseeBrandIconView(size: 24)

            VStack(alignment: .leading, spacing: 2) {
                Text("Download Local Models for \(hardwareProfiler.activeTier.displayName) Tier")
                    .font(.subheadline.weight(.semibold))
                Text("Detected \(String(format: "%.0f", hardwareProfiler.snapshot.totalRAMGB)) GB RAM · \(hardwareProfiler.snapshot.architecture.displayName). Stored locally in Application Support.")
                    .font(.caption)
                    .foregroundColor(.secondary)
            }

            Spacer()

            Button {
                modelManager.downloadTier(hardwareProfiler.activeTier)
            } label: {
                Text("Download Recommended")
                    .font(.caption.weight(.semibold))
                    .foregroundColor(.white)
                    .padding(.horizontal, 11)
                    .padding(.vertical, 5)
                    .background(PulseeTheme.indigoVioletGradient)
                    .clipShape(Capsule())
            }
            .buttonStyle(.plain)

            OpenSettingsButton {
                Text("Manage Models")
            }
            .controlSize(.small)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 9)
        .background(
            LinearGradient(
                colors: [PulseeTheme.brandIndigo.opacity(0.11), PulseeTheme.brandViolet.opacity(0.09)],
                startPoint: .leading,
                endPoint: .trailing
            )
        )
    }
}

private struct ThrottleWarningBanner: View {
    let state: PowerThrottleState

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: state.isPaused ? "exclamationmark.triangle.fill" : "leaf.fill")
                .foregroundColor(state.isPaused ? PulseeTheme.brandRose : PulseeTheme.brandAmber)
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
        .background((state.isPaused ? PulseeTheme.brandRose : PulseeTheme.brandAmber).opacity(0.11))
    }
}

private struct StatusMessageBanner: View {
    let message: String
    let onDismiss: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "info.circle.fill")
                .foregroundColor(PulseeTheme.brandIndigo)
            Text(message)
                .font(.caption.weight(.medium))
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
        .background(PulseeTheme.brandIndigo.opacity(0.08))
    }
}

// MARK: - macOS 13.0 Safe Empty State

struct EmptyStateView: View {
    let systemImage: String
    let title: String
    let message: String
    var gradient: LinearGradient = PulseeTheme.indigoVioletGradient
    var actionTitle: String?
    var actionIcon: String?
    var action: (() -> Void)?

    var body: some View {
        VStack(spacing: 12) {
            VibrantIconBadge(
                systemImage: systemImage,
                gradient: gradient,
                size: 48
            )
            .shadow(color: PulseeTheme.brandIndigo.opacity(0.18), radius: 8, y: 4)

            Text(title)
                .font(.headline)

            Text(message)
                .font(.subheadline)
                .foregroundColor(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 360)

            if let actionTitle, let action {
                Button(action: action) {
                    HStack(spacing: 6) {
                        if let actionIcon {
                            Image(systemName: actionIcon)
                                .font(.caption.weight(.semibold))
                        }
                        Text(actionTitle)
                            .font(.subheadline.weight(.semibold))
                    }
                    .foregroundColor(.white)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 8)
                    .background(gradient)
                    .clipShape(Capsule())
                    .shadow(color: Color.black.opacity(0.12), radius: 4, y: 2)
                }
                .buttonStyle(.plain)
                .padding(.top, 4)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(28)
    }
}

// MARK: - Tab 1: Live / Notes (2-Pane Vibrant Studio Workspace)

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
                    VibrantIconBadge(
                        systemImage: "waveform.and.mic",
                        gradient: PulseeTheme.tabGradient(for: .live),
                        size: 28
                    )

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
                            .lineLimit(1)
                        }
                    }

                    Spacer()

                    Picker("Feed", selection: $selectedFeed) {
                        Text("Transcript (\(displayedTranscripts.count))").tag(LiveFeedSegment.transcript)
                        Text("Screen (\(displayedScreenEvents.count))").tag(LiveFeedSegment.screen)
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .frame(width: 215)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 12)

                if !isViewingHistory && coordinator.isAudioCapturing {
                    HStack(spacing: 18) {
                        PulseAudioVisualizerRow(label: "Me", level: coordinator.micLevel, color: PulseeTheme.speakerMe)
                        PulseAudioVisualizerRow(label: "Them", level: coordinator.systemAudioLevel, color: PulseeTheme.speakerThem)
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 8)
                    .background(
                        LinearGradient(
                            colors: [PulseeTheme.speakerMe.opacity(0.08), PulseeTheme.speakerThem.opacity(0.08)],
                            startPoint: .leading,
                            endPoint: .trailing
                        )
                    )
                }

                // Screen Awareness Status Strip
                if !isViewingHistory && (coordinator.isScreenTracking || coordinator.latestScreenContext != nil || coordinator.screenPermissionsMissing) {
                    VStack(alignment: .leading, spacing: 4) {
                        if coordinator.screenPermissionsMissing {
                            HStack(alignment: .top, spacing: 8) {
                                Image(systemName: "exclamationmark.shield.fill")
                                    .foregroundColor(PulseeTheme.brandAmber)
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
                            .background(PulseeTheme.brandAmber.opacity(0.11))
                        } else if let diag = coordinator.screenObserverDiagnosticMessage {
                            HStack(spacing: 6) {
                                Image(systemName: "exclamationmark.triangle.fill")
                                    .font(.caption2)
                                    .foregroundColor(PulseeTheme.brandAmber)
                                Text(diag)
                                    .font(.caption2)
                                    .foregroundColor(.secondary)
                                    .lineLimit(2)
                                Spacer(minLength: 0)
                            }
                            .padding(.horizontal, 16)
                            .padding(.vertical, 5)
                            .background(PulseeTheme.brandAmber.opacity(0.08))
                        }

                        if let ctx = coordinator.latestScreenContext {
                            Button {
                                selectedFeed = .screen
                            } label: {
                                HStack(spacing: 6) {
                                    Circle()
                                        .fill(PulseeTheme.brandEmerald)
                                        .frame(width: 6, height: 6)
                                    Image(systemName: ctx.extractionSource.systemImage)
                                        .font(.caption2)
                                        .foregroundColor(PulseeTheme.brandEmerald)
                                    Text("\(ctx.appName) — \(ctx.windowTitle)")
                                        .font(.caption2.weight(.medium))
                                        .lineLimit(1)
                                    Spacer()
                                    Text(ctx.extractionSource.displayName)
                                        .font(.caption2.weight(.semibold))
                                        .foregroundColor(PulseeTheme.brandEmerald)
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 1)
                                        .background(PulseeTheme.brandEmerald.opacity(0.14))
                                        .clipShape(Capsule())
                                }
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .padding(.horizontal, 16)
                            .padding(.vertical, 6)
                            .background(PulseeTheme.brandEmerald.opacity(0.08))
                        } else if coordinator.isScreenTracking {
                            HStack(spacing: 6) {
                                Circle()
                                    .fill(PulseeTheme.brandEmerald)
                                    .frame(width: 6, height: 6)
                                Image(systemName: "eye.fill")
                                    .font(.caption2)
                                    .foregroundColor(PulseeTheme.brandEmerald)
                                Text("Screen watcher active — switch to Mail, Chrome, or another app to capture context")
                                    .font(.caption2.weight(.medium))
                                    .foregroundColor(.secondary)
                                    .lineLimit(1)
                                Spacer(minLength: 0)
                            }
                            .padding(.horizontal, 16)
                            .padding(.vertical, 6)
                            .background(PulseeTheme.brandEmerald.opacity(0.08))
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
                                : "Turn Watching on and switch to Mail, Chrome, or Xcode to inspect captured context.",
                            gradient: PulseeTheme.emeraldTealGradient,
                            actionTitle: (!isViewingHistory && !coordinator.isScreenTracking) ? "Start Watching Screen" : nil,
                            actionIcon: (!isViewingHistory && !coordinator.isScreenTracking) ? "eye.fill" : nil,
                            action: (!isViewingHistory && !coordinator.isScreenTracking) ? {
                                coordinator.resumeScreenTracking()
                            } : nil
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
                                : "Record microphone (\"Me\") and meeting audio (\"Them\") entirely on-device with zero bots.",
                            gradient: PulseeTheme.recordGradient,
                            actionTitle: (!isViewingHistory && !coordinator.isAudioCapturing) ? "Record Audio" : nil,
                            actionIcon: (!isViewingHistory && !coordinator.isAudioCapturing) ? "mic.fill" : nil,
                            action: (!isViewingHistory && !coordinator.isAudioCapturing) ? {
                                coordinator.toggleAudioCapture()
                            } : nil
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
                    HStack(spacing: 8) {
                        VibrantIconBadge(
                            systemImage: "square.and.pencil",
                            gradient: PulseeTheme.indigoVioletGradient,
                            size: 24
                        )
                        Text("Scratchpad")
                            .font(.headline)
                        Spacer()
                        HStack(spacing: 5) {
                            QuickTagChip(label: "+ TODO", color: PulseeTheme.brandIndigo) {
                                insertScratchpadPrefix("TODO: ")
                            }
                            QuickTagChip(label: "+ Decision", color: PulseeTheme.brandEmerald) {
                                insertScratchpadPrefix("Decision: ")
                            }
                            QuickTagChip(label: "+ Follow-up", color: PulseeTheme.brandCoral) {
                                insertScratchpadPrefix("Follow-up: ")
                            }
                        }
                    }

                    HStack(spacing: 8) {
                        TextField("Jot a note, decision, or TODO: follow-up…", text: $scratchpadDraft)
                            .textFieldStyle(.roundedBorder)
                            .onSubmit {
                                submitScratchpad()
                            }
                        Button {
                            submitScratchpad()
                        } label: {
                            Text("Add")
                                .font(.caption.weight(.semibold))
                                .foregroundColor(scratchpadDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? .secondary : .white)
                                .padding(.horizontal, 12)
                                .padding(.vertical, 5.5)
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

                    if !displayedScratchpad.isEmpty {
                        ScrollView {
                            LazyVStack(alignment: .leading, spacing: 6) {
                                ForEach(displayedScratchpad.prefix(12)) { note in
                                    let noteTint = scratchpadAccent(for: note.content)
                                    HStack(alignment: .top, spacing: 8) {
                                        Circle()
                                            .fill(noteTint)
                                            .frame(width: 6, height: 6)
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
                                    .background(noteTint.opacity(0.08))
                                    .cornerRadius(8)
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
                        VibrantIconBadge(
                            systemImage: "sparkles",
                            gradient: PulseeTheme.prismaticGradient,
                            size: 24
                        )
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
                            HStack(spacing: 5) {
                                if coordinator.isSynthesizingNotes {
                                    ProgressView().scaleEffect(0.55)
                                        .frame(width: 12, height: 12)
                                    Text("Synthesizing…")
                                } else {
                                    Image(systemName: "sparkles")
                                    Text("Generate Notes")
                                }
                            }
                            .font(.caption.weight(.semibold))
                            .foregroundColor(.white)
                            .padding(.horizontal, 11)
                            .padding(.vertical, 5.5)
                            .background(PulseeTheme.tabGradient(for: .live))
                            .clipShape(Capsule())
                            .shadow(color: PulseeTheme.brandCoral.opacity(0.24), radius: 3, y: 1)
                        }
                        .buttonStyle(.plain)
                        .disabled(coordinator.isSynthesizingNotes)
                    }

                    if displayedNotesMarkdown.isEmpty {
                        EmptyStateView(
                            systemImage: "doc.richtext",
                            title: "Ready to synthesize",
                            message: "Click Generate Notes to render color-coded Summary, Decisions, Action Items, and Open Questions locally.",
                            gradient: PulseeTheme.prismaticGradient
                        )
                    } else {
                        ScrollView {
                            RenderedMarkdownNotesView(markdown: displayedNotesMarkdown)
                                .padding(14)
                        }
                        .background(PulseeTheme.elevatedSurface)
                        .cornerRadius(12)
                        .overlay(
                            RoundedRectangle(cornerRadius: 12)
                                .stroke(PulseeTheme.hairline, lineWidth: 1)
                        )
                    }
                }
                .padding(16)
            }
            .frame(minWidth: 320)
        }
    }

    private func insertScratchpadPrefix(_ prefix: String) {
        if scratchpadDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            scratchpadDraft = prefix
        } else if !scratchpadDraft.hasPrefix(prefix) {
            scratchpadDraft = "\(prefix)\(scratchpadDraft)"
        }
    }

    private func submitScratchpad() {
        coordinator.saveScratchpadNote(scratchpadDraft)
        scratchpadDraft = ""
    }

    private func scratchpadAccent(for content: String) -> Color {
        let lower = content.lowercased()
        if lower.hasPrefix("todo:") || lower.hasPrefix("- [ ]") { return PulseeTheme.brandIndigo }
        if lower.hasPrefix("decision:") { return PulseeTheme.brandEmerald }
        if lower.hasPrefix("follow-up:") { return PulseeTheme.brandCoral }
        return PulseeTheme.brandAmber
    }
}

private struct QuickTagChip: View {
    let label: String
    let color: Color
    let action: () -> Void

    @State private var isHovering = false

    var body: some View {
        Button(action: action) {
            Text(label)
                .font(.caption2.weight(.semibold))
                .foregroundColor(color)
                .padding(.horizontal, 7)
                .padding(.vertical, 3)
                .background(color.opacity(isHovering ? 0.20 : 0.11))
                .clipShape(Capsule())
                .overlay(
                    Capsule()
                        .stroke(color.opacity(isHovering ? 0.42 : 0.22), lineWidth: 0.75)
                )
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            withAnimation(.easeInOut(duration: 0.12)) {
                isHovering = hovering
            }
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
            ZStack {
                Circle()
                    .fill(speakerColor.opacity(0.18))
                    .frame(width: 28, height: 28)
                Image(systemName: chunk.speaker == .me ? "person.fill" : "waveform")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundColor(speakerColor)
            }
            .padding(.top, 2)

            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text(chunk.speaker.displayName)
                        .font(.caption.weight(.bold))
                        .foregroundColor(.white)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 1.5)
                        .background(speakerColor)
                        .clipShape(Capsule())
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
            .background(speakerColor.opacity(chunk.speaker == .me ? 0.09 : 0.08))
            .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .stroke(speakerColor.opacity(0.24), lineWidth: 1)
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
        case .accessibility: return PulseeTheme.brandEmerald
        case .visionOCR: return PulseeTheme.brandCyan
        case .windowMetadata: return PulseeTheme.brandAmber
        }
    }

    var body: some View {
        HStack(spacing: 0) {
            Rectangle()
                .fill(badgeColor)
                .frame(width: 3.5)

            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    Image(systemName: event.extractionSource.systemImage)
                        .font(.caption2.weight(.semibold))
                        .foregroundColor(badgeColor)
                    Text(event.appName)
                        .font(.caption.weight(.semibold))
                    Text("— \(event.windowTitle)")
                        .font(.caption)
                        .foregroundColor(.secondary)
                        .lineLimit(1)
                    Spacer()
                    Text(event.extractionSource.displayName)
                        .font(.caption2.weight(.semibold))
                        .foregroundColor(badgeColor)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(badgeColor.opacity(0.14))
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
                    .frame(width: 22)
                    .opacity(isHovering ? 1.0 : 0.55)
                }

                Text(event.extractedText)
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .lineLimit(3)
                    .textSelection(.enabled)
            }
            .padding(11)
        }
        .background(PulseeTheme.cardSurface)
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .stroke(isHovering ? badgeColor.opacity(0.36) : PulseeTheme.hairline, lineWidth: 1)
        )
        .onHover { hovering in
            withAnimation(.easeInOut(duration: 0.12)) {
                isHovering = hovering
            }
        }
    }
}

// MARK: - Tab 2: Timeline (Category Summary Ribbon + Gradient Rail)

private struct TimelineView: View {
    @EnvironmentObject private var coordinator: PulseeCoordinator
    @State private var selectedCategoryFilter: ActivityCategory?

    private var availableCategories: [(category: ActivityCategory, count: Int)] {
        var counts: [ActivityCategory: Int] = [:]
        for card in coordinator.activityCards {
            counts[card.category, default: 0] += 1
        }
        return counts
            .map { (category: $0.key, count: $0.value) }
            .sorted {
                if $0.count != $1.count { return $0.count > $1.count }
                return $0.category.displayName < $1.category.displayName
            }
    }

    private var filteredCards: [ActivityCard] {
        guard let selected = selectedCategoryFilter,
              availableCategories.contains(where: { $0.category == selected }) else {
            return coordinator.activityCards
        }
        return coordinator.activityCards.filter { $0.category == selected }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                VibrantIconBadge(
                    systemImage: "timeline.selection",
                    gradient: PulseeTheme.cyanEmeraldGradient,
                    size: 28
                )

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
                    selectedCategoryFilter = nil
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
                    HStack(spacing: 5) {
                        if coordinator.isRunningRollup {
                            ProgressView().scaleEffect(0.55)
                                .frame(width: 12, height: 12)
                            Text("Synthesizing…")
                        } else {
                            Image(systemName: "sparkles")
                            Text("Run Rollup Now")
                        }
                    }
                    .font(.caption.weight(.semibold))
                    .foregroundColor(.white)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(PulseeTheme.cyanEmeraldGradient)
                    .clipShape(Capsule())
                    .shadow(color: PulseeTheme.brandCyan.opacity(0.26), radius: 3, y: 1)
                }
                .buttonStyle(.plain)
                .disabled(coordinator.isRunningRollup)
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 12)

            if !coordinator.activityCards.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        CategoryFilterPill(
                            title: "All",
                            count: coordinator.activityCards.count,
                            color: PulseeTheme.brandIndigo,
                            systemImage: "square.grid.2x2",
                            isSelected: selectedCategoryFilter == nil
                        ) {
                            selectedCategoryFilter = nil
                        }

                        ForEach(availableCategories, id: \.category) { item in
                            CategoryFilterPill(
                                title: item.category.displayName,
                                count: item.count,
                                color: PulseeTheme.categoryColor(for: item.category),
                                systemImage: item.category.systemImage,
                                isSelected: selectedCategoryFilter == item.category
                            ) {
                                if selectedCategoryFilter == item.category {
                                    selectedCategoryFilter = nil
                                } else {
                                    selectedCategoryFilter = item.category
                                }
                            }
                        }
                    }
                    .padding(.horizontal, 18)
                    .padding(.bottom, 10)
                }
            }

            Divider()
                .opacity(0.6)

            if filteredCards.isEmpty {
                let pendingMessage: String = {
                    if !coordinator.recentScreenEvents.isEmpty || !coordinator.liveTranscripts.isEmpty {
                        return "\(coordinator.recentScreenEvents.count) screen event(s) and \(coordinator.liveTranscripts.count) transcript(s) ready. Click Run Rollup Now to synthesize Activity Cards."
                    }
                    return "Watch your screen or record a call, then click Run Rollup Now to synthesize Activity Cards locally."
                }()
                EmptyStateView(
                    systemImage: "timeline.selection",
                    title: "No activity cards for this day",
                    message: pendingMessage,
                    gradient: PulseeTheme.cyanEmeraldGradient,
                    actionTitle: coordinator.isRunningRollup ? nil : "Run Rollup Now",
                    actionIcon: "sparkles",
                    action: {
                        Task { await coordinator.runRollupNow(force: true) }
                    }
                )
            } else {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(Array(filteredCards.enumerated()), id: \.element.id) { idx, card in
                            TimelineRailEntryView(
                                card: card,
                                isLast: idx == filteredCards.count - 1,
                                nextColor: idx + 1 < filteredCards.count
                                    ? PulseeTheme.categoryColor(for: filteredCards[idx + 1].category)
                                    : nil
                            )
                        }
                    }
                    .padding(18)
                }
            }
        }
    }
}

private struct CategoryFilterPill: View {
    let title: String
    let count: Int
    let color: Color
    let systemImage: String
    let isSelected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Image(systemName: systemImage)
                    .font(.system(size: 10, weight: .semibold))
                Text(title)
                    .font(.caption.weight(.semibold))
                Text("· \(count)")
                    .font(.caption2.monospacedDigit().weight(.semibold))
                    .opacity(isSelected ? 0.92 : 0.78)
            }
            .foregroundColor(isSelected ? .white : color)
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(isSelected ? color : color.opacity(0.12))
            .clipShape(Capsule())
            .overlay(
                Capsule()
                    .stroke(isSelected ? color.opacity(0.0) : color.opacity(0.28), lineWidth: 1)
            )
            .shadow(color: isSelected ? color.opacity(0.24) : .clear, radius: 3, y: 1)
        }
        .buttonStyle(.plain)
    }
}

private struct TimelineRailEntryView: View {
    let card: ActivityCard
    let isLast: Bool
    let nextColor: Color?

    var body: some View {
        let tint = PulseeTheme.categoryColor(for: card.category)
        HStack(alignment: .top, spacing: 14) {
            // Time label
            Text(card.startedAt, style: .time)
                .font(.caption.monospacedDigit().weight(.medium))
                .foregroundColor(.secondary)
                .frame(width: 64, alignment: .trailing)
                .padding(.top, 14)

            // Vertical gradient rail & glowing category node
            VStack(spacing: 0) {
                Circle()
                    .fill(tint)
                    .frame(width: 11, height: 11)
                    .overlay(
                        Circle()
                            .stroke(tint.opacity(0.32), lineWidth: 4)
                    )
                    .shadow(color: tint.opacity(0.35), radius: 3)
                    .padding(.top, 16)

                if !isLast {
                    Rectangle()
                        .fill(
                            LinearGradient(
                                colors: [tint.opacity(0.55), (nextColor ?? tint).opacity(0.45)],
                                startPoint: .top,
                                endPoint: .bottom
                            )
                        )
                        .frame(width: 2)
                        .frame(maxHeight: .infinity)
                        .padding(.top, 5)
                }
            }
            .frame(width: 18)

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
        HStack(spacing: 0) {
            Rectangle()
                .fill(accentColor)
                .frame(width: 4)

            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    Label(card.category.displayName, systemImage: card.category.systemImage)
                        .font(.caption.weight(.semibold))
                        .foregroundColor(accentColor)
                        .padding(.horizontal, 8.5)
                        .padding(.vertical, 3)
                        .background(accentColor.opacity(0.14))
                        .clipShape(Capsule())

                    Text(card.primaryApp)
                        .font(.caption.weight(.semibold))
                        .foregroundColor(.secondary)

                    Spacer()

                    Text(PulseeTheme.formatDuration(from: card.startedAt, to: card.endedAt))
                        .font(.caption2.monospacedDigit().weight(.semibold))
                        .foregroundColor(accentColor)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 2.5)
                        .background(accentColor.opacity(0.11))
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
                    .opacity(isHovering ? 1.0 : 0.55)
                }

                Text(card.title)
                    .font(.headline)

                Text(card.summary)
                    .font(.subheadline)
                    .foregroundColor(.secondary)
                    .textSelection(.enabled)

                HStack(spacing: 8) {
                    Button {
                        withAnimation(.easeInOut(duration: 0.15)) {
                            isExpanded.toggle()
                        }
                        if isExpanded {
                            Task { await coordinator.loadEvidence(for: card) }
                        }
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                                .font(.system(size: 9, weight: .bold))
                            Text("Evidence (\(card.sourceCount))")
                                .font(.caption2.weight(.semibold))
                        }
                        .foregroundColor(isExpanded ? .white : accentColor)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(isExpanded ? accentColor : accentColor.opacity(0.12))
                        .clipShape(Capsule())
                    }
                    .buttonStyle(.plain)

                    Text("Ended \(card.endedAt, style: .time)")
                        .font(.caption2.monospacedDigit())
                        .foregroundColor(.secondary)

                    Spacer()
                }

                if isExpanded {
                    Divider()
                        .opacity(0.6)
                    evidenceSection
                }
            }
            .padding(14)
        }
        .background(
            ZStack {
                PulseeTheme.cardSurface
                accentColor.opacity(0.045)
            }
        )
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(isHovering ? accentColor.opacity(0.38) : accentColor.opacity(0.16), lineWidth: 1)
        )
        .shadow(color: Color.black.opacity(isHovering ? 0.08 : 0.03), radius: isHovering ? 6 : 2, y: 1.5)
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
                            .foregroundColor(PulseeTheme.brandEmerald)
                        ForEach(evidence.screenEvents.prefix(6)) { event in
                            VStack(alignment: .leading, spacing: 2) {
                                HStack {
                                    Text(event.windowTitle)
                                        .font(.caption2.weight(.semibold))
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
                            .padding(8)
                            .background(PulseeTheme.elevatedSurface.opacity(0.85))
                            .cornerRadius(8)
                        }
                    }

                    if !evidence.transcripts.isEmpty {
                        Text("Transcript Snippets (\(evidence.transcripts.count))")
                            .font(.caption.weight(.semibold))
                            .foregroundColor(PulseeTheme.brandCyan)
                        ForEach(evidence.transcripts.prefix(6)) { chunk in
                            HStack(alignment: .top, spacing: 6) {
                                Text(chunk.speaker.displayName)
                                    .font(.caption2.weight(.bold))
                                    .foregroundColor(chunk.speaker == .me ? PulseeTheme.speakerMe : PulseeTheme.speakerThem)
                                Text(chunk.text)
                                    .font(.caption2)
                                    .textSelection(.enabled)
                                Spacer()
                            }
                            .padding(8)
                            .background(PulseeTheme.elevatedSurface.opacity(0.85))
                            .cornerRadius(8)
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

// MARK: - Tab 3: Vibrant Drag-and-Drop Tasks Board (Did / Doing / Need to Do)

private struct TasksBoardView: View {
    @EnvironmentObject private var coordinator: PulseeCoordinator
    @State private var newTaskTitle = ""
    @State private var newTaskBucket: TaskBucket = .needToDo

    private var openCount: Int {
        coordinator.tasks(in: .doing).count + coordinator.tasks(in: .needToDo).count
    }

    private var doneCount: Int {
        coordinator.filteredTasks(in: .did).count
    }

    private var canSubmit: Bool {
        !newTaskTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        VStack(spacing: 0) {
            // Header Row (Zero wrapping!)
            HStack(spacing: 10) {
                VibrantIconBadge(
                    systemImage: "checklist",
                    gradient: PulseeTheme.indigoVioletGradient,
                    size: 28
                )

                Text("Tasks")
                    .font(.headline)

                HStack(spacing: 6) {
                    Text("\(openCount) open")
                        .foregroundColor(PulseeTheme.brandIndigo)
                    Text("·")
                        .foregroundColor(.secondary)
                    Text("\(doneCount) done")
                        .foregroundColor(PulseeTheme.brandEmerald)
                }
                .font(.caption.weight(.semibold))
                .padding(.horizontal, 9)
                .padding(.vertical, 3.5)
                .background(PulseeTheme.subtleFill)
                .clipShape(Capsule())
                .fixedSize()

                Spacer()

                HStack(spacing: 8) {
                    Text("Done:")
                        .font(.caption.weight(.semibold))
                        .foregroundColor(.secondary)
                        .fixedSize()

                    Picker("Done Filter", selection: $coordinator.taskDateFilter) {
                        ForEach(TaskDateFilter.allCases) { filter in
                            Text(filter.rawValue).tag(filter)
                        }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .frame(width: 112)
                    .help("Filter completed (Did) tasks to Today or All history")
                }
            }
            .padding(.horizontal, 18)
            .padding(.top, 12)
            .padding(.bottom, 10)

            // Friendly Quick-Add Bar with Inline Bucket Chips (Zero dropdown truncation!)
            HStack(spacing: 10) {
                HStack(spacing: 8) {
                    Image(systemName: "plus.circle.fill")
                        .foregroundColor(PulseeTheme.brandIndigo)
                        .font(.subheadline)
                    TextField("Add a task and press Return…", text: $newTaskTitle)
                        .textFieldStyle(.plain)
                        .onSubmit {
                            submitTask()
                        }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6.5)
                .background(PulseeTheme.elevatedSurface)
                .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .stroke(PulseeTheme.brandIndigo.opacity(0.24), lineWidth: 1)
                )

                HStack(spacing: 6) {
                    ForEach([TaskBucket.needToDo, .doing, .did]) { bucket in
                        let tint = PulseeTheme.bucketColor(for: bucket)
                        let isSelected = newTaskBucket == bucket
                        Button {
                            newTaskBucket = bucket
                        } label: {
                            Text(bucket.displayName)
                                .font(.caption.weight(.semibold))
                                .foregroundColor(isSelected ? .white : tint)
                                .padding(.horizontal, 9.5)
                                .padding(.vertical, 5)
                                .background(isSelected ? tint : tint.opacity(0.12))
                                .clipShape(Capsule())
                                .overlay(
                                    Capsule()
                                        .stroke(isSelected ? Color.clear : tint.opacity(0.30), lineWidth: 1)
                                )
                                .fixedSize()
                        }
                        .buttonStyle(.plain)
                    }
                }

                Button {
                    submitTask()
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "plus")
                            .font(.caption.weight(.bold))
                        Text("Add")
                            .font(.caption.weight(.semibold))
                    }
                    .foregroundColor(canSubmit ? .white : .secondary)
                    .padding(.horizontal, 13)
                    .padding(.vertical, 6)
                    .background {
                        if canSubmit {
                            PulseeTheme.indigoVioletGradient
                        } else {
                            PulseeTheme.subtleFill
                        }
                    }
                    .clipShape(Capsule())
                    .shadow(color: canSubmit ? PulseeTheme.brandIndigo.opacity(0.26) : .clear, radius: 3, y: 1)
                    .fixedSize()
                }
                .buttonStyle(.plain)
                .disabled(!canSubmit)
            }
            .padding(.horizontal, 18)
            .padding(.bottom, 12)

            Divider()
                .opacity(0.6)

            // Colorful 3-Column Drag-and-Drop Board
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
    @State private var isDropTargeted = false

    private var bucketTint: Color {
        PulseeTheme.bucketColor(for: bucket)
    }

    var body: some View {
        VStack(spacing: 0) {
            // Crisp top color accent bar
            Rectangle()
                .fill(bucketTint)
                .frame(height: 3.5)

            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 7) {
                    Image(systemName: bucket.systemImage)
                        .font(.subheadline.weight(.semibold))
                        .foregroundColor(bucketTint)
                    Text(bucket.displayName)
                        .font(.subheadline.weight(.bold))
                        .foregroundColor(bucketTint)
                    Spacer()
                    Text("\(items.count)")
                        .font(.caption.monospacedDigit().weight(.bold))
                        .foregroundColor(.white)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 2)
                        .background(bucketTint)
                        .clipShape(Capsule())
                }

                if items.isEmpty {
                    VStack(spacing: 6) {
                        Image(systemName: isDropTargeted ? "arrow.down.circle.fill" : bucket.systemImage)
                            .font(.title3)
                            .foregroundColor(bucketTint.opacity(isDropTargeted ? 0.9 : 0.45))
                        Text(isDropTargeted ? "Drop to move here" : (bucket == .did && coordinator.taskDateFilter == .today ? "No items completed today" : "Drag cards here or add above"))
                            .font(.caption)
                            .foregroundColor(isDropTargeted ? bucketTint : .secondary)
                            .multilineTextAlignment(.center)
                    }
                    .frame(maxWidth: .infinity, minHeight: 96)
                    .padding(.horizontal, 10)
                    .background(bucketTint.opacity(isDropTargeted ? 0.14 : 0.05))
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .strokeBorder(bucketTint.opacity(isDropTargeted ? 0.55 : 0.22), style: StrokeStyle(lineWidth: 1, dash: [4, 4]))
                    )
                } else {
                    ScrollView {
                        LazyVStack(spacing: 10) {
                            ForEach(items) { item in
                                TaskCardView(item: item)
                            }
                        }
                        .padding(.bottom, 4)
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(12)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(bucketTint.opacity(isDropTargeted ? 0.14 : 0.07))
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .stroke(bucketTint.opacity(isDropTargeted ? 0.72 : 0.24), lineWidth: isDropTargeted ? 2 : 1)
        )
        .dropDestination(for: String.self) { droppedItems, _ in
            guard let taskId = droppedItems.first else { return false }
            coordinator.moveTask(id: taskId, to: bucket)
            return true
        } isTargeted: { targeted in
            withAnimation(.easeInOut(duration: 0.14)) {
                isDropTargeted = targeted
            }
        }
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

    private var bucketTint: Color {
        PulseeTheme.bucketColor(for: item.bucket)
    }

    private var stripeColor: Color {
        if item.priority == .high && item.bucket != .did {
            return PulseeTheme.brandRose
        }
        return bucketTint
    }

    var body: some View {
        HStack(spacing: 0) {
            Rectangle()
                .fill(stripeColor)
                .frame(width: 3.5)

            VStack(alignment: .leading, spacing: 8) {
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
                            .labelsHidden()
                            .frame(width: 100)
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
                            .tint(PulseeTheme.brandIndigo)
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
                                .font(.body)
                                .foregroundColor(item.bucket == .did ? PulseeTheme.brandEmerald : bucketTint.opacity(0.8))
                        }
                        .buttonStyle(.plain)
                        .help(item.bucket == .did ? "Reopen task" : "Mark as Did")

                        VStack(alignment: .leading, spacing: 2.5) {
                            Text(item.title)
                                .font(.subheadline.weight(.semibold))
                                .strikethrough(item.bucket == .did, color: .secondary)
                                .foregroundColor(item.bucket == .did ? .secondary : .primary)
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
                        // Always-discoverable 1-click progression pill
                        primaryActionPill

                        Button {
                            beginEditing()
                        } label: {
                            Image(systemName: "pencil")
                                .font(.caption2.weight(.semibold))
                                .foregroundColor(.secondary)
                                .frame(width: 22, height: 22)
                                .background(PulseeTheme.subtleFill)
                                .clipShape(Circle())
                        }
                        .buttonStyle(.plain)
                        .opacity(isHovering ? 1.0 : 0.55)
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
                                .foregroundColor(.secondary)
                        }
                        .menuStyle(.borderlessButton)
                        .frame(width: 22)
                        .opacity(isHovering ? 1.0 : 0.55)

                        Spacer()

                        sourceChip
                    }
                }
            }
            .padding(11)
        }
        .background(PulseeTheme.elevatedSurface)
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .stroke(isHovering ? stripeColor.opacity(0.45) : PulseeTheme.hairline, lineWidth: 1)
        )
        .shadow(color: Color.black.opacity(isHovering ? 0.08 : 0.03), radius: isHovering ? 5 : 2, y: 1.5)
        .contentShape(Rectangle())
        .onTapGesture(count: 2) {
            if !isEditing {
                beginEditing()
            }
        }
        .onHover { hovering in
            withAnimation(.easeInOut(duration: 0.12)) {
                isHovering = hovering
            }
        }
        .draggable(item.id)
    }

    @ViewBuilder
    private var primaryActionPill: some View {
        switch item.bucket {
        case .needToDo:
            Button {
                coordinator.moveTask(item, to: .doing)
            } label: {
                HStack(spacing: 3) {
                    Text("Start")
                    Image(systemName: "arrow.right")
                        .font(.system(size: 8, weight: .bold))
                }
                .font(.caption2.weight(.semibold))
                .foregroundColor(PulseeTheme.brandIndigo)
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(PulseeTheme.brandIndigo.opacity(0.13))
                .clipShape(Capsule())
            }
            .buttonStyle(.plain)

        case .doing:
            Button {
                coordinator.moveTask(item, to: .did)
            } label: {
                HStack(spacing: 3) {
                    Text("Done")
                    Image(systemName: "checkmark")
                        .font(.system(size: 8, weight: .bold))
                }
                .font(.caption2.weight(.semibold))
                .foregroundColor(PulseeTheme.brandEmerald)
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(PulseeTheme.brandEmerald.opacity(0.14))
                .clipShape(Capsule())
            }
            .buttonStyle(.plain)

        case .did:
            Button {
                coordinator.moveTask(item, to: .needToDo)
            } label: {
                Text("Reopen")
                    .font(.caption2.weight(.semibold))
                    .foregroundColor(.secondary)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(PulseeTheme.subtleFill)
                    .clipShape(Capsule())
            }
            .buttonStyle(.plain)
        }
    }

    @ViewBuilder
    private var sourceChip: some View {
        if let ref = item.sourceRefId, !ref.isEmpty {
            let isMeeting = ref.hasPrefix("session:")
            let label = isMeeting ? "Meeting" : (ref.hasPrefix("app:") ? String(ref.dropFirst(4)) : ref)
            let chipColor = isMeeting ? PulseeTheme.brandViolet : PulseeTheme.brandCyan
            Button {
                coordinator.openTaskSource(item)
            } label: {
                HStack(spacing: 3) {
                    Image(systemName: isMeeting ? "mic.fill" : "link")
                        .font(.system(size: 8, weight: .semibold))
                    Text(label)
                        .lineLimit(1)
                }
                .font(.caption2.weight(.semibold))
                .foregroundColor(chipColor)
                .padding(.horizontal, 7)
                .padding(.vertical, 2.5)
                .background(chipColor.opacity(0.13))
                .clipShape(Capsule())
            }
            .buttonStyle(.plain)
            .help("Jump to originating session or app")
        } else {
            Text(item.sourceType == .manual ? "Manual" : "Auto")
                .font(.caption2.weight(.medium))
                .foregroundColor(.secondary)
        }
    }

    private var priorityBadge: some View {
        let color = PulseeTheme.priorityColor(for: item.priority)
        return Text(item.priority.displayName)
            .font(.caption2.weight(.semibold))
            .foregroundColor(color)
            .padding(.horizontal, 6.5)
            .padding(.vertical, 2)
            .background(color.opacity(0.14))
            .clipShape(Capsule())
    }

    private func beginEditing() {
        draftTitle = item.title
        draftDetails = item.details
        draftPriority = item.priority
        isEditing = true
    }
}

// MARK: - FTS5 Search Results

private struct SearchResultsListView: View {
    @EnvironmentObject private var coordinator: PulseeCoordinator

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                VibrantIconBadge(
                    systemImage: "magnifyingglass",
                    gradient: PulseeTheme.indigoVioletGradient,
                    size: 26
                )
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
                    message: "Try another keyword across transcripts, screen OCR, scratchpad notes, activity cards, or tasks.",
                    gradient: PulseeTheme.indigoVioletGradient
                )
            } else {
                List(coordinator.searchResults) { result in
                    let chipColor = resultAccent(for: result.sourceDisplayName)
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text(result.sourceDisplayName)
                                .font(.caption2.weight(.semibold))
                                .foregroundColor(chipColor)
                                .padding(.horizontal, 7)
                                .padding(.vertical, 2)
                                .background(chipColor.opacity(0.14))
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

    private func resultAccent(for sourceName: String) -> Color {
        let lower = sourceName.lowercased()
        if lower.contains("transcript") { return PulseeTheme.brandCoral }
        if lower.contains("screen") { return PulseeTheme.brandEmerald }
        if lower.contains("card") || lower.contains("activity") { return PulseeTheme.brandCyan }
        if lower.contains("task") { return PulseeTheme.brandIndigo }
        return PulseeTheme.brandViolet
    }
}

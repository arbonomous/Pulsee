import AppKit
import SwiftUI

struct SettingsView: View {
    var body: some View {
        TabView {
            HardwareSettingsTab()
                .tabItem {
                    Label("Hardware", systemImage: "cpu")
                }

            ModelsSettingsTab()
                .tabItem {
                    Label("Models", systemImage: "square.stack.3d.down.right")
                }

            PermissionsSettingsTab()
                .tabItem {
                    Label("Permissions", systemImage: "lock.shield")
                }

            PrivacySettingsTab()
                .tabItem {
                    Label("Privacy & Exclusions", systemImage: "hand.raised")
                }

            UpdatesSettingsTab()
                .tabItem {
                    Label("Updates", systemImage: "arrow.triangle.2.circlepath")
                }
        }
        .frame(width: 680, height: 520)
        .padding(12)
        .tint(PulseeTheme.brandIndigo)
    }
}

// MARK: - Hardware Profile Tab

private struct HardwareSettingsTab: View {
    @EnvironmentObject private var coordinator: PulseeCoordinator
    @EnvironmentObject private var hardwareProfiler: HardwareProfiler
    @EnvironmentObject private var permissionManager: PermissionManager
    @EnvironmentObject private var modelManager: ModelManager

    var body: some View {
        let snap = hardwareProfiler.snapshot
        let cfg = hardwareProfiler.activeConfiguration

        Form {
            Section("Startup & Automation") {
                Toggle(
                    "Launch Pulsee at Login",
                    isOn: Binding(
                        get: { permissionManager.launchAtLoginEnabled },
                        set: { permissionManager.setLaunchAtLogin($0) }
                    )
                )
                if let loginErr = permissionManager.launchAtLoginError {
                    Text(loginErr)
                        .font(.caption2)
                        .foregroundColor(.orange)
                }
                Toggle("Auto-start passive Screen Tracking on launch", isOn: $coordinator.autoStartScreenTracking)
                Toggle("Prompt to record when a meeting/call is detected", isOn: $coordinator.meetingDetectionEnabled)
                Toggle("Prompt 1 min before scheduled Calendar meetings", isOn: $coordinator.calendarPromptsEnabled)
                Button("Re-open Setup Checklist") {
                    coordinator.reopenOnboarding()
                }
                .controlSize(.small)
            }

            Section("Detected Hardware") {
                LabeledContent("Architecture", value: snap.architecture.displayName)
                LabeledContent("CPU", value: "\(snap.cpuBrand) (\(snap.physicalCores)P / \(snap.logicalCores)T)")
                LabeledContent("Memory (RAM)", value: String(format: "%.1f GB", snap.totalRAMGB))
                LabeledContent("macOS Version", value: snap.osVersionString)
                LabeledContent("GPU / Acceleration", value: snap.hasMetalGPU && !snap.architecture.isIntel ? (snap.metalDeviceName ?? "Metal") : "CPU / Accelerate fallback")
                LabeledContent("Available Disk", value: String(format: "%.1f GB", snap.availableDiskGB))
                LabeledContent(
                    "Power State",
                    value: "\(snap.isOnBattery ? "Battery" : "AC Power")\(snap.batteryPercent.map { " (\($0)%)" } ?? "") · Low Power: \(snap.isLowPowerModeEnabled ? "On" : "Off")"
                )
                LabeledContent("Thermal State", value: snap.thermalStateLabel)
                LabeledContent("Throttle Policy", value: snap.throttleState.label)
                LabeledContent(
                    "System Audio API",
                    value: snap.supportsCoreAudioProcessTaps ? "Core Audio Process Tap (14.2+)" : "ScreenCaptureKit Audio-Only (13.0–14.1)"
                )
                LabeledContent(
                    "Screen Capture API",
                    value: snap.supportsSCScreenshotManager ? "SCScreenshotManager (14.0+)" : "One-shot SCStream (13.x)"
                )
            }

            Section("Model Profile Tier") {
                Picker("Active Tier", selection: Binding(
                    get: { hardwareProfiler.activeTier },
                    set: { newTier in
                        hardwareProfiler.selectedTierOverride = newTier
                        modelManager.applyRecommendedModels(for: newTier)
                    }
                )) {
                    ForEach(ModelTier.allCases) { tier in
                        Text(tier == snap.recommendedTier ? "\(tier.displayName) (Recommended)" : tier.displayName)
                            .tag(tier)
                    }
                }
                .pickerStyle(.segmented)

                Text(hardwareProfiler.activeTier.subtitle)
                    .font(.caption)
                    .foregroundColor(.secondary)

                Text("Estimated footprint: \(cfg.estimatedRAMDescription)")
                    .font(.caption)
                    .foregroundColor(.secondary)

                if hardwareProfiler.selectedTierOverride != nil {
                    Button("Reset to Auto-Detected (\(snap.recommendedTier.displayName))") {
                        hardwareProfiler.selectedTierOverride = nil
                        hardwareProfiler.customUnloadLLMAfterPass = nil
                        hardwareProfiler.screenCaptureIntervalOverride = nil
                        hardwareProfiler.rollupIntervalOverride = nil
                        modelManager.applyRecommendedModels(for: snap.recommendedTier)
                    }
                    .controlSize(.small)
                }
            }

            Section("Memory & Scheduling") {
                Toggle("Unload LLM immediately after each pass", isOn: Binding(
                    get: { cfg.unloadLLMAfterPass },
                    set: { hardwareProfiler.customUnloadLLMAfterPass = $0 }
                ))

                LabeledContent("Screen Poll Interval") {
                    HStack {
                        Slider(
                            value: Binding(
                                get: { cfg.screenCaptureIntervalSeconds },
                                set: { hardwareProfiler.screenCaptureIntervalOverride = $0 }
                            ),
                            in: 5...20,
                            step: 1
                        )
                        Text("\(Int(cfg.screenCaptureIntervalSeconds))s")
                            .font(.caption.monospacedDigit())
                            .frame(width: 30)
                    }
                }

                LabeledContent("Rollup Interval") {
                    HStack {
                        Slider(
                            value: Binding(
                                get: { cfg.rollupIntervalSeconds },
                                set: { hardwareProfiler.rollupIntervalOverride = $0 }
                            ),
                            in: 60...300,
                            step: 30
                        )
                        Text("\(Int(cfg.rollupIntervalSeconds))s")
                            .font(.caption.monospacedDigit())
                            .frame(width: 38)
                    }
                }
            }
        }
        .formStyle(.grouped)
        .onAppear {
            hardwareProfiler.refresh()
            permissionManager.refreshAll()
        }
    }
}

// MARK: - Model Manager Tab

private struct ModelsSettingsTab: View {
    @EnvironmentObject private var hardwareProfiler: HardwareProfiler
    @EnvironmentObject private var modelManager: ModelManager

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Installed Storage: \(ByteCountFormatter.string(fromByteCount: modelManager.totalInstalledBytes, countStyle: .file))")
                        .font(.subheadline.weight(.medium))
                    Text("Available Disk: \(String(format: "%.1f GB", hardwareProfiler.snapshot.availableDiskGB)) (5.0 GB safety floor)")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
                Spacer()
                Button("Download \(hardwareProfiler.activeTier.displayName) Tier") {
                    modelManager.downloadTier(hardwareProfiler.activeTier)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)

                Button("Reveal Folder") {
                    NSWorkspace.shared.activateFileViewerSelecting([modelManager.modelsDirectoryURL])
                }
                .controlSize(.small)
            }
            .padding(.horizontal, 12)
            .padding(.top, 8)

            List {
                Section("Speech-to-Text Models (whisper.cpp)") {
                    ForEach(ModelManager.catalog.filter { $0.role == .whisper }) { model in
                        ModelRowView(
                            model: model,
                            isSelected: modelManager.selectedWhisperModelID == model.id,
                            onSelect: { modelManager.selectedWhisperModelID = model.id }
                        )
                    }
                }

                Section("Local Distilled LLMs (llama.cpp GGUF)") {
                    ForEach(ModelManager.catalog.filter { $0.role == .llm }) { model in
                        ModelRowView(
                            model: model,
                            isSelected: modelManager.selectedLLMModelID == model.id,
                            onSelect: { modelManager.selectedLLMModelID = model.id }
                        )
                    }
                }
            }
        }
    }
}

private struct ModelRowView: View {
    @EnvironmentObject private var modelManager: ModelManager
    let model: ModelDescriptor
    let isSelected: Bool
    let onSelect: () -> Void

    var body: some View {
        let state = modelManager.state(for: model.id)

        VStack(alignment: .leading, spacing: 6) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(model.name)
                            .font(.subheadline.weight(.semibold))
                        Text(model.tier.displayName)
                            .font(.caption2)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(Color.secondary.opacity(0.15))
                            .clipShape(Capsule())
                        if isSelected {
                            Text("Active")
                                .font(.caption2.weight(.semibold))
                                .foregroundColor(.accentColor)
                                .padding(.horizontal, 5)
                                .padding(.vertical, 1)
                                .background(Color.accentColor.opacity(0.12))
                                .clipShape(Capsule())
                        }
                    }
                    Text("\(model.sizeLabel) · \(model.description)")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }

                Spacer()

                actionControls(for: state)
            }

            stateFooter(for: state)
        }
        .padding(.vertical, 4)
    }

    @ViewBuilder
    private func actionControls(for state: ModelDownloadState) -> some View {
        switch state {
        case .notDownloaded:
            Button("Download") {
                modelManager.startDownload(for: model)
            }
            .controlSize(.small)

        case .resolvingMetadata, .verifying:
            ProgressView().scaleEffect(0.65)

        case .downloading:
            HStack(spacing: 6) {
                Button("Pause") {
                    modelManager.pauseDownload(for: model.id)
                }
                .controlSize(.small)
                Button("Cancel") {
                    modelManager.cancelDownload(for: model)
                }
                .controlSize(.small)
            }

        case .paused:
            HStack(spacing: 6) {
                Button("Resume") {
                    modelManager.startDownload(for: model)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                Button("Discard") {
                    modelManager.cancelDownload(for: model)
                }
                .controlSize(.small)
            }

        case .ready:
            HStack(spacing: 6) {
                if !isSelected {
                    Button("Use") {
                        onSelect()
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                }
                Button("Verify") {
                    Task { await modelManager.verifyInstalledModel(model) }
                }
                .controlSize(.small)
                Button("Delete", role: .destructive) {
                    modelManager.deleteModel(model)
                }
                .controlSize(.small)
            }

        case .failed:
            Button("Retry") {
                modelManager.startDownload(for: model)
            }
            .controlSize(.small)
        }
    }

    @ViewBuilder
    private func stateFooter(for state: ModelDownloadState) -> some View {
        switch state {
        case .resolvingMetadata:
            Text("Checking Hugging Face LFS metadata & SHA-256 digest…")
                .font(.caption2)
                .foregroundColor(.secondary)

        case .downloading(let progress, let written, let total, let speed):
            VStack(alignment: .leading, spacing: 3) {
                ProgressView(value: progress)
                HStack {
                    Text("\(formatBytes(written)) / \(formatBytes(total)) (\(Int(progress * 100))%)")
                    Spacer()
                    if speed > 0 {
                        let remaining = Double(max(0, total - written)) / speed
                        Text("\(formatBytes(Int64(speed)))/s · ETA \(Int(remaining))s")
                    }
                }
                .font(.caption2.monospacedDigit())
                .foregroundColor(.secondary)
            }

        case .verifying:
            Text("Verifying streaming SHA-256 checksum…")
                .font(.caption2)
                .foregroundColor(.accentColor)

        case .paused(let written, let total):
            Text("Paused at \(formatBytes(written)) / \(formatBytes(total)). Click Resume to continue.")
                .font(.caption2)
                .foregroundColor(.orange)

        case .ready(_, let sha256):
            Text("Verified SHA-256: \(String(sha256.prefix(16)))…")
                .font(.caption2.monospaced())
                .foregroundColor(.green)

        case .failed(let message):
            Text(message)
                .font(.caption2)
                .foregroundColor(.red)

        case .notDownloaded:
            EmptyView()
        }
    }

    private func formatBytes(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }
}

// MARK: - Permissions Tab

private struct PermissionsSettingsTab: View {
    @EnvironmentObject private var permissionManager: PermissionManager

    var body: some View {
        Form {
            Section("macOS Privacy Permissions") {
                ForEach(PermissionKind.allCases) { kind in
                    let status = permissionManager.status(for: kind)
                    HStack(alignment: .top, spacing: 12) {
                        Image(systemName: kind.systemImage)
                            .font(.title3)
                            .frame(width: 24)
                            .foregroundColor(statusColor(status))

                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 8) {
                                Text(kind.displayName)
                                    .font(.subheadline.weight(.semibold))
                                Text(status.label)
                                    .font(.caption2.weight(.medium))
                                    .foregroundColor(statusColor(status))
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 1)
                                    .background(statusColor(status).opacity(0.12))
                                    .clipShape(Capsule())
                            }
                            Text(kind.description)
                                .font(.caption)
                                .foregroundColor(.secondary)
                        }

                        Spacer()

                        VStack(spacing: 4) {
                            if status != .granted {
                                Button("Grant") {
                                    Task { await permissionManager.requestAccess(for: kind) }
                                }
                                .controlSize(.small)
                            }
                            Button("Open Settings") {
                                permissionManager.openSystemSettings(for: kind)
                            }
                            .controlSize(.small)
                        }
                    }
                    .padding(.vertical, 4)
                }
            }

            Section {
                Button("Refresh Permission Status") {
                    permissionManager.refreshAll()
                }
                Text("Note: After rebuilding locally via ./Scripts/package-app.sh, ad-hoc signing changes the app's code hash. If macOS ignores a previously granted Accessibility or Screen Recording toggle, turn Pulsee off and back on (or remove with − and re-add) in System Settings → Privacy & Security.")
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
        }
        .formStyle(.grouped)
        .onAppear {
            permissionManager.refreshAll()
        }
    }

    private func statusColor(_ status: PermissionStatus) -> Color {
        switch status {
        case .granted: return .green
        case .promptOnUse: return .blue
        case .notDetermined: return .orange
        case .denied, .suspectedDenied: return .red
        }
    }
}

// MARK: - Privacy & Exclusions Tab

private struct PrivacySettingsTab: View {
    @EnvironmentObject private var coordinator: PulseeCoordinator
    @State private var newBundleId = ""
    @State private var newAppName = ""
    @State private var newWindowPattern = ""
    @State private var showClearConfirm = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Form {
                Section("Add Exclusion Rule") {
                    HStack {
                        TextField("App Name (e.g. Signal)", text: $newAppName)
                        TextField("Bundle ID or *", text: $newBundleId)
                        TextField("Window Title Pattern (optional)", text: $newWindowPattern)
                        Button("Add") {
                            coordinator.addExclusionRule(
                                bundleId: newBundleId,
                                appName: newAppName,
                                windowTitlePattern: newWindowPattern
                            )
                            newBundleId = ""
                            newAppName = ""
                            newWindowPattern = ""
                        }
                        .disabled(newAppName.trimmingCharacters(in: .whitespaces).isEmpty && newBundleId.trimmingCharacters(in: .whitespaces).isEmpty && newWindowPattern.trimmingCharacters(in: .whitespaces).isEmpty)
                    }
                }
            }
            .formStyle(.grouped)
            .frame(height: 110)

            List {
                Section("Excluded Apps & Window Patterns") {
                    ForEach(coordinator.exclusionRules) { rule in
                        HStack {
                            Toggle("", isOn: Binding(
                                get: { rule.isEnabled },
                                set: { _ in coordinator.toggleExclusionRule(rule) }
                            ))
                            .labelsHidden()

                            VStack(alignment: .leading, spacing: 2) {
                                Text(rule.appName)
                                    .font(.subheadline.weight(.medium))
                                HStack(spacing: 8) {
                                    Text("Bundle: \(rule.bundleId)")
                                    if let pattern = rule.windowTitlePattern {
                                        Text("· Title matches: \"\(pattern)\"")
                                    }
                                }
                                .font(.caption)
                                .foregroundColor(.secondary)
                            }
                            Spacer()
                            Button("Remove", role: .destructive) {
                                coordinator.deleteExclusionRule(rule)
                            }
                            .controlSize(.small)
                        }
                    }
                }

                Section("Local Storage & Privacy") {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("SQLite Database: ~/Library/Application Support/Pulsee/pulsee.db")
                                .font(.caption)
                            Text("Current Size: \(ByteCountFormatter.string(fromByteCount: coordinator.databaseSizeBytes, countStyle: .file)) · Raw screenshots are NEVER written to disk.")
                                .font(.caption2)
                                .foregroundColor(.secondary)
                        }
                        Spacer()
                        Button("Clear All Captured Data", role: .destructive) {
                            showClearConfirm = true
                        }
                        .controlSize(.small)
                    }
                }
            }
        }
        .confirmationDialog(
            "Clear all transcripts, screen context, notes, activity cards, and tasks?",
            isPresented: $showClearConfirm,
            titleVisibility: .visible
        ) {
            Button("Clear All Local Data", role: .destructive) {
                coordinator.clearAllLocalData()
            }
            Button("Cancel", role: .cancel) {}
        }
    }
}

// MARK: - Updates Tab

private struct UpdatesSettingsTab: View {
    @EnvironmentObject private var coordinator: PulseeCoordinator
    @EnvironmentObject private var updateManager: UpdateManager

    var body: some View {
        Form {
            Section("Installed Version") {
                LabeledContent("Version", value: "v\(updateManager.installedVersionString)")
                LabeledContent("Build Commit", value: updateManager.installedShortCommit)
                LabeledContent("Status", value: statusDescription)
            }

            Section("Local Source Repository") {
                HStack(spacing: 8) {
                    Text(updateManager.repoPath ?? "Not configured")
                        .font(.caption.monospaced())
                        .foregroundColor(updateManager.repoPath == nil ? .orange : .secondary)
                        .lineLimit(2)
                        .textSelection(.enabled)
                    Spacer()
                    Button("Choose Folder…") {
                        updateManager.chooseRepoFolder()
                    }
                    .controlSize(.small)
                }

                HStack(spacing: 10) {
                    Button {
                        coordinator.checkForAppUpdates()
                    } label: {
                        if case .checking = updateManager.state {
                            HStack(spacing: 6) {
                                ProgressView().scaleEffect(0.6)
                                Text("Checking…")
                            }
                        } else {
                            Label("Check for Updates", systemImage: "arrow.triangle.2.circlepath")
                        }
                    }
                    .disabled(updateManager.state.isBusy)

                    Button {
                        coordinator.installAppUpdate()
                    } label: {
                        if case .updating = updateManager.state {
                            HStack(spacing: 6) {
                                ProgressView().scaleEffect(0.6)
                                Text("Updating…")
                            }
                        } else if case .updateAvailable = updateManager.state {
                            Label("Update & Relaunch", systemImage: "arrow.down.circle.fill")
                        } else {
                            Label("Rebuild & Relaunch", systemImage: "hammer")
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(updateManager.repoPath == nil || updateManager.state.isBusy)
                }

                Text("Updates pull fast-forward changes from origin/main, rebuild and sign Pulsee.app in a staging bundle (automatically using a persistent \"Pulsee Local Dev\" Keychain certificate when available so macOS keeps permissions across updates), then swap and relaunch automatically.")
                    .font(.caption2)
                    .foregroundColor(.secondary)
            }

            if case .updateAvailable(let info) = updateManager.state, !info.commits.isEmpty {
                Section("Available Changes (\(info.commitsBehind))") {
                    ForEach(info.commits) { commit in
                        HStack(alignment: .top, spacing: 8) {
                            Text(commit.shortHash)
                                .font(.caption2.monospaced())
                                .foregroundColor(.accentColor)
                            Text(commit.subject)
                                .font(.caption)
                                .lineLimit(2)
                            Spacer()
                            if !commit.relativeDate.isEmpty {
                                Text(commit.relativeDate)
                                    .font(.caption2)
                                    .foregroundColor(.secondary)
                            }
                        }
                    }
                }
            }

            if !updateManager.buildLogLines.isEmpty {
                Section("Update Log") {
                    ScrollViewReader { proxy in
                        ScrollView {
                            LazyVStack(alignment: .leading, spacing: 2) {
                                ForEach(Array(updateManager.buildLogLines.enumerated()), id: \.offset) { idx, line in
                                    Text(line)
                                        .font(.caption2.monospaced())
                                        .foregroundColor(.secondary)
                                        .textSelection(.enabled)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                        .id(idx)
                                }
                            }
                            .padding(6)
                        }
                        .frame(height: 110)
                        .background(Color(NSColor.textBackgroundColor))
                        .cornerRadius(6)
                        .onChange(of: updateManager.buildLogLines.count) { count in
                            if count > 0 {
                                proxy.scrollTo(count - 1, anchor: .bottom)
                            }
                        }
                    }
                }
            }
        }
        .formStyle(.grouped)
    }

    private var statusDescription: String {
        switch updateManager.state {
        case .idle:
            return "Ready"
        case .checking:
            return "Checking GitHub…"
        case .upToDate(let commit, _):
            return "Up to date (\(commit))"
        case .updateAvailable(let info):
            return "\(info.commitsBehind) new commit(s) available (\(info.latestShortCommit))"
        case .updating(let stage):
            return stage
        case .failed(let message):
            return "Error: \(message)"
        }
    }
}

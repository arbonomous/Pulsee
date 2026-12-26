import SwiftUI

/// Guided 1-screen first-launch setup checklist for local AI models, macOS permissions,
/// and daily automation preferences. Optional permissions can be skipped and granted later.
struct OnboardingView: View {
    @EnvironmentObject private var coordinator: PulseeCoordinator
    @EnvironmentObject private var hardwareProfiler: HardwareProfiler
    @EnvironmentObject private var permissionManager: PermissionManager
    @EnvironmentObject private var modelManager: ModelManager

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                // Header
                HStack(spacing: 16) {
                    PulseeBrandIconView(size: 64)

                    VStack(alignment: .leading, spacing: 4) {
                        Text("Welcome to Pulsee")
                            .font(.title.bold())
                        Text("100% local meeting notepad & passive daily assistant — zero cloud uploads, zero meeting bots.")
                            .font(.subheadline)
                            .foregroundColor(.secondary)
                    }
                    Spacer()
                }
                .padding(.top, 8)

                // Step 1: Local Models
                setupCard(
                    step: "1",
                    title: "Local AI Models",
                    subtitle: "Detected \(String(format: "%.0f", hardwareProfiler.snapshot.totalRAMGB)) GB RAM · \(hardwareProfiler.snapshot.architecture.displayName) → \(hardwareProfiler.activeTier.displayName) tier",
                    isComplete: modelManager.areSelectedModelsReady
                ) {
                    VStack(alignment: .leading, spacing: 10) {
                        onboardingModelRow(modelManager.selectedWhisperModel)
                        onboardingModelRow(modelManager.selectedLLMModel)

                        HStack {
                            if modelManager.areSelectedModelsReady {
                                Label("Models verified & ready offline", systemImage: "checkmark.circle.fill")
                                    .font(.caption.weight(.medium))
                                    .foregroundColor(.green)
                            } else {
                                Button("Download \(hardwareProfiler.activeTier.displayName) Tier") {
                                    modelManager.downloadTier(hardwareProfiler.activeTier)
                                }
                                .buttonStyle(.borderedProminent)
                                .tint(PulseeTheme.brandCoral)
                                .controlSize(.small)

                                OpenSettingsButton {
                                    Text("Choose Different Tier…")
                                }
                                .controlSize(.small)
                            }
                            Spacer()
                            Text("Stored in ~/Library/Application Support/Pulsee/Models/")
                                .font(.caption2)
                                .foregroundColor(.secondary)
                        }
                    }
                }

                // Step 2: macOS Permissions
                setupCard(
                    step: "2",
                    title: "macOS Permissions (Optional to skip for now)",
                    subtitle: "Grant Accessibility or Screen Recording for passive email/app tracking, plus Microphone & System Audio for calls.",
                    isComplete: permissionManager.accessibilityStatus == .granted
                        && permissionManager.microphoneStatus == .granted
                ) {
                    VStack(spacing: 8) {
                        ForEach([PermissionKind.accessibility, .screenRecording, .microphone, .systemAudio]) { kind in
                            let status = permissionManager.status(for: kind)
                            HStack(spacing: 10) {
                                Image(systemName: kind.systemImage)
                                    .frame(width: 20)
                                    .foregroundColor(permissionColor(status))

                                VStack(alignment: .leading, spacing: 1) {
                                    HStack(spacing: 6) {
                                        Text(kind.displayName)
                                            .font(.subheadline.weight(.medium))
                                        Text(status.label)
                                            .font(.caption2.weight(.medium))
                                            .foregroundColor(permissionColor(status))
                                            .padding(.horizontal, 6)
                                            .padding(.vertical, 1)
                                            .background(permissionColor(status).opacity(0.12))
                                            .clipShape(Capsule())
                                    }
                                    Text(kind.description)
                                        .font(.caption2)
                                        .foregroundColor(.secondary)
                                        .lineLimit(2)
                                }

                                Spacer()

                                if status != .granted {
                                    Button("Grant") {
                                        Task { await permissionManager.requestAccess(for: kind) }
                                    }
                                    .controlSize(.small)
                                }

                                Button("Settings") {
                                    permissionManager.openSystemSettings(for: kind)
                                }
                                .controlSize(.small)
                            }
                            if kind != .systemAudio {
                                Divider()
                            }
                        }

                        HStack {
                            Spacer()
                            Button("Refresh Status") {
                                permissionManager.refreshAll()
                            }
                            .controlSize(.small)
                        }
                    }
                }

                // Step 3: Daily Preferences
                setupCard(
                    step: "3",
                    title: "Daily Automation",
                    subtitle: "Screen tracking runs quietly in the background without activating your microphone.",
                    isComplete: true
                ) {
                    VStack(alignment: .leading, spacing: 8) {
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
                    }
                    .font(.subheadline)
                }

                // Footer
                HStack(spacing: 12) {
                    Button("Skip Setup for Now") {
                        coordinator.completeOnboarding()
                    }
                    .buttonStyle(.bordered)

                    Spacer()

                    Button {
                        coordinator.completeOnboarding()
                    } label: {
                        Label("Continue to Pulsee", systemImage: "arrow.right.circle.fill")
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(PulseeTheme.brandCoral)
                    .controlSize(.large)
                }
                .padding(.top, 4)
                .padding(.bottom, 12)
            }
            .frame(maxWidth: 760)
            .padding(28)
            .frame(maxWidth: .infinity)
        }
        .background(Color(NSColor.windowBackgroundColor))
        .tint(PulseeTheme.brandAmber)
        .onAppear {
            permissionManager.refreshAll()
            hardwareProfiler.refresh()
        }
    }

    private func setupCard<Content: View>(
        step: String,
        title: String,
        subtitle: String,
        isComplete: Bool,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                ZStack {
                    Circle()
                        .fill(isComplete ? Color.green.opacity(0.18) : PulseeTheme.brandAmber.opacity(0.16))
                        .frame(width: 26, height: 26)
                    if isComplete {
                        Image(systemName: "checkmark")
                            .font(.caption.bold())
                            .foregroundColor(.green)
                    } else {
                        Text(step)
                            .font(.caption.bold())
                            .foregroundColor(PulseeTheme.brandAmber)
                    }
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.headline)
                    Text(subtitle)
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
                Spacer()
            }

            content()
        }
        .padding(16)
        .background(PulseeTheme.cardSurface)
        .cornerRadius(12)
        .overlay(
            RoundedRectangle(cornerRadius: 12)
                .stroke(PulseeTheme.hairline, lineWidth: 1)
        )
    }

    @ViewBuilder
    private func onboardingModelRow(_ model: ModelDescriptor) -> some View {
        let state = modelManager.state(for: model.id)
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(model.name)
                    .font(.subheadline.weight(.medium))
                Text(model.sizeLabel)
                    .font(.caption2)
                    .foregroundColor(.secondary)
                Spacer()
                switch state {
                case .ready:
                    Label("Ready", systemImage: "checkmark.circle.fill")
                        .font(.caption2.weight(.semibold))
                        .foregroundColor(.green)
                case .downloading(let progress, _, _, _):
                    Text("\(Int(progress * 100))%")
                        .font(.caption2.monospacedDigit())
                        .foregroundColor(.accentColor)
                case .verifying:
                    Text("Verifying…")
                        .font(.caption2)
                        .foregroundColor(.accentColor)
                case .resolvingMetadata:
                    Text("Preparing…")
                        .font(.caption2)
                        .foregroundColor(.secondary)
                case .paused:
                    Text("Paused")
                        .font(.caption2)
                        .foregroundColor(.orange)
                case .failed:
                    Text("Failed")
                        .font(.caption2)
                        .foregroundColor(.red)
                case .notDownloaded:
                    Text("Not downloaded")
                        .font(.caption2)
                        .foregroundColor(.secondary)
                }
            }
            if case .downloading(let progress, let written, let total, _) = state {
                ProgressView(value: progress)
                Text("\(ByteCountFormatter.string(fromByteCount: written, countStyle: .file)) / \(ByteCountFormatter.string(fromByteCount: total, countStyle: .file))")
                    .font(.caption2.monospacedDigit())
                    .foregroundColor(.secondary)
            } else if case .failed(let message) = state {
                Text(message)
                    .font(.caption2)
                    .foregroundColor(.red)
            }
        }
    }

    private func permissionColor(_ status: PermissionStatus) -> Color {
        switch status {
        case .granted: return .green
        case .promptOnUse: return .blue
        case .notDetermined: return .orange
        case .denied, .suspectedDenied: return .red
        }
    }
}

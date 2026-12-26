import AppKit
import Foundation
import SwiftUI

public struct DetectedMeeting: Identifiable, Sendable, Equatable {
    public let id: String
    public let providerName: String
    public let appName: String
    public let bundleID: String
    public let windowTitle: String
    public let detectedAt: Date

    public init(
        providerName: String,
        appName: String,
        bundleID: String,
        windowTitle: String,
        detectedAt: Date = Date()
    ) {
        self.id = "\(providerName.lowercased())|\(bundleID.lowercased())"
        self.providerName = providerName
        self.appName = appName
        self.bundleID = bundleID
        self.windowTitle = windowTitle
        self.detectedAt = detectedAt
    }
}

/// Pure, unit-testable detector for active calls across common macOS meeting apps and browsers.
public enum MeetingDetector {
    private static let browserBundleIDs: Set<String> = [
        "com.apple.safari",
        "com.google.chrome",
        "company.thebrowser.browser",
        "com.brave.browser",
        "com.microsoft.edgemac",
        "org.mozilla.firefox"
    ]

    private static let browserAppNames: Set<String> = [
        "safari",
        "google chrome",
        "arc",
        "brave browser",
        "microsoft edge",
        "firefox"
    ]

    public static func detectMeeting(
        bundleID: String,
        appName: String,
        windowTitle: String,
        now: Date = Date()
    ) -> DetectedMeeting? {
        let lowerBundle = bundleID.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let lowerApp = appName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let lowerTitle = windowTitle.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()

        // Zoom desktop app
        if lowerBundle == "us.zoom.xos" || lowerApp == "zoom.us" || lowerApp == "zoom" {
            if lowerTitle.contains("zoom meeting")
                || lowerTitle.contains("zoom webinar")
                || lowerTitle.contains("zoom workplace") {
                return DetectedMeeting(
                    providerName: "Zoom",
                    appName: appName,
                    bundleID: bundleID,
                    windowTitle: windowTitle,
                    detectedAt: now
                )
            }
            return nil
        }

        // Browsers (Google Meet, Slack Huddle, Teams web)
        if browserBundleIDs.contains(lowerBundle) || browserAppNames.contains(lowerApp) {
            if lowerTitle.contains("meet - ")
                || lowerTitle.contains("google meet")
                || lowerTitle.contains("meet.google.com") {
                return DetectedMeeting(
                    providerName: "Google Meet",
                    appName: appName,
                    bundleID: bundleID,
                    windowTitle: windowTitle,
                    detectedAt: now
                )
            }
            if lowerTitle.contains("huddle") && lowerTitle.contains("slack") {
                return DetectedMeeting(
                    providerName: "Slack Huddle",
                    appName: appName,
                    bundleID: bundleID,
                    windowTitle: windowTitle,
                    detectedAt: now
                )
            }
            if lowerTitle.contains("microsoft teams")
                && (lowerTitle.contains("meeting") || lowerTitle.contains("call") || lowerTitle.contains("| teams")) {
                return DetectedMeeting(
                    providerName: "Microsoft Teams",
                    appName: appName,
                    bundleID: bundleID,
                    windowTitle: windowTitle,
                    detectedAt: now
                )
            }
            return nil
        }

        // Microsoft Teams desktop app
        if lowerBundle == "com.microsoft.teams" || lowerBundle == "com.microsoft.teams2" || lowerApp == "microsoft teams" {
            if lowerTitle.contains("meeting")
                || lowerTitle.contains("call")
                || lowerTitle.contains("| microsoft teams") {
                return DetectedMeeting(
                    providerName: "Microsoft Teams",
                    appName: appName,
                    bundleID: bundleID,
                    windowTitle: windowTitle,
                    detectedAt: now
                )
            }
            return nil
        }

        // FaceTime
        if lowerBundle == "com.apple.facetime" || lowerApp == "facetime" {
            if !lowerTitle.isEmpty {
                return DetectedMeeting(
                    providerName: "FaceTime",
                    appName: appName,
                    bundleID: bundleID,
                    windowTitle: windowTitle,
                    detectedAt: now
                )
            }
            return nil
        }

        // Slack Huddle (desktop)
        if lowerBundle == "com.tinyspeck.slackmacgap" || lowerApp == "slack" {
            if lowerTitle.contains("huddle") {
                return DetectedMeeting(
                    providerName: "Slack Huddle",
                    appName: appName,
                    bundleID: bundleID,
                    windowTitle: windowTitle,
                    detectedAt: now
                )
            }
            return nil
        }

        // Cisco Webex
        if lowerBundle == "com.cisco.webexmeetingsapp" || lowerBundle == "cisco-systems.spark" || lowerApp.contains("webex") {
            if lowerTitle.contains("meeting") || lowerTitle.contains("call") {
                return DetectedMeeting(
                    providerName: "Webex",
                    appName: appName,
                    bundleID: bundleID,
                    windowTitle: windowTitle,
                    detectedAt: now
                )
            }
            return nil
        }

        // Discord
        if lowerBundle == "com.hnc.discord" || lowerApp == "discord" {
            if lowerTitle.contains("voice") || lowerTitle.contains("call") {
                return DetectedMeeting(
                    providerName: "Discord",
                    appName: appName,
                    bundleID: bundleID,
                    windowTitle: windowTitle,
                    detectedAt: now
                )
            }
            return nil
        }

        return nil
    }
}

/// Non-focus-stealing top-right floating pill prompting the user to record a detected call.
@MainActor
public final class MeetingPromptPanelController {
    private var panel: NSPanel?

    public init() {}

    public func show(
        meeting: DetectedMeeting,
        onRecord: @escaping () -> Void,
        onDismiss: @escaping () -> Void
    ) {
        hide()

        let pillView = MeetingPromptPillView(
            meeting: meeting,
            onRecord: { [weak self] in
                self?.hide()
                onRecord()
            },
            onDismiss: { [weak self] in
                self?.hide()
                onDismiss()
            }
        )

        let hosting = NSHostingView(rootView: pillView)
        let fittingSize = hosting.fittingSize
        let width = max(320, fittingSize.width)
        let height = max(48, fittingSize.height)

        let newPanel = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: width, height: height),
            styleMask: [.nonactivatingPanel, .borderless],
            backing: .buffered,
            defer: false
        )
        newPanel.level = .floating
        newPanel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        newPanel.isOpaque = false
        newPanel.backgroundColor = .clear
        newPanel.hasShadow = true
        newPanel.hidesOnDeactivate = false
        newPanel.contentView = hosting

        if let visibleFrame = (NSScreen.main ?? NSScreen.screens.first)?.visibleFrame {
            let x = visibleFrame.maxX - width - 16
            let y = visibleFrame.maxY - height - 16
            newPanel.setFrameOrigin(NSPoint(x: x, y: y))
        }

        newPanel.orderFrontRegardless()
        self.panel = newPanel
    }

    public func hide() {
        panel?.orderOut(nil)
        panel?.close()
        panel = nil
    }
}

private struct MeetingPromptPillView: View {
    let meeting: DetectedMeeting
    let onRecord: () -> Void
    let onDismiss: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            PulseeBrandIconView(size: 32)

            VStack(alignment: .leading, spacing: 1) {
                Text("Call detected in \(meeting.providerName)")
                    .font(.caption.weight(.semibold))
                    .foregroundColor(.primary)
                Text("Record \"Me\" + \"Them\" locally?")
                    .font(.caption2)
                    .foregroundColor(.secondary)
            }

            Spacer(minLength: 8)

            Button {
                onRecord()
            } label: {
                Text("Record")
                    .font(.caption.weight(.semibold))
                    .foregroundColor(.white)
                    .padding(.horizontal, 11)
                    .padding(.vertical, 5)
                    .background(PulseeTheme.recordGradient)
                    .clipShape(Capsule())
                    .shadow(color: PulseeTheme.brandCoral.opacity(0.28), radius: 3, y: 1)
            }
            .buttonStyle(.plain)

            Button("Dismiss") {
                onDismiss()
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .background(
            RoundedRectangle(cornerRadius: 13, style: .continuous)
                .fill(Color(NSColor.windowBackgroundColor).opacity(0.96))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 13, style: .continuous)
                .stroke(
                    LinearGradient(
                        colors: [PulseeTheme.brandIndigo.opacity(0.45), PulseeTheme.brandCoral.opacity(0.45)],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    ),
                    lineWidth: 1.25
                )
        )
    }
}

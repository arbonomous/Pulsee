import AppKit
import ApplicationServices
import AVFoundation
import Combine
import CoreGraphics
import EventKit
import Foundation
import ServiceManagement

public enum PermissionKind: String, CaseIterable, Identifiable, Sendable {
    case microphone
    case systemAudio
    case screenRecording
    case accessibility
    case calendar

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .microphone: return "Microphone"
        case .systemAudio: return "System Audio"
        case .screenRecording: return "Screen Recording"
        case .accessibility: return "Accessibility"
        case .calendar: return "Calendar"
        }
    }

    public var description: String {
        switch self {
        case .microphone:
            return "Captures your voice (\"Me\") locally via AVAudioEngine."
        case .systemAudio:
            if #available(macOS 14.2, *) {
                return "Captures meeting/system audio (\"Them\") via Core Audio Process Tap with no screen recording needed."
            } else {
                return "Captures meeting/system audio (\"Them\") via ScreenCaptureKit fallback on macOS 13.0–14.1."
            }
        case .screenRecording:
            return "Used only for event-driven Vision OCR when Accessibility text is unavailable. Images are discarded immediately."
        case .accessibility:
            return "Preferred zero-screenshot path to read active window titles and text locally."
        case .calendar:
            return "Reads local macOS Calendar events on-device to show today's schedule, auto-name recordings, and prompt before meetings."
        }
    }

    public var systemImage: String {
        switch self {
        case .microphone: return "mic.fill"
        case .systemAudio: return "speaker.wave.2.fill"
        case .screenRecording: return "rectangle.dashed.badge.record"
        case .accessibility: return "accessibility"
        case .calendar: return "calendar"
        }
    }
}

public enum PermissionStatus: Equatable, Sendable {
    case granted
    case denied
    case notDetermined
    case promptOnUse
    case suspectedDenied

    public var label: String {
        switch self {
        case .granted: return "Granted"
        case .denied: return "Denied"
        case .notDetermined: return "Not Requested"
        case .promptOnUse: return "Prompts on Capture"
        case .suspectedDenied: return "Check Permission (Silence Detected)"
        }
    }

    public var isUsable: Bool {
        switch self {
        case .granted, .promptOnUse: return true
        case .denied, .notDetermined, .suspectedDenied: return false
        }
    }
}

@MainActor
public final class PermissionManager: ObservableObject {
    @Published public private(set) var microphoneStatus: PermissionStatus = .notDetermined
    @Published public private(set) var systemAudioStatus: PermissionStatus = .promptOnUse
    @Published public private(set) var screenRecordingStatus: PermissionStatus = .notDetermined
    @Published public private(set) var accessibilityStatus: PermissionStatus = .notDetermined
    @Published public private(set) var calendarStatus: PermissionStatus = .notDetermined
    @Published public private(set) var launchAtLoginEnabled: Bool = false
    @Published public private(set) var launchAtLoginError: String?

    private var activationObserver: NSObjectProtocol?
    private var observedLiveSystemAudio = false
    private var suspectedSystemAudioDenied = false

    public init() {
        refreshAll()
        activationObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.refreshAll()
            }
        }
    }

    deinit {
        if let observer = activationObserver {
            NotificationCenter.default.removeObserver(observer)
        }
    }

    public func status(for kind: PermissionKind) -> PermissionStatus {
        switch kind {
        case .microphone: return microphoneStatus
        case .systemAudio: return systemAudioStatus
        case .screenRecording: return screenRecordingStatus
        case .accessibility: return accessibilityStatus
        case .calendar: return calendarStatus
        }
    }

    public func refreshAll() {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized:
            microphoneStatus = .granted
        case .denied, .restricted:
            microphoneStatus = .denied
        case .notDetermined:
            microphoneStatus = .notDetermined
        @unknown default:
            microphoneStatus = .notDetermined
        }

        let screenGranted = CGPreflightScreenCaptureAccess()
        screenRecordingStatus = screenGranted ? .granted : .notDetermined

        let axGranted = AXIsProcessTrusted()
        accessibilityStatus = axGranted ? .granted : .notDetermined

        if #available(macOS 14.2, *) {
            if observedLiveSystemAudio {
                systemAudioStatus = .granted
            } else if suspectedSystemAudioDenied {
                systemAudioStatus = .suspectedDenied
            } else {
                systemAudioStatus = .promptOnUse
            }
        } else {
            systemAudioStatus = screenRecordingStatus
        }

        let ekAuth = EKEventStore.authorizationStatus(for: .event)
        if #available(macOS 14.0, *) {
            switch ekAuth {
            case .fullAccess:
                calendarStatus = .granted
            case .denied, .restricted, .writeOnly:
                calendarStatus = .denied
            case .notDetermined:
                calendarStatus = .notDetermined
            @unknown default:
                calendarStatus = .notDetermined
            }
        } else {
            switch ekAuth {
            case .authorized:
                calendarStatus = .granted
            case .denied, .restricted:
                calendarStatus = .denied
            case .notDetermined:
                calendarStatus = .notDetermined
            @unknown default:
                calendarStatus = .notDetermined
            }
        }

        launchAtLoginEnabled = (SMAppService.mainApp.status == .enabled)
    }

    public func setLaunchAtLogin(_ enabled: Bool) {
        launchAtLoginError = nil
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
            launchAtLoginEnabled = (SMAppService.mainApp.status == .enabled)
        } catch {
            launchAtLoginEnabled = (SMAppService.mainApp.status == .enabled)
            launchAtLoginError = error.localizedDescription
        }
    }

    public func markSystemAudioActive() {
        observedLiveSystemAudio = true
        suspectedSystemAudioDenied = false
        if #available(macOS 14.2, *) {
            systemAudioStatus = .granted
        }
    }

    public func markSystemAudioSuspectedDenied() {
        if !observedLiveSystemAudio {
            suspectedSystemAudioDenied = true
            if #available(macOS 14.2, *) {
                systemAudioStatus = .suspectedDenied
            }
        }
    }

    public func requestAccess(for kind: PermissionKind) async {
        switch kind {
        case .microphone:
            let granted = await AVCaptureDevice.requestAccess(for: .audio)
            microphoneStatus = granted ? .granted : .denied
        case .accessibility:
            let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
            let trusted = AXIsProcessTrustedWithOptions(options)
            accessibilityStatus = trusted ? .granted : .notDetermined
        case .screenRecording:
            let granted = CGRequestScreenCaptureAccess()
            screenRecordingStatus = granted ? .granted : .denied
            if #unavailable(macOS 14.2) {
                systemAudioStatus = screenRecordingStatus
            }
        case .systemAudio:
            if #available(macOS 14.2, *) {
                openSystemSettings(for: .systemAudio)
            } else {
                let granted = CGRequestScreenCaptureAccess()
                screenRecordingStatus = granted ? .granted : .denied
                systemAudioStatus = screenRecordingStatus
            }
        case .calendar:
            if #available(macOS 14.0, *) {
                let store = EKEventStore()
                let granted = (try? await store.requestFullAccessToEvents()) ?? false
                calendarStatus = granted ? .granted : .denied
            } else {
                let granted = await Self.requestLegacyCalendarAccess()
                calendarStatus = granted ? .granted : .denied
            }
        }
    }

    nonisolated private static func requestLegacyCalendarAccess() async -> Bool {
        await withCheckedContinuation { continuation in
            let store = EKEventStore()
            store.requestAccess(to: .event) { granted, _ in
                continuation.resume(returning: granted)
            }
        }
    }

    public func openSystemSettings(for kind: PermissionKind) {
        let urlString: String
        switch kind {
        case .microphone:
            urlString = "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone"
        case .systemAudio:
            if #available(macOS 14.2, *) {
                urlString = "x-apple.systempreferences:com.apple.preference.security?Privacy_AudioCapture"
            } else {
                urlString = "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture"
            }
        case .screenRecording:
            urlString = "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture"
        case .accessibility:
            urlString = "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility"
        case .calendar:
            urlString = "x-apple.systempreferences:com.apple.preference.security?Privacy_Calendars"
        }

        if let url = URL(string: urlString) {
            NSWorkspace.shared.open(url)
        }
    }
}

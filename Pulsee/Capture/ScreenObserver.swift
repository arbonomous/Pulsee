import AppKit
import ApplicationServices
import CoreGraphics
import CoreImage
import CoreMedia
import CryptoKit
import Foundation
import ScreenCaptureKit

public struct ScreenObservation: Sendable {
    public let appBundleId: String
    public let appName: String
    public let windowTitle: String
    public let displayId: UInt32
    public let extractedText: String
    public let extractionSource: ExtractionSource
    public let contentHash: String
    public let capturedAt: Date

    public init(
        appBundleId: String,
        appName: String,
        windowTitle: String,
        displayId: UInt32,
        extractedText: String,
        extractionSource: ExtractionSource,
        contentHash: String,
        capturedAt: Date = Date()
    ) {
        self.appBundleId = appBundleId
        self.appName = appName
        self.windowTitle = windowTitle
        self.displayId = displayId
        self.extractedText = extractedText
        self.extractionSource = extractionSource
        self.contentHash = contentHash
        self.capturedAt = capturedAt
    }
}

// MARK: - Pure Exclusion Matcher (Unit-Testable)

public enum ExclusionMatcher {
    public static func isExcluded(
        bundleID: String,
        appName: String,
        windowTitle: String,
        rules: [ExclusionRule],
        selfBundleID: String? = Bundle.main.bundleIdentifier
    ) -> Bool {
        let lowerBundle = bundleID.lowercased()
        let lowerApp = appName.lowercased()
        let lowerTitle = windowTitle.lowercased()

        // Always exclude Pulsee itself.
        if let selfBundleID, !selfBundleID.isEmpty, lowerBundle == selfBundleID.lowercased() {
            return true
        }
        if lowerBundle == "com.pulsee.app" {
            return true
        }

        for rule in rules where rule.isEnabled {
            let ruleBundle = rule.bundleId.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let ruleApp = rule.appName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let pattern = rule.windowTitlePattern?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""

            let bundleMatches = !ruleBundle.isEmpty && ruleBundle != "*" && lowerBundle == ruleBundle
            let appMatches = !ruleApp.isEmpty && ruleApp != "*" && lowerApp == ruleApp

            if !pattern.isEmpty {
                let titleMatches: Bool
                if let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) {
                    let range = NSRange(location: 0, length: windowTitle.utf16.count)
                    titleMatches = regex.firstMatch(in: windowTitle, options: [], range: range) != nil
                } else {
                    titleMatches = lowerTitle.contains(pattern.lowercased())
                }

                if ruleBundle.isEmpty || ruleBundle == "*" {
                    if titleMatches { return true }
                } else if (bundleMatches || appMatches) && titleMatches {
                    return true
                }
            } else if bundleMatches || appMatches {
                return true
            }
        }

        return false
    }
}

// MARK: - Multi-Display Active Window Info

private struct ActiveWindowDescriptor: Sendable {
    let pid: pid_t
    let bundleID: String
    let appName: String
    let windowTitle: String
    let windowID: CGWindowID?
    let displayID: CGDirectDisplayID
    let bounds: CGRect
}

public enum ScreenObserverDiagnostic: Sendable, Equatable {
    case permissionsMissing(accessibilityGranted: Bool, screenRecordingGranted: Bool)
    case captureFailed(String)
    case active(accessibilityGranted: Bool, screenRecordingGranted: Bool)
}

/// Event-driven, multi-display screen context observer.
/// Tracks app activation, AX focused-window/title changes, and an adaptive periodic timer.
/// Tries Accessibility text first; falls back to ScreenCaptureKit screenshot + Vision OCR,
/// discarding every raw `CGImage` immediately in memory. If neither yields text (e.g., before
/// permissions are granted), records lightweight app/window metadata on switches so activity
/// is never silently dropped.
public final class ScreenObserver: @unchecked Sendable {
    private let textExtractor = TextExtractor()
    private let workQueue = DispatchQueue(label: "com.pulsee.screen.observer", qos: .utility)

    private let stateLock = NSLock()
    private var isRunning = false
    private var isCapturing = false
    private var pendingReason: TriggerReason?
    private var intervalSeconds: TimeInterval = 7.0
    private var fastOCRMode = false
    private var isPausedForPowerOrDisk = false
    private var exclusionRules: [ExclusionRule] = []
    private var continuation: AsyncStream<ScreenObservation>.Continuation?
    private var onDiagnostic: (@Sendable (ScreenObserverDiagnostic) -> Void)?
    private var lastReportedPermissionState: (Bool, Bool)?

    private var lastContentHashByWindow: [String: String] = [:]
    private var lastFingerprintByWindow: [String: [UInt8]] = [:]
    private var lastWindowKey: String = ""

    private var appSwitchObserver: NSObjectProtocol?
    private var periodicTimer: DispatchSourceTimer?
    private var axObserver: AXObserver?
    private var observedAXPid: pid_t = 0

    private let pixelDiffThreshold: Double = 4.0

    public init() {}

    deinit {
        stop()
    }

    public func setDiagnosticHandler(_ handler: (@Sendable (ScreenObserverDiagnostic) -> Void)?) {
        stateLock.withLock {
            self.onDiagnostic = handler
        }
    }

    public func updateConfiguration(
        intervalSeconds: TimeInterval,
        fastOCRMode: Bool,
        isPaused: Bool,
        exclusionRules: [ExclusionRule]
    ) {
        let shouldReschedule: Bool = stateLock.withLock {
            let changed = abs(self.intervalSeconds - intervalSeconds) > 0.25
            self.intervalSeconds = max(3.0, intervalSeconds)
            self.fastOCRMode = fastOCRMode
            self.isPausedForPowerOrDisk = isPaused
            self.exclusionRules = exclusionRules
            return changed && self.isRunning
        }

        if shouldReschedule {
            schedulePeriodicTimer()
        }
    }

    public func start(
        intervalSeconds: TimeInterval,
        fastOCRMode: Bool,
        exclusionRules: [ExclusionRule]
    ) -> AsyncStream<ScreenObservation> {
        stop()

        var cont: AsyncStream<ScreenObservation>.Continuation!
        let stream = AsyncStream<ScreenObservation>(bufferingPolicy: .bufferingNewest(16)) { c in
            cont = c
        }

        stateLock.withLock {
            self.continuation = cont
            self.isRunning = true
            self.pendingReason = nil
            self.lastReportedPermissionState = nil
            self.intervalSeconds = max(3.0, intervalSeconds)
            self.fastOCRMode = fastOCRMode
            self.exclusionRules = exclusionRules
            self.lastContentHashByWindow.removeAll()
            self.lastFingerprintByWindow.removeAll()
            self.lastWindowKey = ""
        }

        appSwitchObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            guard let self else { return }
            let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            if let pid = app?.processIdentifier {
                self.attachAXObserver(for: pid)
            }
            self.triggerCapture(reason: .appOrWindowChange)
        }

        if let frontmostPID = NSWorkspace.shared.frontmostApplication?.processIdentifier {
            DispatchQueue.main.async { [weak self] in
                self?.attachAXObserver(for: frontmostPID)
            }
        }

        schedulePeriodicTimer()
        triggerCapture(reason: .appOrWindowChange)

        return stream
    }

    public func stop() {
        let activeCont: AsyncStream<ScreenObservation>.Continuation? = stateLock.withLock {
            isRunning = false
            pendingReason = nil
            lastReportedPermissionState = nil
            periodicTimer?.cancel()
            periodicTimer = nil
            let c = continuation
            continuation = nil
            return c
        }

        if let observer = appSwitchObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(observer)
            appSwitchObserver = nil
        }

        if Thread.isMainThread {
            detachAXObserver()
        } else {
            DispatchQueue.main.sync {
                self.detachAXObserver()
            }
        }

        activeCont?.finish()
    }

    public static func buildMetadataFallbackText(
        appName: String,
        windowTitle: String,
        documentURL: String?,
        accessibilityGranted: Bool,
        screenRecordingGranted: Bool
    ) -> String {
        let header: String
        if windowTitle.isEmpty || windowTitle == appName {
            header = "Active app: \(appName)"
        } else {
            header = "Active window: \(appName) — \(windowTitle)"
        }

        var parts = [header]
        if let documentURL, !documentURL.isEmpty {
            parts.append("URL: \(documentURL)")
        }
        if !accessibilityGranted && !screenRecordingGranted {
            parts.append("(Full on-screen text unavailable until Accessibility or Screen Recording is granted in Settings → Permissions.)")
        }
        return parts.joined(separator: "\n")
    }

    private enum TriggerReason {
        case appOrWindowChange
        case periodic
    }

    private func schedulePeriodicTimer() {
        let interval = stateLock.withLock { intervalSeconds }
        stateLock.withLock {
            periodicTimer?.cancel()
            let timer = DispatchSource.makeTimerSource(queue: workQueue)
            timer.schedule(deadline: .now() + interval, repeating: interval)
            timer.setEventHandler { [weak self] in
                self?.triggerCapture(reason: .periodic)
            }
            periodicTimer = timer
            timer.resume()
        }
    }

    private func attachAXObserver(for pid: pid_t) {
        guard AXIsProcessTrusted(), pid > 0, pid != observedAXPid else { return }
        detachAXObserver()

        var observer: AXObserver?
        let callback: AXObserverCallback = { _, _, _, refcon in
            guard let refcon else { return }
            let screenObserver = Unmanaged<ScreenObserver>.fromOpaque(refcon).takeUnretainedValue()
            screenObserver.triggerCapture(reason: .appOrWindowChange)
        }

        let err = AXObserverCreate(pid, callback, &observer)
        guard err == .success, let observer else { return }

        let appElement = AXUIElementCreateApplication(pid)
        let refcon = Unmanaged.passUnretained(self).toOpaque()
        AXObserverAddNotification(observer, appElement, kAXFocusedWindowChangedNotification as CFString, refcon)
        AXObserverAddNotification(observer, appElement, kAXTitleChangedNotification as CFString, refcon)

        CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .defaultMode)
        self.axObserver = observer
        self.observedAXPid = pid
    }

    private func detachAXObserver() {
        guard let observer = axObserver else { return }
        let appElement = AXUIElementCreateApplication(observedAXPid)
        AXObserverRemoveNotification(observer, appElement, kAXFocusedWindowChangedNotification as CFString)
        AXObserverRemoveNotification(observer, appElement, kAXTitleChangedNotification as CFString)
        CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .defaultMode)
        axObserver = nil
        observedAXPid = 0
    }

    private func triggerCapture(reason: TriggerReason) {
        let canProceed: Bool = stateLock.withLock {
            guard isRunning, !isPausedForPowerOrDisk else { return false }
            if isCapturing {
                if pendingReason == nil || reason == .appOrWindowChange {
                    pendingReason = reason
                }
                return false
            }
            isCapturing = true
            return true
        }
        guard canProceed else { return }

        Task.detached(priority: .utility) { [weak self] in
            guard let self else { return }
            var currentReason = reason
            while true {
                await self.performObservationPass(reason: currentReason)
                let nextReason: TriggerReason? = self.stateLock.withLock {
                    if let queued = self.pendingReason, self.isRunning, !self.isPausedForPowerOrDisk {
                        self.pendingReason = nil
                        return queued
                    }
                    self.pendingReason = nil
                    self.isCapturing = false
                    return nil
                }
                if let nextReason {
                    currentReason = nextReason
                } else {
                    break
                }
            }
        }
    }

    private func performObservationPass(reason: TriggerReason) async {
        // Allow macOS a brief moment after app/window activation so titles and AX trees settle.
        if reason == .appOrWindowChange {
            try? await Task.sleep(nanoseconds: 180_000_000)
        }

        let (rules, fastOCR, cont, prevWindowKey, diagHandler) = stateLock.withLock {
            (exclusionRules, fastOCRMode, continuation, lastWindowKey, onDiagnostic)
        }
        guard let cont else { return }

        guard let windowInfo = await Self.resolveActiveWindow() else { return }

        // Enforce privacy exclusion list before any AX, OCR, or metadata extraction.
        if ExclusionMatcher.isExcluded(
            bundleID: windowInfo.bundleID,
            appName: windowInfo.appName,
            windowTitle: windowInfo.windowTitle,
            rules: rules
        ) {
            return
        }

        let axTrusted = AXIsProcessTrusted()
        let screenGranted = CGPreflightScreenCaptureAccess()
        let permissionChanged: Bool = stateLock.withLock {
            if let prev = lastReportedPermissionState, prev.0 == axTrusted && prev.1 == screenGranted {
                return false
            }
            lastReportedPermissionState = (axTrusted, screenGranted)
            return true
        }
        if permissionChanged {
            if !axTrusted && !screenGranted {
                diagHandler?(.permissionsMissing(accessibilityGranted: false, screenRecordingGranted: false))
            } else {
                diagHandler?(.active(accessibilityGranted: axTrusted, screenRecordingGranted: screenGranted))
            }
        }

        var effectiveTitle = windowInfo.windowTitle
        var documentURL: String?

        // Pass 1: Zero-screenshot Accessibility API extraction.
        if axTrusted {
            let axAttempt = await textExtractor.inspectViaAccessibility(pid: windowInfo.pid)
            if let axTitle = axAttempt.windowTitle, !axTitle.isEmpty {
                effectiveTitle = axTitle
            }
            documentURL = axAttempt.documentPathOrURL

            // Re-check exclusions using the resolved AX window title.
            if ExclusionMatcher.isExcluded(
                bundleID: windowInfo.bundleID,
                appName: windowInfo.appName,
                windowTitle: effectiveTitle,
                rules: rules
            ) {
                return
            }

            if let axResult = axAttempt.result {
                let windowKey = "\(windowInfo.bundleID)|\(effectiveTitle)"
                let enrichedText = Self.prependDocumentURL(documentURL, to: axResult.text)
                let hash = Self.sha256Hex(enrichedText)
                let isDuplicate = stateLock.withLock { () -> Bool in
                    let prev = lastContentHashByWindow[windowKey]
                    lastWindowKey = windowKey
                    if prev == hash { return true }
                    lastContentHashByWindow[windowKey] = hash
                    return false
                }

                if !isDuplicate {
                    cont.yield(
                        ScreenObservation(
                            appBundleId: windowInfo.bundleID,
                            appName: windowInfo.appName,
                            windowTitle: effectiveTitle,
                            displayId: windowInfo.displayID,
                            extractedText: enrichedText,
                            extractionSource: .accessibility,
                            contentHash: hash,
                            capturedAt: Date()
                        )
                    )
                }
                return
            }
        }

        let windowKey = "\(windowInfo.bundleID)|\(effectiveTitle)"
        let windowChanged = (windowKey != prevWindowKey) || reason == .appOrWindowChange

        // Pass 2: ScreenCaptureKit screenshot + pixel-diff gate + Vision OCR (discard image immediately).
        if screenGranted {
            let (image, captureError) = await captureWindowOrDisplayImage(for: windowInfo)
            if let image {
                // Pixel-diff check to avoid wasting CPU/battery on static screens.
                var shouldSkipOCR = false
                if let fingerprint = TextExtractor.computeFingerprint(image: image) {
                    shouldSkipOCR = stateLock.withLock { () -> Bool in
                        let prev = lastFingerprintByWindow[windowKey]
                        lastFingerprintByWindow[windowKey] = fingerprint
                        if !windowChanged, let prev,
                           TextExtractor.meanAbsoluteDifference(prev, fingerprint) < pixelDiffThreshold {
                            lastWindowKey = windowKey
                            return true
                        }
                        return false
                    }
                }

                if shouldSkipOCR {
                    return
                }

                if let ocrResult = await textExtractor.extractViaVisionOCR(image: image, fastMode: fastOCR) {
                    // `image` goes out of scope immediately after OCR; never persisted to disk.
                    let enrichedText = Self.prependDocumentURL(documentURL, to: ocrResult.text)
                    let hash = Self.sha256Hex(enrichedText)
                    let isDuplicate = stateLock.withLock { () -> Bool in
                        let prev = lastContentHashByWindow[windowKey]
                        lastWindowKey = windowKey
                        if prev == hash { return true }
                        lastContentHashByWindow[windowKey] = hash
                        return false
                    }

                    if !isDuplicate {
                        cont.yield(
                            ScreenObservation(
                                appBundleId: windowInfo.bundleID,
                                appName: windowInfo.appName,
                                windowTitle: effectiveTitle,
                                displayId: windowInfo.displayID,
                                extractedText: enrichedText,
                                extractionSource: .visionOCR,
                                contentHash: hash,
                                capturedAt: Date()
                            )
                        )
                    }
                    return
                }
            } else if let captureError {
                diagHandler?(.captureFailed(captureError))
            }
        }

        // Pass 3: App / window metadata fallback on actual window switches so activity always registers.
        let shouldEmitFallback: Bool = stateLock.withLock {
            windowKey != lastWindowKey
        }
        guard shouldEmitFallback else { return }

        let fallbackText = Self.buildMetadataFallbackText(
            appName: windowInfo.appName,
            windowTitle: effectiveTitle,
            documentURL: documentURL,
            accessibilityGranted: axTrusted,
            screenRecordingGranted: screenGranted
        )
        let hash = Self.sha256Hex(fallbackText)
        let isDuplicate = stateLock.withLock { () -> Bool in
            let prev = lastContentHashByWindow[windowKey]
            lastWindowKey = windowKey
            if prev == hash { return true }
            lastContentHashByWindow[windowKey] = hash
            return false
        }
        guard !isDuplicate else { return }

        cont.yield(
            ScreenObservation(
                appBundleId: windowInfo.bundleID,
                appName: windowInfo.appName,
                windowTitle: effectiveTitle,
                displayId: windowInfo.displayID,
                extractedText: fallbackText,
                extractionSource: .windowMetadata,
                contentHash: hash,
                capturedAt: Date()
            )
        )
    }

    private static func prependDocumentURL(_ documentURL: String?, to text: String) -> String {
        guard let documentURL, !documentURL.isEmpty else { return text }
        if text.contains(documentURL) {
            return text
        }
        return "URL: \(documentURL)\n\(text)"
    }

    // MARK: - Active Window & Multi-Display Resolution

    @MainActor
    private static func resolveActiveWindow() -> ActiveWindowDescriptor? {
        guard let app = NSWorkspace.shared.frontmostApplication else { return nil }
        let pid = app.processIdentifier
        let bundleID = app.bundleIdentifier ?? ""
        let appName = app.localizedName ?? bundleID

        var bestWindowID: CGWindowID?
        var bestTitle: String = ""
        var bestBounds: CGRect = .zero

        if let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] {
            for info in list {
                guard let ownerPID = info[kCGWindowOwnerPID as String] as? pid_t,
                      ownerPID == pid,
                      let layer = info[kCGWindowLayer as String] as? Int,
                      layer == 0,
                      let boundsDict = info[kCGWindowBounds as String] as? [String: Any],
                      let rect = CGRect(dictionaryRepresentation: boundsDict as CFDictionary),
                      rect.width >= 100,
                      rect.height >= 60 else {
                    continue
                }

                bestWindowID = (info[kCGWindowNumber as String] as? NSNumber)?.uint32Value
                bestTitle = (info[kCGWindowName as String] as? String) ?? ""
                bestBounds = rect
                break
            }
        }

        let displayID = containingDisplayID(for: bestBounds)
        return ActiveWindowDescriptor(
            pid: pid,
            bundleID: bundleID,
            appName: appName,
            windowTitle: bestTitle.isEmpty ? appName : bestTitle,
            windowID: bestWindowID,
            displayID: displayID,
            bounds: bestBounds
        )
    }

    @MainActor
    private static func containingDisplayID(for quartzRect: CGRect) -> CGDirectDisplayID {
        let fallback = CGMainDisplayID()
        guard quartzRect != .zero else { return fallback }

        let primaryHeight = NSScreen.screens.first?.frame.height ?? 0
        // Convert Quartz top-left origin to AppKit bottom-left origin for NSScreen matching.
        let cocoaRect = CGRect(
            x: quartzRect.origin.x,
            y: primaryHeight - quartzRect.origin.y - quartzRect.height,
            width: quartzRect.width,
            height: quartzRect.height
        )
        let center = CGPoint(x: cocoaRect.midX, y: cocoaRect.midY)

        if let exact = NSScreen.screens.first(where: { $0.frame.contains(center) }),
           let num = exact.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber {
            return num.uint32Value
        }

        var bestArea: CGFloat = 0
        var bestID: CGDirectDisplayID = fallback
        for screen in NSScreen.screens {
            let overlap = screen.frame.intersection(cocoaRect)
            let area = overlap.isNull ? 0 : overlap.width * overlap.height
            if area > bestArea,
               let num = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber {
                bestArea = area
                bestID = num.uint32Value
            }
        }
        return bestID
    }

    // MARK: - ScreenCaptureKit Capture (macOS 14.0+ ScreenshotManager / macOS 13.0–13.6 One-Shot SCStream)

    private func captureWindowOrDisplayImage(for info: ActiveWindowDescriptor) async -> (image: CGImage?, errorMessage: String?) {
        let content: SCShareableContent
        do {
            content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        } catch {
            return (nil, error.localizedDescription)
        }

        let targetWindow: SCWindow? = info.windowID.flatMap { id in
            content.windows.first(where: { $0.windowID == id })
        } ?? content.windows
            .filter { $0.owningApplication?.processID == info.pid && $0.frame.width >= 100 && $0.frame.height >= 60 }
            .max(by: { ($0.frame.width * $0.frame.height) < ($1.frame.width * $1.frame.height) })

        let targetDisplay = content.displays.first(where: { $0.displayID == info.displayID }) ?? content.displays.first

        var lastError: String?

        if let targetWindow {
            let filter = SCContentFilter(desktopIndependentWindow: targetWindow)
            let result = await captureImage(
                filter: filter,
                sourceWidth: max(1, Int(targetWindow.frame.width)),
                sourceHeight: max(1, Int(targetWindow.frame.height))
            )
            if let image = result.image {
                return (image, nil)
            }
            lastError = result.errorMessage
        }

        if let targetDisplay {
            let filter = SCContentFilter(display: targetDisplay, excludingWindows: [])
            let result = await captureImage(
                filter: filter,
                sourceWidth: max(1, targetDisplay.width),
                sourceHeight: max(1, targetDisplay.height)
            )
            if let image = result.image {
                return (image, nil)
            }
            lastError = result.errorMessage ?? lastError
        }

        return (nil, lastError ?? "No capturable window or display found.")
    }

    private func captureImage(
        filter: SCContentFilter,
        sourceWidth: Int,
        sourceHeight: Int
    ) async -> (image: CGImage?, errorMessage: String?) {
        let maxDimension = 1920.0
        let scale = min(1.0, maxDimension / Double(max(sourceWidth, sourceHeight)))
        let outWidth = max(16, Int(Double(sourceWidth) * scale))
        let outHeight = max(16, Int(Double(sourceHeight) * scale))

        if #available(macOS 14.0, *) {
            let config = SCStreamConfiguration()
            config.width = outWidth
            config.height = outHeight
            config.showsCursor = false
            do {
                let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
                return (image, nil)
            } catch {
                return (nil, error.localizedDescription)
            }
        } else {
            let image = await captureSingleFrameViaSCStream(filter: filter, width: outWidth, height: outHeight)
            return (image, image == nil ? "SCStream one-shot frame capture timed out." : nil)
        }
    }

    /// macOS 13.0–13.6 fallback using a one-shot `SCStream` capturing exactly one frame (no deprecated APIs).
    private func captureSingleFrameViaSCStream(
        filter: SCContentFilter,
        width: Int,
        height: Int
    ) async -> CGImage? {
        let config = SCStreamConfiguration()
        config.width = width
        config.height = height
        config.showsCursor = false
        config.capturesAudio = false
        config.pixelFormat = kCVPixelFormatType_32BGRA
        config.minimumFrameInterval = CMTime(value: 1, timescale: 2)

        let helper = OneShotFrameCapture()
        return await helper.capture(filter: filter, configuration: config)
    }

    private static func sha256Hex(_ string: String) -> String {
        let digest = SHA256.hash(data: Data(string.utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
    }
}

// MARK: - macOS 13 One-Shot SCStream Helper

private final class OneShotFrameCapture: NSObject, SCStreamOutput, @unchecked Sendable {
    private let queue = DispatchQueue(label: "com.pulsee.screen.oneshot", qos: .utility)
    private let lock = NSLock()
    private var continuation: CheckedContinuation<CGImage?, Never>?
    private var stream: SCStream?
    private var completed = false
    private let ciContext = CIContext(options: nil)

    func capture(filter: SCContentFilter, configuration: SCStreamConfiguration) async -> CGImage? {
        await withCheckedContinuation { cont in
            lock.withLock {
                self.continuation = cont
                self.completed = false
            }

            let scStream = SCStream(filter: filter, configuration: configuration, delegate: nil)
            self.stream = scStream

            do {
                try scStream.addStreamOutput(self, type: .screen, sampleHandlerQueue: queue)
            } catch {
                self.finish(with: nil)
                return
            }

            Task {
                do {
                    try await scStream.startCapture()
                } catch {
                    self.finish(with: nil)
                }
            }

            queue.asyncAfter(deadline: .now() + .seconds(2)) { [weak self] in
                self?.finish(with: nil)
            }
        }
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen,
              let imageBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else {
            return
        }
        let ciImage = CIImage(cvImageBuffer: imageBuffer)
        let cgImage = ciContext.createCGImage(ciImage, from: ciImage.extent)
        finish(with: cgImage)
    }

    private func finish(with image: CGImage?) {
        let (cont, activeStream): (CheckedContinuation<CGImage?, Never>?, SCStream?) = lock.withLock {
            guard !completed else { return (nil, nil) }
            completed = true
            let c = continuation
            let s = stream
            continuation = nil
            stream = nil
            return (c, s)
        }

        if let activeStream {
            Task {
                try? await activeStream.stopCapture()
            }
        }
        cont?.resume(returning: image)
    }
}

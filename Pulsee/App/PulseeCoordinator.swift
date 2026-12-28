import AppKit
import Combine
import Foundation
import UniformTypeIdentifiers

public struct ActivityCardEvidence: Sendable {
    public let screenEvents: [ScreenEvent]
    public let transcripts: [TranscriptChunk]

    public init(screenEvents: [ScreenEvent], transcripts: [TranscriptChunk]) {
        self.screenEvents = screenEvents
        self.transcripts = transcripts
    }
}

public enum TaskDateFilter: String, CaseIterable, Identifiable, Sendable {
    case today = "Today"
    case all = "All"

    public var id: String { rawValue }
}

/// Central @MainActor coordinator wiring HardwareProfiler, PermissionManager, ModelManager,
/// UpdateManager, decoupled Capture modules, WhisperEngine, LocalLLMEngine, DatabaseManager,
/// RollupEngine, and MeetingPromptPanelController.
@MainActor
public final class PulseeCoordinator: ObservableObject {
    private enum DefaultsKey {
        static let hasCompletedOnboarding = "pulsee.onboarding.completed"
        static let autoStartScreenTracking = "pulsee.screenTracking.autoStart"
        static let meetingDetectionEnabled = "pulsee.meetingDetection.enabled"
        static let calendarPromptsEnabled = "pulsee.calendarPrompts.enabled"
    }

    public let hardwareProfiler: HardwareProfiler
    public let permissionManager: PermissionManager
    public let modelManager: ModelManager
    public let updateManager: UpdateManager
    public let calendarManager: CalendarManager

    private var database: DatabaseManager?
    private let whisperEngine = WhisperEngine()
    private let llmEngine = LocalLLMEngine()
    private var rollupEngine: RollupEngine?
    private var askEngine: AskPulseeEngine?

    private let systemAudioCapture = SystemAudioCapture()
    private let micAudioCapture = MicAudioCapture()
    private let screenObserver = ScreenObserver()
    private let meetingPromptController = MeetingPromptPanelController()

    private let userDefaults: UserDefaults

    // MARK: - Preferences

    @Published public var hasCompletedOnboarding: Bool {
        didSet { userDefaults.set(hasCompletedOnboarding, forKey: DefaultsKey.hasCompletedOnboarding) }
    }
    @Published public var autoStartScreenTracking: Bool {
        didSet { userDefaults.set(autoStartScreenTracking, forKey: DefaultsKey.autoStartScreenTracking) }
    }
    @Published public var meetingDetectionEnabled: Bool {
        didSet {
            userDefaults.set(meetingDetectionEnabled, forKey: DefaultsKey.meetingDetectionEnabled)
            if !meetingDetectionEnabled {
                detectedMeeting = nil
                meetingPromptController.hide()
            }
        }
    }
    @Published public var calendarPromptsEnabled: Bool {
        didSet { userDefaults.set(calendarPromptsEnabled, forKey: DefaultsKey.calendarPromptsEnabled) }
    }

    // MARK: - Published UI State

    @Published public var selectedMainTab: MainTab = .live
    @Published public var captureMode: CaptureMode = .full

    // Decoupled capture flags
    @Published public private(set) var isAudioCapturing = false
    @Published public private(set) var isScreenTracking = false
    @Published public private(set) var screenTrackingPausedUntil: Date?
    @Published public private(set) var detectedMeeting: DetectedMeeting?

    /// Backwards-compatible alias indicating active audio/meeting recording.
    public var isCapturing: Bool { isAudioCapturing }

    @Published public private(set) var activeSession: CaptureSession?
    @Published public private(set) var captureElapsedSeconds: Int = 0

    @Published public private(set) var micLevel: Float = 0
    @Published public private(set) var systemAudioLevel: Float = 0
    @Published public private(set) var activeMicName: String = MicAudioCapture.currentDefaultInputDeviceName()
    @Published public private(set) var activeSystemAudioBackend: SystemAudioBackendKind?
    @Published public private(set) var latestScreenContext: ScreenObservation?
    @Published public private(set) var recentScreenEvents: [ScreenEvent] = []
    @Published public private(set) var screenPermissionsMissing = false
    @Published public private(set) var screenObserverDiagnosticMessage: String?

    // Session history inspection
    @Published public var selectedSessionId: String?
    @Published public private(set) var viewedSessionTranscripts: [TranscriptChunk] = []
    @Published public private(set) var viewedSessionScreenEvents: [ScreenEvent] = []
    @Published public private(set) var viewedSessionScratchpad: [ScratchpadNote] = []
    @Published public var viewedSessionNotesMarkdown: String = ""

    @Published public private(set) var sessions: [CaptureSession] = []
    @Published public private(set) var liveTranscripts: [TranscriptChunk] = []
    @Published public private(set) var scratchpadNotes: [ScratchpadNote] = []
    @Published public private(set) var activityCards: [ActivityCard] = []
    @Published public private(set) var cardEvidenceById: [String: ActivityCardEvidence] = [:]
    @Published public private(set) var tasks: [TaskItem] = []
    @Published public var taskDateFilter: TaskDateFilter = .today
    @Published public private(set) var exclusionRules: [ExclusionRule] = []
    @Published public private(set) var databaseSizeBytes: Int64 = 0

    @Published public var searchQuery: String = ""
    @Published public private(set) var searchResults: [SearchResult] = []

    // Ask Pulsee chat state
    @Published public var askMessages: [AskChatMessage] = []
    @Published public var askTimeScope: AskTimeScope = .today
    @Published public private(set) var isAskingPulsee = false
    @Published public var askDraft: String = ""

    // Deep-link highlight state
    @Published public var requestedLiveFeedSegment: LiveFeedSegmentKind?
    @Published public var highlightedTaskId: String?
    @Published public var highlightedActivityCardId: String?
    @Published public var highlightedTranscriptId: String?
    @Published public var highlightedScreenEventId: String?

    @Published public private(set) var isSynthesizingNotes = false
    @Published public var streamingNotesMarkdown: String = ""
    @Published public private(set) var isRunningRollup = false
    @Published public private(set) var lastRollupTime: Date?
    @Published public var statusBannerMessage: String?

    @Published public var selectedTimelineDate: Date = Date()

    // MARK: - Background Tasks

    private var elapsedTimer: Timer?
    private var micStreamTask: Task<Void, Never>?
    private var systemAudioStreamTask: Task<Void, Never>?
    private var screenStreamTask: Task<Void, Never>?
    private var screenPauseTimerTask: Task<Void, Never>?
    private var searchDebounceTask: Task<Void, Never>?
    private var askTask: Task<Void, Never>?
    private var highlightClearTask: Task<Void, Never>?
    private var snoozedMeetings: [String: Date] = [:]
    private var currentCalendarEventId: String?
    private var cancellables: Set<AnyCancellable> = []

    public init(userDefaults: UserDefaults = .standard) {
        self.userDefaults = userDefaults

        self.hasCompletedOnboarding = userDefaults.bool(forKey: DefaultsKey.hasCompletedOnboarding)
        if userDefaults.object(forKey: DefaultsKey.autoStartScreenTracking) != nil {
            self.autoStartScreenTracking = userDefaults.bool(forKey: DefaultsKey.autoStartScreenTracking)
        } else {
            self.autoStartScreenTracking = true
        }
        if userDefaults.object(forKey: DefaultsKey.meetingDetectionEnabled) != nil {
            self.meetingDetectionEnabled = userDefaults.bool(forKey: DefaultsKey.meetingDetectionEnabled)
        } else {
            self.meetingDetectionEnabled = true
        }
        if userDefaults.object(forKey: DefaultsKey.calendarPromptsEnabled) != nil {
            self.calendarPromptsEnabled = userDefaults.bool(forKey: DefaultsKey.calendarPromptsEnabled)
        } else {
            self.calendarPromptsEnabled = true
        }

        let profiler = HardwareProfiler(userDefaults: userDefaults)
        let permissions = PermissionManager()
        let models = ModelManager(hardwareProfiler: profiler)
        let updater = UpdateManager(userDefaults: userDefaults)
        let calendar = CalendarManager()

        self.hardwareProfiler = profiler
        self.permissionManager = permissions
        self.modelManager = models
        self.updateManager = updater
        self.calendarManager = calendar

        configureDiagnostics()
        observeHardwareChanges()

        do {
            try AppDirectories.ensureDirectoriesExist()
            let db = try DatabaseManager(databaseURL: AppDirectories.databaseURL)
            self.database = db
            let rollup = RollupEngine(database: db, llmEngine: llmEngine)
            self.rollupEngine = rollup
            self.askEngine = AskPulseeEngine(database: db, llmEngine: llmEngine)
            Task {
                await self.reloadAllData()
                await self.startRollupScheduler()
                self.autoStartScreenTrackingIfEligible()
                self.calendarManager.refreshAuthorizationAndEvents(selectedDay: self.selectedTimelineDate)
            }
        } catch {
            statusBannerMessage = "Database error: \(error.localizedDescription)"
        }

        Task { [weak self] in
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            await self?.updateManager.checkForUpdates(silent: true)
        }
    }

    // MARK: - Onboarding

    public func completeOnboarding() {
        hasCompletedOnboarding = true
        permissionManager.refreshAll()
        autoStartScreenTrackingIfEligible()
    }

    public func reopenOnboarding() {
        hasCompletedOnboarding = false
    }

    // MARK: - App Updates

    public func checkForAppUpdates() {
        Task {
            await updateManager.checkForUpdates(silent: false)
            if case .upToDate(let commit, _) = updateManager.state {
                statusBannerMessage = "Pulsee is up to date (\(commit))."
            }
        }
    }

    public func installAppUpdate() {
        Task {
            if isAudioCapturing {
                stopAudioCapture()
            }
            await updateManager.installUpdate { [weak self] in
                self?.shutdown()
            }
        }
    }

    // MARK: - Passive Screen Tracking Lifecycle (Decoupled from Audio)

    public func autoStartScreenTrackingIfEligible() {
        guard hasCompletedOnboarding,
              autoStartScreenTracking,
              !isScreenTracking,
              screenTrackingPausedUntil == nil,
              !hardwareProfiler.snapshot.throttleState.isPaused else {
            return
        }
        let hasPermission = permissionManager.accessibilityStatus == .granted
            || permissionManager.screenRecordingStatus == .granted
        if hasPermission {
            startScreenTracking()
        }
    }

    public func toggleScreenTracking() {
        if isScreenTracking {
            stopScreenTracking()
        } else {
            resumeScreenTracking()
        }
    }

    public func startScreenTracking() {
        guard !isScreenTracking else { return }
        guard !hardwareProfiler.snapshot.throttleState.isPaused else {
            statusBannerMessage = hardwareProfiler.snapshot.throttleState.label
            return
        }

        screenPauseTimerTask?.cancel()
        screenPauseTimerTask = nil
        screenTrackingPausedUntil = nil

        permissionManager.refreshAll()
        let axGranted = permissionManager.accessibilityStatus == .granted
        let srGranted = permissionManager.screenRecordingStatus == .granted
        screenPermissionsMissing = (!axGranted && !srGranted)
        if screenPermissionsMissing {
            screenObserverDiagnosticMessage = "Grant Accessibility or Screen Recording in Settings → Permissions to capture full email & page text (logging app switches only)."
        } else {
            screenObserverDiagnosticMessage = nil
        }

        let cfg = hardwareProfiler.activeConfiguration
        let isPaused = hardwareProfiler.snapshot.throttleState.isPaused
        let fastOCR = hardwareProfiler.activeTier == .lite || hardwareProfiler.snapshot.throttleState.isThrottled

        let screenStream = screenObserver.start(
            intervalSeconds: cfg.screenCaptureIntervalSeconds,
            fastOCRMode: fastOCR,
            exclusionRules: exclusionRules
        )
        screenObserver.updateConfiguration(
            intervalSeconds: cfg.screenCaptureIntervalSeconds,
            fastOCRMode: fastOCR,
            isPaused: isPaused,
            exclusionRules: exclusionRules
        )
        isScreenTracking = true
        screenStreamTask?.cancel()
        screenStreamTask = Task { [weak self] in
            for await obs in screenStream {
                await self?.handleScreenObservation(obs)
            }
        }
    }

    public func stopScreenTracking() {
        screenPauseTimerTask?.cancel()
        screenPauseTimerTask = nil
        screenTrackingPausedUntil = nil
        isScreenTracking = false
        screenObserver.stop()
        screenStreamTask?.cancel()
        screenStreamTask = nil
        detectedMeeting = nil
        meetingPromptController.hide()
    }

    public func pauseScreenTracking(minutes: Int) {
        let clampedMinutes = max(1, minutes)
        let resumeAt = Date().addingTimeInterval(TimeInterval(clampedMinutes * 60))

        screenPauseTimerTask?.cancel()
        screenPauseTimerTask = nil
        isScreenTracking = false
        screenObserver.stop()
        screenStreamTask?.cancel()
        screenStreamTask = nil
        screenTrackingPausedUntil = resumeAt
        detectedMeeting = nil
        meetingPromptController.hide()

        screenPauseTimerTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(clampedMinutes) * 60 * 1_000_000_000)
            guard !Task.isCancelled else { return }
            await MainActor.run {
                self?.resumeScreenTracking()
            }
        }
        statusBannerMessage = "Screen tracking paused for \(clampedMinutes) min."
    }

    public func resumeScreenTracking() {
        screenPauseTimerTask?.cancel()
        screenPauseTimerTask = nil
        screenTrackingPausedUntil = nil
        if !isScreenTracking {
            startScreenTracking()
        }
    }

    // MARK: - Active Audio / Meeting Capture Lifecycle

    public func toggleCapture() {
        toggleAudioCapture()
    }

    public func toggleAudioCapture() {
        if isAudioCapturing {
            stopAudioCapture()
        } else {
            Task {
                await startAudioCapture()
            }
        }
    }

    public func startAudioCapture(title: String? = nil) async {
        guard !isAudioCapturing else { return }
        guard let database else {
            statusBannerMessage = "Local database is unavailable."
            return
        }

        if hardwareProfiler.snapshot.throttleState.isPaused {
            statusBannerMessage = hardwareProfiler.snapshot.throttleState.label
            return
        }

        detectedMeeting = nil
        meetingPromptController.hide()
        statusBannerMessage = nil
        permissionManager.refreshAll()

        let resolvedTitle: String = {
            if let title, !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return title
            }
            if let calMeeting = calendarManager.activeOrImminentMeeting(at: Date(), leadMinutes: 10) {
                return CalendarManager.formattedSessionTitle(for: calMeeting)
            }
            return Self.defaultSessionTitle(prefix: isScreenTracking ? "Session" : "Audio Note")
        }()

        let effectiveMode: CaptureMode = isScreenTracking ? .full : .audioOnly
        let session = CaptureSession(
            startedAt: Date(),
            mode: effectiveMode,
            title: resolvedTitle
        )

        do {
            try await database.createSession(session)
        } catch {
            statusBannerMessage = "Could not create session: \(error.localizedDescription)"
            return
        }

        selectedSessionId = nil
        activeSession = session
        liveTranscripts = []
        streamingNotesMarkdown = ""
        captureElapsedSeconds = 0
        isAudioCapturing = true
        startElapsedTimer()

        // Start Microphone ("Me") track.
        do {
            let micStream = try micAudioCapture.start()
            micStreamTask = Task { [weak self] in
                for await chunk in micStream {
                    await self?.handleIncomingAudioChunk(chunk, sessionId: session.id)
                }
            }
        } catch {
            statusBannerMessage = "Microphone capture failed: \(error.localizedDescription)"
        }

        // Start System Audio ("Them") track (Core Audio Process Tap on 14.2+, SCK fallback on 13.0–14.1).
        do {
            let (sysStream, backend) = try await systemAudioCapture.start()
            activeSystemAudioBackend = backend
            systemAudioStreamTask = Task { [weak self] in
                for await chunk in sysStream {
                    await self?.handleIncomingAudioChunk(chunk, sessionId: session.id)
                }
            }
        } catch {
            statusBannerMessage = "System audio capture unavailable: \(error.localizedDescription)"
        }

        await reloadSessions()
    }

    public func stopAudioCapture() {
        guard isAudioCapturing else { return }
        isAudioCapturing = false
        stopElapsedTimer()

        micAudioCapture.stop()
        systemAudioCapture.stop()

        micStreamTask?.cancel()
        micStreamTask = nil
        systemAudioStreamTask?.cancel()
        systemAudioStreamTask = nil

        micLevel = 0
        systemAudioLevel = 0
        activeSystemAudioBackend = nil

        if var session = activeSession, let database {
            session.endedAt = Date()
            session.notesMarkdown = streamingNotesMarkdown
            activeSession = session
            Task {
                try? await database.updateSession(session)
                await self.reloadSessions()
                await self.runRollupNow(force: true)
            }
        }
    }

    public func shutdown() {
        stopElapsedTimer()
        screenPauseTimerTask?.cancel()
        screenPauseTimerTask = nil
        askTask?.cancel()
        askTask = nil
        highlightClearTask?.cancel()
        highlightClearTask = nil
        calendarManager.stop()
        meetingPromptController.hide()
        detectedMeeting = nil

        if isAudioCapturing {
            isAudioCapturing = false
            micAudioCapture.stop()
            systemAudioCapture.stop()
        }
        if isScreenTracking {
            isScreenTracking = false
            screenObserver.stop()
        }

        micStreamTask?.cancel()
        systemAudioStreamTask?.cancel()
        screenStreamTask?.cancel()

        let db = self.database
        let rollup = self.rollupEngine
        let whisper = self.whisperEngine
        let llm = self.llmEngine
        Task.detached(priority: .utility) {
            await rollup?.stopScheduler()
            await whisper.unload()
            await llm.unload()
            await db?.close()
        }
    }

    // MARK: - Meeting Detection Actions

    public func acceptDetectedMeeting() {
        guard let meeting = detectedMeeting else { return }
        let title: String
        if meeting.bundleID == "com.apple.iCal" {
            title = meeting.windowTitle
        } else {
            let fmt = DateFormatter()
            fmt.dateFormat = "MMM d, HH:mm"
            title = "\(meeting.providerName) Call · \(fmt.string(from: Date()))"
        }
        currentCalendarEventId = nil
        detectedMeeting = nil
        meetingPromptController.hide()
        Task {
            await startAudioCapture(title: title)
        }
    }

    public func dismissDetectedMeeting() {
        if let calID = currentCalendarEventId {
            snoozedMeetings["cal:\(calID)"] = Date().addingTimeInterval(45 * 60)
            currentCalendarEventId = nil
        } else if let meeting = detectedMeeting {
            snoozedMeetings[meeting.id] = Date().addingTimeInterval(45 * 60)
        }
        detectedMeeting = nil
        meetingPromptController.hide()
    }

    // MARK: - Session History

    public func selectSession(_ session: CaptureSession?) async {
        guard let session else {
            selectedSessionId = nil
            viewedSessionTranscripts = []
            viewedSessionScreenEvents = []
            viewedSessionScratchpad = []
            viewedSessionNotesMarkdown = ""
            return
        }

        selectedSessionId = session.id
        viewedSessionNotesMarkdown = session.notesMarkdown
        guard let database else { return }

        viewedSessionTranscripts = (try? await database.fetchTranscripts(sessionId: session.id, limit: 400)) ?? []
        viewedSessionScreenEvents = (try? await database.fetchScreenEvents(sessionId: session.id, limit: 100)) ?? []
        viewedSessionScratchpad = (try? await database.fetchScratchpadNotes(sessionId: session.id, limit: 100)) ?? []
    }

    public func deleteSession(_ session: CaptureSession) {
        guard let database else { return }
        Task {
            try? await database.deleteSession(id: session.id)
            if self.selectedSessionId == session.id {
                await self.selectSession(nil)
            }
            if self.activeSession?.id == session.id {
                self.activeSession = nil
            }
            await self.reloadSessions()
            self.databaseSizeBytes = await database.databaseFileSizeBytes()
        }
    }

    public var selectedSession: CaptureSession? {
        guard let selectedSessionId else { return nil }
        return sessions.first(where: { $0.id == selectedSessionId })
    }

    // MARK: - Audio & Screen Ingestion

    private func handleIncomingAudioChunk(_ chunk: AudioChunk, sessionId: String) async {
        guard let database else { return }

        let whisperModel = modelManager.selectedWhisperModel
        guard let modelURL = modelManager.localURL(for: whisperModel) else {
            if statusBannerMessage == nil {
                statusBannerMessage = "Download the \(whisperModel.name) model in Settings → Models to enable live transcription."
            }
            return
        }

        do {
            if let transcript = try await whisperEngine.transcribe(
                chunk: chunk,
                sessionId: sessionId,
                modelDescriptor: whisperModel,
                modelURL: modelURL,
                hardware: hardwareProfiler.snapshot
            ) {
                try await database.insertTranscript(transcript)
                liveTranscripts.append(transcript)
                if liveTranscripts.count > 400 {
                    liveTranscripts.removeFirst(liveTranscripts.count - 400)
                }
                databaseSizeBytes = await database.databaseFileSizeBytes()
            }
        } catch {
            statusBannerMessage = "Transcription error: \(error.localizedDescription)"
        }
    }

    private func handleScreenObservation(_ observation: ScreenObservation) async {
        guard let database else { return }
        latestScreenContext = observation

        let event = ScreenEvent(
            sessionId: activeSession?.id,
            appBundleId: observation.appBundleId,
            appName: observation.appName,
            windowTitle: observation.windowTitle,
            displayId: observation.displayId,
            extractedText: observation.extractedText,
            extractionSource: observation.extractionSource,
            contentHash: observation.contentHash,
            capturedAt: observation.capturedAt
        )

        do {
            try await database.insertScreenEvent(event)
            recentScreenEvents.insert(event, at: 0)
            if recentScreenEvents.count > 50 {
                recentScreenEvents.removeLast(recentScreenEvents.count - 50)
            }
            databaseSizeBytes = await database.databaseFileSizeBytes()
        } catch {
            statusBannerMessage = "Failed to save screen context: \(error.localizedDescription)"
        }

        // Meeting detection (runs only when enabled and audio isn't already recording).
        if meetingDetectionEnabled, !isAudioCapturing {
            if let meeting = MeetingDetector.detectMeeting(
                bundleID: observation.appBundleId,
                appName: observation.appName,
                windowTitle: observation.windowTitle
            ) {
                let isSnoozed = snoozedMeetings[meeting.id].map { $0 > Date() } ?? false
                if !isSnoozed && detectedMeeting?.id != meeting.id {
                    detectedMeeting = meeting
                    meetingPromptController.show(
                        meeting: meeting,
                        onRecord: { [weak self] in
                            self?.acceptDetectedMeeting()
                        },
                        onDismiss: { [weak self] in
                            self?.dismissDetectedMeeting()
                        }
                    )
                }
            }
        }
    }

    // MARK: - Scratchpad

    public func saveScratchpadNote(_ rawText: String) {
        let trimmed = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let database else { return }

        let targetSessionId = selectedSessionId ?? activeSession?.id
        let note = ScratchpadNote(sessionId: targetSessionId, content: trimmed, createdAt: Date())
        Task {
            do {
                try await database.insertScratchpadNote(note)
                self.scratchpadNotes.insert(note, at: 0)
                if self.selectedSessionId == targetSessionId, targetSessionId != nil {
                    self.viewedSessionScratchpad.insert(note, at: 0)
                }
                self.databaseSizeBytes = await database.databaseFileSizeBytes()
            } catch {
                self.statusBannerMessage = "Could not save note: \(error.localizedDescription)"
            }
        }
    }

    // MARK: - Timeline Evidence & Cleanup

    public func loadEvidence(for card: ActivityCard) async {
        guard let database else { return }
        let start = card.startedAt.addingTimeInterval(-30)
        let end = card.endedAt.addingTimeInterval(30)
        let screen = (try? await database.fetchScreenEvents(from: start, to: end, appName: card.primaryApp, limit: 25)) ?? []
        let tx = (try? await database.fetchTranscripts(from: start, to: end, limit: 25)) ?? []
        cardEvidenceById[card.id] = ActivityCardEvidence(screenEvents: screen, transcripts: tx)
    }

    public func deleteActivityCard(_ card: ActivityCard) {
        guard let database else { return }
        Task {
            try? await database.deleteActivityCard(id: card.id)
            self.activityCards.removeAll { $0.id == card.id }
            self.cardEvidenceById.removeValue(forKey: card.id)
            self.databaseSizeBytes = await database.databaseFileSizeBytes()
        }
    }

    public func ignoreApp(bundleId: String, appName: String, purgeExisting: Bool) {
        guard let database else { return }
        let cleanedBundle = bundleId.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanedName = appName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanedBundle.isEmpty || !cleanedName.isEmpty else { return }

        let rule = ExclusionRule(
            bundleId: cleanedBundle.isEmpty ? "*" : cleanedBundle,
            appName: cleanedName.isEmpty ? cleanedBundle : cleanedName,
            windowTitlePattern: nil,
            isEnabled: true
        )
        Task {
            try? await database.saveExclusionRule(rule)
            if purgeExisting && !cleanedName.isEmpty {
                try? await database.deleteScreenEvents(appName: cleanedName)
                try? await database.deleteActivityCards(primaryApp: cleanedName)
            }
            await self.reloadExclusionRules()
            await self.reloadRecentScreenEvents()
            await self.reloadActivityCards()
            self.pushScreenObserverConfig()
            self.statusBannerMessage = "Ignored \(rule.appName)\(purgeExisting ? " and removed existing entries." : ".")"
        }
    }

    // MARK: - Tasks (Did / Doing / Need to Do)

    public func addManualTask(title: String, details: String = "", bucket: TaskBucket = .needToDo, priority: TaskPriority = .medium) {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let database else { return }

        let item = TaskItem(
            title: trimmed,
            details: details.trimmingCharacters(in: .whitespacesAndNewlines),
            bucket: bucket,
            priority: priority,
            sourceType: .manual
        )
        Task {
            try? await database.upsertTaskItem(item)
            await reloadTasks()
        }
    }

    public func updateTask(_ item: TaskItem, title: String, details: String, priority: TaskPriority) {
        let trimmedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedTitle.isEmpty, let database else { return }
        var updated = item
        updated.title = trimmedTitle
        updated.details = details.trimmingCharacters(in: .whitespacesAndNewlines)
        updated.priority = priority
        updated.updatedAt = Date()
        Task {
            try? await database.upsertTaskItem(updated)
            await reloadTasks()
        }
    }

    public func toggleTaskDone(_ item: TaskItem) {
        moveTask(item, to: item.bucket == .did ? .needToDo : .did)
    }

    public func moveTask(_ item: TaskItem, to bucket: TaskBucket) {
        guard let database else { return }
        var updated = item
        updated.bucket = bucket
        updated.updatedAt = Date()
        Task {
            try? await database.upsertTaskItem(updated)
            await reloadTasks()
        }
    }

    public func moveTask(id: String, to bucket: TaskBucket) {
        guard let item = tasks.first(where: { $0.id == id }), item.bucket != bucket else { return }
        moveTask(item, to: bucket)
    }

    public func deleteTask(_ item: TaskItem) {
        guard let database else { return }
        Task {
            try? await database.deleteTaskItem(id: item.id)
            await reloadTasks()
        }
    }

    public func tasks(in bucket: TaskBucket) -> [TaskItem] {
        tasks.filter { $0.bucket == bucket }
    }

    public func filteredTasks(in bucket: TaskBucket) -> [TaskItem] {
        let bucketItems = tasks.filter { $0.bucket == bucket }
        if bucket == .did && taskDateFilter == .today {
            return bucketItems.filter { Calendar.current.isDateInToday($0.updatedAt) }
        }
        return bucketItems
    }

    public func openTaskSource(_ item: TaskItem) {
        guard let ref = item.sourceRefId, !ref.isEmpty else { return }
        if ref.hasPrefix("session:") {
            let sid = String(ref.dropFirst("session:".count))
            selectedMainTab = .live
            if let match = sessions.first(where: { $0.id == sid }) {
                Task { await selectSession(match) }
            }
        } else if ref.hasPrefix("app:") {
            let app = String(ref.dropFirst("app:".count))
            if !app.isEmpty {
                searchQuery = app
            }
        }
    }

    // MARK: - Exclusion Rules

    public func addExclusionRule(bundleId: String, appName: String, windowTitlePattern: String?) {
        guard let database else { return }
        let cleanedPattern = windowTitlePattern?.trimmingCharacters(in: .whitespacesAndNewlines)
        let rule = ExclusionRule(
            bundleId: bundleId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "*" : bundleId.trimmingCharacters(in: .whitespacesAndNewlines),
            appName: appName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "Custom Rule" : appName.trimmingCharacters(in: .whitespacesAndNewlines),
            windowTitlePattern: (cleanedPattern?.isEmpty == false) ? cleanedPattern : nil,
            isEnabled: true
        )
        Task {
            try? await database.saveExclusionRule(rule)
            await reloadExclusionRules()
            pushScreenObserverConfig()
        }
    }

    public func toggleExclusionRule(_ rule: ExclusionRule) {
        guard let database else { return }
        var updated = rule
        updated.isEnabled.toggle()
        Task {
            try? await database.saveExclusionRule(updated)
            await reloadExclusionRules()
            pushScreenObserverConfig()
        }
    }

    public func deleteExclusionRule(_ rule: ExclusionRule) {
        guard let database else { return }
        Task {
            try? await database.deleteExclusionRule(id: rule.id)
            await reloadExclusionRules()
            pushScreenObserverConfig()
        }
    }

    // MARK: - Rollup & Meeting Notes Synthesis

    public func runRollupNow(force: Bool = true) async {
        guard let rollupEngine, !isRunningRollup else { return }
        isRunningRollup = true
        defer { isRunningRollup = false }

        let context = makeRollupContext()
        let outcome = await rollupEngine.runRollupNow(context: context, force: force)
        handleRollupOutcome(outcome)
        await reloadActivityCards()
        await reloadTasks()
        if let database {
            databaseSizeBytes = await database.databaseFileSizeBytes()
        }
    }

    public func generateMeetingNotes() async {
        guard !isSynthesizingNotes, let database else { return }
        let llmModel = modelManager.selectedLLMModel
        guard let modelURL = modelManager.localURL(for: llmModel) else {
            statusBannerMessage = "Download the \(llmModel.name) model in Settings → Models to generate AI meeting notes."
            return
        }

        let targetSession: CaptureSession? = selectedSession ?? activeSession ?? sessions.first
        guard let session = targetSession else {
            statusBannerMessage = "Start a recording session first to generate meeting notes."
            return
        }

        let editingViewedSession = (selectedSessionId == session.id)
        isSynthesizingNotes = true
        if editingViewedSession {
            viewedSessionNotesMarkdown = ""
        } else {
            streamingNotesMarkdown = ""
        }
        defer { isSynthesizingNotes = false }

        do {
            let transcripts = try await database.fetchTranscripts(sessionId: session.id, limit: 300)
            let screenEvents = try await database.fetchScreenEvents(sessionId: session.id, limit: 60)
            let notes = try await database.fetchScratchpadNotes(sessionId: session.id, limit: 60)
            let tierConfig = hardwareProfiler.activeConfiguration

            let markdown = try await llmEngine.generateMeetingNotes(
                session: session,
                transcripts: transcripts,
                screenEvents: screenEvents,
                scratchpadNotes: notes,
                tierConfig: tierConfig,
                modelURL: modelURL,
                onToken: { [weak self] token in
                    Task { @MainActor in
                        guard let self else { return }
                        if editingViewedSession {
                            self.viewedSessionNotesMarkdown += token
                        } else {
                            self.streamingNotesMarkdown += token
                        }
                    }
                }
            )

            if editingViewedSession {
                viewedSessionNotesMarkdown = markdown
            } else {
                streamingNotesMarkdown = markdown
            }
            var updatedSession = session
            updatedSession.notesMarkdown = markdown
            try await database.updateSession(updatedSession)
            if activeSession?.id == session.id {
                activeSession = updatedSession
            }
            await reloadSessions()
        } catch {
            statusBannerMessage = "Note generation failed: \(error.localizedDescription)"
        }
    }

    // MARK: - Ask Pulsee (Local Memory Chat)

    public func openAskPulsee(prefill: String? = nil, autoSend: Bool = false) {
        selectedMainTab = .ask
        searchQuery = ""
        searchResults = []
        if let prefill {
            let trimmed = prefill.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                askDraft = trimmed
                if autoSend {
                    sendAskPrompt(trimmed)
                }
            }
        }
    }

    public func clearAskChat() {
        askTask?.cancel()
        askTask = nil
        isAskingPulsee = false
        askMessages = []
        askDraft = ""
    }

    public func sendAskPrompt(_ rawPrompt: String? = nil) {
        let question = (rawPrompt ?? askDraft).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !question.isEmpty, !isAskingPulsee, let askEngine else { return }

        askDraft = ""
        selectedMainTab = .ask
        let priorHistory = askMessages
        let scope = askTimeScope
        let userMessage = AskChatMessage(role: .user, text: question)
        let assistantId = UUID().uuidString
        let placeholder = AskChatMessage(
            id: assistantId,
            role: .assistant,
            text: "",
            citations: [],
            usedLLM: false,
            isStreaming: true
        )

        askMessages.append(userMessage)
        askMessages.append(placeholder)
        isAskingPulsee = true

        let llmURL = modelManager.localURL(for: modelManager.selectedLLMModel)
        let tierConfig = hardwareProfiler.activeConfiguration
        let calendarEvents = calendarManager.todayEvents

        askTask?.cancel()
        askTask = Task { [weak self] in
            guard let self else { return }
            let response = await askEngine.ask(
                question: question,
                scope: scope,
                history: priorHistory,
                calendarEvents: calendarEvents,
                tierConfig: tierConfig,
                llmModelURL: llmURL,
                onCitationsReady: { [weak self] citations in
                    Task { @MainActor in
                        guard let self, let idx = self.askMessages.firstIndex(where: { $0.id == assistantId }) else { return }
                        self.askMessages[idx].citations = citations
                    }
                },
                onToken: { [weak self] token in
                    Task { @MainActor in
                        guard let self, let idx = self.askMessages.firstIndex(where: { $0.id == assistantId }) else { return }
                        self.askMessages[idx].text.append(token)
                    }
                }
            )

            guard !Task.isCancelled else { return }
            if let idx = self.askMessages.firstIndex(where: { $0.id == assistantId }) {
                self.askMessages[idx].text = response.answerMarkdown
                self.askMessages[idx].citations = response.citations
                self.askMessages[idx].usedLLM = response.usedLLM
                self.askMessages[idx].isStreaming = false
            }
            self.isAskingPulsee = false
        }
    }

    public func createTaskFromAskAnswer(_ message: AskChatMessage) {
        let lines = message.text
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && !$0.hasPrefix("#") }

        let rawCandidate = lines.first(where: { $0.hasPrefix("- ") || $0.hasPrefix("* ") }) ?? lines.first ?? "Follow up from Ask Pulsee"
        let cleaned = rawCandidate
            .replacingOccurrences(of: "- ", with: "")
            .replacingOccurrences(of: "* ", with: "")
            .replacingOccurrences(of: "**", with: "")
            .replacingOccurrences(of: #"\s*\[[0-9]+\]"#, with: "", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let title = String(cleaned.prefix(90))
        addManualTask(
            title: title.isEmpty ? "Follow up from Ask Pulsee" : title,
            details: String(message.text.prefix(240)),
            bucket: .needToDo,
            priority: .medium
        )
        statusBannerMessage = "Added task to Need to Do: \(title)"
    }

    // MARK: - Search & Deep-Link Navigation

    public func updateSearch(query: String) {
        searchDebounceTask?.cancel()
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            searchResults = []
            return
        }
        guard let database else { return }

        searchDebounceTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 180_000_000)
            guard !Task.isCancelled else { return }
            let hits = (try? await database.search(query: trimmed, limit: 60)) ?? []
            await MainActor.run {
                self?.searchResults = hits
            }
        }
    }

    public func openSearchResult(_ result: SearchResult) {
        Task {
            await navigateToRecord(sourceType: result.sourceType, sourceId: result.sourceId, occurredAt: result.occurredAt)
        }
    }

    public func openCitation(_ citation: MemoryCitation) {
        Task {
            await navigateToRecord(sourceType: citation.sourceType, sourceId: citation.sourceId, occurredAt: citation.occurredAt)
        }
    }

    private func navigateToRecord(sourceType: String, sourceId: String, occurredAt: Date) async {
        searchQuery = ""
        searchResults = []

        if sourceType.lowercased() == "calendar" {
            selectedMainTab = .timeline
            selectedTimelineDate = occurredAt
            await reloadActivityCards()
            return
        }

        guard let database else { return }
        guard let target = try? await database.resolveNavigationTarget(sourceType: sourceType, sourceId: sourceId) else {
            statusBannerMessage = "Could not locate original record."
            return
        }

        switch target {
        case .session(let sid, let txId, _):
            selectedMainTab = .live
            if let match = sessions.first(where: { $0.id == sid }) {
                await selectSession(match)
            } else {
                await selectSession(nil)
            }
            requestedLiveFeedSegment = .transcript
            highlightedTranscriptId = txId
            scheduleHighlightClear()

        case .liveScreen(let eventId, let sid, _):
            selectedMainTab = .live
            if let sid, let match = sessions.first(where: { $0.id == sid }) {
                await selectSession(match)
            } else {
                await selectSession(nil)
                await reloadRecentScreenEvents()
            }
            requestedLiveFeedSegment = .screen
            highlightedScreenEventId = eventId
            scheduleHighlightClear()

        case .liveScratchpad:
            selectedMainTab = .live
            await selectSession(nil)

        case .timelineCard(let cardId, let date):
            selectedMainTab = .timeline
            selectedTimelineDate = date
            await reloadActivityCards()
            highlightedActivityCardId = cardId
            if let card = activityCards.first(where: { $0.id == cardId }) {
                await loadEvidence(for: card)
            }
            scheduleHighlightClear()

        case .task(let taskId, let bucket):
            selectedMainTab = .tasks
            if bucket == .did {
                let visible = filteredTasks(in: .did).contains { $0.id == taskId }
                if !visible {
                    taskDateFilter = .all
                }
            }
            highlightedTaskId = taskId
            scheduleHighlightClear()

        case .calendarDay(let date):
            selectedMainTab = .timeline
            selectedTimelineDate = date
            await reloadActivityCards()
        }
    }

    private func scheduleHighlightClear() {
        highlightClearTask?.cancel()
        highlightClearTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 3_500_000_000)
            guard !Task.isCancelled else { return }
            await MainActor.run {
                self?.highlightedTaskId = nil
                self?.highlightedActivityCardId = nil
                self?.highlightedTranscriptId = nil
                self?.highlightedScreenEventId = nil
            }
        }
    }

    // MARK: - Export & Clipboard

    public func copyStandupSummary() {
        let did = filteredTasks(in: .did)
        let doing = filteredTasks(in: .doing)
        let needToDo = filteredTasks(in: .needToDo)

        var lines: [String] = ["## Did"]
        lines.append(contentsOf: did.isEmpty ? ["- (none)"] : did.map { "- \($0.title)" })
        lines.append("")
        lines.append("## Doing")
        lines.append(contentsOf: doing.isEmpty ? ["- (none)"] : doing.map { "- \($0.title)" })
        lines.append("")
        lines.append("## Need to Do")
        lines.append(contentsOf: needToDo.isEmpty ? ["- (none)"] : needToDo.map { "- \($0.title)" })

        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(lines.joined(separator: "\n"), forType: .string)
        statusBannerMessage = "Copied Did / Doing / Need to Do summary to clipboard."
    }

    public func exportSelectedDayMarkdown() {
        guard let database else { return }
        let targetDate = selectedTimelineDate
        Task {
            do {
                let markdown = try await database.exportDayMarkdown(for: targetDate)
                let formatter = DateFormatter()
                formatter.dateFormat = "yyyy-MM-dd"
                let panel = NSSavePanel()
                panel.allowedContentTypes = [UTType.plainText]
                panel.nameFieldStringValue = "pulsee-\(formatter.string(from: targetDate)).md"
                panel.title = "Export Pulsee Daily Log"
                if panel.runModal() == .OK, let url = panel.url {
                    try markdown.write(to: url, atomically: true, encoding: .utf8)
                    self.statusBannerMessage = "Exported log to \(url.lastPathComponent)."
                }
            } catch {
                self.statusBannerMessage = "Export failed: \(error.localizedDescription)"
            }
        }
    }

    public func clearAllLocalData() {
        guard let database else { return }
        Task {
            try? await database.clearCapturedData()
            self.liveTranscripts = []
            self.recentScreenEvents = []
            self.latestScreenContext = nil
            self.scratchpadNotes = []
            self.activityCards = []
            self.cardEvidenceById = [:]
            self.tasks = []
            self.sessions = []
            self.selectedSessionId = nil
            self.viewedSessionTranscripts = []
            self.viewedSessionScreenEvents = []
            self.viewedSessionScratchpad = []
            self.viewedSessionNotesMarkdown = ""
            self.searchResults = []
            self.askMessages = []
            self.streamingNotesMarkdown = ""
            self.databaseSizeBytes = await database.databaseFileSizeBytes()
            self.statusBannerMessage = "Cleared all local logs and transcripts."
        }
    }

    // MARK: - Reload Helpers

    public func reloadAllData() async {
        await reloadSessions()
        await reloadRecentScreenEvents()
        await reloadScratchpad()
        await reloadActivityCards()
        await reloadTasks()
        await reloadExclusionRules()
        if let database {
            databaseSizeBytes = await database.databaseFileSizeBytes()
        }
    }

    public func reloadActivityCards() async {
        calendarManager.refreshAuthorizationAndEvents(selectedDay: selectedTimelineDate)
        guard let database else { return }
        activityCards = (try? await database.fetchActivityCards(forDay: selectedTimelineDate, limit: 200)) ?? []
    }

    private func reloadRecentScreenEvents() async {
        guard let database else { return }
        recentScreenEvents = (try? await database.fetchRecentScreenEvents(limit: 50)) ?? []
    }

    private func reloadSessions() async {
        guard let database else { return }
        sessions = (try? await database.fetchSessions(limit: 50)) ?? []
    }

    private func reloadScratchpad() async {
        guard let database else { return }
        scratchpadNotes = (try? await database.fetchScratchpadNotes(limit: 100)) ?? []
    }

    private func reloadTasks() async {
        guard let database else { return }
        tasks = (try? await database.fetchTaskItems()) ?? []
    }

    private func reloadExclusionRules() async {
        guard let database else { return }
        exclusionRules = (try? await database.fetchExclusionRules()) ?? []
    }

    // MARK: - Diagnostics & Power Awareness

    private func configureDiagnostics() {
        micAudioCapture.setHandlers(
            onLevel: { [weak self] level in
                Task { @MainActor in
                    self?.micLevel = level
                }
            },
            onDiagnostic: { [weak self] diag in
                Task { @MainActor in
                    guard let self else { return }
                    switch diag {
                    case .started(let name), .deviceSwitched(let name):
                        self.activeMicName = name
                    case .error(let msg):
                        self.statusBannerMessage = msg
                    }
                }
            }
        )

        systemAudioCapture.setHandlers(
            onLevel: { [weak self] level in
                Task { @MainActor in
                    self?.systemAudioLevel = level
                }
            },
            onDiagnostic: { [weak self] diag in
                Task { @MainActor in
                    guard let self else { return }
                    switch diag {
                    case .started(let backend):
                        self.activeSystemAudioBackend = backend
                    case .activeAudioDetected:
                        self.permissionManager.markSystemAudioActive()
                    case .suspectedPermissionDenied:
                        self.permissionManager.markSystemAudioSuspectedDenied()
                        self.statusBannerMessage = "System audio tap is receiving exact silence. Check Screen & System Audio Recording permission."
                    case .deviceChanged(let reason):
                        self.statusBannerMessage = "Audio route updated: \(reason)."
                    case .error(let msg):
                        self.statusBannerMessage = msg
                    }
                }
            }
        )

        screenObserver.setDiagnosticHandler { [weak self] diag in
            Task { @MainActor in
                guard let self else { return }
                switch diag {
                case .permissionsMissing(let axGranted, let screenGranted):
                    self.screenPermissionsMissing = (!axGranted && !screenGranted)
                    self.permissionManager.refreshAll()
                    self.screenObserverDiagnosticMessage = "Grant Accessibility or Screen Recording in Settings → Permissions to capture full email & page text (logging app switches only)."
                case .captureFailed(let msg):
                    self.screenObserverDiagnosticMessage = "Screen OCR capture error: \(msg)"
                case .active(let axGranted, let screenGranted):
                    self.screenPermissionsMissing = (!axGranted && !screenGranted)
                    self.screenObserverDiagnosticMessage = nil
                }
            }
        }

        calendarManager.onImminentMeeting = { [weak self] event in
            guard let self else { return }
            guard self.calendarPromptsEnabled,
                  self.meetingDetectionEnabled,
                  !self.isAudioCapturing else {
                return
            }
            let snoozeKey = "cal:\(event.id)"
            let isSnoozed = self.snoozedMeetings[snoozeKey].map { $0 > Date() } ?? false
            guard !isSnoozed else { return }

            let title = CalendarManager.formattedSessionTitle(for: event)
            let meeting = DetectedMeeting(
                providerName: "Calendar",
                appName: event.calendarTitle,
                bundleID: "com.apple.iCal",
                windowTitle: title,
                detectedAt: Date()
            )
            self.currentCalendarEventId = event.id
            self.detectedMeeting = meeting
            self.meetingPromptController.show(
                meeting: meeting,
                onRecord: { [weak self] in
                    self?.acceptDetectedMeeting()
                },
                onDismiss: { [weak self] in
                    self?.dismissDetectedMeeting()
                }
            )
        }
    }

    private func observeHardwareChanges() {
        hardwareProfiler.$snapshot
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                self?.pushScreenObserverConfig()
            }
            .store(in: &cancellables)

        Publishers.CombineLatest(
            permissionManager.$accessibilityStatus,
            permissionManager.$screenRecordingStatus
        )
        .receive(on: RunLoop.main)
        .sink { [weak self] axStatus, screenStatus in
            guard let self else { return }
            let missing = (axStatus != .granted && screenStatus != .granted)
            if !missing {
                self.screenPermissionsMissing = false
                if let msg = self.screenObserverDiagnosticMessage,
                   msg.contains("Settings → Permissions") {
                    self.screenObserverDiagnosticMessage = nil
                }
                self.autoStartScreenTrackingIfEligible()
            } else if self.isScreenTracking {
                self.screenPermissionsMissing = true
            }
        }
        .store(in: &cancellables)

        permissionManager.$calendarStatus
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                guard let self else { return }
                self.calendarManager.refreshAuthorizationAndEvents(selectedDay: self.selectedTimelineDate)
            }
            .store(in: &cancellables)
    }

    private func pushScreenObserverConfig() {
        let cfg = hardwareProfiler.activeConfiguration
        let throttle = hardwareProfiler.snapshot.throttleState
        let fastOCR = hardwareProfiler.activeTier == .lite || throttle.isThrottled
        screenObserver.updateConfiguration(
            intervalSeconds: cfg.screenCaptureIntervalSeconds,
            fastOCRMode: fastOCR,
            isPaused: throttle.isPaused,
            exclusionRules: exclusionRules
        )
    }

    private func startRollupScheduler() async {
        await rollupEngine?.startScheduler(
            contextProvider: { [weak self] in
                guard let self else {
                    return RollupRunContext(
                        tierConfig: HardwareProfiler.configuration(for: .balanced, hardware: HardwareSnapshot(
                            architecture: .arm64,
                            cpuBrand: "",
                            physicalCores: 4,
                            logicalCores: 4,
                            performanceCores: 4,
                            totalRAMBytes: 16 * 1024 * 1024 * 1024,
                            osVersion: OperatingSystemVersion(majorVersion: 14, minorVersion: 0, patchVersion: 0),
                            metalDeviceName: nil,
                            hasMetalGPU: false,
                            availableDiskBytes: 20 * 1024 * 1024 * 1024,
                            isOnBattery: false,
                            batteryPercent: nil,
                            isCharging: false,
                            isLowPowerModeEnabled: false,
                            thermalState: .nominal,
                            recommendedTier: .balanced,
                            throttleState: .normal
                        )),
                        throttleState: .normal,
                        llmModelURL: nil,
                        activeSessionId: nil
                    )
                }
                return await MainActor.run {
                    self.makeRollupContext()
                }
            },
            onCompleted: { [weak self] outcome in
                guard let self else { return }
                await MainActor.run {
                    self.handleRollupOutcome(outcome)
                }
                await self.reloadActivityCards()
                await self.reloadTasks()
            }
        )
    }

    private func makeRollupContext() -> RollupRunContext {
        let llmURL = modelManager.localURL(for: modelManager.selectedLLMModel)
        return RollupRunContext(
            tierConfig: hardwareProfiler.activeConfiguration,
            throttleState: hardwareProfiler.snapshot.throttleState,
            llmModelURL: llmURL,
            activeSessionId: activeSession?.id
        )
    }

    private func handleRollupOutcome(_ outcome: RollupRunOutcome) {
        switch outcome {
        case .completed(let cards, let tasksUpdated, let usedLLM):
            lastRollupTime = Date()
            if cards > 0 || tasksUpdated > 0 {
                let engineLabel = usedLLM ? "Local LLM" : "Heuristic"
                statusBannerMessage = "\(engineLabel) rollup created \(cards) card(s), updated \(tasksUpdated) task(s)."
            }
        case .skippedThrottled:
            break
        case .skippedPaused(let reason):
            statusBannerMessage = "Background rollup paused (\(reason))."
        case .skippedNoNewEvents:
            break
        case .failed(let msg):
            statusBannerMessage = "Rollup error: \(msg)"
        }
    }

    private func startElapsedTimer() {
        stopElapsedTimer()
        elapsedTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.isAudioCapturing else { return }
                self.captureElapsedSeconds += 1
            }
        }
    }

    private func stopElapsedTimer() {
        elapsedTimer?.invalidate()
        elapsedTimer = nil
    }

    private static func defaultSessionTitle(prefix: String) -> String {
        let fmt = DateFormatter()
        fmt.dateFormat = "MMM d, HH:mm"
        return "\(prefix) · \(fmt.string(from: Date()))"
    }
}

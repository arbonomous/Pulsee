import AppKit
import Combine
import Foundation
import UniformTypeIdentifiers

/// Central @MainActor coordinator wiring HardwareProfiler, PermissionManager, ModelManager,
/// Capture modules, WhisperEngine, LocalLLMEngine, DatabaseManager, and RollupEngine.
@MainActor
public final class PulseeCoordinator: ObservableObject {
    public let hardwareProfiler: HardwareProfiler
    public let permissionManager: PermissionManager
    public let modelManager: ModelManager
    public let updateManager: UpdateManager

    private var database: DatabaseManager?
    private let whisperEngine = WhisperEngine()
    private let llmEngine = LocalLLMEngine()
    private var rollupEngine: RollupEngine?

    private let systemAudioCapture = SystemAudioCapture()
    private let micAudioCapture = MicAudioCapture()
    private let screenObserver = ScreenObserver()

    // MARK: - Published UI State

    @Published public var selectedMainTab: MainTab = .live
    @Published public var captureMode: CaptureMode = .full
    @Published public private(set) var isCapturing = false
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

    @Published public private(set) var sessions: [CaptureSession] = []
    @Published public private(set) var liveTranscripts: [TranscriptChunk] = []
    @Published public private(set) var scratchpadNotes: [ScratchpadNote] = []
    @Published public private(set) var activityCards: [ActivityCard] = []
    @Published public private(set) var tasks: [TaskItem] = []
    @Published public private(set) var exclusionRules: [ExclusionRule] = []
    @Published public private(set) var databaseSizeBytes: Int64 = 0

    @Published public var searchQuery: String = ""
    @Published public private(set) var searchResults: [SearchResult] = []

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
    private var searchDebounceTask: Task<Void, Never>?
    private var cancellables: Set<AnyCancellable> = []

    public init() {
        let profiler = HardwareProfiler()
        let permissions = PermissionManager()
        let models = ModelManager(hardwareProfiler: profiler)
        let updater = UpdateManager()

        self.hardwareProfiler = profiler
        self.permissionManager = permissions
        self.modelManager = models
        self.updateManager = updater

        configureDiagnostics()
        observeHardwareChanges()

        do {
            try AppDirectories.ensureDirectoriesExist()
            let db = try DatabaseManager(databaseURL: AppDirectories.databaseURL)
            self.database = db
            let rollup = RollupEngine(database: db, llmEngine: llmEngine)
            self.rollupEngine = rollup
            Task {
                await self.reloadAllData()
                await self.startRollupScheduler()
            }
        } catch {
            statusBannerMessage = "Database error: \(error.localizedDescription)"
        }

        Task { [weak self] in
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            await self?.updateManager.checkForUpdates(silent: true)
        }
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
            if isCapturing {
                stopCapture()
            }
            await updateManager.installUpdate { [weak self] in
                self?.shutdown()
            }
        }
    }

    // MARK: - Capture Lifecycle

    public func toggleCapture() {
        if isCapturing {
            stopCapture()
        } else {
            Task {
                await startCapture()
            }
        }
    }

    public func startCapture() async {
        guard !isCapturing else { return }
        guard let database else {
            statusBannerMessage = "Local database is unavailable."
            return
        }

        if hardwareProfiler.snapshot.throttleState.isPaused {
            statusBannerMessage = hardwareProfiler.snapshot.throttleState.label
            return
        }

        statusBannerMessage = nil
        permissionManager.refreshAll()
        let session = CaptureSession(
            startedAt: Date(),
            mode: captureMode,
            title: Self.defaultSessionTitle(mode: captureMode)
        )

        do {
            try await database.createSession(session)
        } catch {
            statusBannerMessage = "Could not create session: \(error.localizedDescription)"
            return
        }

        activeSession = session
        liveTranscripts = []
        streamingNotesMarkdown = ""
        captureElapsedSeconds = 0
        isCapturing = true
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

        // Start Screen Observer ONLY in full mode (zero screen-recording overhead in audio-only mode).
        if captureMode == .full {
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
            screenStreamTask = Task { [weak self] in
                for await obs in screenStream {
                    await self?.handleScreenObservation(obs, sessionId: session.id)
                }
            }
        } else {
            screenPermissionsMissing = false
            screenObserverDiagnosticMessage = nil
        }

        await reloadSessions()
    }

    public func stopCapture() {
        guard isCapturing else { return }
        isCapturing = false
        stopElapsedTimer()

        micAudioCapture.stop()
        systemAudioCapture.stop()
        screenObserver.stop()

        micStreamTask?.cancel()
        micStreamTask = nil
        systemAudioStreamTask?.cancel()
        systemAudioStreamTask = nil
        screenStreamTask?.cancel()
        screenStreamTask = nil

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
        if isCapturing {
            isCapturing = false
            stopElapsedTimer()
            micAudioCapture.stop()
            systemAudioCapture.stop()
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

    private func handleScreenObservation(_ observation: ScreenObservation, sessionId: String) async {
        guard let database else { return }
        latestScreenContext = observation

        let event = ScreenEvent(
            sessionId: sessionId,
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
    }

    // MARK: - Scratchpad

    public func saveScratchpadNote(_ rawText: String) {
        let trimmed = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let database else { return }

        let note = ScratchpadNote(sessionId: activeSession?.id, content: trimmed, createdAt: Date())
        Task {
            do {
                try await database.insertScratchpadNote(note)
                self.scratchpadNotes.insert(note, at: 0)
                self.databaseSizeBytes = await database.databaseFileSizeBytes()
            } catch {
                self.statusBannerMessage = "Could not save note: \(error.localizedDescription)"
            }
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

        guard let session = activeSession ?? sessions.first else {
            statusBannerMessage = "Start a capture session first to generate meeting notes."
            return
        }

        isSynthesizingNotes = true
        streamingNotesMarkdown = ""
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
                        self?.streamingNotesMarkdown += token
                    }
                }
            )

            streamingNotesMarkdown = markdown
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

    // MARK: - Search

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

    // MARK: - Export & Clipboard

    public func copyStandupSummary() {
        let did = tasks(in: .did)
        let doing = tasks(in: .doing)
        let needToDo = tasks(in: .needToDo)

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
            self.tasks = []
            self.sessions = []
            self.searchResults = []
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
            } else if self.isCapturing && self.captureMode == .full {
                self.screenPermissionsMissing = true
            }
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
        case .skippedThrottled(let reason):
            statusBannerMessage = "Background rollup paused (\(reason))."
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
                guard let self, self.isCapturing else { return }
                self.captureElapsedSeconds += 1
            }
        }
    }

    private func stopElapsedTimer() {
        elapsedTimer?.invalidate()
        elapsedTimer = nil
    }

    private static func defaultSessionTitle(mode: CaptureMode) -> String {
        let fmt = DateFormatter()
        fmt.dateFormat = "MMM d, HH:mm"
        let prefix = mode == .audioOnly ? "Audio Note" : "Session"
        return "\(prefix) · \(fmt.string(from: Date()))"
    }
}

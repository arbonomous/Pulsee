import Foundation

public struct RollupRunContext: Sendable {
    public let tierConfig: TierConfiguration
    public let throttleState: PowerThrottleState
    public let llmModelURL: URL?
    public let activeSessionId: String?

    public init(
        tierConfig: TierConfiguration,
        throttleState: PowerThrottleState,
        llmModelURL: URL?,
        activeSessionId: String?
    ) {
        self.tierConfig = tierConfig
        self.throttleState = throttleState
        self.llmModelURL = llmModelURL
        self.activeSessionId = activeSessionId
    }
}

public enum RollupRunOutcome: Sendable {
    case completed(cardsCreated: Int, tasksUpdated: Int, usedLLM: Bool)
    case skippedNoNewEvents
    case skippedThrottled(reason: String)
    case skippedPaused(reason: String)
    case failed(message: String)
}

/// Periodically synthesizes Activity Cards and Did / Doing / Need to Do task logs
/// from unrolled transcripts, screen context events, and scratchpad notes.
/// Falls back to a deterministic heuristic rollup if no LLM GGUF model is installed yet.
public actor RollupEngine {
    private static let watermarkKey = "last_rollup_watermark"

    private let database: DatabaseManager
    private let llmEngine: LocalLLMEngine
    private var loopTask: Task<Void, Never>?
    private var isRunningPass = false

    public init(database: DatabaseManager, llmEngine: LocalLLMEngine) {
        self.database = database
        self.llmEngine = llmEngine
    }

    deinit {
        loopTask?.cancel()
    }

    public func startScheduler(
        contextProvider: @escaping @Sendable () async -> RollupRunContext,
        onCompleted: @escaping @Sendable (RollupRunOutcome) async -> Void
    ) {
        stopScheduler()
        loopTask = Task { [weak self] in
            while !Task.isCancelled {
                let ctx = await contextProvider()
                let sleepSeconds = max(30.0, ctx.tierConfig.rollupIntervalSeconds)
                try? await Task.sleep(nanoseconds: UInt64(sleepSeconds * 1_000_000_000))
                guard !Task.isCancelled, let self else { break }

                let currentCtx = await contextProvider()
                let outcome = await self.runRollupNow(context: currentCtx, force: false)
                await onCompleted(outcome)
            }
        }
    }

    public func stopScheduler() {
        loopTask?.cancel()
        loopTask = nil
    }

    public func runRollupNow(context: RollupRunContext, force: Bool) async -> RollupRunOutcome {
        guard !isRunningPass else { return .skippedNoNewEvents }

        var allowLLM = true
        if !force {
            switch context.throttleState {
            case .paused(let reason):
                return .skippedPaused(reason: reason)
            case .throttled:
                // Keep Timeline and Tasks fresh with instant heuristics; reserve heavy LLM runs for AC or manual clicks.
                allowLLM = false
            case .normal:
                allowLLM = true
            }
        }

        isRunningPass = true
        defer { isRunningPass = false }

        do {
            let watermarkDate = try await loadWatermark()
            let transcripts = try await database.fetchTranscripts(since: watermarkDate, limit: 120)
            let screenEvents = try await database.fetchScreenEvents(since: watermarkDate, limit: 60)
            let scratchpadNotes = try await database.fetchScratchpadNotes(since: watermarkDate, limit: 40)

            guard !transcripts.isEmpty || !screenEvents.isEmpty || !scratchpadNotes.isEmpty else {
                return .skippedNoNewEvents
            }

            let existingTasks = try await database.fetchTaskItems()
            var synthesis: RollupSynthesisResult
            var usedLLM: Bool

            if allowLLM, let modelURL = context.llmModelURL, FileManager.default.fileExists(atPath: modelURL.path) {
                let llmResult = try await llmEngine.synthesizeRollup(
                    transcripts: transcripts,
                    screenEvents: screenEvents,
                    scratchpadNotes: scratchpadNotes,
                    existingTasks: existingTasks,
                    tierConfig: context.tierConfig,
                    modelURL: modelURL
                )
                let llmEmpty = llmResult.activityCards.isEmpty
                    && llmResult.didTasks.isEmpty
                    && llmResult.doingTasks.isEmpty
                    && llmResult.needToDoTasks.isEmpty
                    && llmResult.completedExistingTitles.isEmpty
                if llmEmpty {
                    synthesis = Self.heuristicRollup(
                        transcripts: transcripts,
                        screenEvents: screenEvents,
                        scratchpadNotes: scratchpadNotes
                    )
                    usedLLM = false
                } else {
                    synthesis = llmResult
                    usedLLM = true
                }
            } else {
                synthesis = Self.heuristicRollup(
                    transcripts: transcripts,
                    screenEvents: screenEvents,
                    scratchpadNotes: scratchpadNotes
                )
                usedLLM = false
            }

            var cardsCreated = 0
            for card in synthesis.activityCards {
                let record = ActivityCard(
                    sessionId: context.activeSessionId,
                    title: card.title,
                    summary: card.summary,
                    category: card.category,
                    primaryApp: card.primaryApp,
                    startedAt: card.startedAt,
                    endedAt: card.endedAt,
                    sourceCount: max(1, transcripts.count + screenEvents.count + scratchpadNotes.count)
                )
                try await database.insertActivityCard(record)
                cardsCreated += 1
            }

            let defaultSourceRefId: String? = {
                if let sid = context.activeSessionId {
                    return "session:\(sid)"
                }
                if let primaryApp = synthesis.activityCards.first?.primaryApp {
                    return "app:\(primaryApp)"
                }
                if let app = screenEvents.first?.appName {
                    return "app:\(app)"
                }
                return nil
            }()

            var tasksUpdated = 0
            var existingByLowerTitle: [String: TaskItem] = [:]
            for t in existingTasks {
                existingByLowerTitle[t.title.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)] = t
            }

            // Promote matched existing tasks to Did when LLM reports completion.
            for completedTitle in synthesis.completedExistingTitles {
                let key = completedTitle.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
                if var matched = existingByLowerTitle[key], matched.bucket != .did {
                    matched.bucket = .did
                    matched.updatedAt = Date()
                    try await database.upsertTaskItem(matched)
                    existingByLowerTitle[key] = matched
                    tasksUpdated += 1
                }
            }

            tasksUpdated += try await persistEntries(synthesis.didTasks, bucket: .did, sourceRefId: defaultSourceRefId, existing: &existingByLowerTitle)
            tasksUpdated += try await persistEntries(synthesis.doingTasks, bucket: .doing, sourceRefId: defaultSourceRefId, existing: &existingByLowerTitle)
            tasksUpdated += try await persistEntries(synthesis.needToDoTasks, bucket: .needToDo, sourceRefId: defaultSourceRefId, existing: &existingByLowerTitle)

            // Advance watermark to the newest timestamp across all processed records.
            let latestTimestamps: [Date] =
                transcripts.map(\.startedAt) +
                screenEvents.map(\.capturedAt) +
                scratchpadNotes.map(\.createdAt)
            if let maxDate = latestTimestamps.max() {
                try await saveWatermark(maxDate)
            }

            return .completed(cardsCreated: cardsCreated, tasksUpdated: tasksUpdated, usedLLM: usedLLM)
        } catch {
            return .failed(message: error.localizedDescription)
        }
    }

    // MARK: - Heuristic Fallback (Before GGUF Download Completes)

    public static func heuristicRollup(
        transcripts: [TranscriptChunk],
        screenEvents: [ScreenEvent],
        scratchpadNotes: [ScratchpadNote]
    ) -> RollupSynthesisResult {
        let allDates = transcripts.map(\.startedAt) + screenEvents.map(\.capturedAt) + scratchpadNotes.map(\.createdAt)
        let start = allDates.min() ?? Date()
        let end = (transcripts.map(\.endedAt) + allDates).max() ?? Date()

        var cards: [SynthesizedActivityCard] = []

        if !screenEvents.isEmpty {
            let grouped = Dictionary(grouping: screenEvents, by: \.appName)
            let sortedGroups = grouped.values
                .sorted { ($0.map(\.capturedAt).min() ?? .distantPast) < ($1.map(\.capturedAt).min() ?? .distantPast) }
                .prefix(6)
            let hasThemSpeaker = transcripts.contains { $0.speaker == .them }

            for groupEvents in sortedGroups {
                guard let primaryApp = groupEvents.first?.appName else { continue }
                let groupStart = groupEvents.map(\.capturedAt).min() ?? start
                let groupEnd = groupEvents.map(\.capturedAt).max() ?? end
                let uniqueTitles = Array(NSOrderedSet(array: groupEvents.map(\.windowTitle)).compactMap { $0 as? String }).prefix(3)
                let combinedTitle = uniqueTitles.joined(separator: " ")
                let category = guessCategory(
                    appName: primaryApp,
                    windowTitle: combinedTitle,
                    hasTranscripts: !transcripts.isEmpty,
                    hasThemSpeaker: hasThemSpeaker
                )
                var summaryParts: [String] = []
                if !uniqueTitles.isEmpty {
                    summaryParts.append("Active across: \(uniqueTitles.joined(separator: ", ")).")
                }
                if sortedGroups.count == 1 {
                    if !transcripts.isEmpty {
                        summaryParts.append("Captured \(transcripts.count) transcript segment(s).")
                    }
                    if !scratchpadNotes.isEmpty {
                        summaryParts.append("Logged \(scratchpadNotes.count) scratchpad note(s).")
                    }
                }
                cards.append(
                    SynthesizedActivityCard(
                        title: "Working in \(primaryApp)",
                        summary: summaryParts.isEmpty ? "Captured screen activity." : summaryParts.joined(separator: " "),
                        category: category,
                        primaryApp: primaryApp,
                        startedAt: groupStart,
                        endedAt: groupEnd,
                        sourceCount: groupEvents.count
                    )
                )
            }
        } else if !transcripts.isEmpty {
            let meCount = transcripts.filter { $0.speaker == .me }.count
            let themCount = transcripts.count - meCount
            cards.append(
                SynthesizedActivityCard(
                    title: "Audio Session",
                    summary: "Captured \(transcripts.count) spoken segment(s) (Me: \(meCount), Them: \(themCount)). Download a local LLM in Settings for rich synthesis.",
                    category: .meeting,
                    primaryApp: "Audio",
                    startedAt: start,
                    endedAt: end,
                    sourceCount: transcripts.count
                )
            )
        }

        // Extract explicit action items from scratchpad notes (TODO:, Action:, - [ ]).
        var todoEntries: [SynthesizedTaskEntry] = []
        for note in scratchpadNotes {
            let lines = note.content.components(separatedBy: .newlines)
            for rawLine in lines {
                let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
                let lower = line.lowercased()
                if lower.hasPrefix("todo:") {
                    let text = String(line.dropFirst(5)).trimmingCharacters(in: .whitespaces)
                    if !text.isEmpty { todoEntries.append(SynthesizedTaskEntry(title: text)) }
                } else if lower.hasPrefix("action:") {
                    let text = String(line.dropFirst(7)).trimmingCharacters(in: .whitespaces)
                    if !text.isEmpty { todoEntries.append(SynthesizedTaskEntry(title: text, priority: .high)) }
                } else if lower.hasPrefix("- [ ] ") || lower.hasPrefix("* [ ] ") {
                    let text = String(line.dropFirst(6)).trimmingCharacters(in: .whitespaces)
                    if !text.isEmpty { todoEntries.append(SynthesizedTaskEntry(title: text)) }
                }
            }
        }

        return RollupSynthesisResult(
            activityCards: cards,
            didTasks: [],
            doingTasks: [],
            needToDoTasks: todoEntries,
            completedExistingTitles: []
        )
    }

    // MARK: - Helpers

    private func persistEntries(
        _ entries: [SynthesizedTaskEntry],
        bucket: TaskBucket,
        sourceRefId: String?,
        existing: inout [String: TaskItem]
    ) async throws -> Int {
        var count = 0
        for entry in entries {
            let key = entry.title.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
            guard !key.isEmpty else { continue }
            if var match = existing[key] {
                if match.bucket != bucket || (!entry.details.isEmpty && match.details.isEmpty) {
                    match.bucket = bucket
                    if !entry.details.isEmpty {
                        match.details = entry.details
                    }
                    match.updatedAt = Date()
                    try await database.upsertTaskItem(match)
                    existing[key] = match
                    count += 1
                }
            } else {
                let newItem = TaskItem(
                    title: entry.title,
                    details: entry.details,
                    bucket: bucket,
                    priority: entry.priority,
                    sourceType: .rollup,
                    sourceRefId: sourceRefId
                )
                try await database.upsertTaskItem(newItem)
                existing[key] = newItem
                count += 1
            }
        }
        return count
    }

    private func loadWatermark() async throws -> Date? {
        guard let raw = try await database.getMetadata(key: Self.watermarkKey),
              let ts = Double(raw) else {
            return nil
        }
        return Date(timeIntervalSince1970: ts)
    }

    private func saveWatermark(_ date: Date) async throws {
        try await database.setMetadata(key: Self.watermarkKey, value: String(date.timeIntervalSince1970))
    }

    private static func guessCategory(
        appName: String,
        windowTitle: String,
        hasTranscripts: Bool,
        hasThemSpeaker: Bool
    ) -> ActivityCategory {
        let lowerApp = appName.lowercased()
        let lowerTitle = windowTitle.lowercased()
        if lowerApp.contains("zoom") || lowerApp.contains("meet") || lowerApp.contains("facetime") || lowerApp.contains("webex") {
            return .meeting
        }
        if hasThemSpeaker && hasTranscripts {
            return .meeting
        }
        if lowerTitle.contains("gmail") || lowerTitle.contains("inbox") || lowerTitle.contains("outlook")
            || lowerTitle.contains("mail") || lowerTitle.contains("slack") || lowerTitle.contains("messages")
            || lowerTitle.contains("discord") {
            return .communication
        }
        if lowerTitle.contains("github") || lowerTitle.contains("pull request") || lowerTitle.contains("localhost")
            || lowerTitle.contains("xcode") || lowerTitle.contains("vscode") {
            return .coding
        }
        if lowerApp.contains("xcode") || lowerApp.contains("code") || lowerApp.contains("terminal") || lowerApp.contains("cursor") {
            return .coding
        }
        if lowerApp.contains("slack") || lowerApp.contains("mail") || lowerApp.contains("messages") || lowerApp.contains("teams") || lowerApp.contains("discord") {
            return .communication
        }
        if lowerApp.contains("notes") || lowerApp.contains("notion") || lowerApp.contains("pages") || lowerApp.contains("obsidian") {
            return .writing
        }
        if lowerApp.contains("safari") || lowerApp.contains("chrome") || lowerApp.contains("arc") || lowerApp.contains("firefox") {
            return .browsing
        }
        return .other
    }
}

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

        if !force {
            switch context.throttleState {
            case .paused(let reason):
                return .skippedPaused(reason: reason)
            case .throttled(let reason):
                return .skippedThrottled(reason: reason)
            case .normal:
                break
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
            let synthesis: RollupSynthesisResult
            let usedLLM: Bool

            if let modelURL = context.llmModelURL, FileManager.default.fileExists(atPath: modelURL.path) {
                synthesis = try await llmEngine.synthesizeRollup(
                    transcripts: transcripts,
                    screenEvents: screenEvents,
                    scratchpadNotes: scratchpadNotes,
                    existingTasks: existingTasks,
                    tierConfig: context.tierConfig,
                    modelURL: modelURL
                )
                usedLLM = true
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

            tasksUpdated += try await persistEntries(synthesis.didTasks, bucket: .did, existing: &existingByLowerTitle)
            tasksUpdated += try await persistEntries(synthesis.doingTasks, bucket: .doing, existing: &existingByLowerTitle)
            tasksUpdated += try await persistEntries(synthesis.needToDoTasks, bucket: .needToDo, existing: &existingByLowerTitle)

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
            let topAppEntry = grouped.max { $0.value.count < $1.value.count }
            let primaryApp = topAppEntry?.key ?? "Workspace"
            let uniqueTitles = Array(Set(screenEvents.map(\.windowTitle))).prefix(3)
            let category = guessCategory(appName: primaryApp, hasTranscripts: !transcripts.isEmpty)
            var summaryParts: [String] = []
            if !uniqueTitles.isEmpty {
                summaryParts.append("Active across: \(uniqueTitles.joined(separator: ", ")).")
            }
            if !transcripts.isEmpty {
                summaryParts.append("Captured \(transcripts.count) transcript segment(s).")
            }
            if !scratchpadNotes.isEmpty {
                summaryParts.append("Logged \(scratchpadNotes.count) scratchpad note(s).")
            }
            cards.append(
                SynthesizedActivityCard(
                    title: "Working in \(primaryApp)",
                    summary: summaryParts.isEmpty ? "Captured screen activity." : summaryParts.joined(separator: " "),
                    category: category,
                    primaryApp: primaryApp,
                    startedAt: start,
                    endedAt: end,
                    sourceCount: screenEvents.count + transcripts.count + scratchpadNotes.count
                )
            )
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
                    sourceType: .rollup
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

    private static func guessCategory(appName: String, hasTranscripts: Bool) -> ActivityCategory {
        if hasTranscripts { return .meeting }
        let lower = appName.lowercased()
        if lower.contains("xcode") || lower.contains("code") || lower.contains("terminal") || lower.contains("cursor") {
            return .coding
        }
        if lower.contains("slack") || lower.contains("mail") || lower.contains("messages") || lower.contains("teams") {
            return .communication
        }
        if lower.contains("zoom") || lower.contains("meet") || lower.contains("facetime") {
            return .meeting
        }
        if lower.contains("notes") || lower.contains("notion") || lower.contains("pages") || lower.contains("obsidian") {
            return .writing
        }
        if lower.contains("safari") || lower.contains("chrome") || lower.contains("arc") || lower.contains("firefox") {
            return .browsing
        }
        return .other
    }
}

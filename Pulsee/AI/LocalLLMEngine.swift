import Foundation
import PulseeLlamaBridge

/// Serialized actor wrapping embedded llama.cpp (`PulseeLlamaBridge`).
/// Enforces strict immediate unload after each pass on Lite tier (8 GB / Intel Macs),
/// plus memory-pressure and idle-timeout unloading on Balanced/Pro tiers.
public actor LocalLLMEngine {
    private var context: LlamaCContext?
    private var loadedModelPath: String?
    private var loadedContextSize: UInt32 = 0
    private var loadedGPULayers: Int32 = 0
    private var idleUnloadTask: Task<Void, Never>?
    private let memoryPressureSource: DispatchSourceMemoryPressure
    private var isGenerating = false

    private static let idleTimeoutSeconds: UInt64 = 10 * 60 // 10 minutes

    public init() {
        let source = DispatchSource.makeMemoryPressureSource(
            eventMask: [.warning, .critical],
            queue: DispatchQueue.global(qos: .utility)
        )
        self.memoryPressureSource = source
        source.setEventHandler { [weak self] in
            guard let self else { return }
            Task {
                await self.handleMemoryPressure()
            }
        }
        source.resume()
    }

    deinit {
        idleUnloadTask?.cancel()
        memoryPressureSource.cancel()
    }

    public func isModelLoaded() -> Bool {
        context != nil
    }

    public func unload() {
        idleUnloadTask?.cancel()
        idleUnloadTask = nil
        context = nil
        loadedModelPath = nil
        loadedContextSize = 0
        loadedGPULayers = 0
    }

    private func handleMemoryPressure() {
        if !isGenerating {
            unload()
        }
    }

    private func scheduleIdleUnload() {
        idleUnloadTask?.cancel()
        idleUnloadTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: Self.idleTimeoutSeconds * 1_000_000_000)
            guard !Task.isCancelled, let self else { return }
            await self.unloadIfIdle()
        }
    }

    private func unloadIfIdle() {
        if !isGenerating {
            unload()
        }
    }

    // MARK: - Activity Card & Did / Doing / Need to Do Rollup Synthesis

    public func synthesizeRollup(
        transcripts: [TranscriptChunk],
        screenEvents: [ScreenEvent],
        scratchpadNotes: [ScratchpadNote],
        existingTasks: [TaskItem],
        tierConfig: TierConfiguration,
        modelURL: URL
    ) throws -> RollupSynthesisResult {
        isGenerating = true
        defer {
            isGenerating = false
            if tierConfig.unloadLLMAfterPass {
                unload()
            } else {
                scheduleIdleUnload()
            }
        }

        let ctx = try ensureContext(modelURL: modelURL, tierConfig: tierConfig)
        let fallbackStart = ([transcripts.map(\.startedAt), screenEvents.map(\.capturedAt), scratchpadNotes.map(\.createdAt)].flatMap { $0 }).min() ?? Date()
        let fallbackEnd = ([transcripts.map(\.endedAt), screenEvents.map(\.capturedAt), scratchpadNotes.map(\.createdAt)].flatMap { $0 }).max() ?? Date()

        let systemPrompt = """
        You are Pulsee, a private on-device daily activity and meeting assistant.
        Analyze the user's recent transcripts ("Me" / "Them"), active window context, and scratchpad notes.
        Respond with ONLY valid JSON matching this schema (no markdown explanation outside JSON):
        {
          "activity_cards": [
            {
              "title": "Short descriptive title",
              "summary": "1-2 concise factual sentences",
              "category": "meeting|coding|writing|browsing|communication|planning|other",
              "primary_app": "App name"
            }
          ],
          "task_updates": {
            "did": [{"title": "...", "details": "...", "priority": "low|medium|high"}],
            "doing": [{"title": "...", "details": "...", "priority": "low|medium|high"}],
            "need_to_do": [{"title": "...", "details": "...", "priority": "low|medium|high"}],
            "completed_existing_titles": ["Exact title of an existing Doing/Need to Do task that is now completed"]
          }
        }
        Be concise, factual, and avoid inventing facts not grounded in the input.
        """

        let charBudget = max(1_800, Int(tierConfig.llmContextSize) * 2)
        let userPrompt = Self.buildRollupUserPrompt(
            transcripts: transcripts,
            screenEvents: screenEvents,
            scratchpadNotes: scratchpadNotes,
            existingTasks: existingTasks,
            maxChars: charBudget
        )

        let rawOutput = try ctx.generate(
            systemPrompt: systemPrompt,
            userPrompt: userPrompt,
            maxTokens: tierConfig.llmMaxTokens,
            temperature: 0.15
        )

        return Self.parseRollupJSON(rawOutput, fallbackStart: fallbackStart, fallbackEnd: fallbackEnd)
    }

    // MARK: - Streaming Meeting Notes Generation

    public func generateMeetingNotes(
        session: CaptureSession,
        transcripts: [TranscriptChunk],
        screenEvents: [ScreenEvent],
        scratchpadNotes: [ScratchpadNote],
        tierConfig: TierConfiguration,
        modelURL: URL,
        onToken: @escaping @Sendable (String) -> Void
    ) throws -> String {
        isGenerating = true
        defer {
            isGenerating = false
            if tierConfig.unloadLLMAfterPass {
                unload()
            } else {
                scheduleIdleUnload()
            }
        }

        let ctx = try ensureContext(modelURL: modelURL, tierConfig: tierConfig)

        let systemPrompt = """
        You are Pulsee, a private on-device meeting notepad.
        Write crisp, well-structured Markdown meeting notes using these exact headings:
        ## Summary
        ## Key Decisions
        ## Action Items
        ## Open Questions
        Use bullet points. Attribute speaker items to "Me" or "Them" where relevant. Do not invent facts.
        """

        let charBudget = max(2_000, Int(tierConfig.llmContextSize) * 2)
        let userPrompt = Self.buildNotesUserPrompt(
            session: session,
            transcripts: transcripts,
            screenEvents: screenEvents,
            scratchpadNotes: scratchpadNotes,
            maxChars: charBudget
        )

        return try ctx.generate(
            systemPrompt: systemPrompt,
            userPrompt: userPrompt,
            maxTokens: tierConfig.llmMaxTokens,
            temperature: 0.25,
            onToken: onToken
        )
    }

    // MARK: - Grounded Ask Pulsee Memory Chat

    public func answerMemoryQuestion(
        question: String,
        history: [(role: String, text: String)],
        citations: [MemoryCitation],
        timeScopeLabel: String,
        tierConfig: TierConfiguration,
        modelURL: URL,
        onToken: @escaping @Sendable (String) -> Void
    ) throws -> String {
        isGenerating = true
        defer {
            isGenerating = false
            if tierConfig.unloadLLMAfterPass {
                unload()
            } else {
                scheduleIdleUnload()
            }
        }

        let ctx = try ensureContext(modelURL: modelURL, tierConfig: tierConfig)

        let systemPrompt = """
        You are Pulsee, a private on-device memory assistant.
        Answer the user's question in crisp, helpful Markdown using ONLY the provided numbered sources [1]..[N] and recent conversation turns.
        Cite specific facts inline with bracketed numbers like [1] or [2].
        Do not invent facts or people not grounded in the sources.
        If nothing relevant appears in the sources, say so plainly and suggest switching the time scope (for example, 7 Days or All Time).
        """

        let charBudget = max(2_200, Int(tierConfig.llmContextSize) * 2)
        let userPrompt = Self.buildAskUserPrompt(
            question: question,
            history: history,
            citations: citations,
            timeScopeLabel: timeScopeLabel,
            maxChars: charBudget
        )

        return try ctx.generate(
            systemPrompt: systemPrompt,
            userPrompt: userPrompt,
            maxTokens: tierConfig.llmMaxTokens,
            temperature: 0.25,
            onToken: onToken
        )
    }

    // MARK: - Prompt Builders

    private static func buildAskUserPrompt(
        question: String,
        history: [(role: String, text: String)],
        citations: [MemoryCitation],
        timeScopeLabel: String,
        maxChars: Int
    ) -> String {
        var sections: [String] = ["TIME SCOPE: \(timeScopeLabel)"]

        let recentTurns = history.suffix(4)
        if !recentTurns.isEmpty {
            let lines = recentTurns.map { turn in
                let label = turn.role.lowercased() == "user" ? "User" : "Assistant"
                return "\(label): \(String(turn.text.prefix(400)))"
            }
            sections.append("RECENT CONVERSATION:\n" + lines.joined(separator: "\n"))
        }

        if !citations.isEmpty {
            let sourceLines = citations.map { citation in
                let excerpt = citation.excerpt
                    .replacingOccurrences(of: "\n", with: " ")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                let clipped = String(excerpt.prefix(280))
                return "[\(citation.index)] [\(citation.sourceDisplayName) | \(citation.subtitle)] \(citation.title) — \(clipped)"
            }
            sections.append("SOURCES:\n" + sourceLines.joined(separator: "\n"))
        }

        let questionBlock = "USER QUESTION: \(question)"
        let combinedContext = sections.joined(separator: "\n\n")
        let remainingBudget = max(400, maxChars - questionBlock.count - 4)
        if combinedContext.count <= remainingBudget {
            return "\(combinedContext)\n\n\(questionBlock)"
        }
        return "\(String(combinedContext.suffix(remainingBudget)))\n\n\(questionBlock)"
    }

    private static func buildRollupUserPrompt(
        transcripts: [TranscriptChunk],
        screenEvents: [ScreenEvent],
        scratchpadNotes: [ScratchpadNote],
        existingTasks: [TaskItem],
        maxChars: Int
    ) -> String {
        let timeFormatter = DateFormatter()
        timeFormatter.dateFormat = "HH:mm"

        var sections: [String] = []

        if !existingTasks.isEmpty {
            let activeLines = existingTasks
                .filter { $0.bucket != .did }
                .prefix(20)
                .map { "- [\($0.bucket.displayName)] \($0.title)" }
            if !activeLines.isEmpty {
                sections.append("EXISTING OPEN TASKS:\n" + activeLines.joined(separator: "\n"))
            }
        }

        if !scratchpadNotes.isEmpty {
            let noteLines = scratchpadNotes.suffix(20).map {
                "[\(timeFormatter.string(from: $0.createdAt))] \($0.content)"
            }
            sections.append("USER SCRATCHPAD NOTES:\n" + noteLines.joined(separator: "\n"))
        }

        if !transcripts.isEmpty {
            let txLines = transcripts.suffix(40).map {
                "[\(timeFormatter.string(from: $0.startedAt))] \($0.speaker.rawValue): \($0.text)"
            }
            sections.append("AUDIO TRANSCRIPTS:\n" + txLines.joined(separator: "\n"))
        }

        if !screenEvents.isEmpty {
            let screenLines = screenEvents.suffix(20).map { event in
                let snippet = String(event.extractedText.replacingOccurrences(of: "\n", with: " ").prefix(280))
                return "[\(timeFormatter.string(from: event.capturedAt))] \(event.appName) — \(event.windowTitle): \(snippet)"
            }
            sections.append("SCREEN CONTEXT:\n" + screenLines.joined(separator: "\n"))
        }

        let combined = sections.joined(separator: "\n\n")
        if combined.count <= maxChars {
            return combined
        }
        return String(combined.suffix(maxChars))
    }

    private static func buildNotesUserPrompt(
        session: CaptureSession,
        transcripts: [TranscriptChunk],
        screenEvents: [ScreenEvent],
        scratchpadNotes: [ScratchpadNote],
        maxChars: Int
    ) -> String {
        let timeFormatter = DateFormatter()
        timeFormatter.dateFormat = "HH:mm:ss"

        var sections: [String] = [
            "SESSION: \(session.title) (started \(timeFormatter.string(from: session.startedAt)))"
        ]

        if !scratchpadNotes.isEmpty {
            let lines = scratchpadNotes.map { "- \($0.content)" }
            sections.append("SCRATCHPAD:\n" + lines.joined(separator: "\n"))
        }

        if !transcripts.isEmpty {
            let lines = transcripts.map {
                "[\(timeFormatter.string(from: $0.startedAt))] \($0.speaker.rawValue): \($0.text)"
            }
            sections.append("TRANSCRIPT:\n" + lines.joined(separator: "\n"))
        }

        if !screenEvents.isEmpty {
            let lines = screenEvents.suffix(15).map { event in
                let snippet = String(event.extractedText.replacingOccurrences(of: "\n", with: " ").prefix(220))
                return "- \(event.appName) (\(event.windowTitle)): \(snippet)"
            }
            sections.append("ACTIVE SCREEN CONTEXT:\n" + lines.joined(separator: "\n"))
        }

        let combined = sections.joined(separator: "\n\n")
        if combined.count <= maxChars {
            return combined
        }
        return String(combined.suffix(maxChars))
    }

    // MARK: - Resilient Rollup JSON Parser (Unit-Testable)

    public static func parseRollupJSON(
        _ rawOutput: String,
        fallbackStart: Date = Date(),
        fallbackEnd: Date = Date()
    ) -> RollupSynthesisResult {
        guard let jsonString = extractJSONObject(from: rawOutput),
              let data = jsonString.data(using: .utf8),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return RollupSynthesisResult()
        }

        var cards: [SynthesizedActivityCard] = []
        if let rawCards = root["activity_cards"] as? [[String: Any]] {
            for item in rawCards {
                guard let title = (item["title"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                      !title.isEmpty else {
                    continue
                }
                let summary = ((item["summary"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                let catRaw = ((item["category"] as? String) ?? "other").lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
                let category = ActivityCategory(rawValue: catRaw) ?? .other
                let primaryApp = ((item["primary_app"] as? String) ?? "Workspace").trimmingCharacters(in: .whitespacesAndNewlines)
                cards.append(
                    SynthesizedActivityCard(
                        title: title,
                        summary: summary.isEmpty ? title : summary,
                        category: category,
                        primaryApp: primaryApp.isEmpty ? "Workspace" : primaryApp,
                        startedAt: fallbackStart,
                        endedAt: fallbackEnd,
                        sourceCount: 1
                    )
                )
            }
        }

        let updates = (root["task_updates"] as? [String: Any]) ?? root
        let did = parseTaskList(updates["did"])
        let doing = parseTaskList(updates["doing"])
        let needToDo = parseTaskList(updates["need_to_do"])
        let completedTitles = (updates["completed_existing_titles"] as? [String])?
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty } ?? []

        return RollupSynthesisResult(
            activityCards: cards,
            didTasks: did,
            doingTasks: doing,
            needToDoTasks: needToDo,
            completedExistingTitles: completedTitles
        )
    }

    private static func parseTaskList(_ value: Any?) -> [SynthesizedTaskEntry] {
        guard let rawArray = value as? [Any] else { return [] }
        var entries: [SynthesizedTaskEntry] = []

        for element in rawArray {
            if let dict = element as? [String: Any] {
                guard let title = (dict["title"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                      !title.isEmpty else {
                    continue
                }
                let details = ((dict["details"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                let priorityRaw = ((dict["priority"] as? String) ?? "medium").lowercased()
                let priority = TaskPriority(rawValue: priorityRaw) ?? .medium
                entries.append(SynthesizedTaskEntry(title: title, details: details, priority: priority))
            } else if let str = element as? String {
                let title = str.trimmingCharacters(in: .whitespacesAndNewlines)
                if !title.isEmpty {
                    entries.append(SynthesizedTaskEntry(title: title))
                }
            }
        }

        return entries
    }

    private static func extractJSONObject(from text: String) -> String? {
        var cleaned = text.trimmingCharacters(in: .whitespacesAndNewlines)

        // Strip common markdown code fences (```json ... ``` or ``` ... ```).
        if let fenceStart = cleaned.range(of: "```") {
            let afterFence = cleaned[fenceStart.upperBound...]
            let withoutLang: Substring
            if let newlineIdx = afterFence.firstIndex(of: "\n") {
                withoutLang = afterFence[afterFence.index(after: newlineIdx)...]
            } else {
                withoutLang = afterFence
            }
            if let fenceEnd = withoutLang.range(of: "```") {
                cleaned = String(withoutLang[..<fenceEnd.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }

        // Balance braces to extract the first complete top-level JSON object.
        guard let startIdx = cleaned.firstIndex(of: "{") else { return nil }
        var depth = 0
        var inString = false
        var escapeNext = false
        var idx = startIdx

        while idx < cleaned.endIndex {
            let ch = cleaned[idx]
            if escapeNext {
                escapeNext = false
            } else if ch == "\\" && inString {
                escapeNext = true
            } else if ch == "\"" {
                inString.toggle()
            } else if !inString {
                if ch == "{" {
                    depth += 1
                } else if ch == "}" {
                    depth -= 1
                    if depth == 0 {
                        return String(cleaned[startIdx...idx])
                    }
                }
            }
            idx = cleaned.index(after: idx)
        }

        // Attempt graceful recovery on truncated JSON by finding last closing brace.
        if let lastBrace = cleaned.lastIndex(of: "}"), lastBrace > startIdx {
            return String(cleaned[startIdx...lastBrace])
        }
        return nil
    }

    // MARK: - Context Lifecycle

    private func ensureContext(modelURL: URL, tierConfig: TierConfiguration) throws -> LlamaCContext {
        if let context,
           loadedModelPath == modelURL.path,
           loadedContextSize == tierConfig.llmContextSize,
           loadedGPULayers == tierConfig.llmGPULayers {
            return context
        }

        unload()
        let newContext = try LlamaCContext(
            modelPath: modelURL.path,
            contextSize: tierConfig.llmContextSize,
            gpuLayers: tierConfig.llmGPULayers,
            threads: tierConfig.llmThreads
        )
        self.context = newContext
        self.loadedModelPath = modelURL.path
        self.loadedContextSize = tierConfig.llmContextSize
        self.loadedGPULayers = tierConfig.llmGPULayers
        return newContext
    }
}

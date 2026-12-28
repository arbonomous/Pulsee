import Foundation

public struct AskPulseeResponse: Sendable {
    public let answerMarkdown: String
    public let citations: [MemoryCitation]
    public let usedLLM: Bool

    public init(answerMarkdown: String, citations: [MemoryCitation], usedLLM: Bool) {
        self.answerMarkdown = answerMarkdown
        self.citations = citations
        self.usedLLM = usedLLM
    }
}

/// On-device retrieval-augmented memory Q&A actor combining FTS5 search, recent activity windows,
/// local Calendar events, streamed llama.cpp synthesis, and an instant heuristic Markdown fallback.
public actor AskPulseeEngine {
    private static let stopWords: Set<String> = [
        "a", "an", "the", "and", "or", "but", "if", "then", "than", "that", "this", "these", "those",
        "is", "are", "was", "were", "be", "been", "being", "am", "do", "does", "did", "done",
        "have", "has", "had", "having", "can", "could", "should", "would", "will", "shall", "may", "might",
        "to", "of", "in", "on", "at", "for", "from", "with", "about", "into", "over", "after", "before",
        "by", "as", "it", "its", "my", "me", "mine", "our", "ours", "you", "your", "yours", "we", "they",
        "them", "their", "what", "which", "who", "whom", "when", "where", "why", "how", "any", "all",
        "some", "just", "very", "also", "so", "up", "out", "no", "not", "only", "there", "here"
    ]

    private static let broadIntentKeywords: [String] = [
        "summarize", "summary", "standup", "today", "day", "recap", "overview",
        "emails", "email", "calls", "call", "schedule", "meetings", "meeting",
        "working", "did", "doing", "todo", "tasks", "follow"
    ]

    private let database: DatabaseManager
    private let llmEngine: LocalLLMEngine

    public init(database: DatabaseManager, llmEngine: LocalLLMEngine) {
        self.database = database
        self.llmEngine = llmEngine
    }

    // MARK: - Pure Unit-Testable Helpers

    public static func extractSearchTerms(from question: String) -> [String] {
        let rawParts = question
            .lowercased()
            .components(separatedBy: CharacterSet.alphanumerics.inverted)

        var seen: Set<String> = []
        var terms: [String] = []
        for part in rawParts {
            let trimmed = part.trimmingCharacters(in: .whitespacesAndNewlines)
            guard trimmed.count >= 2, !stopWords.contains(trimmed) else { continue }
            if seen.insert(trimmed).inserted {
                terms.append(trimmed)
                if terms.count >= 6 { break }
            }
        }
        return terms
    }

    public static func dateRange(
        for scope: AskTimeScope,
        question: String,
        now: Date = Date()
    ) -> (start: Date?, end: Date?) {
        let cal = Calendar.current
        switch scope {
        case .allTime:
            return (nil, nil)
        case .last7Days:
            let startOfToday = cal.startOfDay(for: now)
            let start = cal.date(byAdding: .day, value: -6, to: startOfToday) ?? now.addingTimeInterval(-7 * 86_400)
            let end = cal.date(byAdding: .day, value: 1, to: startOfToday) ?? now.addingTimeInterval(86_400)
            return (start, end)
        case .today:
            let startOfToday = cal.startOfDay(for: now)
            let end = cal.date(byAdding: .day, value: 1, to: startOfToday) ?? now.addingTimeInterval(86_400)
            if question.lowercased().contains("yesterday") {
                let startOfYesterday = cal.date(byAdding: .day, value: -1, to: startOfToday) ?? startOfToday.addingTimeInterval(-86_400)
                return (startOfYesterday, end)
            }
            return (startOfToday, end)
        }
    }

    public static func isBroadQuestion(_ question: String) -> Bool {
        let lower = question.lowercased()
        return broadIntentKeywords.contains { lower.contains($0) }
    }

    public static func buildHeuristicAnswer(
        question: String,
        scope: AskTimeScope,
        citations: [MemoryCitation]
    ) -> String {
        guard !citations.isEmpty else {
            let suggestion = scope == .allTime
                ? "Try recording a call, watching your screen, or rephrasing with a different keyword."
                : "Try switching the time scope to **7 Days** or **All Time**, or record/capture more context."
            return "## No matching memories found\nI couldn't find matching local records in **\(scope.rawValue)** for *\"\(question)\"*.\n\n\(suggestion)"
        }

        let calendarItems = citations.filter { $0.sourceType == "calendar" }
        let activityItems = citations.filter { $0.sourceType == "activity" || $0.sourceType == "screen" }
        let talkItems = citations.filter { $0.sourceType == "transcript" || $0.sourceType == "scratchpad" }
        let taskItems = citations.filter { $0.sourceType == "task" }

        var sections: [String] = []
        sections.append("## Summary\nFound **\(citations.count)** relevant local record(s) in **\(scope.rawValue)** for *\"\(question)\"*.")

        if !calendarItems.isEmpty {
            let lines = calendarItems.map { "- **\($0.title)** (\($0.subtitle)) [\($0.index)]" }
            sections.append("### Schedule & Meetings\n" + lines.joined(separator: "\n"))
        }
        if !activityItems.isEmpty {
            let lines = activityItems.map { item in
                let snippet = cleanSnippet(item.excerpt, limit: 120)
                return "- **\(item.title)** — \(snippet) [\(item.index)]"
            }
            sections.append("### Activity & Screen\n" + lines.joined(separator: "\n"))
        }
        if !talkItems.isEmpty {
            let lines = talkItems.map { item in
                let snippet = cleanSnippet(item.excerpt, limit: 140)
                return "- **\(item.subtitle):** \(snippet) [\(item.index)]"
            }
            sections.append("### Transcripts & Notes\n" + lines.joined(separator: "\n"))
        }
        if !taskItems.isEmpty {
            let lines = taskItems.map { item in
                let detail = cleanSnippet(item.excerpt, limit: 100)
                if detail.isEmpty || detail == item.title {
                    return "- **\(item.title)** (\(item.subtitle)) [\(item.index)]"
                }
                return "- **\(item.title)** — \(detail) [\(item.index)]"
            }
            sections.append("### Tasks\n" + lines.joined(separator: "\n"))
        }

        sections.append("Instant on-device search result — download a local GGUF model in **Settings → Models** for full AI synthesis.")
        return sections.joined(separator: "\n\n")
    }

    private static func cleanSnippet(_ raw: String, limit: Int) -> String {
        let single = raw
            .replacingOccurrences(of: "«", with: "")
            .replacingOccurrences(of: "»", with: "")
            .replacingOccurrences(of: "\n", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if single.count <= limit { return single }
        return String(single.prefix(limit)).trimmingCharacters(in: .whitespaces) + "…"
    }

    // MARK: - Retrieval + Grounded Generation

    public func retrieveCitations(
        question: String,
        scope: AskTimeScope,
        calendarEvents: [CalendarMeetingEvent],
        now: Date = Date()
    ) async -> [MemoryCitation] {
        let range = Self.dateRange(for: scope, question: question, now: now)
        let terms = Self.extractSearchTerms(from: question)
        let broad = Self.isBroadQuestion(question)

        var candidates: [MemoryCitation] = []
        var seenKeys: Set<String> = []
        let timeFormatter = DateFormatter()
        timeFormatter.timeStyle = .short
        timeFormatter.dateStyle = scope == .today ? .none : .short

        func appendCandidate(
            sourceType: String,
            sourceId: String,
            sessionId: String?,
            title: String,
            subtitle: String,
            excerpt: String,
            occurredAt: Date
        ) {
            let key = "\(sourceType):\(sourceId)"
            guard seenKeys.insert(key).inserted else { return }
            candidates.append(
                MemoryCitation(
                    index: 0,
                    sourceType: sourceType,
                    sourceId: sourceId,
                    sessionId: sessionId,
                    title: title,
                    subtitle: subtitle,
                    excerpt: excerpt,
                    occurredAt: occurredAt
                )
            )
        }

        // 1. Targeted FTS5 OR search across all local records
        if !terms.isEmpty {
            let hits = (try? await database.searchAnyKeyword(
                terms: terms,
                since: range.start,
                until: range.end,
                limit: 16
            )) ?? []

            for hit in hits {
                var resolvedSessionId: String?
                if hit.sourceType == "transcript" || hit.sourceType == "scratchpad" {
                    if let target = try? await database.resolveNavigationTarget(sourceType: hit.sourceType, sourceId: hit.sourceId),
                       case .session(let sid, _, _) = target {
                        resolvedSessionId = sid
                    }
                }
                let when = timeFormatter.string(from: hit.occurredAt)
                let sub = hit.speakerOrApp.isEmpty ? when : "\(hit.speakerOrApp) · \(when)"
                appendCandidate(
                    sourceType: hit.sourceType,
                    sourceId: hit.sourceId,
                    sessionId: resolvedSessionId,
                    title: hit.title,
                    subtitle: sub,
                    excerpt: hit.snippet,
                    occurredAt: hit.occurredAt
                )
            }
        }

        // 2. Include relevant Calendar events in range
        let calWindowStart = range.start ?? .distantPast
        let calWindowEnd = range.end ?? .distantFuture
        for event in calendarEvents {
            guard event.endDate >= calWindowStart && event.startDate <= calWindowEnd else { continue }
            let haystack = "\(event.title) \(event.attendeeNames.joined(separator: " ")) \(event.calendarTitle)".lowercased()
            let matchesTerms = terms.isEmpty || broad || terms.contains { haystack.contains($0) }
            guard matchesTerms else { continue }
            let attendeeSummary = event.attendeeNames.isEmpty ? event.calendarTitle : event.attendeeNames.prefix(3).joined(separator: ", ")
            appendCandidate(
                sourceType: "calendar",
                sourceId: event.id,
                sessionId: nil,
                title: event.title,
                subtitle: "\(event.timeRangeLabel)",
                excerpt: "\(event.calendarTitle) — \(attendeeSummary)",
                occurredAt: event.startDate
            )
        }

        // 3. Supplement with recent records if hits are sparse or question is broad
        if candidates.count < 8 || broad {
            let fetchStart = range.start ?? now.addingTimeInterval(-30 * 86_400)
            let fetchEnd = range.end ?? now.addingTimeInterval(86_400)

            let cards = (try? await database.fetchActivityCards(from: fetchStart, to: fetchEnd, limit: 8)) ?? []
            for card in cards {
                appendCandidate(
                    sourceType: "activity",
                    sourceId: card.id,
                    sessionId: card.sessionId,
                    title: card.title,
                    subtitle: "\(card.primaryApp) · \(timeFormatter.string(from: card.startedAt))",
                    excerpt: card.summary,
                    occurredAt: card.startedAt
                )
            }

            let tasks = (try? await database.fetchTaskItems()) ?? []
            let filteredTasks = tasks.filter { item in
                guard let start = range.start else { return true }
                return item.updatedAt >= start || item.bucket != .did
            }
            for task in filteredTasks.prefix(8) {
                appendCandidate(
                    sourceType: "task",
                    sourceId: task.id,
                    sessionId: nil,
                    title: task.title,
                    subtitle: task.bucket.displayName,
                    excerpt: task.details.isEmpty ? task.title : task.details,
                    occurredAt: task.updatedAt
                )
            }

            let transcripts = (try? await database.fetchTranscripts(from: fetchStart, to: fetchEnd, limit: 8)) ?? []
            for tx in transcripts.reversed().prefix(6) {
                appendCandidate(
                    sourceType: "transcript",
                    sourceId: tx.id,
                    sessionId: tx.sessionId,
                    title: "\(tx.speaker.displayName) transcript",
                    subtitle: "\(tx.speaker.displayName) · \(timeFormatter.string(from: tx.startedAt))",
                    excerpt: tx.text,
                    occurredAt: tx.startedAt
                )
            }

            let notes = (try? await database.fetchScratchpadNotes(from: fetchStart, to: fetchEnd, limit: 6)) ?? []
            for note in notes {
                appendCandidate(
                    sourceType: "scratchpad",
                    sourceId: note.id,
                    sessionId: note.sessionId,
                    title: "Scratchpad note",
                    subtitle: timeFormatter.string(from: note.createdAt),
                    excerpt: note.content,
                    occurredAt: note.createdAt
                )
            }

            let screens = (try? await database.fetchScreenEvents(from: fetchStart, to: fetchEnd, appName: nil, limit: 6)) ?? []
            for event in screens.reversed().prefix(4) {
                appendCandidate(
                    sourceType: "screen",
                    sourceId: event.id,
                    sessionId: event.sessionId,
                    title: "\(event.appName) — \(event.windowTitle)",
                    subtitle: "\(event.appName) · \(timeFormatter.string(from: event.capturedAt))",
                    excerpt: event.extractedText,
                    occurredAt: event.capturedAt
                )
            }
        }

        // Cap to top 12 and assign 1-based citation numbers.
        return candidates.prefix(12).enumerated().map { offset, item in
            MemoryCitation(
                index: offset + 1,
                sourceType: item.sourceType,
                sourceId: item.sourceId,
                sessionId: item.sessionId,
                title: item.title,
                subtitle: item.subtitle,
                excerpt: item.excerpt,
                occurredAt: item.occurredAt
            )
        }
    }

    public func ask(
        question: String,
        scope: AskTimeScope,
        history: [AskChatMessage],
        calendarEvents: [CalendarMeetingEvent],
        tierConfig: TierConfiguration,
        llmModelURL: URL?,
        onCitationsReady: @escaping @Sendable ([MemoryCitation]) -> Void,
        onToken: @escaping @Sendable (String) -> Void
    ) async -> AskPulseeResponse {
        let citations = await retrieveCitations(
            question: question,
            scope: scope,
            calendarEvents: calendarEvents
        )
        onCitationsReady(citations)

        if let modelURL = llmModelURL,
           FileManager.default.fileExists(atPath: modelURL.path),
           !citations.isEmpty {
            let historyPairs: [(role: String, text: String)] = history.map {
                (role: $0.role.rawValue, text: $0.text)
            }
            if let answer = try? await llmEngine.answerMemoryQuestion(
                question: question,
                history: historyPairs,
                citations: citations,
                timeScopeLabel: scope.rawValue,
                tierConfig: tierConfig,
                modelURL: modelURL,
                onToken: onToken
            ) {
                let trimmed = answer.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty {
                    return AskPulseeResponse(
                        answerMarkdown: trimmed,
                        citations: citations,
                        usedLLM: true
                    )
                }
            }
        }

        let heuristic = Self.buildHeuristicAnswer(
            question: question,
            scope: scope,
            citations: citations
        )
        return AskPulseeResponse(
            answerMarkdown: heuristic,
            citations: citations,
            usedLLM: false
        )
    }
}

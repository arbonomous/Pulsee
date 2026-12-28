import Foundation

// MARK: - Core Enums

public enum Speaker: String, Codable, CaseIterable, Sendable, Hashable {
    case me = "Me"
    case them = "Them"

    public var displayName: String { rawValue }
}

public enum CaptureMode: String, Codable, CaseIterable, Sendable, Hashable, Identifiable {
    case full = "full"
    case audioOnly = "audio_only"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .full: return "Audio + Screen"
        case .audioOnly: return "Audio Only"
        }
    }

    public var shortDescription: String {
        switch self {
        case .full: return "Dual-track audio + event-driven Accessibility/OCR screen context"
        case .audioOnly: return "Dual-track audio only (no screen capture overhead)"
        }
    }
}

public enum ExtractionSource: String, Codable, Sendable, Hashable {
    case accessibility = "accessibility"
    case visionOCR = "vision_ocr"
    case windowMetadata = "window_metadata"

    public var displayName: String {
        switch self {
        case .accessibility: return "Accessibility"
        case .visionOCR: return "Vision OCR"
        case .windowMetadata: return "App Only"
        }
    }

    public var systemImage: String {
        switch self {
        case .accessibility: return "accessibility"
        case .visionOCR: return "text.viewfinder"
        case .windowMetadata: return "macwindow"
        }
    }
}

public enum ActivityCategory: String, Codable, CaseIterable, Sendable, Hashable {
    case meeting = "meeting"
    case coding = "coding"
    case writing = "writing"
    case browsing = "browsing"
    case communication = "communication"
    case planning = "planning"
    case other = "other"

    public var displayName: String {
        rawValue.capitalized
    }

    public var systemImage: String {
        switch self {
        case .meeting: return "person.2.wave.2"
        case .coding: return "chevron.left.forwardslash.chevron.right"
        case .writing: return "doc.text"
        case .browsing: return "globe"
        case .communication: return "bubble.left.and.bubble.right"
        case .planning: return "checklist"
        case .other: return "square.grid.2x2"
        }
    }
}

public enum TaskBucket: String, Codable, CaseIterable, Sendable, Hashable, Identifiable {
    case did = "did"
    case doing = "doing"
    case needToDo = "need_to_do"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .did: return "Did"
        case .doing: return "Doing"
        case .needToDo: return "Need to Do"
        }
    }

    public var systemImage: String {
        switch self {
        case .did: return "checkmark.circle.fill"
        case .doing: return "clock.arrow.circlepath"
        case .needToDo: return "circle.dashed"
        }
    }
}

public enum TaskPriority: String, Codable, CaseIterable, Sendable, Hashable {
    case low = "low"
    case medium = "medium"
    case high = "high"

    public var displayName: String { rawValue.capitalized }
}

public enum TaskSourceType: String, Codable, Sendable, Hashable {
    case rollup = "rollup"
    case manual = "manual"
}

public enum MainTab: String, CaseIterable, Identifiable, Sendable {
    case live = "Live / Notes"
    case timeline = "Timeline"
    case tasks = "Tasks"
    case ask = "Ask Pulsee"

    public var id: String { rawValue }

    public var systemImage: String {
        switch self {
        case .live: return "waveform.and.mic"
        case .timeline: return "timeline.selection"
        case .tasks: return "checklist"
        case .ask: return "sparkles"
        }
    }
}

// MARK: - Domain Records

public struct CaptureSession: Identifiable, Codable, Sendable, Hashable {
    public let id: String
    public let startedAt: Date
    public var endedAt: Date?
    public var mode: CaptureMode
    public var title: String
    public var notesMarkdown: String

    public init(
        id: String = UUID().uuidString,
        startedAt: Date = Date(),
        endedAt: Date? = nil,
        mode: CaptureMode = .full,
        title: String = "Session",
        notesMarkdown: String = ""
    ) {
        self.id = id
        self.startedAt = startedAt
        self.endedAt = endedAt
        self.mode = mode
        self.title = title
        self.notesMarkdown = notesMarkdown
    }
}

public struct TranscriptChunk: Identifiable, Codable, Sendable, Hashable {
    public let id: String
    public let sessionId: String
    public let speaker: Speaker
    public let text: String
    public let startedAt: Date
    public let endedAt: Date
    public let confidence: Float
    public let modelId: String

    public init(
        id: String = UUID().uuidString,
        sessionId: String,
        speaker: Speaker,
        text: String,
        startedAt: Date,
        endedAt: Date,
        confidence: Float = 1.0,
        modelId: String = ""
    ) {
        self.id = id
        self.sessionId = sessionId
        self.speaker = speaker
        self.text = text
        self.startedAt = startedAt
        self.endedAt = endedAt
        self.confidence = confidence
        self.modelId = modelId
    }
}

public struct ScreenEvent: Identifiable, Codable, Sendable, Hashable {
    public let id: String
    public let sessionId: String?
    public let appBundleId: String
    public let appName: String
    public let windowTitle: String
    public let displayId: UInt32
    public let extractedText: String
    public let extractionSource: ExtractionSource
    public let contentHash: String
    public let capturedAt: Date

    public init(
        id: String = UUID().uuidString,
        sessionId: String? = nil,
        appBundleId: String,
        appName: String,
        windowTitle: String,
        displayId: UInt32,
        extractedText: String,
        extractionSource: ExtractionSource,
        contentHash: String,
        capturedAt: Date = Date()
    ) {
        self.id = id
        self.sessionId = sessionId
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

public struct ScratchpadNote: Identifiable, Codable, Sendable, Hashable {
    public let id: String
    public let sessionId: String?
    public var content: String
    public let createdAt: Date

    public init(
        id: String = UUID().uuidString,
        sessionId: String? = nil,
        content: String,
        createdAt: Date = Date()
    ) {
        self.id = id
        self.sessionId = sessionId
        self.content = content
        self.createdAt = createdAt
    }
}

public struct ActivityCard: Identifiable, Codable, Sendable, Hashable {
    public let id: String
    public let sessionId: String?
    public var title: String
    public var summary: String
    public var category: ActivityCategory
    public var primaryApp: String
    public let startedAt: Date
    public let endedAt: Date
    public let sourceCount: Int

    public init(
        id: String = UUID().uuidString,
        sessionId: String? = nil,
        title: String,
        summary: String,
        category: ActivityCategory,
        primaryApp: String,
        startedAt: Date,
        endedAt: Date,
        sourceCount: Int = 1
    ) {
        self.id = id
        self.sessionId = sessionId
        self.title = title
        self.summary = summary
        self.category = category
        self.primaryApp = primaryApp
        self.startedAt = startedAt
        self.endedAt = endedAt
        self.sourceCount = sourceCount
    }
}

public struct TaskItem: Identifiable, Codable, Sendable, Hashable {
    public let id: String
    public var title: String
    public var details: String
    public var bucket: TaskBucket
    public var priority: TaskPriority
    public var sourceType: TaskSourceType
    public var sourceRefId: String?
    public let createdAt: Date
    public var updatedAt: Date

    public init(
        id: String = UUID().uuidString,
        title: String,
        details: String = "",
        bucket: TaskBucket,
        priority: TaskPriority = .medium,
        sourceType: TaskSourceType = .rollup,
        sourceRefId: String? = nil,
        createdAt: Date = Date(),
        updatedAt: Date = Date()
    ) {
        self.id = id
        self.title = title
        self.details = details
        self.bucket = bucket
        self.priority = priority
        self.sourceType = sourceType
        self.sourceRefId = sourceRefId
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }
}

public struct ExclusionRule: Identifiable, Codable, Sendable, Hashable {
    public let id: String
    public var bundleId: String
    public var appName: String
    public var windowTitlePattern: String?
    public var isEnabled: Bool
    public let createdAt: Date

    public init(
        id: String = UUID().uuidString,
        bundleId: String,
        appName: String,
        windowTitlePattern: String? = nil,
        isEnabled: Bool = true,
        createdAt: Date = Date()
    ) {
        self.id = id
        self.bundleId = bundleId
        self.appName = appName
        self.windowTitlePattern = windowTitlePattern
        self.isEnabled = isEnabled
        self.createdAt = createdAt
    }
}

public struct SearchResult: Identifiable, Sendable, Hashable {
    public let id: String
    public let sourceType: String
    public let sourceId: String
    public let title: String
    public let snippet: String
    public let speakerOrApp: String
    public let occurredAt: Date
    public let rank: Double

    public init(
        sourceType: String,
        sourceId: String,
        title: String,
        snippet: String,
        speakerOrApp: String,
        occurredAt: Date,
        rank: Double
    ) {
        self.id = "\(sourceType):\(sourceId)"
        self.sourceType = sourceType
        self.sourceId = sourceId
        self.title = title
        self.snippet = snippet
        self.speakerOrApp = speakerOrApp
        self.occurredAt = occurredAt
        self.rank = rank
    }

    public var sourceDisplayName: String {
        switch sourceType {
        case "transcript": return "Transcript"
        case "screen": return "Screen"
        case "scratchpad": return "Scratchpad"
        case "activity": return "Activity"
        case "task": return "Task"
        case "calendar": return "Calendar"
        default: return sourceType.capitalized
        }
    }
}

public enum LiveFeedSegmentKind: String, Sendable, Equatable {
    case transcript
    case screen
}

public enum AskTimeScope: String, CaseIterable, Identifiable, Sendable {
    case today = "Today"
    case last7Days = "7 Days"
    case allTime = "All Time"

    public var id: String { rawValue }
}

public enum AskMessageRole: String, Sendable, Equatable {
    case user
    case assistant
}

public struct MemoryCitation: Identifiable, Sendable, Hashable {
    public let id: String
    public let index: Int
    public let sourceType: String
    public let sourceId: String
    public let sessionId: String?
    public let title: String
    public let subtitle: String
    public let excerpt: String
    public let occurredAt: Date

    public init(
        index: Int,
        sourceType: String,
        sourceId: String,
        sessionId: String? = nil,
        title: String,
        subtitle: String,
        excerpt: String,
        occurredAt: Date
    ) {
        self.id = "\(sourceType):\(sourceId)"
        self.index = index
        self.sourceType = sourceType
        self.sourceId = sourceId
        self.sessionId = sessionId
        self.title = title
        self.subtitle = subtitle
        self.excerpt = excerpt
        self.occurredAt = occurredAt
    }

    public var sourceDisplayName: String {
        switch sourceType {
        case "transcript": return "Transcript"
        case "screen": return "Screen"
        case "scratchpad": return "Scratchpad"
        case "activity": return "Activity"
        case "task": return "Task"
        case "calendar": return "Calendar"
        default: return sourceType.capitalized
        }
    }
}

public struct AskChatMessage: Identifiable, Sendable, Equatable {
    public let id: String
    public let role: AskMessageRole
    public var text: String
    public var citations: [MemoryCitation]
    public var usedLLM: Bool
    public var isStreaming: Bool
    public let createdAt: Date

    public init(
        id: String = UUID().uuidString,
        role: AskMessageRole,
        text: String,
        citations: [MemoryCitation] = [],
        usedLLM: Bool = false,
        isStreaming: Bool = false,
        createdAt: Date = Date()
    ) {
        self.id = id
        self.role = role
        self.text = text
        self.citations = citations
        self.usedLLM = usedLLM
        self.isStreaming = isStreaming
        self.createdAt = createdAt
    }
}

public enum SearchNavigationTarget: Sendable, Equatable {
    case session(sessionId: String, highlightTranscriptId: String?, highlightScratchpadId: String?)
    case liveScreen(eventId: String, sessionId: String?, occurredAt: Date)
    case liveScratchpad(noteId: String)
    case timelineCard(cardId: String, date: Date)
    case task(taskId: String, bucket: TaskBucket)
    case calendarDay(date: Date)
}

// MARK: - Pipeline Transfer Types

public struct AudioChunk: Sendable {
    public let id: String
    public let speaker: Speaker
    public let samples: [Float]
    public let startedAt: Date
    public let endedAt: Date
    public let rmsLevel: Float

    public init(
        id: String = UUID().uuidString,
        speaker: Speaker,
        samples: [Float],
        startedAt: Date,
        endedAt: Date,
        rmsLevel: Float
    ) {
        self.id = id
        self.speaker = speaker
        self.samples = samples
        self.startedAt = startedAt
        self.endedAt = endedAt
        self.rmsLevel = rmsLevel
    }

    public var durationSeconds: Double {
        Double(samples.count) / 16_000.0
    }
}

public struct SynthesizedActivityCard: Sendable, Codable, Hashable {
    public let title: String
    public let summary: String
    public let category: ActivityCategory
    public let primaryApp: String
    public let startedAt: Date
    public let endedAt: Date
    public let sourceCount: Int

    public init(
        title: String,
        summary: String,
        category: ActivityCategory,
        primaryApp: String,
        startedAt: Date,
        endedAt: Date,
        sourceCount: Int = 1
    ) {
        self.title = title
        self.summary = summary
        self.category = category
        self.primaryApp = primaryApp
        self.startedAt = startedAt
        self.endedAt = endedAt
        self.sourceCount = sourceCount
    }
}

public struct SynthesizedTaskEntry: Sendable, Codable, Hashable {
    public let title: String
    public let details: String
    public let priority: TaskPriority

    public init(title: String, details: String = "", priority: TaskPriority = .medium) {
        self.title = title
        self.details = details
        self.priority = priority
    }
}

public struct RollupSynthesisResult: Sendable, Codable, Hashable {
    public let activityCards: [SynthesizedActivityCard]
    public let didTasks: [SynthesizedTaskEntry]
    public let doingTasks: [SynthesizedTaskEntry]
    public let needToDoTasks: [SynthesizedTaskEntry]
    public let completedExistingTitles: [String]

    public init(
        activityCards: [SynthesizedActivityCard] = [],
        didTasks: [SynthesizedTaskEntry] = [],
        doingTasks: [SynthesizedTaskEntry] = [],
        needToDoTasks: [SynthesizedTaskEntry] = [],
        completedExistingTitles: [String] = []
    ) {
        self.activityCards = activityCards
        self.didTasks = didTasks
        self.doingTasks = doingTasks
        self.needToDoTasks = needToDoTasks
        self.completedExistingTitles = completedExistingTitles
    }
}

// MARK: - App Storage Directories

public enum AppDirectories {
    public static var appSupportURL: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support", isDirectory: true)
        return base.appendingPathComponent("Pulsee", isDirectory: true)
    }

    public static var modelsURL: URL {
        appSupportURL.appendingPathComponent("Models", isDirectory: true)
    }

    public static var databaseURL: URL {
        appSupportURL.appendingPathComponent("pulsee.db", isDirectory: false)
    }

    public static var modelManifestURL: URL {
        modelsURL.appendingPathComponent("manifest.json", isDirectory: false)
    }

    public static func ensureDirectoriesExist() throws {
        let fm = FileManager.default
        try fm.createDirectory(at: appSupportURL, withIntermediateDirectories: true, attributes: nil)
        try fm.createDirectory(at: modelsURL, withIntermediateDirectories: true, attributes: nil)
    }
}

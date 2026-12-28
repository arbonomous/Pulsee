import XCTest
@testable import Pulsee

final class PulseeTests: XCTestCase {

    // MARK: - HardwareProfiler Policy Tests

    func testRecommendTierAppleSilicon() {
        let gb: UInt64 = 1024 * 1024 * 1024
        XCTAssertEqual(HardwareProfiler.recommendTier(ramBytes: 8 * gb, architecture: .arm64), .lite)
        XCTAssertEqual(HardwareProfiler.recommendTier(ramBytes: 16 * gb, architecture: .arm64), .balanced)
        XCTAssertEqual(HardwareProfiler.recommendTier(ramBytes: 24 * gb, architecture: .arm64), .balanced)
        XCTAssertEqual(HardwareProfiler.recommendTier(ramBytes: 32 * gb, architecture: .arm64), .pro)
        XCTAssertEqual(HardwareProfiler.recommendTier(ramBytes: 64 * gb, architecture: .arm64), .pro)
        XCTAssertEqual(HardwareProfiler.recommendTier(ramBytes: 128 * gb, architecture: .arm64), .pro)
    }

    func testRecommendTierIntelAlwaysLite() {
        let gb: UInt64 = 1024 * 1024 * 1024
        XCTAssertEqual(HardwareProfiler.recommendTier(ramBytes: 8 * gb, architecture: .x86_64), .lite)
        XCTAssertEqual(HardwareProfiler.recommendTier(ramBytes: 32 * gb, architecture: .x86_64), .lite)
        XCTAssertEqual(HardwareProfiler.recommendTier(ramBytes: 64 * gb, architecture: .x86_64), .lite)
    }

    func testPowerThrottleStateEvaluation() {
        let gb: Int64 = 1024 * 1024 * 1024

        XCTAssertEqual(
            HardwareProfiler.evaluateThrottleState(
                isOnBattery: false,
                isLowPowerMode: false,
                availableDiskBytes: 20 * gb,
                thermalState: .nominal
            ),
            .normal
        )

        let lowPowerBattery = HardwareProfiler.evaluateThrottleState(
            isOnBattery: true,
            isLowPowerMode: true,
            availableDiskBytes: 20 * gb,
            thermalState: .nominal
        )
        XCTAssertTrue(lowPowerBattery.isThrottled)

        let lowDisk = HardwareProfiler.evaluateThrottleState(
            isOnBattery: false,
            isLowPowerMode: false,
            availableDiskBytes: 4 * gb,
            thermalState: .nominal
        )
        XCTAssertTrue(lowDisk.isPaused)

        let criticalThermal = HardwareProfiler.evaluateThrottleState(
            isOnBattery: false,
            isLowPowerMode: false,
            availableDiskBytes: 50 * gb,
            thermalState: .critical
        )
        XCTAssertTrue(criticalThermal.isPaused)
    }

    // MARK: - DatabaseManager & FTS5 Tests

    func testDatabaseMigrationsSeedingAndFTS5Search() async throws {
        let db = try DatabaseManager(inMemory: true)

        let rules = try await db.fetchExclusionRules()
        XCTAssertGreaterThanOrEqual(rules.count, 5, "Default privacy exclusion rules should be seeded.")

        let session = CaptureSession(id: "sess-1", mode: .full, title: "Weekly Sync")
        try await db.createSession(session)

        let tx = TranscriptChunk(
            id: "tx-1",
            sessionId: "sess-1",
            speaker: .them,
            text: "Let's finalize the architecture migration before Friday.",
            startedAt: Date(timeIntervalSince1970: 1_700_000_000),
            endedAt: Date(timeIntervalSince1970: 1_700_000_008)
        )
        try await db.insertTranscript(tx)

        let screen = ScreenEvent(
            id: "scr-1",
            sessionId: "sess-1",
            appBundleId: "com.apple.dt.Xcode",
            appName: "Xcode",
            windowTitle: "DatabaseManager.swift",
            displayId: 1,
            extractedText: "Implementing SQLite FTS5 indexing triggers for offline search.",
            extractionSource: .accessibility,
            contentHash: "abc123",
            capturedAt: Date(timeIntervalSince1970: 1_700_000_010)
        )
        try await db.insertScreenEvent(screen)

        let note = ScratchpadNote(
            id: "note-1",
            sessionId: "sess-1",
            content: "TODO: Benchmark Distil-Whisper latency on M1 Air",
            createdAt: Date(timeIntervalSince1970: 1_700_000_012)
        )
        try await db.insertScratchpadNote(note)

        let card = ActivityCard(
            id: "card-1",
            sessionId: "sess-1",
            title: "Architecture Migration Review",
            summary: "Discussed SQLite FTS5 schema and latency targets.",
            category: .meeting,
            primaryApp: "Xcode",
            startedAt: Date(timeIntervalSince1970: 1_700_000_000),
            endedAt: Date(timeIntervalSince1970: 1_700_000_300)
        )
        try await db.insertActivityCard(card)

        let task = TaskItem(
            id: "task-1",
            title: "Ship offline search",
            details: "Verify FTS5 ranking",
            bucket: .doing,
            priority: .high
        )
        try await db.upsertTaskItem(task)

        // Query sanitization with punctuation and reserved operators
        let sanitized = DatabaseManager.sanitizeFTSQuery("FTS5: offline (OR) search!")
        XCTAssertEqual(sanitized, "\"FTS5\"* AND \"offline\"* AND \"OR\"* AND \"search\"*")

        let archHits = try await db.search(query: "architecture migration")
        XCTAssertFalse(archHits.isEmpty)

        let ftsHits = try await db.search(query: "FTS5!")
        XCTAssertGreaterThanOrEqual(ftsHits.count, 2)

        // Verify delete trigger removes task from FTS5 index
        try await db.deleteTaskItem(id: "task-1")
        let afterDelete = try await db.search(query: "Ship offline")
        XCTAssertFalse(afterDelete.contains(where: { $0.sourceId == "task-1" }))

        // Export Markdown includes Did/Doing/Need to Do headings
        let md = try await db.exportDayMarkdown(for: Date(timeIntervalSince1970: 1_700_000_000))
        XCTAssertTrue(md.contains("## Did"))
        XCTAssertTrue(md.contains("## Doing"))
        XCTAssertTrue(md.contains("## Need to Do"))
        XCTAssertTrue(md.contains("Architecture Migration Review"))

        await db.close()
    }

    // MARK: - Audio Ring Buffer & Chunk Accumulator Tests

    func testRealTimeAudioRingBufferWrapAndOverflow() {
        let ring = RealTimeAudioRingBuffer(capacity: 1024)
        let first = (0..<600).map { Float($0) }
        _ = first.withUnsafeBufferPointer { ptr in
            ring.write(from: ptr.baseAddress!, count: ptr.count)
        }
        XCTAssertEqual(ring.availableFrames, 600)

        let second = (600..<1200).map { Float($0) }
        _ = second.withUnsafeBufferPointer { ptr in
            ring.write(from: ptr.baseAddress!, count: ptr.count)
        }
        XCTAssertEqual(ring.availableFrames, 1024)
        XCTAssertEqual(ring.droppedFrames, 176)

        let drained = ring.read(maxFrames: 1024)
        XCTAssertEqual(drained.count, 1024)
        XCTAssertEqual(drained.first, 176)
        XCTAssertEqual(drained.last, 1199)
    }

    func testAudioChunkAccumulatorSilenceGatingAndChunkBounds() {
        let accum = AudioChunkAccumulator(
            speaker: .me,
            minSeconds: 5.0,
            targetSeconds: 8.0,
            maxSeconds: 10.0,
            pauseSplitSeconds: 1.0
        )

        // Pure silence for 11 seconds should emit zero chunks.
        let silence = [Float](repeating: 0.0, count: 16_000 * 11)
        XCTAssertTrue(accum.append(samples: silence).isEmpty)

        // Speech signal for 10.5 seconds should emit 1 chunk of maxChunkSamples (10s).
        let tone = (0..<(16_000 * 10 + 8_000)).map { Float(sin(Double($0) * 0.08)) * 0.25 }
        let emitted = accum.append(samples: tone)
        XCTAssertEqual(emitted.count, 1)
        XCTAssertEqual(emitted[0].samples.count, 160_000)
        XCTAssertEqual(emitted[0].speaker, .me)
    }

    // MARK: - LLM Rollup JSON Parser Tests

    func testParseRollupJSONCleanAndFenced() {
        let clean = """
        {
          "activity_cards": [
            {
              "title": "Design Review",
              "summary": "Reviewed SwiftUI layout and permissions.",
              "category": "meeting",
              "primary_app": "Zoom"
            }
          ],
          "task_updates": {
            "did": [{"title": "Finished HardwareProfiler", "details": "Tests passing", "priority": "high"}],
            "doing": [{"title": "Implement Process Tap", "details": "", "priority": "medium"}],
            "need_to_do": ["Write README"],
            "completed_existing_titles": ["Scaffold Package.swift"]
          }
        }
        """

        let parsed = LocalLLMEngine.parseRollupJSON(clean)
        XCTAssertEqual(parsed.activityCards.count, 1)
        XCTAssertEqual(parsed.activityCards[0].category, .meeting)
        XCTAssertEqual(parsed.didTasks.count, 1)
        XCTAssertEqual(parsed.doingTasks.count, 1)
        XCTAssertEqual(parsed.needToDoTasks.first?.title, "Write README")
        XCTAssertEqual(parsed.completedExistingTitles, ["Scaffold Package.swift"])

        let fenced = "Here is the summary:\n```json\n\(clean)\n```\nHope this helps!"
        let parsedFenced = LocalLLMEngine.parseRollupJSON(fenced)
        XCTAssertEqual(parsedFenced.activityCards.count, 1)
        XCTAssertEqual(parsedFenced.didTasks.count, 1)

        let garbage = "Sorry, I could not parse anything."
        let empty = LocalLLMEngine.parseRollupJSON(garbage)
        XCTAssertTrue(empty.activityCards.isEmpty)
        XCTAssertTrue(empty.needToDoTasks.isEmpty)
    }

    // MARK: - Exclusion Matcher Tests

    func testExclusionMatcher() {
        let rules = [
            ExclusionRule(bundleId: "com.1password.1password", appName: "1Password", windowTitlePattern: nil, isEnabled: true),
            ExclusionRule(bundleId: "*", appName: "Any Browser", windowTitlePattern: "Incognito", isEnabled: true),
            ExclusionRule(bundleId: "com.example.disabled", appName: "DisabledApp", windowTitlePattern: nil, isEnabled: false)
        ]

        // Self-exclusion always applies.
        XCTAssertTrue(ExclusionMatcher.isExcluded(bundleID: "com.pulsee.app", appName: "Pulsee", windowTitle: "Main", rules: rules))
        // Bundle ID match.
        XCTAssertTrue(ExclusionMatcher.isExcluded(bundleID: "com.1password.1password", appName: "1Password 8", windowTitle: "Vault", rules: rules))
        // Window title pattern match (case-insensitive).
        XCTAssertTrue(ExclusionMatcher.isExcluded(bundleID: "com.google.Chrome", appName: "Google Chrome", windowTitle: "Banking — incognito window", rules: rules))
        // Disabled rule must not exclude.
        XCTAssertFalse(ExclusionMatcher.isExcluded(bundleID: "com.example.disabled", appName: "DisabledApp", windowTitle: "Work", rules: rules))
        // Regular coding app is not excluded.
        XCTAssertFalse(ExclusionMatcher.isExcluded(bundleID: "com.apple.dt.Xcode", appName: "Xcode", windowTitle: "PulseeApp.swift", rules: rules))
    }

    // MARK: - Heuristic Rollup Tests

    func testHeuristicRollupExtractsTodos() {
        let notes = [
            ScratchpadNote(content: "Good call\nTODO: Send follow-up email\n- [ ] Update CI matrix\nAction: Fix mic switch crash")
        ]
        let events = [
            ScreenEvent(
                appBundleId: "com.apple.dt.Xcode",
                appName: "Xcode",
                windowTitle: "Pulsee.xcodeproj",
                displayId: 1,
                extractedText: "SwiftUI build succeeded",
                extractionSource: .accessibility,
                contentHash: "hash1"
            )
        ]

        let result = RollupEngine.heuristicRollup(transcripts: [], screenEvents: events, scratchpadNotes: notes)
        XCTAssertEqual(result.activityCards.count, 1)
        XCTAssertEqual(result.activityCards[0].category, .coding)
        XCTAssertEqual(result.needToDoTasks.count, 3)
    }

    func testFetchRecentScreenEventsAndWindowMetadataSource() async throws {
        let db = try DatabaseManager(inMemory: true)
        let older = ScreenEvent(
            id: "scr-old",
            appBundleId: "com.apple.mail",
            appName: "Mail",
            windowTitle: "Inbox",
            displayId: 1,
            extractedText: "Active window: Mail — Inbox",
            extractionSource: .windowMetadata,
            contentHash: "h1",
            capturedAt: Date(timeIntervalSince1970: 1_700_000_001)
        )
        let newer = ScreenEvent(
            id: "scr-new",
            appBundleId: "com.google.Chrome",
            appName: "Google Chrome",
            windowTitle: "Gmail - Inbox",
            displayId: 1,
            extractedText: "URL: mail.google.com/mail/u/0/\nMeeting follow-up thread",
            extractionSource: .accessibility,
            contentHash: "h2",
            capturedAt: Date(timeIntervalSince1970: 1_700_000_020)
        )
        try await db.insertScreenEvent(older)
        try await db.insertScreenEvent(newer)

        let recent = try await db.fetchRecentScreenEvents(limit: 10)
        XCTAssertEqual(recent.count, 2)
        XCTAssertEqual(recent[0].id, "scr-new")
        XCTAssertEqual(recent[1].id, "scr-old")
        XCTAssertEqual(recent[1].extractionSource, .windowMetadata)

        let hits = try await db.search(query: "Inbox")
        XCTAssertGreaterThanOrEqual(hits.count, 2)
        await db.close()
    }

    func testTextExtractorURLSanitization() {
        let sanitized = TextExtractor.sanitizeURLForContext("https://mail.google.com/mail/u/0/?authuser=1#inbox/abc123")
        XCTAssertEqual(sanitized, "mail.google.com/mail/u/0/")

        let rootOnly = TextExtractor.sanitizeURLForContext("https://example.com/?token=secret")
        XCTAssertEqual(rootOnly, "example.com")

        let filePath = TextExtractor.sanitizeURLForContext("file:///Users/dev/project/README.md?foo=bar#top")
        XCTAssertEqual(filePath, "file:///Users/dev/project/README.md")
    }

    func testScreenMetadataFallbackAndMultiAppEmailRollup() {
        let missingPermsText = ScreenObserver.buildMetadataFallbackText(
            appName: "Mail",
            windowTitle: "Inbox — All Mail",
            documentURL: nil,
            accessibilityGranted: false,
            screenRecordingGranted: false
        )
        XCTAssertTrue(missingPermsText.contains("Active window: Mail — Inbox — All Mail"))
        XCTAssertTrue(missingPermsText.contains("Settings → Permissions"))

        let withPermsText = ScreenObserver.buildMetadataFallbackText(
            appName: "Google Chrome",
            windowTitle: "Google Chrome",
            documentURL: "mail.google.com/mail/u/0/",
            accessibilityGranted: true,
            screenRecordingGranted: false
        )
        XCTAssertTrue(withPermsText.contains("Active app: Google Chrome"))
        XCTAssertTrue(withPermsText.contains("URL: mail.google.com/mail/u/0/"))
        XCTAssertFalse(withPermsText.contains("Settings → Permissions"))

        let events = [
            ScreenEvent(
                appBundleId: "com.google.Chrome",
                appName: "Google Chrome",
                windowTitle: "Inbox (3) - Gmail",
                displayId: 1,
                extractedText: "Unread emails",
                extractionSource: .accessibility,
                contentHash: "e1",
                capturedAt: Date(timeIntervalSince1970: 1_700_000_001)
            ),
            ScreenEvent(
                appBundleId: "com.apple.dt.Xcode",
                appName: "Xcode",
                windowTitle: "ScreenObserver.swift",
                displayId: 1,
                extractedText: "struct ScreenObservation",
                extractionSource: .accessibility,
                contentHash: "e2",
                capturedAt: Date(timeIntervalSince1970: 1_700_000_010)
            )
        ]
        let voiceNote = [
            TranscriptChunk(
                sessionId: "s1",
                speaker: .me,
                text: "Checking my emails now.",
                startedAt: Date(timeIntervalSince1970: 1_700_000_002),
                endedAt: Date(timeIntervalSince1970: 1_700_000_005)
            )
        ]

        let rollup = RollupEngine.heuristicRollup(transcripts: voiceNote, screenEvents: events, scratchpadNotes: [])
        XCTAssertEqual(rollup.activityCards.count, 2)
        XCTAssertEqual(rollup.activityCards[0].primaryApp, "Google Chrome")
        XCTAssertEqual(rollup.activityCards[0].category, .communication)
        XCTAssertEqual(rollup.activityCards[1].primaryApp, "Xcode")
        XCTAssertEqual(rollup.activityCards[1].category, .coding)
    }

    func testUpdateManagerHelpers() throws {
        // Git log parser
        let sampleLog = [
            "abc1234\u{1F}Fix screen awareness\u{1F}2 minutes ago",
            "",
            "malformed line without separator",
            "def5678\u{1F}Add in-app updater\u{1F}1 hour ago"
        ].joined(separator: "\n")
        let commits = UpdateManager.parseGitLogLines(sampleLog)
        XCTAssertEqual(commits.count, 2)
        XCTAssertEqual(commits[0].shortHash, "abc1234")
        XCTAssertEqual(commits[0].subject, "Fix screen awareness")
        XCTAssertEqual(commits[0].relativeDate, "2 minutes ago")
        XCTAssertEqual(commits[1].shortHash, "def5678")

        // Commit comparison
        let fullSHA = "abc1234567890def1234567890def1234567890d"
        XCTAssertFalse(UpdateManager.isUpdateAvailable(installedCommit: fullSHA, remoteCommit: fullSHA))
        XCTAssertFalse(UpdateManager.isUpdateAvailable(installedCommit: "abc1234", remoteCommit: fullSHA))
        XCTAssertTrue(UpdateManager.isUpdateAvailable(installedCommit: "1111111", remoteCommit: fullSHA))
        XCTAssertTrue(UpdateManager.isUpdateAvailable(installedCommit: nil, remoteCommit: fullSHA))

        // Repo directory validation
        let fm = FileManager.default
        let tempDir = fm.temporaryDirectory.appendingPathComponent("pulsee-update-test-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tempDir) }
        XCTAssertFalse(UpdateManager.validateRepoDirectory(tempDir))

        try fm.createDirectory(at: tempDir.appendingPathComponent(".git"), withIntermediateDirectories: true)
        try fm.createDirectory(at: tempDir.appendingPathComponent("Scripts"), withIntermediateDirectories: true)
        fm.createFile(atPath: tempDir.appendingPathComponent("Package.swift").path, contents: Data())
        fm.createFile(atPath: tempDir.appendingPathComponent("Scripts/package-app.sh").path, contents: Data())
        XCTAssertTrue(UpdateManager.validateRepoDirectory(tempDir))

        // Relaunch script quoting & commands
        let script = UpdateManager.buildRelaunchScript(
            oldPID: 4242,
            stagingAppPath: "/Users/O'Brien/My Apps/Pulsee.app.staging",
            targetAppPath: "/Users/O'Brien/My Apps/Pulsee.app",
            scriptPath: "/tmp/relaunch 'test'.sh"
        )
        XCTAssertTrue(script.contains("'/Users/O'\\''Brien/My Apps/Pulsee.app.staging'"))
        XCTAssertTrue(script.contains("'/Users/O'\\''Brien/My Apps/Pulsee.app'"))
        XCTAssertTrue(script.contains("rm -rf"))
        XCTAssertTrue(script.contains("mv "))
        XCTAssertTrue(script.contains("ditto "))
        XCTAssertTrue(script.contains("touch "))
        XCTAssertTrue(script.contains("lsregister"))
        XCTAssertTrue(script.contains("open "))
    }

    func testMeetingDetectorPatterns() {
        XCTAssertEqual(
            MeetingDetector.detectMeeting(bundleID: "us.zoom.xos", appName: "zoom.us", windowTitle: "Zoom Meeting")?.providerName,
            "Zoom"
        )
        XCTAssertNil(
            MeetingDetector.detectMeeting(bundleID: "us.zoom.xos", appName: "zoom.us", windowTitle: "Settings")
        )
        XCTAssertEqual(
            MeetingDetector.detectMeeting(bundleID: "com.google.Chrome", appName: "Google Chrome", windowTitle: "Meet - abc-defg-hij")?.providerName,
            "Google Meet"
        )
        XCTAssertEqual(
            MeetingDetector.detectMeeting(bundleID: "com.microsoft.teams2", appName: "Microsoft Teams", windowTitle: "Weekly Standup | Microsoft Teams")?.providerName,
            "Microsoft Teams"
        )
        XCTAssertEqual(
            MeetingDetector.detectMeeting(bundleID: "com.apple.FaceTime", appName: "FaceTime", windowTitle: "Alex")?.providerName,
            "FaceTime"
        )
        XCTAssertEqual(
            MeetingDetector.detectMeeting(bundleID: "com.tinyspeck.slackmacgap", appName: "Slack", windowTitle: "Huddle - #engineering")?.providerName,
            "Slack Huddle"
        )
        XCTAssertEqual(
            MeetingDetector.detectMeeting(bundleID: "com.cisco.webexmeetingsapp", appName: "Webex", windowTitle: "Product Call")?.providerName,
            "Webex"
        )
        XCTAssertEqual(
            MeetingDetector.detectMeeting(bundleID: "com.hnc.Discord", appName: "Discord", windowTitle: "Voice Connected - General")?.providerName,
            "Discord"
        )

        // Non-meeting apps and tabs must return nil.
        XCTAssertNil(MeetingDetector.detectMeeting(bundleID: "com.apple.mail", appName: "Mail", windowTitle: "Inbox"))
        XCTAssertNil(MeetingDetector.detectMeeting(bundleID: "com.apple.dt.Xcode", appName: "Xcode", windowTitle: "PulseeApp.swift"))
        XCTAssertNil(MeetingDetector.detectMeeting(bundleID: "com.google.Chrome", appName: "Google Chrome", windowTitle: "GitHub - arbonomous/Pulsee"))
    }

    func testWhisperPhantomTranscriptSuppression() {
        XCTAssertTrue(WhisperEngine.shouldSuppressPhantomTranscript(text: "I'm.", rmsLevel: 0.008, avgNoSpeechProb: 0.2))
        XCTAssertTrue(WhisperEngine.shouldSuppressPhantomTranscript(text: "Thanks.", rmsLevel: 0.005, avgNoSpeechProb: 0.3))
        XCTAssertTrue(WhisperEngine.shouldSuppressPhantomTranscript(text: "Okay", rmsLevel: 0.04, avgNoSpeechProb: 0.65))
        XCTAssertTrue(WhisperEngine.shouldSuppressPhantomTranscript(text: "a.", rmsLevel: 0.009, avgNoSpeechProb: 0.1))
        XCTAssertTrue(WhisperEngine.shouldSuppressPhantomTranscript(text: "  ...  ", rmsLevel: 0.05, avgNoSpeechProb: 0.0))

        // Real speech or louder short responses must be preserved.
        XCTAssertFalse(WhisperEngine.shouldSuppressPhantomTranscript(text: "Thanks.", rmsLevel: 0.04, avgNoSpeechProb: 0.1))
        XCTAssertFalse(WhisperEngine.shouldSuppressPhantomTranscript(text: "Let's ship the onboarding checklist today.", rmsLevel: 0.01, avgNoSpeechProb: 0.1))
    }

    func testLowPowerModeHeuristicRollupRunsAutomatically() async throws {
        let db = try DatabaseManager(inMemory: true)
        let llm = LocalLLMEngine()
        let rollup = RollupEngine(database: db, llmEngine: llm)

        let event = ScreenEvent(
            id: "scr-lpm",
            appBundleId: "com.apple.mail",
            appName: "Mail",
            windowTitle: "Inbox - Quarterly Update",
            displayId: 1,
            extractedText: "Please send the slides before Friday.",
            extractionSource: .accessibility,
            contentHash: "lpm1",
            capturedAt: Date(timeIntervalSince1970: 1_700_000_100)
        )
        let note = ScratchpadNote(
            id: "note-lpm",
            content: "TODO: Reply with updated deck",
            createdAt: Date(timeIntervalSince1970: 1_700_000_110)
        )
        try await db.insertScreenEvent(event)
        try await db.insertScratchpadNote(note)

        let hw = HardwareSnapshot(
            architecture: .arm64,
            cpuBrand: "Apple M3",
            physicalCores: 8,
            logicalCores: 8,
            performanceCores: 4,
            totalRAMBytes: 16 * 1024 * 1024 * 1024,
            osVersion: OperatingSystemVersion(majorVersion: 14, minorVersion: 5, patchVersion: 0),
            metalDeviceName: "Apple M3",
            hasMetalGPU: true,
            availableDiskBytes: 50 * 1024 * 1024 * 1024,
            isOnBattery: true,
            batteryPercent: 60,
            isCharging: false,
            isLowPowerModeEnabled: true,
            thermalState: .nominal,
            recommendedTier: .balanced,
            throttleState: .throttled(reason: "Battery + Low Power Mode")
        )
        let ctx = RollupRunContext(
            tierConfig: HardwareProfiler.configuration(for: .balanced, hardware: hw),
            throttleState: .throttled(reason: "Battery + Low Power Mode"),
            llmModelURL: nil,
            activeSessionId: nil
        )

        let outcome = await rollup.runRollupNow(context: ctx, force: false)
        guard case .completed(let cardsCreated, let tasksUpdated, let usedLLM) = outcome else {
            return XCTFail("Expected heuristic rollup completion on .throttled, got \(outcome)")
        }
        XCTAssertFalse(usedLLM)
        XCTAssertGreaterThanOrEqual(cardsCreated, 1)
        XCTAssertEqual(tasksUpdated, 1)

        let tasks = try await db.fetchTaskItems()
        XCTAssertEqual(tasks.first?.sourceRefId, "app:Mail")
        await db.close()
    }

    func testActivityCardEvidenceDeleteAndTaskEdit() async throws {
        let db = try DatabaseManager(inMemory: true)
        let session = CaptureSession(id: "sess-ev", mode: .full, title: "Design Sync")
        try await db.createSession(session)

        let t0 = Date(timeIntervalSince1970: 1_700_000_000)
        try await db.insertScreenEvent(ScreenEvent(
            id: "ev-s1",
            sessionId: "sess-ev",
            appBundleId: "com.apple.mail",
            appName: "Mail",
            windowTitle: "Thread",
            displayId: 1,
            extractedText: "Action needed",
            extractionSource: .accessibility,
            contentHash: "eh1",
            capturedAt: t0.addingTimeInterval(10)
        ))
        try await db.insertTranscript(TranscriptChunk(
            id: "ev-t1",
            sessionId: "sess-ev",
            speaker: .them,
            text: "Can you share the prototype?",
            startedAt: t0.addingTimeInterval(15),
            endedAt: t0.addingTimeInterval(22)
        ))
        try await db.insertActivityCard(ActivityCard(
            id: "ev-c1",
            sessionId: "sess-ev",
            title: "Mail Thread",
            summary: "Reviewed email thread",
            category: .communication,
            primaryApp: "Mail",
            startedAt: t0,
            endedAt: t0.addingTimeInterval(60)
        ))

        let screenEvidence = try await db.fetchScreenEvents(from: t0, to: t0.addingTimeInterval(60), appName: "Mail")
        XCTAssertEqual(screenEvidence.count, 1)
        let txEvidence = try await db.fetchTranscripts(from: t0, to: t0.addingTimeInterval(60))
        XCTAssertEqual(txEvidence.count, 1)

        try await db.deleteActivityCard(id: "ev-c1")
        let remainingCards = try await db.fetchActivityCards(forDay: nil)
        XCTAssertTrue(remainingCards.isEmpty)

        var task = TaskItem(id: "task-edit", title: "Old title", details: "Old details", bucket: .needToDo, priority: .low)
        try await db.upsertTaskItem(task)
        task.title = "New title"
        task.details = "New details"
        task.priority = .high
        task.bucket = .doing
        try await db.upsertTaskItem(task)

        let fetched = try await db.fetchTaskItems()
        XCTAssertEqual(fetched.count, 1)
        XCTAssertEqual(fetched[0].title, "New title")
        XCTAssertEqual(fetched[0].details, "New details")
        XCTAssertEqual(fetched[0].priority, .high)
        XCTAssertEqual(fetched[0].bucket, .doing)

        try await db.deleteSession(id: "sess-ev")
        let remainingSessions = try await db.fetchSessions()
        XCTAssertTrue(remainingSessions.isEmpty)
        await db.close()
    }

    func testBrandThemeMarkdownAndMenuBarIcon() {
        let md = """
        ## Summary
        Discussed **local-first** branding.
        ### Action Items
        - Ship Concept 1 icon
        * Update sidebar toolbar
        • Verify light and dark mode
        """
        let blocks = MarkdownNoteParser.parseBlocks(md)
        XCTAssertEqual(blocks.count, 6)
        XCTAssertEqual(blocks[0], .heading(level: 2, text: "Summary"))
        XCTAssertEqual(blocks[1], .paragraph(text: "Discussed **local-first** branding."))
        XCTAssertEqual(blocks[2], .heading(level: 3, text: "Action Items"))
        XCTAssertEqual(blocks[3], .bullet(text: "Ship Concept 1 icon"))
        XCTAssertEqual(blocks[4], .bullet(text: "Update sidebar toolbar"))
        XCTAssertEqual(blocks[5], .bullet(text: "Verify light and dark mode"))

        let base = Date(timeIntervalSince1970: 1_700_000_000)
        XCTAssertEqual(PulseeTheme.formatDuration(from: base, to: base.addingTimeInterval(25)), "<1m")
        XCTAssertEqual(PulseeTheme.formatDuration(from: base, to: base.addingTimeInterval(720)), "12m")
        XCTAssertEqual(PulseeTheme.formatDuration(from: base, to: base.addingTimeInterval(3600)), "1h")
        XCTAssertEqual(PulseeTheme.formatDuration(from: base, to: base.addingTimeInterval(4500)), "1h 15m")

        let watching = PulseeTheme.menuBarImage(state: .watching)
        let paused = PulseeTheme.menuBarImage(state: .paused)
        let recording = PulseeTheme.menuBarImage(state: .recording)
        let callDetected = PulseeTheme.menuBarImage(state: .callDetected)

        for img in [watching, paused, recording, callDetected] {
            XCTAssertEqual(img.size.width, 18)
            XCTAssertEqual(img.size.height, 18)
        }
        XCTAssertTrue(watching.isTemplate)
        XCTAssertTrue(paused.isTemplate)
        XCTAssertFalse(recording.isTemplate)
        XCTAssertFalse(callDetected.isTemplate)

        // Semantic studio helpers return distinct colors across tabs, buckets, priorities, and headings
        XCTAssertEqual(PulseeTheme.tabAccent(for: .live), PulseeTheme.brandCoral)
        XCTAssertEqual(PulseeTheme.tabAccent(for: .timeline), PulseeTheme.brandCyan)
        XCTAssertEqual(PulseeTheme.tabAccent(for: .tasks), PulseeTheme.brandIndigo)
        XCTAssertEqual(PulseeTheme.tabAccent(for: .ask), PulseeTheme.brandViolet)

        XCTAssertEqual(PulseeTheme.sourceAccent(for: "calendar"), PulseeTheme.brandViolet)
        XCTAssertEqual(PulseeTheme.sourceAccent(for: "transcript"), PulseeTheme.brandCoral)
        XCTAssertEqual(PulseeTheme.sourceAccent(for: "screen"), PulseeTheme.brandEmerald)
        XCTAssertEqual(PulseeTheme.sourceAccent(for: "activity"), PulseeTheme.brandCyan)
        XCTAssertEqual(PulseeTheme.sourceAccent(for: "task"), PulseeTheme.brandIndigo)
        XCTAssertEqual(PulseeTheme.sourceAccent(for: "scratchpad"), PulseeTheme.brandAmber)

        XCTAssertEqual(PulseeTheme.bucketColor(for: .did), PulseeTheme.brandEmerald)
        XCTAssertEqual(PulseeTheme.bucketColor(for: .doing), PulseeTheme.brandAmber)
        XCTAssertEqual(PulseeTheme.bucketColor(for: .needToDo), PulseeTheme.brandIndigo)

        XCTAssertEqual(PulseeTheme.priorityColor(for: .high), PulseeTheme.brandRose)
        XCTAssertEqual(PulseeTheme.priorityColor(for: .medium), PulseeTheme.brandAmber)
        XCTAssertEqual(PulseeTheme.priorityColor(for: .low), PulseeTheme.brandCyan)

        XCTAssertEqual(PulseeTheme.headingAccentColor(for: "Summary"), PulseeTheme.brandIndigo)
        XCTAssertEqual(PulseeTheme.headingAccentColor(for: "Key Decisions"), PulseeTheme.brandEmerald)
        XCTAssertEqual(PulseeTheme.headingAccentColor(for: "Action Items"), PulseeTheme.brandCoral)
        XCTAssertEqual(PulseeTheme.headingAccentColor(for: "Open Questions"), PulseeTheme.brandViolet)
        XCTAssertEqual(PulseeTheme.headingAccentColor(for: "Notes"), PulseeTheme.brandAmber)
    }

    func testCalendarSmartMeetingFilteringAndFormatting() {
        // Excluded calendars
        XCTAssertTrue(CalendarManager.isExcludedCalendar(title: "US Holidays", isBirthdayOrSubscription: false))
        XCTAssertTrue(CalendarManager.isExcludedCalendar(title: "Birthdays", isBirthdayOrSubscription: true))
        XCTAssertTrue(CalendarManager.isExcludedCalendar(title: "Siri Suggestions", isBirthdayOrSubscription: false))
        XCTAssertFalse(CalendarManager.isExcludedCalendar(title: "Work", isBirthdayOrSubscription: false))

        // Video link extraction
        let zoomURL = CalendarManager.extractVideoMeetingURL(
            url: URL(string: "https://us02web.zoom.us/j/123456789"),
            location: nil,
            notes: nil
        )
        XCTAssertEqual(zoomURL?.host, "us02web.zoom.us")

        let meetURL = CalendarManager.extractVideoMeetingURL(
            url: nil,
            location: "Join: https://meet.google.com/abc-defg-hij",
            notes: nil
        )
        XCTAssertEqual(meetURL?.host, "meet.google.com")

        let teamsURL = CalendarManager.extractVideoMeetingURL(
            url: nil,
            location: "Conference Room B",
            notes: "Link https://teams.microsoft.com/l/meetup-join/19%3ameeting"
        )
        XCTAssertEqual(teamsURL?.host, "teams.microsoft.com")

        XCTAssertNil(CalendarManager.extractVideoMeetingURL(url: nil, location: "Coffee shop", notes: "See https://example.com"))

        // Smart meeting filter
        XCTAssertFalse(CalendarManager.isSmartMeeting(isAllDay: true, attendeeCount: 5, videoURL: zoomURL))
        XCTAssertFalse(CalendarManager.isSmartMeeting(isAllDay: false, attendeeCount: 1, videoURL: nil))
        XCTAssertTrue(CalendarManager.isSmartMeeting(isAllDay: false, attendeeCount: 2, videoURL: nil))
        XCTAssertTrue(CalendarManager.isSmartMeeting(isAllDay: false, attendeeCount: 0, videoURL: meetURL))

        // Title formatting
        let base = Date(timeIntervalSince1970: 1_700_000_000)
        let solo = CalendarMeetingEvent(id: "e0", title: "Weekly Sync", startDate: base, endDate: base.addingTimeInterval(1800))
        let duo = CalendarMeetingEvent(id: "e1", title: "Design Review", startDate: base, endDate: base.addingTimeInterval(1800), attendeeNames: ["Alice", "Bob"])
        let quad = CalendarMeetingEvent(id: "e2", title: "All Hands", startDate: base, endDate: base.addingTimeInterval(1800), attendeeNames: ["Alice", "Bob", "Carol", "Dave"])
        XCTAssertEqual(CalendarManager.formattedSessionTitle(for: solo), "Weekly Sync")
        XCTAssertEqual(CalendarManager.formattedSessionTitle(for: duo), "Design Review (Alice, Bob)")
        XCTAssertEqual(CalendarManager.formattedSessionTitle(for: quad), "All Hands (Alice, Bob +2)")

        // Active / imminent & next upcoming
        let focus = CalendarMeetingEvent(
            id: "focus",
            title: "Focus Time",
            startDate: base.addingTimeInterval(300),
            endDate: base.addingTimeInterval(2100),
            attendeeNames: [],
            videoURL: nil,
            isSmartMeeting: false
        )
        let upcomingCall = CalendarMeetingEvent(
            id: "call",
            title: "Standup",
            startDate: base.addingTimeInterval(60),
            endDate: base.addingTimeInterval(1860),
            attendeeNames: ["Alice", "Bob"],
            videoURL: zoomURL,
            isSmartMeeting: true
        )
        let pastCall = CalendarMeetingEvent(
            id: "past",
            title: "Retro",
            startDate: base.addingTimeInterval(-3600),
            endDate: base.addingTimeInterval(-1800),
            attendeeNames: ["Alice", "Bob"],
            videoURL: zoomURL,
            isSmartMeeting: true
        )
        XCTAssertEqual(CalendarManager.activeOrImminentMeeting(in: [pastCall, focus, upcomingCall], at: base, leadMinutes: 1.5)?.id, "call")
        XCTAssertEqual(CalendarManager.nextUpcomingMeeting(in: [pastCall, focus, upcomingCall], at: base)?.id, "call")
        XCTAssertNil(CalendarManager.activeOrImminentMeeting(in: [pastCall, focus], at: base, leadMinutes: 1.5))
    }

    func testAskPulseeTermExtractionHeuristicAndRelaxedSearch() async throws {
        // Term extraction
        let terms = AskPulseeEngine.extractSearchTerms(from: "What did we discuss with Alice about the onboarding checklist and onboarding?")
        XCTAssertTrue(terms.contains("discuss"))
        XCTAssertTrue(terms.contains("alice"))
        XCTAssertTrue(terms.contains("onboarding"))
        XCTAssertTrue(terms.contains("checklist"))
        XCTAssertFalse(terms.contains("the"))
        XCTAssertFalse(terms.contains("what"))
        XCTAssertEqual(terms.filter { $0 == "onboarding" }.count, 1)

        // Date range widening on "yesterday"
        let now = Date(timeIntervalSince1970: 1_700_100_000)
        let todayRange = AskPulseeEngine.dateRange(for: .today, question: "Summarize today", now: now)
        let yesterdayRange = AskPulseeEngine.dateRange(for: .today, question: "What happened yesterday?", now: now)
        let allRange = AskPulseeEngine.dateRange(for: .allTime, question: "Anything", now: now)
        XCTAssertNotNil(todayRange.start)
        XCTAssertNotNil(yesterdayRange.start)
        if let tStart = todayRange.start, let yStart = yesterdayRange.start {
            XCTAssertLessThan(yStart, tStart)
        }
        XCTAssertNil(allRange.start)
        XCTAssertNil(allRange.end)

        // Relaxed FTS5 query builder
        XCTAssertEqual(DatabaseManager.sanitizeRelaxedFTSQuery(["alpha", "beta-2"]), "\"alpha\"* OR \"beta\"* OR \"2\"*")
        XCTAssertEqual(DatabaseManager.sanitizeRelaxedFTSQuery([]), "")

        // Heuristic answer formatting
        let emptyAnswer = AskPulseeEngine.buildHeuristicAnswer(question: "budget", scope: .today, citations: [])
        XCTAssertTrue(emptyAnswer.contains("7 Days"))
        let sampleCitation = MemoryCitation(
            index: 1,
            sourceType: "activity",
            sourceId: "card-1",
            title: "Reviewing PR",
            subtitle: "Xcode · 10:00",
            excerpt: "Fixed onboarding checklist layout.",
            occurredAt: now
        )
        let groundedAnswer = AskPulseeEngine.buildHeuristicAnswer(question: "onboarding", scope: .today, citations: [sampleCitation])
        XCTAssertTrue(groundedAnswer.contains("Reviewing PR"))
        XCTAssertTrue(groundedAnswer.contains("[1]"))

        // Database relaxed OR search + navigation resolver across all source types
        let db = try DatabaseManager(inMemory: true)
        let session = CaptureSession(id: "s-nav", startedAt: now, mode: .full, title: "Planning Call")
        try await db.createSession(session)

        let tx = TranscriptChunk(
            id: "tx-nav",
            sessionId: "s-nav",
            speaker: .them,
            text: "Let's ship the onboarding checklist by Friday.",
            startedAt: now,
            endedAt: now.addingTimeInterval(5)
        )
        try await db.insertTranscript(tx)

        let noteSession = ScratchpadNote(id: "note-s", sessionId: "s-nav", content: "Action: confirm roadmap", createdAt: now)
        let noteLive = ScratchpadNote(id: "note-l", sessionId: nil, content: "Quick unattached idea", createdAt: now)
        try await db.insertScratchpadNote(noteSession)
        try await db.insertScratchpadNote(noteLive)

        let screen = ScreenEvent(
            id: "scr-nav",
            sessionId: nil,
            appBundleId: "com.apple.mail",
            appName: "Mail",
            windowTitle: "Quarterly Budget",
            displayId: 1,
            extractedText: "Approved budget numbers for Q1.",
            extractionSource: .accessibility,
            contentHash: "h-nav",
            capturedAt: now
        )
        try await db.insertScreenEvent(screen)

        let card = ActivityCard(
            id: "card-nav",
            sessionId: "s-nav",
            title: "Budget & Onboarding Sync",
            summary: "Aligned on timeline.",
            category: .meeting,
            primaryApp: "Zoom",
            startedAt: now,
            endedAt: now.addingTimeInterval(900),
            sourceCount: 2
        )
        try await db.insertActivityCard(card)

        let task = TaskItem(id: "task-nav", title: "Send budget memo", bucket: .doing, priority: .high)
        try await db.upsertTaskItem(task)

        let orHits = try await db.searchAnyKeyword(
            terms: ["checklist", "budget"],
            since: now.addingTimeInterval(-60),
            until: now.addingTimeInterval(60),
            limit: 10
        )
        XCTAssertTrue(orHits.contains { $0.sourceType == "transcript" && $0.sourceId == "tx-nav" })
        XCTAssertTrue(orHits.contains { $0.sourceType == "screen" && $0.sourceId == "scr-nav" })

        let outOfRange = try await db.searchAnyKeyword(
            terms: ["checklist", "budget"],
            since: now.addingTimeInterval(3600),
            until: now.addingTimeInterval(7200),
            limit: 10
        )
        XCTAssertTrue(outOfRange.isEmpty)

        // Navigation target resolver checks
        let txTarget = try await db.resolveNavigationTarget(sourceType: "transcript", sourceId: "tx-nav")
        XCTAssertEqual(txTarget, .session(sessionId: "s-nav", highlightTranscriptId: "tx-nav", highlightScratchpadId: nil))

        let noteSessionTarget = try await db.resolveNavigationTarget(sourceType: "scratchpad", sourceId: "note-s")
        XCTAssertEqual(noteSessionTarget, .session(sessionId: "s-nav", highlightTranscriptId: nil, highlightScratchpadId: "note-s"))

        let noteLiveTarget = try await db.resolveNavigationTarget(sourceType: "scratchpad", sourceId: "note-l")
        XCTAssertEqual(noteLiveTarget, .liveScratchpad(noteId: "note-l"))

        let screenTarget = try await db.resolveNavigationTarget(sourceType: "screen", sourceId: "scr-nav")
        if case .liveScreen(let eid, let sid, _) = screenTarget {
            XCTAssertEqual(eid, "scr-nav")
            XCTAssertNil(sid)
        } else {
            XCTFail("Expected liveScreen target, got \(String(describing: screenTarget))")
        }

        let cardTarget = try await db.resolveNavigationTarget(sourceType: "activity", sourceId: "card-nav")
        if case .timelineCard(let cid, _) = cardTarget {
            XCTAssertEqual(cid, "card-nav")
        } else {
            XCTFail("Expected timelineCard target, got \(String(describing: cardTarget))")
        }

        let taskTarget = try await db.resolveNavigationTarget(sourceType: "task", sourceId: "task-nav")
        XCTAssertEqual(taskTarget, .task(taskId: "task-nav", bucket: .doing))

        await db.close()
    }
}

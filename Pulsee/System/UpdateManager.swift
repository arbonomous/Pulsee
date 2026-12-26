import AppKit
import Combine
import Foundation

public struct UpdateCommit: Identifiable, Sendable, Equatable {
    public let id: String
    public let shortHash: String
    public let subject: String
    public let relativeDate: String

    public init(shortHash: String, subject: String, relativeDate: String) {
        self.id = shortHash
        self.shortHash = shortHash
        self.subject = subject
        self.relativeDate = relativeDate
    }
}

public struct UpdateInfo: Sendable, Equatable {
    public let currentShortCommit: String
    public let latestShortCommit: String
    public let latestFullCommit: String
    public let commitsBehind: Int
    public let commits: [UpdateCommit]
    public let canInstallLocally: Bool

    public init(
        currentShortCommit: String,
        latestShortCommit: String,
        latestFullCommit: String,
        commitsBehind: Int,
        commits: [UpdateCommit],
        canInstallLocally: Bool
    ) {
        self.currentShortCommit = currentShortCommit
        self.latestShortCommit = latestShortCommit
        self.latestFullCommit = latestFullCommit
        self.commitsBehind = commitsBehind
        self.commits = commits
        self.canInstallLocally = canInstallLocally
    }
}

public enum UpdateState: Sendable, Equatable {
    case idle
    case checking
    case upToDate(commit: String, checkedAt: Date)
    case updateAvailable(UpdateInfo)
    case updating(stage: String)
    case failed(String)

    public var isBusy: Bool {
        switch self {
        case .checking, .updating: return true
        default: return false
        }
    }
}

/// Checks GitHub / the local git checkout for newer Pulsee commits,
/// pulls fast-forward changes, builds & signs into a staging `.app` bundle,
/// and swaps + relaunches cleanly via a detached helper script.
@MainActor
public final class UpdateManager: ObservableObject {
    private enum DefaultsKey {
        static let repoPath = "pulsee.updater.repoPath"
    }

    private static let githubCommitAPIURL = URL(string: "https://api.github.com/repos/arbonomous/Pulsee/commits/main")!
    nonisolated private static let enrichedPath = "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"
    private static let maxLogLines = 120

    @Published public private(set) var state: UpdateState = .idle
    @Published public private(set) var buildLogLines: [String] = []
    @Published public private(set) var repoPath: String?
    @Published public var lastCheckDate: Date?

    public let installedVersionString: String
    public let installedFullCommit: String?
    public let installedShortCommit: String

    private let userDefaults: UserDefaults

    public init(userDefaults: UserDefaults = .standard) {
        self.userDefaults = userDefaults

        let info = Bundle.main.infoDictionary ?? [:]
        self.installedVersionString = (info["CFBundleShortVersionString"] as? String) ?? "1.0.0"

        let rawFull = (info["PulseeGitCommit"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.installedFullCommit = (rawFull?.isEmpty == false) ? rawFull : nil

        if let rawShort = (info["PulseeGitShortCommit"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
           !rawShort.isEmpty {
            self.installedShortCommit = rawShort
        } else if let full = self.installedFullCommit {
            self.installedShortCommit = String(full.prefix(7))
        } else {
            self.installedShortCommit = "dev"
        }

        self.repoPath = resolveRepoURL()?.path
    }

    // MARK: - Repository Discovery

    public func resolveRepoURL() -> URL? {
        let fm = FileManager.default
        var candidates: [URL] = []

        if let saved = userDefaults.string(forKey: DefaultsKey.repoPath), !saved.isEmpty {
            candidates.append(URL(fileURLWithPath: saved, isDirectory: true))
        }

        if let stamped = Bundle.main.infoDictionary?["PulseeSourceRepoPath"] as? String, !stamped.isEmpty {
            candidates.append(URL(fileURLWithPath: stamped, isDirectory: true))
        }

        // Handle running from `<repo>/build/Pulsee.app`.
        let bundleParentRepo = Bundle.main.bundleURL
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        candidates.append(bundleParentRepo)

        // Default user home clone path.
        let homeRepo = URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true)
            .appendingPathComponent("Pulsee", isDirectory: true)
        candidates.append(homeRepo)

        for candidate in candidates {
            let standardized = candidate.standardizedFileURL
            if fm.fileExists(atPath: standardized.path), Self.validateRepoDirectory(standardized) {
                return standardized
            }
        }
        return nil
    }

    public func chooseRepoFolder() {
        let panel = NSOpenPanel()
        panel.title = "Select Pulsee Source Folder"
        panel.message = "Choose the local git folder containing Package.swift and Scripts/package-app.sh."
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false

        if panel.runModal() == .OK, let url = panel.url {
            let standardized = url.standardizedFileURL
            if Self.validateRepoDirectory(standardized) {
                userDefaults.set(standardized.path, forKey: DefaultsKey.repoPath)
                repoPath = standardized.path
                if case .failed = state {
                    state = .idle
                }
            } else {
                state = .failed("Selected folder does not contain .git, Package.swift, and Scripts/package-app.sh.")
            }
        }
    }

    public func clearError() {
        if case .failed = state {
            state = .idle
        }
    }

    // MARK: - Update Check

    public func checkForUpdates(silent: Bool = false) async {
        guard !state.isBusy else { return }

        let preservedUpdate: UpdateState? = {
            if case .updateAvailable = state { return state }
            return nil
        }()

        if !silent || preservedUpdate == nil {
            state = .checking
        }

        let resolvedRepo = resolveRepoURL()
        repoPath = resolvedRepo?.path

        if let repoURL = resolvedRepo {
            let fetch = await Self.runProcess(
                executable: "/usr/bin/env",
                arguments: ["git", "fetch", "origin", "main", "--quiet"],
                workingDirectory: repoURL
            )

            if fetch.exitCode == 0 {
                let localHead = await Self.runProcess(
                    executable: "/usr/bin/env",
                    arguments: ["git", "rev-parse", "HEAD"],
                    workingDirectory: repoURL
                ).trimmedStdout

                let remoteHead = await Self.runProcess(
                    executable: "/usr/bin/env",
                    arguments: ["git", "rev-parse", "origin/main"],
                    workingDirectory: repoURL
                ).trimmedStdout

                let baseCommit = installedFullCommit ?? (localHead.isEmpty ? nil : localHead)
                if !remoteHead.isEmpty {
                    lastCheckDate = Date()
                    if !Self.isUpdateAvailable(installedCommit: baseCommit, remoteCommit: remoteHead) {
                        state = .upToDate(commit: String(remoteHead.prefix(7)), checkedAt: Date())
                        return
                    }

                    var commitsBehind = 1
                    var logOutput = ""
                    if let base = baseCommit, !base.isEmpty {
                        let countRes = await Self.runProcess(
                            executable: "/usr/bin/env",
                            arguments: ["git", "rev-list", "--count", "\(base)..origin/main"],
                            workingDirectory: repoURL
                        )
                        if countRes.exitCode == 0, let parsed = Int(countRes.trimmedStdout), parsed > 0 {
                            commitsBehind = parsed
                            logOutput = await Self.runProcess(
                                executable: "/usr/bin/env",
                                arguments: ["git", "log", "--format=%h%x1f%s%x1f%ar", "-n", "8", "\(base)..origin/main"],
                                workingDirectory: repoURL
                            ).stdout
                        }
                    }

                    if logOutput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        logOutput = await Self.runProcess(
                            executable: "/usr/bin/env",
                            arguments: ["git", "log", "--format=%h%x1f%s%x1f%ar", "-n", "5", "origin/main"],
                            workingDirectory: repoURL
                        ).stdout
                    }

                    let info = UpdateInfo(
                        currentShortCommit: installedFullCommit.map { String($0.prefix(7)) } ?? (localHead.isEmpty ? installedShortCommit : String(localHead.prefix(7))),
                        latestShortCommit: String(remoteHead.prefix(7)),
                        latestFullCommit: remoteHead,
                        commitsBehind: commitsBehind,
                        commits: Self.parseGitLogLines(logOutput),
                        canInstallLocally: true
                    )
                    state = .updateAvailable(info)
                    return
                }
            } else if silent {
                state = preservedUpdate ?? .idle
                return
            } else {
                let err = fetch.trimmedStderr.isEmpty ? "git fetch failed (exit \(fetch.exitCode))." : fetch.trimmedStderr
                state = .failed("Could not check GitHub for updates: \(err)")
                return
            }
        }

        // Fallback: check GitHub REST API when no local git folder is configured.
        do {
            var request = URLRequest(url: Self.githubCommitAPIURL)
            request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
            request.setValue("Pulsee-macOS-Updater", forHTTPHeaderField: "User-Agent")
            request.timeoutInterval = 15

            let (data, response) = try await URLSession.shared.data(for: request)
            guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode),
                  let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let sha = root["sha"] as? String, !sha.isEmpty else {
                if silent {
                    state = preservedUpdate ?? .idle
                } else {
                    state = .failed("GitHub API returned an unexpected response while checking for updates.")
                }
                return
            }

            lastCheckDate = Date()
            if !Self.isUpdateAvailable(installedCommit: installedFullCommit, remoteCommit: sha) {
                state = .upToDate(commit: String(sha.prefix(7)), checkedAt: Date())
                return
            }

            let commitObj = root["commit"] as? [String: Any]
            let rawMsg = (commitObj?["message"] as? String) ?? "New commit available on main"
            let firstLine = rawMsg.components(separatedBy: .newlines).first ?? rawMsg
            let authorDate = ((commitObj?["committer"] as? [String: Any])?["date"] as? String) ?? ""

            let info = UpdateInfo(
                currentShortCommit: installedShortCommit,
                latestShortCommit: String(sha.prefix(7)),
                latestFullCommit: sha,
                commitsBehind: 1,
                commits: [UpdateCommit(shortHash: String(sha.prefix(7)), subject: firstLine, relativeDate: authorDate)],
                canInstallLocally: false
            )
            state = .updateAvailable(info)
        } catch {
            if silent {
                state = preservedUpdate ?? .idle
            } else {
                state = .failed("Could not reach GitHub: \(error.localizedDescription)")
            }
        }
    }

    // MARK: - In-Place Pull, Build, Sign & Relaunch

    public func installUpdate(beforeRelaunch: @escaping @MainActor () -> Void) async {
        if case .updating = state { return }

        guard let repoURL = resolveRepoURL() else {
            state = .failed("Could not locate the local Pulsee git folder. Select your Pulsee folder in Settings → Updates.")
            return
        }
        repoPath = repoURL.path
        buildLogLines = []

        // 1. Refuse to overwrite uncommitted local changes.
        state = .updating(stage: "Checking local repository…")
        let statusRes = await Self.runProcess(
            executable: "/usr/bin/env",
            arguments: ["git", "status", "--porcelain"],
            workingDirectory: repoURL
        )
        if statusRes.exitCode != 0 {
            let err = statusRes.trimmedStderr.isEmpty ? "git status failed." : statusRes.trimmedStderr
            state = .failed("Could not inspect repository: \(err)")
            return
        }
        if !statusRes.trimmedStdout.isEmpty {
            state = .failed("Your local Pulsee folder has uncommitted changes. Commit or stash them before updating.")
            return
        }

        // 2. Fetch and fast-forward pull from origin/main.
        state = .updating(stage: "Pulling latest changes from GitHub…")
        let fetchRes = await Self.runProcess(
            executable: "/usr/bin/env",
            arguments: ["git", "fetch", "origin", "main"],
            workingDirectory: repoURL,
            onLine: { [weak self] line in
                Task { @MainActor in
                    self?.appendBuildLog(line)
                }
            }
        )
        guard fetchRes.exitCode == 0 else {
            let err = fetchRes.trimmedStderr.isEmpty ? "git fetch failed (exit \(fetchRes.exitCode))." : fetchRes.trimmedStderr
            state = .failed("Failed to fetch updates: \(err)")
            return
        }

        let pullRes = await Self.runProcess(
            executable: "/usr/bin/env",
            arguments: ["git", "pull", "--ff-only", "origin", "main"],
            workingDirectory: repoURL,
            onLine: { [weak self] line in
                Task { @MainActor in
                    self?.appendBuildLog(line)
                }
            }
        )
        guard pullRes.exitCode == 0 else {
            let err = pullRes.trimmedStderr.isEmpty ? "git pull failed (exit \(pullRes.exitCode))." : pullRes.trimmedStderr
            state = .failed("Failed to pull updates: \(err)")
            return
        }

        // 3. Build, stamp commit metadata, and sign into a staging bundle.
        state = .updating(stage: "Building Pulsee (release)…")
        let buildRes = await Self.runProcess(
            executable: "/bin/bash",
            arguments: ["Scripts/package-app.sh", "--staging-only"],
            workingDirectory: repoURL,
            onLine: { [weak self] line in
                Task { @MainActor in
                    guard let self else { return }
                    self.appendBuildLog(line)
                    if line.contains("==> Building") {
                        self.state = .updating(stage: "Building Pulsee (release)…")
                    } else if line.contains("==> Assembling") {
                        self.state = .updating(stage: "Assembling app bundle…")
                    } else if line.contains("==> Embedding") {
                        self.state = .updating(stage: "Embedding local AI frameworks…")
                    } else if line.contains("==> Signing") {
                        self.state = .updating(stage: "Signing app bundle…")
                    } else if line.contains("==> Verifying") {
                        self.state = .updating(stage: "Verifying signature…")
                    }
                }
            }
        )
        guard buildRes.exitCode == 0 else {
            let tail = buildLogLines.suffix(4).joined(separator: " | ")
            state = .failed("Build failed (exit \(buildRes.exitCode)). \(tail.isEmpty ? "Check build log in Settings → Updates." : tail)")
            return
        }

        let stagingAppURL = repoURL.appendingPathComponent("build/Pulsee.app.staging", isDirectory: true)
        guard FileManager.default.fileExists(atPath: stagingAppURL.path) else {
            state = .failed("Staged app bundle was not found at \(stagingAppURL.path).")
            return
        }

        // 4. Atomically swap & relaunch after this process exits.
        state = .updating(stage: "Relaunching Pulsee…")
        let bundleURL = Bundle.main.bundleURL
        let fm = FileManager.default
        let targetAppURL: URL
        if bundleURL.pathExtension == "app",
           fm.isWritableFile(atPath: bundleURL.deletingLastPathComponent().path) {
            targetAppURL = bundleURL
        } else {
            targetAppURL = repoURL.appendingPathComponent("build/Pulsee.app", isDirectory: true)
        }

        let scriptURL = fm.temporaryDirectory.appendingPathComponent("pulsee-relaunch-\(UUID().uuidString).sh")
        let script = Self.buildRelaunchScript(
            oldPID: ProcessInfo.processInfo.processIdentifier,
            stagingAppPath: stagingAppURL.path,
            targetAppPath: targetAppURL.path,
            scriptPath: scriptURL.path
        )

        do {
            try script.write(to: scriptURL, atomically: true, encoding: .utf8)
            try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: scriptURL.path)

            let helper = Process()
            helper.executableURL = URL(fileURLWithPath: "/bin/bash")
            helper.arguments = [scriptURL.path]
            helper.standardInput = FileHandle.nullDevice
            helper.standardOutput = FileHandle.nullDevice
            helper.standardError = FileHandle.nullDevice
            try helper.run()

            beforeRelaunch()
            NSApp.terminate(nil)
        } catch {
            state = .failed("Failed to relaunch updated app: \(error.localizedDescription)")
        }
    }

    private func appendBuildLog(_ line: String) {
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        buildLogLines.append(trimmed)
        if buildLogLines.count > Self.maxLogLines {
            buildLogLines.removeFirst(buildLogLines.count - Self.maxLogLines)
        }
    }

    // MARK: - Pure Unit-Testable Helpers

    nonisolated public static func validateRepoDirectory(_ url: URL) -> Bool {
        let fm = FileManager.default
        let gitPath = url.appendingPathComponent(".git").path
        let packagePath = url.appendingPathComponent("Package.swift").path
        let scriptPath = url.appendingPathComponent("Scripts/package-app.sh").path
        return fm.fileExists(atPath: gitPath)
            && fm.fileExists(atPath: packagePath)
            && fm.fileExists(atPath: scriptPath)
    }

    nonisolated public static func isUpdateAvailable(installedCommit: String?, remoteCommit: String) -> Bool {
        let remote = remoteCommit.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !remote.isEmpty else { return false }
        guard let rawInstalled = installedCommit?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
              !rawInstalled.isEmpty else {
            return true
        }
        if rawInstalled == remote {
            return false
        }
        if rawInstalled.count >= 7 && remote.hasPrefix(rawInstalled) {
            return false
        }
        return true
    }

    nonisolated public static func parseGitLogLines(_ output: String) -> [UpdateCommit] {
        output
            .components(separatedBy: .newlines)
            .compactMap { rawLine -> UpdateCommit? in
                let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !line.isEmpty else { return nil }
                let parts = line.components(separatedBy: "\u{1F}")
                guard parts.count >= 2 else { return nil }
                let hash = parts[0].trimmingCharacters(in: .whitespacesAndNewlines)
                let subject = parts[1].trimmingCharacters(in: .whitespacesAndNewlines)
                guard !hash.isEmpty, !subject.isEmpty else { return nil }
                let relative = parts.count >= 3 ? parts[2].trimmingCharacters(in: .whitespacesAndNewlines) : ""
                return UpdateCommit(shortHash: hash, subject: subject, relativeDate: relative)
            }
    }

    nonisolated public static func shellQuote(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    nonisolated public static func buildRelaunchScript(
        oldPID: Int32,
        stagingAppPath: String,
        targetAppPath: String,
        scriptPath: String
    ) -> String {
        let quotedStaging = shellQuote(stagingAppPath)
        let quotedTarget = shellQuote(targetAppPath)
        let quotedScript = shellQuote(scriptPath)
        return """
        #!/usr/bin/env bash
        set -euo pipefail
        OLD_PID=\(oldPID)
        STAGING_APP=\(quotedStaging)
        TARGET_APP=\(quotedTarget)
        SCRIPT_PATH=\(quotedScript)

        for _ in $(seq 1 100); do
            if ! kill -0 "${OLD_PID}" 2>/dev/null; then
                break
            fi
            sleep 0.2
        done

        mkdir -p "$(dirname "${TARGET_APP}")"
        rm -rf "${TARGET_APP}"
        if ! mv "${STAGING_APP}" "${TARGET_APP}" 2>/dev/null; then
            ditto "${STAGING_APP}" "${TARGET_APP}"
            rm -rf "${STAGING_APP}"
        fi

        touch "${TARGET_APP}"
        LSREGISTER="/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister"
        if [[ -x "${LSREGISTER}" ]]; then
            "${LSREGISTER}" -f "${TARGET_APP}" >/dev/null 2>&1 || true
        fi

        open "${TARGET_APP}"
        rm -f "${SCRIPT_PATH}"
        """
    }

    // MARK: - Deadlock-Free Subprocess Runner

    private struct ProcessResult: Sendable {
        let exitCode: Int32
        let stdout: String
        let stderr: String

        var trimmedStdout: String { stdout.trimmingCharacters(in: .whitespacesAndNewlines) }
        var trimmedStderr: String { stderr.trimmingCharacters(in: .whitespacesAndNewlines) }
    }

    private final class PipeCollector: @unchecked Sendable {
        private let lock = NSLock()
        private var stdoutData = Data()
        private var stderrData = Data()
        private var stdoutPending = Data()
        private var stderrPending = Data()
        private var finished = false
        private let onLine: (@Sendable (String) -> Void)?

        init(onLine: (@Sendable (String) -> Void)?) {
            self.onLine = onLine
        }

        func append(data: Data, isError: Bool) {
            guard !data.isEmpty else { return }
            let linesToEmit: [String] = lock.withLock {
                if isError {
                    stderrData.append(data)
                    stderrPending.append(data)
                    return drainLines(from: &stderrPending)
                } else {
                    stdoutData.append(data)
                    stdoutPending.append(data)
                    return drainLines(from: &stdoutPending)
                }
            }
            if let onLine {
                for line in linesToEmit {
                    onLine(line)
                }
            }
        }

        func finish(exitCode: Int32) -> ProcessResult? {
            let payload: (ProcessResult, [String])? = lock.withLock {
                guard !finished else { return nil }
                finished = true
                var trailing: [String] = []
                if !stdoutPending.isEmpty, let s = String(data: stdoutPending, encoding: .utf8) {
                    trailing.append(s)
                    stdoutPending.removeAll()
                }
                if !stderrPending.isEmpty, let s = String(data: stderrPending, encoding: .utf8) {
                    trailing.append(s)
                    stderrPending.removeAll()
                }
                let result = ProcessResult(
                    exitCode: exitCode,
                    stdout: String(decoding: stdoutData, as: UTF8.self),
                    stderr: String(decoding: stderrData, as: UTF8.self)
                )
                return (result, trailing)
            }
            guard let payload else { return nil }
            if let onLine {
                for line in payload.1 {
                    onLine(line)
                }
            }
            return payload.0
        }

        private func drainLines(from buffer: inout Data) -> [String] {
            var lines: [String] = []
            while let newlineIdx = buffer.firstIndex(of: 0x0A) {
                let slice = buffer.subdata(in: buffer.startIndex..<newlineIdx)
                buffer.removeSubrange(buffer.startIndex...newlineIdx)
                lines.append(String(decoding: slice, as: UTF8.self))
            }
            return lines
        }
    }

    nonisolated private static func runProcess(
        executable: String,
        arguments: [String],
        workingDirectory: URL,
        onLine: (@Sendable (String) -> Void)? = nil
    ) async -> ProcessResult {
        await withCheckedContinuation { continuation in
            let process = Process()
            process.executableURL = URL(fileURLWithPath: executable)
            process.arguments = arguments
            process.currentDirectoryURL = workingDirectory

            var env = ProcessInfo.processInfo.environment
            let existingPath = env["PATH"] ?? ""
            env["PATH"] = existingPath.isEmpty ? enrichedPath : "\(enrichedPath):\(existingPath)"
            process.environment = env

            let stdoutPipe = Pipe()
            let stderrPipe = Pipe()
            process.standardOutput = stdoutPipe
            process.standardError = stderrPipe

            let collector = PipeCollector(onLine: onLine)

            stdoutPipe.fileHandleForReading.readabilityHandler = { handle in
                let data = handle.availableData
                if !data.isEmpty {
                    collector.append(data: data, isError: false)
                } else {
                    handle.readabilityHandler = nil
                }
            }

            stderrPipe.fileHandleForReading.readabilityHandler = { handle in
                let data = handle.availableData
                if !data.isEmpty {
                    collector.append(data: data, isError: true)
                } else {
                    handle.readabilityHandler = nil
                }
            }

            process.terminationHandler = { proc in
                stdoutPipe.fileHandleForReading.readabilityHandler = nil
                stderrPipe.fileHandleForReading.readabilityHandler = nil
                collector.append(data: stdoutPipe.fileHandleForReading.readDataToEndOfFile(), isError: false)
                collector.append(data: stderrPipe.fileHandleForReading.readDataToEndOfFile(), isError: true)
                if let result = collector.finish(exitCode: proc.terminationStatus) {
                    continuation.resume(returning: result)
                }
            }

            do {
                try process.run()
            } catch {
                stdoutPipe.fileHandleForReading.readabilityHandler = nil
                stderrPipe.fileHandleForReading.readabilityHandler = nil
                if let _ = collector.finish(exitCode: -1) {
                    continuation.resume(returning: ProcessResult(exitCode: -1, stdout: "", stderr: error.localizedDescription))
                }
            }
        }
    }
}

import Combine
import CryptoKit
import Foundation

// MARK: - Model Catalog Types

public enum ModelRole: String, Codable, Sendable, Hashable {
    case whisper
    case llm

    public var displayName: String {
        switch self {
        case .whisper: return "Speech-to-Text (whisper.cpp)"
        case .llm: return "Local LLM (llama.cpp)"
        }
    }
}

public struct ModelDescriptor: Identifiable, Codable, Sendable, Hashable {
    public let id: String
    public let name: String
    public let filename: String
    public let role: ModelRole
    public let tier: ModelTier
    public let url: URL
    public let expectedBytes: Int64
    public let pinnedSHA256: String?
    public let isDistilWhisper: Bool
    public let description: String

    public init(
        id: String,
        name: String,
        filename: String,
        role: ModelRole,
        tier: ModelTier,
        url: URL,
        expectedBytes: Int64,
        pinnedSHA256: String? = nil,
        isDistilWhisper: Bool = false,
        description: String
    ) {
        self.id = id
        self.name = name
        self.filename = filename
        self.role = role
        self.tier = tier
        self.url = url
        self.expectedBytes = expectedBytes
        self.pinnedSHA256 = pinnedSHA256
        self.isDistilWhisper = isDistilWhisper
        self.description = description
    }

    public var sizeLabel: String {
        ByteCountFormatter.string(fromByteCount: expectedBytes, countStyle: .file)
    }
}

public enum ModelDownloadState: Sendable, Equatable {
    case notDownloaded
    case resolvingMetadata
    case downloading(progress: Double, bytesWritten: Int64, totalBytes: Int64, bytesPerSecond: Double)
    case verifying
    case paused(bytesWritten: Int64, totalBytes: Int64)
    case ready(localURL: URL, sha256: String)
    case failed(message: String)

    public var isReady: Bool {
        if case .ready = self { return true }
        return false
    }

    public var isActive: Bool {
        switch self {
        case .resolvingMetadata, .downloading, .verifying:
            return true
        default:
            return false
        }
    }
}

private struct ModelManifestEntry: Codable, Sendable {
    let modelId: String
    let filename: String
    let sha256: String
    let sizeBytes: Int64
    let verifiedAt: Date
}

// MARK: - Model Manager

@MainActor
public final class ModelManager: ObservableObject {
    public static let catalog: [ModelDescriptor] = [
        // Whisper Speech-to-Text Models
        ModelDescriptor(
            id: "whisper-tiny-en",
            name: "Whisper Tiny (English)",
            filename: "ggml-tiny.en.bin",
            role: .whisper,
            tier: .lite,
            url: URL(string: "https://huggingface.co/ggerganov/whisper.cpp/resolve/main/ggml-tiny.en.bin")!,
            expectedBytes: 77_704_715,
            pinnedSHA256: nil,
            isDistilWhisper: false,
            description: "Ultra-fast English transcription for 8 GB & Intel Macs (~270 MB RAM)."
        ),
        ModelDescriptor(
            id: "whisper-base-en",
            name: "Whisper Base (English)",
            filename: "ggml-base.en.bin",
            role: .whisper,
            tier: .lite,
            url: URL(string: "https://huggingface.co/ggerganov/whisper.cpp/resolve/main/ggml-base.en.bin")!,
            expectedBytes: 147_964_211,
            pinnedSHA256: nil,
            isDistilWhisper: false,
            description: "Higher accuracy Lite alternative (~390 MB RAM)."
        ),
        ModelDescriptor(
            id: "whisper-distil-small-en",
            name: "Distil-Whisper Small (English)",
            filename: "ggml-distil-small.en.bin",
            role: .whisper,
            tier: .balanced,
            url: URL(string: "https://huggingface.co/distil-whisper/distil-small.en/resolve/main/ggml-distil-small.en.bin")!,
            expectedBytes: 336_000_000,
            pinnedSHA256: nil,
            isDistilWhisper: true,
            description: "Recommended Balanced model: 6x faster distilled Whisper (~500 MB RAM)."
        ),
        ModelDescriptor(
            id: "whisper-distil-medium-en",
            name: "Distil-Whisper Medium (English)",
            filename: "ggml-distil-medium.en.bin",
            role: .whisper,
            tier: .pro,
            url: URL(string: "https://huggingface.co/distil-whisper/distil-medium.en/resolve/main/ggml-medium-32-2.en.bin")!,
            expectedBytes: 794_000_000,
            pinnedSHA256: nil,
            isDistilWhisper: true,
            description: "Recommended Pro model: highest speed-to-accuracy distilled Whisper (~1.0 GB RAM)."
        ),
        ModelDescriptor(
            id: "whisper-small-en",
            name: "Whisper Small (English)",
            filename: "ggml-small.en.bin",
            role: .whisper,
            tier: .pro,
            url: URL(string: "https://huggingface.co/ggerganov/whisper.cpp/resolve/main/ggml-small.en.bin")!,
            expectedBytes: 487_614_201,
            pinnedSHA256: "c6138d6d58ecc8322097e0f987c32f1be8bb0a18532a3f88f734d1bbf9c41e5d",
            isDistilWhisper: false,
            description: "Full Whisper Small with word-aligned segment timestamps (~850 MB RAM)."
        ),

        // Distilled Local LLMs (Q4_K_M GGUF)
        ModelDescriptor(
            id: "llm-qwen25-1.5b-q4km",
            name: "Qwen 2.5 1.5B Instruct (Q4_K_M)",
            filename: "Qwen2.5-1.5B-Instruct-Q4_K_M.gguf",
            role: .llm,
            tier: .lite,
            url: URL(string: "https://huggingface.co/bartowski/Qwen2.5-1.5B-Instruct-GGUF/resolve/main/Qwen2.5-1.5B-Instruct-Q4_K_M.gguf")!,
            expectedBytes: 986_048_736,
            pinnedSHA256: "50961d9b7d3b89e46be230528fc66d38bbdda8ac3748323dd34f129a714124fc",
            description: "Lite tier LLM (~1.2 GB RAM, automatically unloaded after each pass)."
        ),
        ModelDescriptor(
            id: "llm-qwen25-3b-q4km",
            name: "Qwen 2.5 3B Instruct (Q4_K_M)",
            filename: "qwen2.5-3b-instruct-q4_k_m.gguf",
            role: .llm,
            tier: .balanced,
            url: URL(string: "https://huggingface.co/Qwen/Qwen2.5-3B-Instruct-GGUF/resolve/main/qwen2.5-3b-instruct-q4_k_m.gguf")!,
            expectedBytes: 2_104_932_768,
            pinnedSHA256: "626b4a6678b86442240e33df819e00132d3ba7dddfe1cdc4fbb18e0a9615c62d",
            description: "Balanced default LLM (~2.5–3.0 GB RAM) tuned for 16 GB Apple Silicon."
        ),
        ModelDescriptor(
            id: "llm-qwen25-7b-q4km",
            name: "Qwen 2.5 7B Instruct (Q4_K_M)",
            filename: "Qwen2.5-7B-Instruct-Q4_K_M.gguf",
            role: .llm,
            tier: .pro,
            url: URL(string: "https://huggingface.co/bartowski/Qwen2.5-7B-Instruct-GGUF/resolve/main/Qwen2.5-7B-Instruct-Q4_K_M.gguf")!,
            expectedBytes: 4_683_073_952,
            pinnedSHA256: "65b8fcd92af6b4fefa935c625d1ac27ea29dcb6ee14589c55a8f115ceaaa1423",
            description: "Pro tier LLM (~5.0–5.5 GB RAM) for 32 GB+ Macs needing deeper synthesis."
        )
    ]

    private enum DefaultsKey {
        static let selectedWhisperModelID = "pulsee.models.selectedWhisperId"
        static let selectedLLMModelID = "pulsee.models.selectedLLMId"
    }

    @Published public private(set) var states: [String: ModelDownloadState] = [:]
    @Published public var selectedWhisperModelID: String {
        didSet {
            userDefaults.set(selectedWhisperModelID, forKey: DefaultsKey.selectedWhisperModelID)
        }
    }
    @Published public var selectedLLMModelID: String {
        didSet {
            userDefaults.set(selectedLLMModelID, forKey: DefaultsKey.selectedLLMModelID)
        }
    }

    private let hardwareProfiler: HardwareProfiler
    private let userDefaults: UserDefaults
    private var manifest: [String: ModelManifestEntry] = [:]
    private var activeTasks: [String: ModelDownloadTask] = [:]

    public init(hardwareProfiler: HardwareProfiler, userDefaults: UserDefaults = .standard) {
        self.hardwareProfiler = hardwareProfiler
        self.userDefaults = userDefaults

        let config = hardwareProfiler.activeConfiguration
        self.selectedWhisperModelID = userDefaults.string(forKey: DefaultsKey.selectedWhisperModelID) ?? config.defaultWhisperModelID
        self.selectedLLMModelID = userDefaults.string(forKey: DefaultsKey.selectedLLMModelID) ?? config.defaultLLMModelID

        try? AppDirectories.ensureDirectoriesExist()
        loadManifest()
        scanInstalledModels()
    }

    public var modelsDirectoryURL: URL {
        AppDirectories.modelsURL
    }

    public func descriptor(id: String) -> ModelDescriptor? {
        Self.catalog.first { $0.id == id }
    }

    public var selectedWhisperModel: ModelDescriptor {
        descriptor(id: selectedWhisperModelID)
            ?? descriptor(id: hardwareProfiler.activeConfiguration.defaultWhisperModelID)
            ?? Self.catalog.first(where: { $0.role == .whisper })!
    }

    public var selectedLLMModel: ModelDescriptor {
        descriptor(id: selectedLLMModelID)
            ?? descriptor(id: hardwareProfiler.activeConfiguration.defaultLLMModelID)
            ?? Self.catalog.first(where: { $0.role == .llm })!
    }

    public func state(for modelID: String) -> ModelDownloadState {
        states[modelID] ?? .notDownloaded
    }

    public func localURL(for model: ModelDescriptor) -> URL? {
        let url = modelsDirectoryURL.appendingPathComponent(model.filename)
        guard FileManager.default.fileExists(atPath: url.path) else {
            return nil
        }
        if case .ready = state(for: model.id) {
            return url
        }
        return nil
    }

    public func applyRecommendedModels(for tier: ModelTier) {
        let cfg = HardwareProfiler.configuration(for: tier, hardware: hardwareProfiler.snapshot)
        selectedWhisperModelID = cfg.defaultWhisperModelID
        selectedLLMModelID = cfg.defaultLLMModelID
    }

    public func isTierReady(_ tier: ModelTier) -> Bool {
        let cfg = HardwareProfiler.configuration(for: tier, hardware: hardwareProfiler.snapshot)
        guard let whisper = descriptor(id: cfg.defaultWhisperModelID),
              let llm = descriptor(id: cfg.defaultLLMModelID) else {
            return false
        }
        return localURL(for: whisper) != nil && localURL(for: llm) != nil
    }

    public var areSelectedModelsReady: Bool {
        localURL(for: selectedWhisperModel) != nil && localURL(for: selectedLLMModel) != nil
    }

    public var totalInstalledBytes: Int64 {
        let fm = FileManager.default
        guard let contents = try? fm.contentsOfDirectory(at: modelsDirectoryURL, includingPropertiesForKeys: [.fileSizeKey]) else {
            return 0
        }
        return contents.reduce(Int64(0)) { sum, url in
            let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
            return sum + Int64(size)
        }
    }

    public func downloadTier(_ tier: ModelTier) {
        let cfg = HardwareProfiler.configuration(for: tier, hardware: hardwareProfiler.snapshot)
        applyRecommendedModels(for: tier)
        if let whisper = descriptor(id: cfg.defaultWhisperModelID), !state(for: whisper.id).isReady {
            startDownload(for: whisper)
        }
        if let llm = descriptor(id: cfg.defaultLLMModelID), !state(for: llm.id).isReady {
            startDownload(for: llm)
        }
    }

    public func startDownload(for model: ModelDescriptor) {
        if activeTasks[model.id] != nil { return }
        try? AppDirectories.ensureDirectoriesExist()

        let finalURL = modelsDirectoryURL.appendingPathComponent(model.filename)
        if FileManager.default.fileExists(atPath: finalURL.path), let entry = manifest[model.id] {
            states[model.id] = .ready(localURL: finalURL, sha256: entry.sha256)
            return
        }

        let partURL = modelsDirectoryURL.appendingPathComponent("\(model.filename).part")
        let existingBytes = Self.fileSize(at: partURL)
        let remainingBytes = max(0, model.expectedBytes - existingBytes)

        // Preflight disk-space check with 2 GB headroom + 5 GB safety floor.
        guard hardwareProfiler.hasEnoughDiskSpace(forRequiredBytes: remainingBytes) else {
            let neededGB = Double(remainingBytes + HardwareProfiler.defaultDownloadHeadroomBytes) / (1024 * 1024 * 1024)
            let freeGB = hardwareProfiler.snapshot.availableDiskGB
            states[model.id] = .failed(
                message: String(format: "Insufficient disk space (%.1f GB free; need ~%.1f GB plus 5.0 GB floor).", freeGB, neededGB)
            )
            return
        }

        states[model.id] = .resolvingMetadata

        let task = ModelDownloadTask(
            model: model,
            destinationURL: finalURL,
            partURL: partURL,
            onStateChange: { [weak self] newState in
                Task { @MainActor in
                    guard let self else { return }
                    self.states[model.id] = newState
                    switch newState {
                    case .ready(let url, let sha):
                        self.activeTasks.removeValue(forKey: model.id)
                        let size = Self.fileSize(at: url)
                        self.manifest[model.id] = ModelManifestEntry(
                            modelId: model.id,
                            filename: model.filename,
                            sha256: sha,
                            sizeBytes: size,
                            verifiedAt: Date()
                        )
                        self.saveManifest()
                    case .failed, .paused, .notDownloaded:
                        self.activeTasks.removeValue(forKey: model.id)
                    default:
                        break
                    }
                }
            }
        )
        activeTasks[model.id] = task
        task.start()
    }

    public func pauseDownload(for modelID: String) {
        activeTasks[modelID]?.pause()
    }

    public func cancelDownload(for model: ModelDescriptor) {
        activeTasks[model.id]?.cancel()
        activeTasks.removeValue(forKey: model.id)
        let partURL = modelsDirectoryURL.appendingPathComponent("\(model.filename).part")
        try? FileManager.default.removeItem(at: partURL)
        states[model.id] = .notDownloaded
    }

    public func deleteModel(_ model: ModelDescriptor) {
        cancelDownload(for: model)
        let finalURL = modelsDirectoryURL.appendingPathComponent(model.filename)
        try? FileManager.default.removeItem(at: finalURL)
        manifest.removeValue(forKey: model.id)
        saveManifest()
        states[model.id] = .notDownloaded
    }

    public func verifyInstalledModel(_ model: ModelDescriptor) async {
        let finalURL = modelsDirectoryURL.appendingPathComponent(model.filename)
        guard FileManager.default.fileExists(atPath: finalURL.path) else {
            states[model.id] = .notDownloaded
            return
        }

        states[model.id] = .verifying
        let expectedHash = model.pinnedSHA256 ?? manifest[model.id]?.sha256

        let computed = await Task.detached(priority: .utility) {
            Self.computeStreamingSHA256(fileURL: finalURL)
        }.value

        guard let computed else {
            states[model.id] = .failed(message: "Unable to read model file for SHA-256 verification.")
            return
        }

        if let expectedHash, computed.lowercased() != expectedHash.lowercased() {
            states[model.id] = .failed(message: "SHA-256 mismatch! File may be corrupted. Delete and re-download.")
            return
        }

        let size = Self.fileSize(at: finalURL)
        manifest[model.id] = ModelManifestEntry(
            modelId: model.id,
            filename: model.filename,
            sha256: computed,
            sizeBytes: size,
            verifiedAt: Date()
        )
        saveManifest()
        states[model.id] = .ready(localURL: finalURL, sha256: computed)
    }

    // MARK: - Persistence & Scanning

    private func scanInstalledModels() {
        let fm = FileManager.default
        for model in Self.catalog {
            let finalURL = modelsDirectoryURL.appendingPathComponent(model.filename)
            let partURL = modelsDirectoryURL.appendingPathComponent("\(model.filename).part")

            if fm.fileExists(atPath: finalURL.path) {
                if let entry = manifest[model.id] {
                    states[model.id] = .ready(localURL: finalURL, sha256: entry.sha256)
                } else {
                    // Present on disk without manifest entry; mark ready with placeholder hash until verified.
                    states[model.id] = .ready(localURL: finalURL, sha256: "unverified-local")
                }
            } else if fm.fileExists(atPath: partURL.path) {
                let bytes = Self.fileSize(at: partURL)
                states[model.id] = .paused(bytesWritten: bytes, totalBytes: model.expectedBytes)
            } else {
                states[model.id] = .notDownloaded
            }
        }
    }

    private func loadManifest() {
        guard let data = try? Data(contentsOf: AppDirectories.modelManifestURL),
              let decoded = try? JSONDecoder().decode([String: ModelManifestEntry].self, from: data) else {
            manifest = [:]
            return
        }
        manifest = decoded
    }

    private func saveManifest() {
        try? AppDirectories.ensureDirectoriesExist()
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? encoder.encode(manifest) {
            try? data.write(to: AppDirectories.modelManifestURL, options: .atomic)
        }
    }

    nonisolated static func fileSize(at url: URL) -> Int64 {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
              let size = attrs[.size] as? NSNumber else {
            return 0
        }
        return size.int64Value
    }

    nonisolated static func computeStreamingSHA256(fileURL: URL) -> String? {
        guard let handle = try? FileHandle(forReadingFrom: fileURL) else {
            return nil
        }
        defer { try? handle.close() }

        var hasher = SHA256()
        let chunkSize = 4 * 1024 * 1024 // 4 MB streaming chunks
        while true {
            let chunk: Data
            do {
                guard let data = try handle.read(upToCount: chunkSize), !data.isEmpty else {
                    break
                }
                chunk = data
            } catch {
                return nil
            }
            hasher.update(data: chunk)
        }

        let digest = hasher.finalize()
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    nonisolated static func parseSHA256Header(_ raw: String?) -> String? {
        guard let raw else { return nil }
        var cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if cleaned.hasPrefix("W/") {
            cleaned = String(cleaned.dropFirst(2))
        }
        cleaned = cleaned.trimmingCharacters(in: CharacterSet(charactersIn: "\""))
        guard cleaned.count == 64,
              cleaned.allSatisfy({ $0.isHexDigit }) else {
            return nil
        }
        return cleaned.lowercased()
    }
}

// MARK: - Resumable Streaming Downloader

private final class MetadataRedirectBlocker: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        // Stop before following CDN redirect so Hugging Face X-Linked-Etag & X-Linked-Size remain visible.
        completionHandler(nil)
    }
}

private final class ModelDownloadTask: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private let model: ModelDescriptor
    private let destinationURL: URL
    private let partURL: URL
    private let onStateChange: @Sendable (ModelDownloadState) -> Void

    private var session: URLSession?
    private var dataTask: URLSessionDataTask?
    private var fileHandle: FileHandle?

    private var expectedSHA256: String?
    private var totalBytes: Int64
    private var bytesWritten: Int64 = 0
    private var startTime = Date()
    private var initialOffset: Int64 = 0
    private var lastProgressEmit = Date.distantPast
    private var isPaused = false
    private var isCancelled = false

    init(
        model: ModelDescriptor,
        destinationURL: URL,
        partURL: URL,
        onStateChange: @escaping @Sendable (ModelDownloadState) -> Void
    ) {
        self.model = model
        self.destinationURL = destinationURL
        self.partURL = partURL
        self.totalBytes = model.expectedBytes
        self.expectedSHA256 = model.pinnedSHA256
        self.onStateChange = onStateChange
    }

    func start() {
        Task.detached(priority: .utility) { [weak self] in
            guard let self else { return }
            await self.resolveMetadataAndBeginTransfer()
        }
    }

    func pause() {
        isPaused = true
        dataTask?.cancel()
        closeFile()
        session?.invalidateAndCancel()
        onStateChange(.paused(bytesWritten: bytesWritten, totalBytes: totalBytes))
    }

    func cancel() {
        isCancelled = true
        dataTask?.cancel()
        closeFile()
        session?.invalidateAndCancel()
    }

    private func resolveMetadataAndBeginTransfer() async {
        guard model.url.scheme?.lowercased() == "https" else {
            onStateChange(.failed(message: "Model URL must use HTTPS."))
            return
        }

        // Probe Hugging Face HEAD without following redirect to extract authoritative LFS SHA-256.
        let metaDelegate = MetadataRedirectBlocker()
        let metaConfig = URLSessionConfiguration.ephemeral
        metaConfig.timeoutIntervalForRequest = 20
        let metaSession = URLSession(configuration: metaConfig, delegate: metaDelegate, delegateQueue: nil)
        defer { metaSession.invalidateAndCancel() }

        var headRequest = URLRequest(url: model.url)
        headRequest.httpMethod = "HEAD"

        if let (_, response) = try? await metaSession.data(for: headRequest),
           let http = response as? HTTPURLResponse {
            if let linkedSizeStr = http.value(forHTTPHeaderField: "X-Linked-Size"),
               let linkedSize = Int64(linkedSizeStr), linkedSize > 0 {
                self.totalBytes = linkedSize
            } else if http.expectedContentLength > 0 {
                self.totalBytes = http.expectedContentLength
            }

            if self.expectedSHA256 == nil {
                if let hubHash = ModelManager.parseSHA256Header(http.value(forHTTPHeaderField: "X-Linked-Etag")) {
                    self.expectedSHA256 = hubHash
                } else if let etagHash = ModelManager.parseSHA256Header(http.value(forHTTPHeaderField: "ETag")) {
                    self.expectedSHA256 = etagHash
                }
            }
        }

        guard !isPaused, !isCancelled else { return }

        let existing = ModelManager.fileSize(at: partURL)
        self.bytesWritten = existing
        self.initialOffset = existing
        self.startTime = Date()

        var request = URLRequest(url: model.url)
        request.timeoutInterval = 60
        if existing > 0 {
            request.setValue("bytes=\(existing)-", forHTTPHeaderField: "Range")
        }

        let config = URLSessionConfiguration.default
        config.waitsForConnectivity = true
        config.timeoutIntervalForResource = 60 * 60 * 2
        let dlSession = URLSession(configuration: config, delegate: self, delegateQueue: nil)
        self.session = dlSession

        let task = dlSession.dataTask(with: request)
        self.dataTask = task
        task.resume()
    }

    // Reject insecure HTTP downgrades during redirect chains.
    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        if request.url?.scheme?.lowercased() != "https" {
            completionHandler(nil)
            return
        }
        completionHandler(request)
    }

    func urlSession(
        _ session: URLSession,
        dataTask: URLSessionDataTask,
        didReceive response: URLResponse,
        completionHandler: @escaping (URLSession.ResponseDisposition) -> Void
    ) {
        guard let http = response as? HTTPURLResponse else {
            completionHandler(.cancel)
            onStateChange(.failed(message: "Invalid server response while downloading \(model.name)."))
            return
        }

        guard (200...299).contains(http.statusCode) else {
            completionHandler(.cancel)
            onStateChange(.failed(message: "Download failed with HTTP \(http.statusCode)."))
            return
        }

        let fm = FileManager.default
        if http.statusCode == 200 && bytesWritten > 0 {
            // Server ignored Range header; restart cleanly from byte 0.
            try? fm.removeItem(at: partURL)
            bytesWritten = 0
            initialOffset = 0
            startTime = Date()
        }

        if http.statusCode == 206 {
            if let rangeHeader = http.value(forHTTPHeaderField: "Content-Range"),
               let slashIndex = rangeHeader.lastIndex(of: "/"),
               let fullSize = Int64(rangeHeader[rangeHeader.index(after: slashIndex)...]) {
                totalBytes = fullSize
            }
        } else if http.expectedContentLength > 0 {
            totalBytes = http.expectedContentLength
        }

        if !fm.fileExists(atPath: partURL.path) {
            fm.createFile(atPath: partURL.path, contents: nil, attributes: nil)
        }

        do {
            let handle = try FileHandle(forWritingTo: partURL)
            try handle.seekToEnd()
            self.fileHandle = handle
            completionHandler(.allow)
        } catch {
            completionHandler(.cancel)
            onStateChange(.failed(message: "Unable to open partial file for writing: \(error.localizedDescription)"))
        }
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        guard !isPaused, !isCancelled, let fileHandle else { return }
        do {
            try fileHandle.write(contentsOf: data)
            bytesWritten += Int64(data.count)
            emitProgressIfNeeded()
        } catch {
            dataTask.cancel()
            closeFile()
            onStateChange(.failed(message: "Disk write error: \(error.localizedDescription)"))
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        closeFile()
        session.finishTasksAndInvalidate()

        if isPaused || isCancelled {
            return
        }

        if let error {
            let nsErr = error as NSError
            if nsErr.domain == NSURLErrorDomain && nsErr.code == NSURLErrorCancelled {
                return
            }
            onStateChange(.paused(bytesWritten: bytesWritten, totalBytes: totalBytes))
            return
        }

        onStateChange(.verifying)

        let expected = self.expectedSHA256
        let part = self.partURL
        let dest = self.destinationURL

        Task.detached(priority: .utility) { [onStateChange] in
            guard let computed = ModelManager.computeStreamingSHA256(fileURL: part) else {
                onStateChange(.failed(message: "Failed to compute SHA-256 checksum for downloaded model."))
                return
            }

            if let expected, computed.lowercased() != expected.lowercased() {
                try? FileManager.default.removeItem(at: part)
                onStateChange(.failed(message: "SHA-256 verification failed. The partial file was deleted; please retry."))
                return
            }

            do {
                let fm = FileManager.default
                if fm.fileExists(atPath: dest.path) {
                    try fm.removeItem(at: dest)
                }
                try fm.moveItem(at: part, to: dest)
                onStateChange(.ready(localURL: dest, sha256: computed))
            } catch {
                onStateChange(.failed(message: "Failed to finalize model file: \(error.localizedDescription)"))
            }
        }
    }

    private func emitProgressIfNeeded() {
        let now = Date()
        guard now.timeIntervalSince(lastProgressEmit) >= 0.15 else { return }
        lastProgressEmit = now

        let elapsed = max(0.1, now.timeIntervalSince(startTime))
        let deltaBytes = max(0, bytesWritten - initialOffset)
        let speed = Double(deltaBytes) / elapsed
        let denom = max(1, totalBytes)
        let progress = min(1.0, max(0.0, Double(bytesWritten) / Double(denom)))

        onStateChange(.downloading(progress: progress, bytesWritten: bytesWritten, totalBytes: totalBytes, bytesPerSecond: speed))
    }

    private func closeFile() {
        if let fileHandle {
            try? fileHandle.synchronize()
            try? fileHandle.close()
            self.fileHandle = nil
        }
    }
}

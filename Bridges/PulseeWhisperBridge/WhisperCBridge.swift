import Foundation
import whisper

public struct WhisperSegment: Sendable, Hashable {
    public let text: String
    public let startSeconds: Double
    public let endSeconds: Double
    public let noSpeechProbability: Float

    public init(text: String, startSeconds: Double, endSeconds: Double, noSpeechProbability: Float) {
        self.text = text
        self.startSeconds = startSeconds
        self.endSeconds = endSeconds
        self.noSpeechProbability = noSpeechProbability
    }
}

public enum WhisperBridgeError: Error, LocalizedError, Sendable {
    case modelFileMissing(String)
    case initializationFailed(String)
    case transcriptionFailed(code: Int32)

    public var errorDescription: String? {
        switch self {
        case .modelFileMissing(let path):
            return "Whisper model file was not found at \(path)."
        case .initializationFailed(let path):
            return "Failed to initialize whisper.cpp context from \(path)."
        case .transcriptionFailed(let code):
            return "whisper.cpp transcription failed with status code \(code)."
        }
    }
}

private enum WhisperLogging {
    static let configure: Void = {
        whisper_log_set({ level, text, _ in
            guard level == GGML_LOG_LEVEL_ERROR, let text else { return }
            let message = String(cString: text).trimmingCharacters(in: .whitespacesAndNewlines)
            if !message.isEmpty {
                fputs("[whisper.cpp] \(message)\n", stderr)
            }
        }, nil)
    }()
}

/// Thread-confined wrapper around a `whisper_context` pointer.
/// Callers must serialize access (Pulsee wraps this inside `actor WhisperEngine`).
public final class WhisperCContext: @unchecked Sendable {
    private let context: OpaquePointer
    public let modelPath: String
    public let usesGPU: Bool

    private static let hallucinationMarkers: Set<String> = [
        "[blank_audio]",
        "(music)",
        "[music]",
        "[silence]",
        "(silence)",
        "[applause]",
        "(applause)",
        "[laughter]",
        "(laughter)",
        "..."
    ]

    public init(modelPath: String, useGPU: Bool) throws {
        _ = WhisperLogging.configure

        guard FileManager.default.fileExists(atPath: modelPath) else {
            throw WhisperBridgeError.modelFileMissing(modelPath)
        }

        var cparams = whisper_context_default_params()
        cparams.use_gpu = useGPU
        cparams.flash_attn = useGPU

        guard let ctx = modelPath.withCString({ pathPtr in
            whisper_init_from_file_with_params(pathPtr, cparams)
        }) else {
            throw WhisperBridgeError.initializationFailed(modelPath)
        }

        self.context = ctx
        self.modelPath = modelPath
        self.usesGPU = useGPU
    }

    deinit {
        whisper_free(context)
    }

    public func transcribe(
        samples: [Float],
        threads: Int32,
        language: String = "en",
        isDistilModel: Bool = false
    ) throws -> [WhisperSegment] {
        guard !samples.isEmpty else { return [] }

        var params = whisper_full_default_params(WHISPER_SAMPLING_GREEDY)
        params.n_threads = max(1, threads)
        params.translate = false
        params.no_context = true
        params.single_segment = false
        params.no_timestamps = isDistilModel
        params.print_special = false
        params.print_progress = false
        params.print_realtime = false
        params.print_timestamps = false
        params.suppress_blank = true
        params.suppress_nst = true
        params.detect_language = false
        params.offset_ms = 0
        params.temperature = 0.0

        let status: Int32 = language.withCString { langPtr in
            params.language = langPtr
            return samples.withUnsafeBufferPointer { buffer in
                whisper_full(context, params, buffer.baseAddress, Int32(buffer.count))
            }
        }

        guard status == 0 else {
            throw WhisperBridgeError.transcriptionFailed(code: status)
        }

        let segmentCount = whisper_full_n_segments(context)
        var segments: [WhisperSegment] = []
        segments.reserveCapacity(Int(max(0, segmentCount)))

        let chunkDurationSeconds = Double(samples.count) / 16_000.0

        for idx in 0..<segmentCount {
            guard let textPtr = whisper_full_get_segment_text(context, idx) else {
                continue
            }

            let rawText = String(cString: textPtr).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !rawText.isEmpty else { continue }

            let noSpeechProb = whisper_full_get_segment_no_speech_prob(context, idx)
            if noSpeechProb > 0.75 {
                continue
            }

            if Self.hallucinationMarkers.contains(rawText.lowercased()) {
                continue
            }

            let startSec: Double
            let endSec: Double
            if isDistilModel {
                startSec = 0
                endSec = chunkDurationSeconds
            } else {
                startSec = Double(whisper_full_get_segment_t0(context, idx)) * 0.01
                endSec = max(startSec, Double(whisper_full_get_segment_t1(context, idx)) * 0.01)
            }

            segments.append(
                WhisperSegment(
                    text: rawText,
                    startSeconds: startSec,
                    endSeconds: endSec,
                    noSpeechProbability: noSpeechProb
                )
            )
        }

        return segments
    }
}

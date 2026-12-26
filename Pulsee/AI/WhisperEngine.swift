import Foundation
import PulseeWhisperBridge

/// Serialized actor wrapping embedded whisper.cpp (`PulseeWhisperBridge`).
/// Automatically selects Metal GPU acceleration on Apple Silicon and CPU/Accelerate on Intel.
public actor WhisperEngine {
    private var context: WhisperCContext?
    private var loadedModelID: String?
    private var loadedModelPath: String?

    public init() {}

    public func isLoaded(modelID: String) -> Bool {
        context != nil && loadedModelID == modelID
    }

    public func transcribe(
        chunk: AudioChunk,
        sessionId: String,
        modelDescriptor: ModelDescriptor,
        modelURL: URL,
        hardware: HardwareSnapshot
    ) throws -> TranscriptChunk? {
        guard !chunk.samples.isEmpty else { return nil }

        let useGPU = hardware.hasMetalGPU && !hardware.architecture.isIntel
        let threads = Int32(max(1, min(6, hardware.performanceCores)))

        let ctx = try ensureContext(
            modelID: modelDescriptor.id,
            modelPath: modelURL.path,
            useGPU: useGPU
        )

        let segments = try ctx.transcribe(
            samples: chunk.samples,
            threads: threads,
            language: "en",
            isDistilModel: modelDescriptor.isDistilWhisper
        )

        let combinedText = segments
            .map(\.text)
            .joined(separator: " ")
            .replacingOccurrences(of: "  ", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)

        guard !combinedText.isEmpty else {
            return nil
        }

        let avgSpeechProb = segments.reduce(Float(0)) { $0 + (1.0 - $1.noSpeechProbability) } / Float(max(1, segments.count))
        let avgNoSpeechProb = max(0.0, min(1.0, 1.0 - avgSpeechProb))

        if Self.shouldSuppressPhantomTranscript(
            text: combinedText,
            rmsLevel: chunk.rmsLevel,
            avgNoSpeechProb: avgNoSpeechProb
        ) {
            return nil
        }

        return TranscriptChunk(
            sessionId: sessionId,
            speaker: chunk.speaker,
            text: combinedText,
            startedAt: chunk.startedAt,
            endedAt: chunk.endedAt,
            confidence: max(0.0, min(1.0, avgSpeechProb)),
            modelId: modelDescriptor.id
        )
    }

    private static let phantomShortUtterances: Set<String> = [
        "", "i'm", "thanks", "thank you", "you", "bye", "ok", "okay", "yeah", "uh", "um", "hmm", "..."
    ]

    public static func shouldSuppressPhantomTranscript(
        text: String,
        rmsLevel: Float,
        avgNoSpeechProb: Float
    ) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return true }

        let normalized = trimmed
            .lowercased()
            .trimmingCharacters(in: CharacterSet(charactersIn: ".,!?;:—–-…\"' "))

        if normalized.isEmpty {
            return true
        }

        if phantomShortUtterances.contains(normalized) && (rmsLevel < 0.015 || avgNoSpeechProb > 0.45) {
            return true
        }

        if !normalized.contains(" ") && normalized.count <= 2 && rmsLevel < 0.012 {
            return true
        }

        return false
    }

    public func unload() {
        context = nil
        loadedModelID = nil
        loadedModelPath = nil
    }

    private func ensureContext(modelID: String, modelPath: String, useGPU: Bool) throws -> WhisperCContext {
        if let context, loadedModelID == modelID, loadedModelPath == modelPath {
            return context
        }

        // Release old context before loading a new model to avoid peak RAM spikes.
        unload()
        let newContext = try WhisperCContext(modelPath: modelPath, useGPU: useGPU)
        self.context = newContext
        self.loadedModelID = modelID
        self.loadedModelPath = modelPath
        return newContext
    }
}

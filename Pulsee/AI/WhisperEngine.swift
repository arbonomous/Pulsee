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

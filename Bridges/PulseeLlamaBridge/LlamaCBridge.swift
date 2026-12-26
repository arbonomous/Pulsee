import Foundation
import llama

public enum LlamaBridgeError: Error, LocalizedError, Sendable {
    case modelFileMissing(String)
    case modelLoadFailed(String)
    case contextInitializationFailed
    case tokenizationFailed
    case decodeFailed(code: Int32)

    public var errorDescription: String? {
        switch self {
        case .modelFileMissing(let path):
            return "LLM model file was not found at \(path)."
        case .modelLoadFailed(let path):
            return "Failed to load GGUF model from \(path)."
        case .contextInitializationFailed:
            return "Failed to initialize llama.cpp inference context."
        case .tokenizationFailed:
            return "Failed to tokenize prompt text."
        case .decodeFailed(let code):
            return "llama.cpp decode failed with status code \(code)."
        }
    }
}

private enum LlamaBackendLifecycle {
    // Initialize the global llama/ggml backend once per process.
    // Do NOT call llama_backend_free() inside instance deinit so Lite-tier
    // reload cycles never tear down the shared Metal/CPU backend.
    static let initialized: Void = {
        llama_backend_init()
        llama_log_set({ level, text, _ in
            guard level == GGML_LOG_LEVEL_ERROR, let text else { return }
            let message = String(cString: text).trimmingCharacters(in: .whitespacesAndNewlines)
            if !message.isEmpty {
                fputs("[llama.cpp] \(message)\n", stderr)
            }
        }, nil)
    }()
}

/// Thread-confined wrapper around `llama_model`, `llama_context`, and `llama_batch_ext`.
/// Callers must serialize access (Pulsee wraps this inside `actor LocalLLMEngine`).
public final class LlamaCContext: @unchecked Sendable {
    private let model: OpaquePointer
    private let context: OpaquePointer
    private let vocab: OpaquePointer
    private let batch: OpaquePointer
    public let contextSize: Int32
    public let batchSize: Int32
    public let modelPath: String
    public let gpuLayers: Int32

    public init(
        modelPath: String,
        contextSize: UInt32 = 4096,
        gpuLayers: Int32 = 99,
        threads: Int32 = 4
    ) throws {
        _ = LlamaBackendLifecycle.initialized

        guard FileManager.default.fileExists(atPath: modelPath) else {
            throw LlamaBridgeError.modelFileMissing(modelPath)
        }

        var modelParams = llama_model_default_params()
        modelParams.n_gpu_layers = gpuLayers

        guard let loadedModel = modelPath.withCString({ pathPtr in
            llama_model_load_from_file(pathPtr, modelParams)
        }) else {
            throw LlamaBridgeError.modelLoadFailed(modelPath)
        }

        let effectiveCtx = max(512, contextSize)
        let effectiveBatch = min(512, effectiveCtx)
        let effectiveThreads = max(1, threads)

        var ctxParams = llama_context_default_params()
        ctxParams.n_ctx = effectiveCtx
        ctxParams.n_batch = effectiveBatch
        ctxParams.n_threads = effectiveThreads
        ctxParams.n_threads_batch = effectiveThreads

        guard let loadedContext = llama_init_from_model(loadedModel, ctxParams) else {
            llama_model_free(loadedModel)
            throw LlamaBridgeError.contextInitializationFailed
        }

        guard let loadedVocab = llama_model_get_vocab(loadedModel),
              let loadedBatch = llama_batch_ext_init(loadedContext) else {
            llama_free(loadedContext)
            llama_model_free(loadedModel)
            throw LlamaBridgeError.contextInitializationFailed
        }

        self.model = loadedModel
        self.context = loadedContext
        self.vocab = loadedVocab
        self.batch = loadedBatch
        self.contextSize = Int32(effectiveCtx)
        self.batchSize = Int32(effectiveBatch)
        self.modelPath = modelPath
        self.gpuLayers = gpuLayers
    }

    deinit {
        // Strict reverse teardown order matching llama.h lifetime requirements.
        llama_batch_ext_free(batch)
        llama_free(context)
        llama_model_free(model)
    }

    public func formatChatPrompt(systemPrompt: String, userPrompt: String) -> String {
        let fallback = """
        <|im_start|>system
        \(systemPrompt)<|im_end|>
        <|im_start|>user
        \(userPrompt)<|im_end|>
        <|im_start|>assistant
        """

        guard let templatePtr = llama_model_chat_template(model, nil) else {
            return fallback
        }

        return "system".withCString { systemRole in
            systemPrompt.withCString { systemContent in
                "user".withCString { userRole in
                    userPrompt.withCString { userContent in
                        var messages: [llama_chat_message] = [
                            llama_chat_message(role: systemRole, content: systemContent),
                            llama_chat_message(role: userRole, content: userContent)
                        ]

                        let initialCapacity = max(1024, (systemPrompt.utf8.count + userPrompt.utf8.count) * 2 + 256)
                        var buffer = [CChar](repeating: 0, count: initialCapacity)

                        let required = llama_chat_apply_template(
                            templatePtr,
                            &messages,
                            messages.count,
                            true,
                            &buffer,
                            Int32(buffer.count)
                        )

                        if required < 0 {
                            return fallback
                        }

                        if Int(required) >= buffer.count {
                            buffer = [CChar](repeating: 0, count: Int(required) + 16)
                            let retry = llama_chat_apply_template(
                                templatePtr,
                                &messages,
                                messages.count,
                                true,
                                &buffer,
                                Int32(buffer.count)
                            )
                            guard retry >= 0 else { return fallback }
                            let count = min(Int(retry), buffer.count)
                            let bytes = buffer.prefix(count).map { UInt8(bitPattern: $0) }
                            return String(decoding: bytes, as: UTF8.self)
                        }

                        let bytes = buffer.prefix(Int(required)).map { UInt8(bitPattern: $0) }
                        return String(decoding: bytes, as: UTF8.self)
                    }
                }
            }
        }
    }

    public func generate(
        systemPrompt: String,
        userPrompt: String,
        maxTokens: Int32 = 512,
        temperature: Float = 0.2,
        seed: UInt32 = 42,
        shouldCancel: (@Sendable () -> Bool)? = nil,
        onToken: (@Sendable (String) -> Void)? = nil
    ) throws -> String {
        llama_memory_clear(llama_get_memory(context), true)

        let prompt = formatChatPrompt(systemPrompt: systemPrompt, userPrompt: userPrompt)
        var promptTokens = try tokenize(prompt: prompt, addSpecial: true, parseSpecial: true)

        let maxPromptTokens = max(1, Int(contextSize) - Int(maxTokens) - 32)
        if promptTokens.count > maxPromptTokens {
            // Preserve the end of the prompt where recent context and instructions sit.
            let keepStart = max(0, promptTokens.count - maxPromptTokens)
            promptTokens = Array(promptTokens[keepStart...])
        }

        // Prefill prompt in batches respecting context batchSize.
        var offset = 0
        while offset < promptTokens.count {
            if shouldCancel?() == true {
                return ""
            }
            let chunkEnd = min(offset + Int(batchSize), promptTokens.count)
            llama_batch_ext_clear(batch)

            for idx in offset..<chunkEnd {
                let batchIdx = llama_batch_ext_add_token(batch, 0, promptTokens[idx])
                if batchIdx < 0 {
                    throw LlamaBridgeError.decodeFailed(code: batchIdx)
                }
                var pos: llama_pos = Int32(idx)
                llama_batch_ext_set_pos(batch, batchIdx, &pos)
                let wantsLogits = (idx == promptTokens.count - 1)
                llama_batch_ext_set_output_logits(batch, batchIdx, wantsLogits)
            }

            let status = llama_process(context, LLAMA_PROCESS_TYPE_DECODE, batch)
            if status != 0 {
                throw LlamaBridgeError.decodeFailed(code: status)
            }
            offset = chunkEnd
        }

        let sparams = llama_sampler_chain_default_params()
        guard let sampler = llama_sampler_chain_init(sparams) else {
            throw LlamaBridgeError.contextInitializationFailed
        }
        defer { llama_sampler_free(sampler) }

        llama_sampler_chain_add(sampler, llama_sampler_init_top_k(40))
        llama_sampler_chain_add(sampler, llama_sampler_init_top_p(0.9, 1))
        llama_sampler_chain_add(sampler, llama_sampler_init_min_p(0.05, 1))
        if temperature <= 0.0 {
            llama_sampler_chain_add(sampler, llama_sampler_init_greedy())
        } else {
            llama_sampler_chain_add(sampler, llama_sampler_init_temp(temperature))
            llama_sampler_chain_add(sampler, llama_sampler_init_dist(seed))
        }

        var currentPos = Int32(promptTokens.count)
        var generated = ""
        var pendingUTF8: [CChar] = []
        let hardLimit = min(maxTokens, contextSize - currentPos - 1)

        guard hardLimit > 0 else { return "" }

        for _ in 0..<hardLimit {
            if shouldCancel?() == true {
                break
            }

            let nextToken = llama_sampler_sample(sampler, context, -1)
            if llama_vocab_is_eog(vocab, nextToken) {
                if !pendingUTF8.isEmpty {
                    let tail = String(cString: pendingUTF8 + [0])
                    generated += tail
                    onToken?(tail)
                    pendingUTF8.removeAll()
                }
                break
            }

            let pieceBytes = tokenToPiece(token: nextToken)
            pendingUTF8.append(contentsOf: pieceBytes)

            if let validPiece = flushValidUTF8(buffer: &pendingUTF8), !validPiece.isEmpty {
                generated += validPiece
                onToken?(validPiece)
            }

            llama_batch_ext_clear(batch)
            let batchIdx = llama_batch_ext_add_token(batch, 0, nextToken)
            if batchIdx < 0 {
                throw LlamaBridgeError.decodeFailed(code: batchIdx)
            }
            var pos: llama_pos = currentPos
            llama_batch_ext_set_pos(batch, batchIdx, &pos)
            llama_batch_ext_set_output_logits(batch, batchIdx, true)

            let status = llama_process(context, LLAMA_PROCESS_TYPE_DECODE, batch)
            if status != 0 {
                throw LlamaBridgeError.decodeFailed(code: status)
            }

            currentPos += 1
        }

        if !pendingUTF8.isEmpty {
            let tail = String(cString: pendingUTF8 + [0])
            generated += tail
            onToken?(tail)
        }

        return generated.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func tokenize(prompt: String, addSpecial: Bool, parseSpecial: Bool) throws -> [llama_token] {
        let utf8Count = Int32(prompt.utf8.count)
        let maxTokens = max(16, utf8Count + (addSpecial ? 2 : 0) + 8)
        var tokens = [llama_token](repeating: 0, count: Int(maxTokens))

        let count = prompt.withCString { cstr in
            llama_tokenize(vocab, cstr, utf8Count, &tokens, maxTokens, addSpecial, parseSpecial)
        }

        if count < 0 {
            let needed = Int(-count)
            tokens = [llama_token](repeating: 0, count: needed)
            let retry = prompt.withCString { cstr in
                llama_tokenize(vocab, cstr, utf8Count, &tokens, Int32(needed), addSpecial, parseSpecial)
            }
            guard retry >= 0 else {
                throw LlamaBridgeError.tokenizationFailed
            }
            return Array(tokens.prefix(Int(retry)))
        }

        return Array(tokens.prefix(Int(count)))
    }

    private func tokenToPiece(token: llama_token) -> [CChar] {
        var buffer = [CChar](repeating: 0, count: 16)
        let written = llama_token_to_piece(vocab, token, &buffer, Int32(buffer.count), 0, false)
        if written < 0 {
            let needed = Int(-written)
            buffer = [CChar](repeating: 0, count: needed)
            let retry = llama_token_to_piece(vocab, token, &buffer, Int32(needed), 0, false)
            guard retry > 0 else { return [] }
            return Array(buffer.prefix(Int(retry)))
        }
        return Array(buffer.prefix(Int(written)))
    }

    private func flushValidUTF8(buffer: inout [CChar]) -> String? {
        if let valid = String(validatingUTF8: buffer + [0]) {
            buffer.removeAll(keepingCapacity: true)
            return valid
        }
        if (1..<buffer.count).contains(where: { suffixLen in
            String(validatingUTF8: Array(buffer.suffix(suffixLen)) + [0]) != nil
        }) {
            let decoded = String(cString: buffer + [0])
            buffer.removeAll(keepingCapacity: true)
            return decoded
        }
        return nil
    }
}

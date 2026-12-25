import Foundation
import Observation
import llama

struct GenerationStats {
    var finalText: String
    var thinkingText: String = ""
    var interrupted: Bool
    var warning: String?
    var generatedTokens: Int
    var tokensPerSecond: Double
}

/// Cumulative streamed reply: reasoning (thinking mode only) + answer.
struct PartialReply: Sendable {
    var thinking: String
    var answer: String
}

enum EngineError: LocalizedError {
    case modelLoadFailed(String)
    case contextFailed
    case promptTooLong
    case decodeFailed(Int32)
    case tokenizeFailed
    case busy

    var errorDescription: String? {
        switch self {
        case .modelLoadFailed(let name):
            return "模型載入失敗（\(name)），可能是記憶體不足或檔案損壞"
        case .contextFailed:
            return "推論 context 建立失敗，可能是記憶體不足，請降低 context 長度"
        case .promptTooLong:
            return "對話太長，塞不進目前的 context，請開新對話或提高 context 長度"
        case .decodeFailed(let code):
            return "生成中斷（llama_process 回傳 \(code)）"
        case .tokenizeFailed:
            return "文字編碼失敗"
        case .busy:
            return "我還在忙上一句，請等我說完"
        }
    }
}

/// Thread-safe stop flag shared between the UI and the decode loop.
final class CancelFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false

    func cancel() {
        lock.lock()
        cancelled = true
        lock.unlock()
    }

    func reset() {
        lock.lock()
        cancelled = false
        lock.unlock()
    }

    var isCancelled: Bool {
        lock.lock()
        defer { lock.unlock() }
        return cancelled
    }
}

/// Owns the llama.cpp model/context. All C calls happen on this actor so
/// the UI thread never blocks on inference.
actor LlamaCore {
    private var model: OpaquePointer?
    private var context: OpaquePointer?
    private var vocab: OpaquePointer?
    private var batch: OpaquePointer?
    private var loadedKey: String?
    private static var backendInitialized = false

    var isLoaded: Bool { model != nil }

    func load(path: String, key: String, settings: AppSettings) throws {
        if loadedKey == key, model != nil {
            return
        }
        unload()

        if !Self.backendInitialized {
            llama_backend_init()
            Self.backendInitialized = true
        }

        var modelParams = llama_model_default_params()
        #if targetEnvironment(simulator)
        modelParams.n_gpu_layers = 0
        #else
        modelParams.n_gpu_layers = 999 // all layers on Metal
        #endif
        modelParams.load_mode = LLAMA_LOAD_MODE_MMAP
        modelParams.load_mtp = false

        guard let loadedModel = llama_model_load_from_file(path, modelParams) else {
            throw EngineError.modelLoadFailed((path as NSString).lastPathComponent)
        }

        var ctxParams = llama_context_default_params()
        ctxParams.n_ctx = UInt32(settings.contextLength)
        ctxParams.n_batch = UInt32(min(settings.contextLength, 1024))
        ctxParams.n_ubatch = 512
        ctxParams.n_seq_max = 1
        let processors = ProcessInfo.processInfo.processorCount
        ctxParams.n_threads = Int32(max(1, min(4, processors - 2)))
        ctxParams.n_threads_batch = Int32(max(1, min(6, processors)))
        if settings.quantizeKVCache {
            ctxParams.flash_attn_type = LLAMA_FLASH_ATTN_TYPE_AUTO
            ctxParams.type_k = GGML_TYPE_Q8_0
            ctxParams.type_v = GGML_TYPE_Q8_0
        } else {
            ctxParams.flash_attn_type = LLAMA_FLASH_ATTN_TYPE_AUTO
            ctxParams.type_k = GGML_TYPE_F16
            ctxParams.type_v = GGML_TYPE_F16
        }
        ctxParams.offload_kqv = true

        var loadedContext = llama_init_from_model(loadedModel, ctxParams)
        if loadedContext == nil && settings.quantizeKVCache {
            // Quantized V cache needs flash attention; some models /
            // backends cannot provide it. Fall back to f16 KV instead
            // of failing the whole load.
            ctxParams.type_k = GGML_TYPE_F16
            ctxParams.type_v = GGML_TYPE_F16
            ctxParams.flash_attn_type = LLAMA_FLASH_ATTN_TYPE_AUTO
            loadedContext = llama_init_from_model(loadedModel, ctxParams)
        }
        guard let loadedContext else {
            llama_model_free(loadedModel)
            throw EngineError.contextFailed
        }

        model = loadedModel
        context = loadedContext
        vocab = llama_model_get_vocab(loadedModel)
        batch = llama_batch_ext_init(loadedContext)
        loadedKey = key
    }

    func unload() {
        if let batch { llama_batch_ext_free(batch) }
        if let context { llama_free(context) }
        if let model { llama_model_free(model) }
        batch = nil
        context = nil
        model = nil
        vocab = nil
        loadedKey = nil
    }

    func modelDescription() -> String? {
        guard let model else { return nil }
        var buffer = [CChar](repeating: 0, count: 256)
        let count = llama_model_desc(model, &buffer, 256)
        guard count > 0 else { return nil }
        return String(cString: buffer)
    }

    /// Run one generation. `onPartial` receives the cumulative
    /// (thinking, answer) after each token; in non-thinking mode the
    /// thinking part is always empty and think blocks are stripped.
    func generate(
        messages: [PromptMessage],
        settings: AppSettings,
        cancelFlag: CancelFlag,
        onPartial: @Sendable (PartialReply) -> Void
    ) throws -> GenerationStats {
        guard let context, let vocab, let batch else {
            throw EngineError.contextFailed
        }

        // Trim oldest history until prompt + reply fits the context.
        var working = messages
        var promptTokens = try tokenize(ChatTemplate.buildPrompt(messages: working, thinking: settings.thinkingEnabled), vocab: vocab)
        let budget = settings.contextLength - settings.effectiveMaxTokens - 16
        while promptTokens.count > budget {
            // Keep system (first) and the latest user message (last).
            guard working.count > 2 else { throw EngineError.promptTooLong }
            working.remove(at: 1)
            promptTokens = try tokenize(ChatTemplate.buildPrompt(messages: working, thinking: settings.thinkingEnabled), vocab: vocab)
        }

        llama_memory_clear(llama_get_memory(context), true)

        // Prompt processing in chunks of n_batch.
        let chunkSize = max(1, Int(llama_n_batch(context)))
        var position: Int32 = 0
        var index = 0
        while index < promptTokens.count {
            if cancelFlag.isCancelled {
                return GenerationStats(finalText: "", interrupted: true, warning: nil,
                                       generatedTokens: 0, tokensPerSecond: 0)
            }
            let end = min(index + chunkSize, promptTokens.count)
            llama_batch_ext_clear(batch)
            for i in index..<end {
                let idx = llama_batch_ext_add_token(batch, 0, promptTokens[i])
                if idx < 0 { throw EngineError.decodeFailed(idx) }
                var pos = position
                llama_batch_ext_set_pos(batch, idx, &pos)
                llama_batch_ext_set_output_logits(batch, idx, i == promptTokens.count - 1)
                position += 1
            }
            let result = llama_process(context, LLAMA_PROCESS_TYPE_DECODE, batch)
            if result != 0 { throw EngineError.decodeFailed(result) }
            index = end
        }

        // Sampler chain: top-k -> top-p -> temperature -> distribution.
        let sampler: UnsafeMutablePointer<llama_sampler>
        if settings.thinkingEnabled {
            // Qwen thinking-mode recommendation; independent of the
            // user's non-thinking sliders so neither pollutes the other.
            sampler = llama_sampler_chain_init(llama_sampler_chain_default_params())
            llama_sampler_chain_add(sampler, llama_sampler_init_top_k(20))
            llama_sampler_chain_add(sampler, llama_sampler_init_top_p(0.95, 1))
            llama_sampler_chain_add(sampler, llama_sampler_init_temp(0.6))
            llama_sampler_chain_add(sampler, llama_sampler_init_dist(UInt32.random(in: 1...UInt32.max)))
        } else if settings.temperature <= 0.01 {
            sampler = llama_sampler_chain_init(llama_sampler_chain_default_params())
            llama_sampler_chain_add(sampler, llama_sampler_init_greedy())
        } else {
            sampler = llama_sampler_chain_init(llama_sampler_chain_default_params())
            llama_sampler_chain_add(sampler, llama_sampler_init_top_k(20))
            // Qwen3.5 non-thinking recommendation: presence penalty 1.5.
            llama_sampler_chain_add(sampler, llama_sampler_init_penalties(llama_vocab_n_tokens(vocab), 64, 1.0, 0.0, 1.5))
            llama_sampler_chain_add(sampler, llama_sampler_init_top_p(Float(settings.topP), 1))
            llama_sampler_chain_add(sampler, llama_sampler_init_temp(Float(settings.temperature)))
            llama_sampler_chain_add(sampler, llama_sampler_init_dist(UInt32.random(in: 1...UInt32.max)))
        }
        defer { llama_sampler_free(sampler) }

        var stripper = ThinkStripper()
        var thinkParser = ThinkParser()
        var displayText = ""
        var thinkingText = ""
        var pendingBytes: [UInt8] = []
        var generated = 0
        var interrupted = false
        var warning: String?
        let start = Date()

        while generated < settings.effectiveMaxTokens {
            if cancelFlag.isCancelled {
                interrupted = true
                break
            }
            if generated > 0 && generated % 16 == 0 {
                switch ProcessInfo.processInfo.thermalState {
                case .critical:
                    interrupted = true
                    warning = "手機太熱了，我先停下來休息一下，涼一點再繼續聊。"
                case .serious:
                    warning = "手機有點熱，生成速度會變慢，建議休息一下再繼續。"
                default:
                    break
                }
                if interrupted { break }
            }
            if position >= Int32(settings.contextLength) {
                interrupted = true
                warning = "Context 滿了，這次先說到這裡。開新對話或提高 context 長度可以聊更長。"
                break
            }

            let token = llama_sampler_sample(sampler, context, -1)
            if llama_vocab_is_eog(vocab, token) {
                break
            }
            generated += 1

            pendingBytes.append(contentsOf: pieceBytes(token: token, vocab: vocab))
            if let decoded = String(bytes: pendingBytes, encoding: .utf8) {
                pendingBytes.removeAll()
                if settings.thinkingEnabled {
                    let parts = thinkParser.feed(decoded)
                    thinkingText = parts.thinking
                    let truncated = ChatTemplate.truncateAtStop(parts.answer)
                    displayText = truncated.text
                    onPartial(PartialReply(thinking: thinkingText, answer: displayText))
                    if truncated.stopped {
                        break
                    }
                } else {
                    let visible = stripper.feed(decoded)
                    if !visible.isEmpty {
                        displayText += visible
                        let truncated = ChatTemplate.truncateAtStop(displayText)
                        displayText = truncated.text
                        onPartial(PartialReply(thinking: "", answer: displayText))
                        if truncated.stopped {
                            break
                        }
                    }
                }
            }

            llama_batch_ext_clear(batch)
            let idx = llama_batch_ext_add_token(batch, 0, token)
            if idx < 0 { throw EngineError.decodeFailed(idx) }
            var pos = position
            llama_batch_ext_set_pos(batch, idx, &pos)
            llama_batch_ext_set_output_logits(batch, idx, true)
            position += 1
            let result = llama_process(context, LLAMA_PROCESS_TYPE_DECODE, batch)
            if result != 0 {
                // Keep whatever was already streamed instead of throwing
                // the partial reply away.
                if generated > 0 {
                    interrupted = true
                    warning = "生成中斷了（llama_process 回傳 \(result)），先保留寫到一半的回覆。"
                    break
                }
                throw EngineError.decodeFailed(result)
            }
        }

        if !pendingBytes.isEmpty {
            let tail = String(decoding: pendingBytes, as: UTF8.self)
            if settings.thinkingEnabled {
                let parts = thinkParser.feed(tail)
                thinkingText = parts.thinking
                displayText = parts.answer
            } else {
                displayText += stripper.feed(tail)
            }
        }
        if settings.thinkingEnabled {
            let parts = thinkParser.finish()
            thinkingText = parts.thinking.trimmingCharacters(in: .whitespacesAndNewlines)
            displayText = parts.answer
        } else {
            displayText += stripper.finish()
        }
        displayText = ChatTemplate.truncateAtStop(displayText).text
            .trimmingCharacters(in: .whitespacesAndNewlines)

        let elapsed = Date().timeIntervalSince(start)
        let speed = elapsed > 0 ? Double(generated) / elapsed : 0
        return GenerationStats(
            finalText: displayText,
            thinkingText: thinkingText,
            interrupted: interrupted,
            warning: warning,
            generatedTokens: generated,
            tokensPerSecond: speed
        )
    }

    private func tokenize(_ text: String, vocab: OpaquePointer) throws -> [llama_token] {
        let utf8Count = text.utf8.count
        let capacity = utf8Count + 16
        let buffer = UnsafeMutablePointer<llama_token>.allocate(capacity: capacity)
        defer { buffer.deallocate() }
        // parse_special: <|im_start|> / <|im_end|> must become special
        // tokens, not literal text. add_special: Qwen ChatML has no BOS.
        let count = llama_tokenize(vocab, text, Int32(utf8Count), buffer, Int32(capacity), false, true)
        guard count >= 0 else { throw EngineError.tokenizeFailed }
        return (0..<Int(count)).map { buffer[$0] }
    }

    private func pieceBytes(token: llama_token, vocab: OpaquePointer) -> [UInt8] {
        var buffer = [CChar](repeating: 0, count: 64)
        let count = llama_token_to_piece(vocab, token, &buffer, 64, 0, false)
        if count < 0 {
            var bigger = [CChar](repeating: 0, count: Int(-count))
            let recount = llama_token_to_piece(vocab, token, &bigger, -count, 0, false)
            guard recount > 0 else { return [] }
            return bigger.prefix(Int(recount)).map { UInt8(bitPattern: $0) }
        }
        guard count > 0 else { return [] }
        return buffer.prefix(Int(count)).map { UInt8(bitPattern: $0) }
    }
}

/// UI-facing engine state. Loading is lazy: the model loads on first send
/// (or reloads when model/context/KV settings change).
@MainActor
@Observable
final class EngineController {
    private(set) var statusText = "模型尚未載入"
    private(set) var isGenerating = false
    private(set) var isLoadingModel = false
    /// True from the moment a send starts (including model load) until
    /// generation finishes; the UI guards sending on this.
    var isBusy: Bool { isGenerating || isLoadingModel }
    private(set) var isModelLoaded = false
    private(set) var loadedModelFileName: String?
    private(set) var tokensPerSecond: Double = 0
    private(set) var lastTokensPerSecond: Double = 0

    let engineVersion = "llama.cpp \(String(cString: llama_version()))"

    private let core = LlamaCore()
    private let cancelFlag = CancelFlag()
    private var loadedKey: String?

    func generate(
        model: InstalledModel,
        messages: [PromptMessage],
        settings: AppSettings,
        onPartial: @MainActor (PartialReply) -> Void
    ) async throws -> GenerationStats {
        guard !isBusy else { throw EngineError.busy }
        isLoadingModel = true
        cancelFlag.reset()
        defer { isLoadingModel = false }
        let key = "\(model.fileName)|\(settings.contextLength)|\(settings.quantizeKVCache)"
        if loadedKey != key || !isModelLoaded {
            if let warning = DeviceDiagnostics.loadWarning(modelBytes: model.byteCount) {
                statusText = warning
            } else {
                statusText = "載入模型中…"
            }
            do {
                try await core.load(path: model.url.path, key: key, settings: settings)
            } catch {
                // Core already unloaded any previous model; do not leave
                // stale "loaded" state behind.
                loadedKey = nil
                loadedModelFileName = nil
                isModelLoaded = false
                statusText = "模型載入失敗"
                throw error
            }
            loadedKey = key
            loadedModelFileName = model.fileName
            isModelLoaded = true
        }

        isGenerating = true
        tokensPerSecond = 0
        statusText = "汐音正在想…"
        defer {
            isGenerating = false
            statusText = isModelLoaded ? "模型已載入：\(model.displayName)" : "模型尚未載入"
        }

        let (stream, continuation) = AsyncStream<PartialReply>.makeStream(bufferingPolicy: .bufferingNewest(1))
        let core = self.core
        let cancelFlag = self.cancelFlag
        let generationTask = Task.detached {
            do {
                let stats = try await core.generate(
                    messages: messages,
                    settings: settings,
                    cancelFlag: cancelFlag
                ) { partial in
                    continuation.yield(partial)
                }
                continuation.finish()
                return Result<GenerationStats, Error>.success(stats)
            } catch {
                continuation.finish()
                return Result<GenerationStats, Error>.failure(error)
            }
        }

        let start = Date()
        var partialCount = 0
        for await partial in stream {
            partialCount += 1
            let elapsed = Date().timeIntervalSince(start)
            if elapsed > 0.5 {
                tokensPerSecond = Double(partialCount) / elapsed
            }
            onPartial(partial)
        }

        let result = await generationTask.value
        switch result {
        case .success(let stats):
            lastTokensPerSecond = stats.tokensPerSecond
            tokensPerSecond = stats.tokensPerSecond
            return stats
        case .failure(let error):
            throw error
        }
    }

    func stopGeneration() {
        cancelFlag.cancel()
    }

    func unloadModel(reason: String) {
        cancelFlag.cancel()
        isModelLoaded = false
        loadedModelFileName = nil
        loadedKey = nil
        statusText = "模型已卸載（\(reason)）"
        let core = self.core
        Task.detached {
            await core.unload()
        }
    }
}

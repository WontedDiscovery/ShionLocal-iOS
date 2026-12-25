import Foundation

/// One message in a chat, in the model's own role vocabulary.
struct PromptMessage: Equatable {
    enum Role: String {
        case system
        case user
        case assistant
    }
    var role: Role
    var content: String
}

/// Qwen3.5 ChatML prompt construction.
///
/// Qwen3.5 uses the ChatML format:
///   <|im_start|>system\n...<|im_end|>\n
///   <|im_start|>user\n...<|im_end|>\n
///   <|im_start|>assistant\n
///
/// Thinking mode: Qwen3.5 is a hybrid-thinking model. With thinking
/// disabled the template pre-fills an empty think block so the model
/// answers directly:
///   <|im_start|>assistant\n<think>\n\n</think>\n\n
/// We always generate in non-thinking mode for this app (faster, and the
/// reasoning trace should never be shown as the reply). As a second line
/// of defence, `ThinkStripper` removes any think block that still appears
/// in the streamed output.
enum ChatTemplate {
    static let imStart = "<|im_start|>"
    static let imEnd = "<|im_end|>"

    /// Build the full prompt. With thinking disabled (default) the
    /// final assistant header includes the empty think block that
    /// makes the model answer directly. With thinking enabled the
    /// header opens a think block and the model reasons inside it
    /// before closing with </think> and answering.
    static func buildPrompt(messages: [PromptMessage], thinking: Bool = false) -> String {
        var out = ""
        for message in messages {
            out += "\(imStart)\(message.role.rawValue)\n\(message.content)\(imEnd)\n"
        }
        if thinking {
            out += "\(imStart)assistant\n<think>\n"
        } else {
            out += "\(imStart)assistant\n<think>\n\n</think>\n\n"
        }
        return out
    }

    /// Strings that must stop generation if the model emits them as text
    /// (the tokenizer normally turns <|im_end|> into the EOS token, but
    /// some quants / templates leak them as plain text).
    static let stopStrings = [imEnd, imStart, "<|endoftext|>"]

    /// Truncate `text` at the first stop string, if any.
    /// Returns the cleaned text and whether a stop string was found.
    static func truncateAtStop(_ text: String) -> (text: String, stopped: Bool) {
        var cut = text.endIndex
        var found = false
        for stop in stopStrings {
            if let range = text.range(of: stop), range.lowerBound < cut {
                cut = range.lowerBound
                found = true
            }
        }
        return (String(text[..<cut]), found)
    }
}

/// Streaming filter that removes <think>...</think> blocks from generated
/// text, even when the tags arrive split across tokens. Text outside think
/// blocks is passed through as soon as it is known not to be part of a tag.
struct ThinkStripper {
    init() {}
    private var buffer = ""
    private var inThink = false
    /// Newlines still to drop right after a </think> close (the blank line
    /// Qwen emits), tracked across pieces because it may arrive separately.
    private var skipNewlinesAfterThink = 0
    private(set) var sawThinkBlock = false

    /// Feed one streamed piece; returns text that is safe to display now.
    mutating func feed(_ piece: String) -> String {
        buffer += piece
        var output = ""
        while true {
            if skipNewlinesAfterThink > 0 && !buffer.isEmpty {
                if buffer.hasPrefix("\n") {
                    buffer = String(buffer.dropFirst(1))
                    skipNewlinesAfterThink -= 1
                    continue
                }
                skipNewlinesAfterThink = 0
            }
            if inThink {
                if let range = buffer.range(of: "</think>") {
                    buffer = String(buffer[range.upperBound...])
                    inThink = false
                    // Qwen emits "\n\n" after </think>; drop one leading
                    // blank line so the reply does not start empty.
                    skipNewlinesAfterThink = 2
                    continue
                }
                // Keep only a tail that could be a partial "</think>".
                let keep = min(buffer.count, "</think>".count - 1)
                buffer = String(buffer.suffix(keep))
                break
            } else {
                if let range = buffer.range(of: "<think>") {
                    output += String(buffer[..<range.lowerBound])
                    buffer = String(buffer[range.upperBound...])
                    inThink = true
                    sawThinkBlock = true
                    continue
                }
                // Hold back a tail that could be a partial "<think>".
                let hold = partialTagSuffixLength(buffer, tag: "<think>")
                let safeCount = buffer.count - hold
                if safeCount > 0 {
                    output += String(buffer.prefix(safeCount))
                    buffer = String(buffer.suffix(hold))
                }
                break
            }
        }
        return output
    }

    /// Flush at end of generation. Anything left inside an unclosed think
    /// block is discarded; other held-back text is returned.
    mutating func finish() -> String {
        defer { buffer = "" }
        if inThink { return "" }
        return buffer
    }

    /// Length of the longest suffix of `text` that is a proper prefix of `tag`.
    private func partialTagSuffixLength(_ text: String, tag: String) -> Int {
        let maxLen = min(text.count, tag.count - 1)
        guard maxLen > 0 else { return 0 }
        for len in stride(from: maxLen, through: 1, by: -1) {
            if text.hasSuffix(String(tag.prefix(len))) {
                return len
            }
        }
        return 0
    }
}

/// Streaming splitter for thinking mode: everything up to </think> is
/// reasoning, everything after is the answer. The prompt already ends
/// with "<think>\n", so generation starts inside the block; if the
/// model still emits its own <think> tag first, it is dropped. Tags
/// split across tokens are handled by holding back partial tails.
/// Stopping mid-think keeps the partial reasoning and an empty answer.
struct ThinkParser {
    private var buffer = ""
    private var inThink = true
    private var atStart = true
    private var skipNewlinesAfterThink = 0
    private(set) var thinking = ""
    private(set) var answer = ""
    private(set) var finishedThinking = false

    /// Feed one streamed piece; returns the cumulative
    /// (thinking, answer) so far for display.
    mutating func feed(_ piece: String) -> (thinking: String, answer: String) {
        buffer += piece
        while true {
            if atStart {
                if buffer.hasPrefix("<think>") {
                    buffer = String(buffer.dropFirst("<think>".count))
                    atStart = false
                    continue
                }
                // Wait until we can rule out a leading <think> tag.
                if "<think>".hasPrefix(buffer) && !buffer.isEmpty {
                    break
                }
                atStart = false
                continue
            }
            if skipNewlinesAfterThink > 0 && !buffer.isEmpty {
                if buffer.hasPrefix("\n") {
                    buffer = String(buffer.dropFirst(1))
                    skipNewlinesAfterThink -= 1
                    continue
                }
                skipNewlinesAfterThink = 0
            }
            if inThink {
                if let range = buffer.range(of: "</think>") {
                    thinking += String(buffer[..<range.lowerBound])
                    buffer = String(buffer[range.upperBound...])
                    inThink = false
                    finishedThinking = true
                    skipNewlinesAfterThink = 2
                    continue
                }
                let hold = partialSuffixLength(buffer, tag: "</think>")
                let safe = buffer.count - hold
                if safe > 0 {
                    thinking += String(buffer.prefix(safe))
                    buffer = String(buffer.suffix(hold))
                }
                break
            } else {
                answer += buffer
                buffer = ""
                break
            }
        }
        return (thinking, answer)
    }

    /// Flush at end of generation (normal finish or user stop).
    /// Partial reasoning is kept; a dangling partial tag is dropped
    /// from thinking but kept if it was answer text.
    mutating func finish() -> (thinking: String, answer: String) {
        if atStart {
            // Nothing but a partial tag ever arrived.
            buffer = ""
            atStart = false
        } else if inThink {
            // Drop a trailing partial "</think>" fragment.
            let hold = partialSuffixLength(buffer, tag: "</think>")
            thinking += String(buffer.prefix(buffer.count - hold))
            buffer = ""
        } else {
            answer += buffer
            buffer = ""
        }
        return (thinking, answer)
    }

    private func partialSuffixLength(_ text: String, tag: String) -> Int {
        let maxLen = min(text.count, tag.count - 1)
        guard maxLen > 0 else { return 0 }
        for len in stride(from: maxLen, through: 1, by: -1) {
            if text.hasSuffix(String(tag.prefix(len))) {
                return len
            }
        }
        return 0
    }
}

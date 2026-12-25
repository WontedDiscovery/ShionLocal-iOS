import Foundation

struct ChatMessage: Identifiable, Codable, Equatable {
    enum Role: String, Codable {
        case user
        case assistant
    }

    var id: UUID = UUID()
    var role: Role
    var text: String
    var createdAt: Date = Date()
    /// True when generation was stopped early (user tap, background, heat).
    var interrupted: Bool = false
    /// Attachment carried by a user message: display name plus the
    /// extracted (already context-truncated) text. Stored only inside
    /// this conversation; deleting the conversation deletes it too.
    var attachmentName: String? = nil
    var attachmentText: String? = nil
    /// Reasoning trace when thinking mode produced one (assistant only).
    var thinkingText: String? = nil
}

struct Conversation: Identifiable, Codable, Equatable {
    var id: UUID = UUID()
    var title: String = "新的對話"
    var messages: [ChatMessage] = []
    var createdAt: Date = Date()
    var updatedAt: Date = Date()

    /// Title derived from the first user message, for the history list.
    var displayTitle: String {
        if let first = messages.first(where: { $0.role == .user }) {
            let trimmed = first.text.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                return String(trimmed.prefix(24))
            }
        }
        return title
    }
}

struct MemoryNote: Identifiable, Codable, Equatable {
    var id: UUID = UUID()
    var text: String
    var createdAt: Date = Date()
    var updatedAt: Date = Date()
}

/// Every field here is wired to real behaviour in the engine / prompt.
struct AppSettings: Codable, Equatable {
    /// Context window in tokens. 4096 is the safe default on 8GB phones;
    /// 8192 works but leaves less memory headroom.
    var contextLength: Int = 4096
    var temperature: Double = 0.7
    var topP: Double = 0.8
    var maxReplyTokens: Int = 512
    /// Quantize the KV cache to q8_0 (halves its memory). Requires flash
    /// attention, which the engine enables automatically in this mode.
    var quantizeKVCache: Bool = true
    var careLevel: CareLevel = .gentle
    /// File name (inside the app's Models folder) of the chosen model.
    var selectedModelFileName: String? = nil
    var hasSeenOnboarding: Bool = false
    /// Thinking mode: let Qwen3.5 reason in a <think> block before
    /// answering. Slower; uses Qwen's thinking sampling (0.6/0.95/20)
    /// instead of the sliders below, which stay untouched.
    var thinkingEnabled: Bool = false

    static let contextChoices = [2048, 4096, 8192]
    static let maxReplyChoices = [256, 512, 1024]

    /// Token cap for one generation. Thinking spends tokens before the
    /// answer starts, so it gets a higher floor.
    var effectiveMaxTokens: Int {
        thinkingEnabled ? max(maxReplyTokens, 1024) : maxReplyTokens
    }

    // Custom decoding so settings saved by older versions (missing
    // newer keys) still load instead of resetting everything,
    // including the selected model.
    enum CodingKeys: String, CodingKey {
        case contextLength, temperature, topP, maxReplyTokens
        case quantizeKVCache, careLevel, selectedModelFileName
        case hasSeenOnboarding, thinkingEnabled
    }

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        contextLength = try c.decodeIfPresent(Int.self, forKey: .contextLength) ?? 4096
        temperature = try c.decodeIfPresent(Double.self, forKey: .temperature) ?? 0.7
        topP = try c.decodeIfPresent(Double.self, forKey: .topP) ?? 0.8
        maxReplyTokens = try c.decodeIfPresent(Int.self, forKey: .maxReplyTokens) ?? 512
        quantizeKVCache = try c.decodeIfPresent(Bool.self, forKey: .quantizeKVCache) ?? true
        careLevel = try c.decodeIfPresent(CareLevel.self, forKey: .careLevel) ?? .gentle
        selectedModelFileName = try c.decodeIfPresent(String.self, forKey: .selectedModelFileName)
        hasSeenOnboarding = try c.decodeIfPresent(Bool.self, forKey: .hasSeenOnboarding) ?? false
        thinkingEnabled = try c.decodeIfPresent(Bool.self, forKey: .thinkingEnabled) ?? false
    }
}

/// Picks the few memory notes worth spending context on for one reply:
/// keyword overlap with the latest user message first, then recency.
/// Caps both count and total characters so notes can never flood context.
enum MemorySelector {
    static let maxNotes = 5
    static let maxTotalCharacters = 600
    static let maxNoteCharacters = 200

    static func select(notes: [MemoryNote], for query: String) -> [String] {
        guard !notes.isEmpty else { return [] }
        let queryGrams = bigrams(of: query)
        let queryChars = Set(query.lowercased().filter { !$0.isWhitespace }.map(String.init))
        let scored = notes.map { note -> (note: MemoryNote, score: Int) in
            // Bigrams weigh most; single-character overlap still counts so
            // a short query like "我想喝茶" matches "喜歡喝無糖的茶".
            let bigramOverlap = bigrams(of: note.text).intersection(queryGrams).count
            let charOverlap = Set(note.text.lowercased().filter { !$0.isWhitespace }.map(String.init))
                .intersection(queryChars).count
            return (note, bigramOverlap * 3 + charOverlap)
        }
        let ranked = scored.sorted { a, b in
            if a.score != b.score { return a.score > b.score }
            return a.note.updatedAt > b.note.updatedAt
        }
        var picked: [String] = []
        var total = 0
        for entry in ranked {
            if picked.count >= maxNotes { break }
            // With zero overlap everywhere, still include the most recent
            // couple of notes so standing preferences are not forgotten.
            if entry.score == 0 && picked.count >= 2 { break }
            let text = String(entry.note.text.prefix(maxNoteCharacters))
            if total + text.count > maxTotalCharacters && !picked.isEmpty { break }
            picked.append(text)
            total += text.count
        }
        return picked
    }

    /// Character bigrams work reasonably for Chinese text without a
    /// tokenizer; single characters are included for very short strings.
    static func bigrams(of text: String) -> Set<String> {
        let chars = Array(text.lowercased().filter { !$0.isWhitespace })
        guard chars.count >= 2 else {
            return Set(chars.map(String.init))
        }
        var grams = Set<String>()
        for i in 0..<(chars.count - 1) {
            grams.insert(String(chars[i...(i + 1)]))
        }
        return grams
    }
}

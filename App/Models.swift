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

    static let contextChoices = [2048, 4096, 8192]
    static let maxReplyChoices = [256, 512, 1024]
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

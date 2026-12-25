import Foundation
import Observation

/// On-device persistence for conversations, memory notes and settings.
/// Everything lives in Application Support as JSON; nothing leaves the
/// phone. Writes are atomic and debounced by the callers saving on change.
@MainActor
@Observable
final class AppStore {
    var conversations: [Conversation] = []
    var currentConversationID: UUID?
    var memoryNotes: [MemoryNote] = []
    var settings = AppSettings()

    /// Screenshot / demo launches seed sample content in memory only and
    /// never write it over the user's real data.
    let isDemoMode: Bool

    private let directory: URL

    init(demoMode: Bool = false) {
        self.isDemoMode = demoMode
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        self.directory = base.appendingPathComponent("ShionLocal", isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

        if demoMode {
            seedDemoContent()
        } else {
            load()
        }
        if conversations.isEmpty {
            let first = Conversation()
            conversations = [first]
            currentConversationID = first.id
        } else if currentConversationID == nil
                    || !conversations.contains(where: { $0.id == currentConversationID }) {
            currentConversationID = conversations.sorted { $0.updatedAt > $1.updatedAt }.first?.id
        }
    }

    var currentConversation: Conversation? {
        get { conversations.first { $0.id == currentConversationID } }
        set {
            guard let newValue else { return }
            if let index = conversations.firstIndex(where: { $0.id == newValue.id }) {
                conversations[index] = newValue
            } else {
                conversations.append(newValue)
            }
        }
    }

    var sortedConversations: [Conversation] {
        conversations.sorted { $0.updatedAt > $1.updatedAt }
    }

    // MARK: - Conversations

    @discardableResult
    func newConversation() -> Conversation {
        let conversation = Conversation()
        conversations.append(conversation)
        currentConversationID = conversation.id
        saveConversations()
        return conversation
    }

    func selectConversation(_ id: UUID) {
        currentConversationID = id
    }

    func deleteConversation(_ id: UUID) {
        conversations.removeAll { $0.id == id }
        if conversations.isEmpty {
            let fresh = Conversation()
            conversations = [fresh]
            currentConversationID = fresh.id
        } else if currentConversationID == id {
            currentConversationID = sortedConversations.first?.id
        }
        saveConversations()
    }

    func clearCurrentConversation() {
        guard var conversation = currentConversation else { return }
        conversation.messages = []
        conversation.updatedAt = Date()
        currentConversation = conversation
        saveConversations()
    }

    func appendMessage(_ message: ChatMessage) {
        guard var conversation = currentConversation else { return }
        conversation.messages.append(message)
        conversation.updatedAt = Date()
        currentConversation = conversation
        saveConversations()
    }

    /// Update one assistant message in place (streaming), addressed by
    /// conversation + message id so switching chats mid-generation can
    /// never write the reply into the wrong conversation. Persists at
    /// most once a second while streaming (plus on the final update) so
    /// a background kill loses at most a moment of text.
    private var lastStreamingSave = Date.distantPast
    func updateAssistantMessage(conversationID: UUID, messageID: UUID,
                                text: String, interrupted: Bool, final: Bool = false,
                                thinking: String? = nil) {
        guard let cIndex = conversations.firstIndex(where: { $0.id == conversationID }),
              let mIndex = conversations[cIndex].messages.firstIndex(where: { $0.id == messageID })
        else { return }
        conversations[cIndex].messages[mIndex].text = text
        conversations[cIndex].messages[mIndex].interrupted = interrupted
        if let thinking, !thinking.isEmpty {
            conversations[cIndex].messages[mIndex].thinkingText = thinking
        }
        conversations[cIndex].updatedAt = Date()
        if final || Date().timeIntervalSince(lastStreamingSave) > 1 {
            lastStreamingSave = Date()
            saveConversations()
        }
    }

    /// Flush any throttled streaming state (call on backgrounding).
    func flushConversations() { saveConversations() }

    // MARK: - Memory notes

    func addMemoryNote(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        memoryNotes.append(MemoryNote(text: trimmed))
        saveMemoryNotes()
    }

    func updateMemoryNote(id: UUID, text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let index = memoryNotes.firstIndex(where: { $0.id == id }) else { return }
        memoryNotes[index].text = trimmed
        memoryNotes[index].updatedAt = Date()
        saveMemoryNotes()
    }

    func deleteMemoryNote(id: UUID) {
        memoryNotes.removeAll { $0.id == id }
        saveMemoryNotes()
    }

    // MARK: - Settings

    func saveSettings() {
        write(settings, to: "settings.json")
    }

    // MARK: - Disk

    private func load() {
        if let loaded: [Conversation] = read("conversations.json") {
            conversations = loaded
        }
        if let loaded: [MemoryNote] = read("memories.json") {
            memoryNotes = loaded
        }
        if let loaded: AppSettings = read("settings.json") {
            settings = loaded
        }
    }

    private func saveConversations() { write(conversations, to: "conversations.json") }
    private func saveMemoryNotes() { write(memoryNotes, to: "memories.json") }

    private func read<T: Decodable>(_ name: String) -> T? {
        let url = directory.appendingPathComponent(name)
        guard let data = try? Data(contentsOf: url) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try? decoder.decode(T.self, from: data)
    }

    private func write<T: Encodable>(_ value: T, to name: String) {
        guard !isDemoMode else { return }
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(value) else { return }
        let url = directory.appendingPathComponent(name)
        try? data.write(to: url, options: [.atomic])
    }

    // MARK: - Demo seed (screenshot launches only)

    private func seedDemoContent() {
        var conversation = Conversation()
        conversation.messages = [
            ChatMessage(role: .user, text: "我回來了，今天有點累。"),
            ChatMessage(role: .assistant, text: "辛苦了，先坐下來休息一下吧。我替你把事情整理好了，晚餐有好好吃嗎？不要又只喝飲料喔。"),
            ChatMessage(role: .user, text: "還沒，你陪我聊聊就好。"),
            ChatMessage(role: .user, text: "幫我看這份筆記", attachmentName: "語言學筆記.md", attachmentText: "X-bar 理論筆記內容"),
            ChatMessage(role: .assistant, text: "看完了，這是 X-bar 的重點整理喔。",
                        thinkingText: "先看附件內容，再整理重點，用簡單的話說明。"),
            ChatMessage(role: .assistant, text: "嗯，我在這裡陪你。先喝點溫水，我們慢慢聊，晚一點記得吃點東西、早點休息，好嗎？🌿"),
        ]
        conversations = [conversation]
        currentConversationID = conversation.id
        memoryNotes = [
            MemoryNote(text: "喜歡喝無糖的茶"),
            MemoryNote(text: "怕冷，冬天出門要提醒穿外套"),
        ]
        settings.hasSeenOnboarding = true
    }
}

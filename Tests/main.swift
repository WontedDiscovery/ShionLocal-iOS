import CryptoKit
import Foundation

// Unit tests for the pure-logic files (ChatTemplate, Persona, Models).
// Compiled and run on the CI macOS runner with the host swiftc:
//   swiftc App/ChatTemplate.swift App/Persona.swift App/Models.swift Tests/main.swift
// Exits non-zero on the first failure summary if any check fails.

var failures = 0
var checks = 0

func check(_ condition: Bool, _ name: String) {
    checks += 1
    if condition {
        print("ok - \(name)")
    } else {
        failures += 1
        print("FAIL - \(name)")
    }
}

func checkEqual<T: Equatable>(_ actual: T, _ expected: T, _ name: String) {
    checks += 1
    if actual == expected {
        print("ok - \(name)")
    } else {
        failures += 1
        print("FAIL - \(name): expected \(expected), got \(actual)")
    }
}

// MARK: - Chat template

let prompt = ChatTemplate.buildPrompt(messages: [
    PromptMessage(role: .system, content: "你是汐音。"),
    PromptMessage(role: .user, content: "你好"),
])
checkEqual(
    prompt,
    "<|im_start|>system\n你是汐音。<|im_end|>\n<|im_start|>user\n你好<|im_end|>\n<|im_start|>assistant\n<think>\n\n</think>\n\n",
    "ChatML prompt with empty think block (thinking disabled)"
)

let multiTurn = ChatTemplate.buildPrompt(messages: [
    PromptMessage(role: .system, content: "S"),
    PromptMessage(role: .user, content: "U1"),
    PromptMessage(role: .assistant, content: "A1"),
    PromptMessage(role: .user, content: "U2"),
])
check(multiTurn.contains("<|im_start|>assistant\nA1<|im_end|>\n"), "history assistant turn has no think block")
check(multiTurn.hasSuffix("<|im_start|>assistant\n<think>\n\n</think>\n\n"), "generation prompt ends with empty think block")

let stopped = ChatTemplate.truncateAtStop("晚安<|im_end|>多餘的")
checkEqual(stopped.text, "晚安", "truncate at <|im_end|>")
check(stopped.stopped, "stop flag set")
let notStopped = ChatTemplate.truncateAtStop("晚安，明天見")
checkEqual(notStopped.text, "晚安，明天見", "no truncation without stop string")
check(!notStopped.stopped, "stop flag clear")

// MARK: - Think stripping (streaming)

func stripAll(_ pieces: [String]) -> String {
    var stripper = ThinkStripper()
    var out = ""
    for piece in pieces { out += stripper.feed(piece) }
    out += stripper.finish()
    return out
}

checkEqual(stripAll(["你好，今天過得好嗎？"]), "你好，今天過得好嗎？", "plain text passes through")
checkEqual(
    stripAll(["<think>先想一下要怎麼回</think>\n\n你好呀"]),
    "你好呀",
    "think block removed with following blank line"
)
checkEqual(
    stripAll(["<thi", "nk>思考中", "</thi", "nk>", "\n\n", "回覆內容"]),
    "回覆內容",
    "think tags split across tokens"
)
checkEqual(
    stripAll(["前半", "<think>秘密</think>後半"]),
    "前半後半",
    "think block in the middle"
)
checkEqual(
    stripAll(["<think>沒有結束的思考"]),
    "",
    "unclosed think block discarded"
)
checkEqual(
    stripAll(["這句話裡有 < 符號和 <thi 不是標籤"]),
    "這句話裡有 < 符號和 <thi 不是標籤",
    "partial tag lookalike eventually flushed"
)

// MARK: - Persona

let quiet = Persona.systemPrompt(careLevel: .quiet, memoryNotes: [])
let doting = Persona.systemPrompt(careLevel: .doting, memoryNotes: [])
check(quiet != doting, "care level changes the prompt")
check(doting.contains("很婆的"), "doting prompt mentions doting care")
check(quiet.contains("克制"), "quiet prompt restrains fussing")
check(!quiet.contains("主人」") || quiet.contains("不要叫使用者「主人」"), "persona forbids calling user master")
check(quiet.contains("繁體中文"), "persona requires Traditional Chinese")

let withNotes = Persona.systemPrompt(careLevel: .gentle, memoryNotes: ["喜歡喝無糖茶", "  ", "怕冷"])
check(withNotes.contains("- 喜歡喝無糖茶"), "memory note included")
check(withNotes.contains("- 怕冷"), "second memory note included")
check(!withNotes.contains("- \n"), "blank notes skipped")

// MARK: - Memory selection

let now = Date()
func note(_ text: String, daysAgo: Double) -> MemoryNote {
    MemoryNote(text: text, createdAt: now.addingTimeInterval(-daysAgo * 86400),
               updatedAt: now.addingTimeInterval(-daysAgo * 86400))
}

let notes = [
    note("喜歡喝無糖的茶", daysAgo: 10),
    note("最近在準備語言學期末考", daysAgo: 1),
    note("怕冷，冬天要穿外套", daysAgo: 5),
]
let picked = MemorySelector.select(notes: notes, for: "我想喝茶")
checkEqual(picked.first, "喜歡喝無糖的茶", "keyword overlap ranks first")
check(picked.count <= MemorySelector.maxNotes, "note count capped")

let many = (0..<20).map { note("筆記\($0) 內容內容內容", daysAgo: Double($0)) }
let pickedMany = MemorySelector.select(notes: many, for: "完全無關的話題xyz")
check(pickedMany.count <= 2, "zero-overlap keeps only recent couple")
checkEqual(MemorySelector.select(notes: [], for: "你好").count, 0, "no notes, no picks")

let longNote = note(String(repeating: "長", count: 500), daysAgo: 0)
let pickedLong = MemorySelector.select(notes: [longNote], for: "長")
check((pickedLong.first?.count ?? 0) <= MemorySelector.maxNoteCharacters, "long note truncated")

// MARK: - Settings defaults

let settings = AppSettings()
checkEqual(settings.contextLength, 4096, "default context 4096")
check(settings.quantizeKVCache, "KV cache quantization on by default")
checkEqual(settings.careLevel, .gentle, "default care level gentle")

// MARK: - Conversation title

var convo = Conversation()
convo.messages = [ChatMessage(role: .user, text: "幫我想晚餐吃什麼好呢")]
checkEqual(convo.displayTitle, "幫我想晚餐吃什麼好呢", "title from first user message")

// MARK: - Store (demo mode, never touches real data)

MainActor.assumeIsolated {
    let store = AppStore(demoMode: true)
    let before = store.memoryNotes.count
    store.addMemoryNote("測試記憶")
    checkEqual(store.memoryNotes.count, before + 1, "memory note added")
    if let added = store.memoryNotes.first(where: { $0.text == "測試記憶" }) {
        store.updateMemoryNote(id: added.id, text: "改過的記憶")
        check(store.memoryNotes.contains { $0.text == "改過的記憶" }, "memory note edited")
        store.deleteMemoryNote(id: added.id)
        checkEqual(store.memoryNotes.count, before, "memory note deleted")
    } else {
        check(false, "added note findable")
    }
    store.addMemoryNote("   ")
    checkEqual(store.memoryNotes.count, before, "blank note rejected")

    let convoCount = store.conversations.count
    let fresh = store.newConversation()
    checkEqual(store.conversations.count, convoCount + 1, "new conversation created")
    store.appendMessage(ChatMessage(role: .user, text: "你好"))
    let placeholder = ChatMessage(role: .assistant, text: "")
    store.appendMessage(placeholder)
    store.updateAssistantMessage(conversationID: fresh.id, messageID: placeholder.id,
                                 text: "你好呀", interrupted: false, final: true)
    checkEqual(store.currentConversation?.messages.last?.text, "你好呀", "streaming update lands")
    store.deleteConversation(fresh.id)
    checkEqual(store.conversations.count, convoCount, "conversation deleted")
}

// MARK: - Model file verification

let tempDir = FileManager.default.temporaryDirectory
let fakeModel = tempDir.appendingPathComponent("fake-model-\(UUID().uuidString).gguf")
let fakeData = Data("GGUF".utf8) + Data(repeating: 0xAB, count: 1024)
try? fakeData.write(to: fakeModel)
check(ModelFileVerifier.hasGGUFMagic(url: fakeModel), "GGUF magic detected")
// SHA-256 of the fixture, computed independently in the test.
let expectedHash = SHA256.hash(data: fakeData).map { String(format: "%02x", $0) }.joined()
switch ModelFileVerifier.verify(url: fakeModel, expectedBytes: Int64(fakeData.count), expectedSHA256: expectedHash) {
case .success:
    check(true, "size + SHA-256 verification passes")
case .failure(let error):
    check(false, "size + SHA-256 verification passes (\(error.message))")
}
switch ModelFileVerifier.verify(url: fakeModel, expectedBytes: 123, expectedSHA256: expectedHash) {
case .success:
    check(false, "wrong size rejected")
case .failure:
    check(true, "wrong size rejected")
}
let notModel = tempDir.appendingPathComponent("not-model-\(UUID().uuidString).gguf")
try? Data("NOPE".utf8).write(to: notModel)
check(!ModelFileVerifier.hasGGUFMagic(url: notModel), "non-GGUF magic rejected")
try? FileManager.default.removeItem(at: fakeModel)
try? FileManager.default.removeItem(at: notModel)

// MARK: - Catalog sanity

checkEqual(ModelCatalog.models.count, 2, "two catalog models")
for model in ModelCatalog.models {
    check(model.byteCount > 2_000_000_000, "\(model.quantName) size plausible")
    check(model.sha256.count == 64, "\(model.quantName) sha256 present")
    check(model.downloadURL.absoluteString.contains(model.fileName), "\(model.quantName) URL contains file name")
    check(model.downloadURL.absoluteString.contains("e87f176479d0855a907a41277aca2f8ee7a09523"),
          "\(model.quantName) URL pinned to revision")
}

print("\(checks - failures)/\(checks) checks passed")
if failures > 0 {
    print("TESTS FAILED: \(failures)")
    exit(1)
}
print("ALL TESTS PASSED")

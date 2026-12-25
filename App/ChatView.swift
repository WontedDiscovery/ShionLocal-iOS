import SwiftUI
import UIKit

struct ChatView: View {
    @Environment(AppStore.self) private var store
    @Environment(ModelManager.self) private var modelManager
    @Environment(EngineController.self) private var engine
    @Environment(\.scenePhase) private var scenePhase
    @Binding var selectedTab: AppTab

    @State private var input = ""
    @State private var showHistory = false
    @State private var bannerMessage: String?
    @FocusState private var inputFocused: Bool

    private var messages: [ChatMessage] {
        store.currentConversation?.messages ?? []
    }

    private var selectedModel: InstalledModel? {
        modelManager.installedModel(fileName: store.settings.selectedModelFileName)
            ?? modelManager.installedModels.first
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                statusBar
                Divider()
                if let bannerMessage {
                    banner(bannerMessage)
                }
                messageList
                inputBar
            }
            .background(Theme.background)
            .navigationTitle("本地汐音")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button {
                        showHistory = true
                    } label: {
                        Image(systemName: "clock.arrow.circlepath")
                            .frame(minWidth: 44, minHeight: 44)
                    }
                    .accessibilityLabel("對話紀錄")
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        store.newConversation()
                    } label: {
                        Image(systemName: "square.and.pencil")
                            .frame(minWidth: 44, minHeight: 44)
                    }
                    .accessibilityLabel("新的對話")
                }
            }
            .sheet(isPresented: $showHistory) {
                HistoryView()
            }
            .onChange(of: scenePhase) { _, phase in
                if phase == .background {
                    store.flushConversations()
                    if engine.isBusy {
                        engine.stopGeneration()
                        bannerMessage = "切到背景了，我先停下來，剛剛寫到一半的回覆已經保存好。"
                    }
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.didReceiveMemoryWarningNotification)) { _ in
                if engine.isModelLoaded {
                    engine.unloadModel(reason: "系統記憶體不足")
                    bannerMessage = "記憶體有點吃緊，我先把模型卸下來休息。關掉其他 App 後，傳訊息時我會再載入。"
                }
            }
        }
    }

    // MARK: - Pieces

    private var statusBar: some View {
        HStack(spacing: 8) {
            Circle()
                .fill(engine.isModelLoaded ? Color.green : Color.secondary.opacity(0.5))
                .frame(width: 8, height: 8)
            Text(engine.statusText)
                .font(.footnote)
                .foregroundStyle(.secondary)
                .lineLimit(1)
            Spacer()
            if engine.isGenerating {
                Text(String(format: "%.1f tok/s", engine.tokensPerSecond))
                    .font(.footnote.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
    }

    private func banner(_ message: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "info.circle")
                .foregroundStyle(Theme.accentDeep)
            Text(message)
                .font(.footnote)
            Spacer()
            Button {
                bannerMessage = nil
            } label: {
                Image(systemName: "xmark")
                    .frame(minWidth: 44, minHeight: 44)
            }
            .accessibilityLabel("關閉提示")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 4)
        .background(Theme.ribbon.opacity(0.25))
    }

    private var messageList: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 12) {
                    if messages.isEmpty {
                        emptyState
                    }
                    ForEach(messages) { message in
                        MessageBubble(message: message)
                            .id(message.id)
                    }
                }
                .padding(16)
                .frame(maxWidth: .infinity, minHeight: 1)
                .contentShape(Rectangle())
            }
            .scrollDismissesKeyboard(.interactively)
            .simultaneousGesture(
                TapGesture().onEnded { inputFocused = false }
            )
            .onChange(of: messages.last?.text) { _, _ in
                if let last = messages.last {
                    withAnimation(.easeOut(duration: 0.2)) {
                        proxy.scrollTo(last.id, anchor: .bottom)
                    }
                }
            }
            .onAppear {
                if let last = messages.last {
                    proxy.scrollTo(last.id, anchor: .bottom)
                }
            }
        }
    }

    private var emptyState: some View {
        VStack(spacing: 16) {
            RibbonMark(size: 56)
                .padding(.top, 48)
            if selectedModel == nil {
                Text("還沒有下載模型喔")
                    .font(.headline)
                Text("先到「模型」頁下載推薦的 Qwen3.5-4B，\n下載好之後，我就能在這裡陪你說話了。")
                    .multilineTextAlignment(.center)
                    .foregroundStyle(.secondary)
                Button {
                    selectedTab = .models
                } label: {
                    Text("去下載模型")
                        .frame(minHeight: 44)
                        .padding(.horizontal, 8)
                }
                .buttonStyle(.borderedProminent)
                .tint(Theme.accent)
            } else {
                Text("我在這裡喔")
                    .font(.headline)
                Text("今天過得好嗎？有吃飯嗎？\n想聊什麼都可以慢慢跟我說。")
                    .multilineTextAlignment(.center)
                    .foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity)
    }

    private var inputBar: some View {
        HStack(alignment: .bottom, spacing: 10) {
            TextField("跟汐音說話…", text: $input, axis: .vertical)
                .lineLimit(1...5)
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .background(Theme.card, in: RoundedRectangle(cornerRadius: 20))
                .overlay(
                    RoundedRectangle(cornerRadius: 20)
                        .stroke(Color.secondary.opacity(0.25), lineWidth: 1)
                )
                .focused($inputFocused)
                .submitLabel(.send)
                .onSubmit { send() }

            if engine.isBusy {
                Button {
                    engine.stopGeneration()
                } label: {
                    Image(systemName: "stop.circle.fill")
                        .font(.system(size: 34))
                        .foregroundStyle(.red)
                        .frame(width: 44, height: 44)
                }
                .accessibilityLabel("停止生成")
            } else {
                Button(action: send) {
                    Image(systemName: "arrow.up.circle.fill")
                        .font(.system(size: 34))
                        .foregroundStyle(canSend ? Theme.accent : Color.secondary.opacity(0.4))
                        .frame(width: 44, height: 44)
                }
                .disabled(!canSend)
                .accessibilityLabel("傳送")
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(.bar)
        .toolbar {
            ToolbarItemGroup(placement: .keyboard) {
                Spacer()
                Button {
                    inputFocused = false
                } label: {
                    Image(systemName: "chevron.down")
                        .frame(minWidth: 44, minHeight: 44)
                }
                .accessibilityLabel("收起鍵盤")
            }
        }
    }

    private var canSend: Bool {
        !input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !engine.isBusy
    }

    // MARK: - Sending

    private func send() {
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !engine.isBusy else { return }
        guard let model = selectedModel else {
            bannerMessage = "還沒有模型喔，先到「模型」頁下載，我才能回話。"
            selectedTab = .models
            return
        }
        input = ""
        bannerMessage = nil
        guard let conversationID = store.currentConversationID else { return }
        let assistantMessage = ChatMessage(role: .assistant, text: "")
        store.appendMessage(ChatMessage(role: .user, text: text))
        store.appendMessage(assistantMessage)

        let notes = MemorySelector.select(notes: store.memoryNotes, for: text)
        let system = Persona.systemPrompt(careLevel: store.settings.careLevel, memoryNotes: notes)
        var promptMessages = [PromptMessage(role: .system, content: system)]
        for message in messages.dropLast() where !message.text.isEmpty {
            promptMessages.append(PromptMessage(
                role: message.role == .user ? .user : .assistant,
                content: message.text
            ))
        }
        let settings = store.settings

        Task {
            do {
                let stats = try await engine.generate(
                    model: model,
                    messages: promptMessages,
                    settings: settings
                ) { partial in
                    store.updateAssistantMessage(conversationID: conversationID,
                                                 messageID: assistantMessage.id,
                                                 text: partial, interrupted: false)
                }
                store.updateAssistantMessage(
                    conversationID: conversationID,
                    messageID: assistantMessage.id,
                    text: stats.finalText.isEmpty ? "嗯……我一時想不到怎麼說，你再跟我說一次好嗎？" : stats.finalText,
                    interrupted: stats.interrupted, final: true)
                if let warning = stats.warning {
                    bannerMessage = warning
                }
            } catch {
                store.updateAssistantMessage(
                    conversationID: conversationID,
                    messageID: assistantMessage.id,
                    text: "嗯……我剛剛沒能把話說完（\(error.localizedDescription)）。請再傳一次，或到「設定」看診斷資訊。",
                    interrupted: true, final: true
                )
            }
        }
    }
}

struct MessageBubble: View {
    let message: ChatMessage

    var body: some View {
        HStack {
            if message.role == .user { Spacer(minLength: 48) }
            VStack(alignment: message.role == .user ? .trailing : .leading, spacing: 4) {
                Text(message.text.isEmpty ? "……" : message.text)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                    .background(
                        message.role == .user ? Theme.userBubble : Theme.card,
                        in: RoundedRectangle(cornerRadius: 18)
                    )
                    .foregroundStyle(message.role == .user ? Color.white : Color.primary)
                    .textSelection(.enabled)
                if message.interrupted {
                    Text("（未說完）")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }
            if message.role == .assistant { Spacer(minLength: 48) }
        }
    }
}

struct HistoryView: View {
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                ForEach(store.sortedConversations) { conversation in
                    Button {
                        store.selectConversation(conversation.id)
                        dismiss()
                    } label: {
                        HStack {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(conversation.displayTitle)
                                    .foregroundStyle(.primary)
                                    .lineLimit(1)
                                Text(conversation.updatedAt, style: .relative)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            if conversation.id == store.currentConversationID {
                                Image(systemName: "checkmark")
                                    .foregroundStyle(Theme.accent)
                            }
                        }
                        .frame(minHeight: 44)
                    }
                }
                .onDelete { offsets in
                    let snapshot = store.sortedConversations
                    for index in offsets where snapshot.indices.contains(index) {
                        store.deleteConversation(snapshot[index].id)
                    }
                }
            }
            .navigationTitle("對話紀錄")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("清除目前對話") {
                        store.clearCurrentConversation()
                        dismiss()
                    }
                    .frame(minHeight: 44)
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("完成") { dismiss() }
                        .frame(minHeight: 44)
                }
            }
        }
    }
}

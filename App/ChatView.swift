import PhotosUI
import SwiftUI
import UniformTypeIdentifiers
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
    @State private var pendingAttachment: PendingAttachment?
    @State private var showAttachMenu = false
    @State private var showFileImporter = false
    @State private var showPhotoPicker = false
    @State private var photoItem: PhotosPickerItem?
    @State private var isExtractingAttachment = false
    @FocusState private var inputFocused: Bool

    init(selectedTab: Binding<AppTab>) {
        _selectedTab = selectedTab
        // CI screenshot seed: show the attachment card without a picker.
        if ProcessInfo.processInfo.arguments.contains("-attachmentdemo") {
            _pendingAttachment = State(initialValue: PendingAttachment(
                fileName: "語言學筆記.md", byteCount: 12_480,
                text: String(repeating: "筆記內容", count: 800),
                originalCharacters: 5200, droppedCharacters: 2000))
        }
    }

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
                if let pendingAttachment {
                    attachmentCard(pendingAttachment)
                }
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
            .confirmationDialog("附上檔案", isPresented: $showAttachMenu, titleVisibility: .visible) {
                Button("從「檔案」選文件") { showFileImporter = true }
                Button("從照片選圖片（OCR 讀字）") { showPhotoPicker = true }
                Button("取消", role: .cancel) {}
            } message: {
                Text("文字檔、PDF 直接讀內容；圖片用 OCR 讀裡面的字。全部在本機處理，不上傳。")
            }
            .fileImporter(
                isPresented: $showFileImporter,
                allowedContentTypes: Self.attachmentContentTypes
            ) { result in
                switch result {
                case .success(let url):
                    extractAttachment { try await AttachmentExtractor.extract(fileURL: url, settings: store.settings) }
                case .failure(let error):
                    if (error as NSError).code != NSUserCancelledError {
                        bannerMessage = "選檔失敗：\(error.localizedDescription)"
                    }
                }
            }
            .photosPicker(isPresented: $showPhotoPicker, selection: $photoItem, matching: .images)
            .onChange(of: photoItem) { _, item in
                guard let item else { return }
                photoItem = nil
                extractAttachment {
                    guard let data = try await item.loadTransferable(type: Data.self) else {
                        throw AttachmentError.imageUnreadable
                    }
                    return try await AttachmentExtractor.extract(photoData: data, settings: store.settings)
                }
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

    private static var attachmentContentTypes: [UTType] {
        var types: [UTType] = [.plainText, .pdf, .json, .commaSeparatedText,
                               .sourceCode, .image, .xml, .html]
        for ext in ["md", "markdown", "log", "yaml", "yml", "toml", "csv"] {
            if let t = UTType(filenameExtension: ext) { types.append(t) }
        }
        return types
    }

    private func extractAttachment(_ work: @escaping () async throws -> PendingAttachment) {
        isExtractingAttachment = true
        Task {
            do {
                pendingAttachment = try await work()
                bannerMessage = nil
            } catch {
                bannerMessage = error.localizedDescription
            }
            isExtractingAttachment = false
        }
    }

    private func attachmentCard(_ attachment: PendingAttachment) -> some View {
        HStack(spacing: 10) {
            Image(systemName: attachment.isImageOCR ? "photo" : "doc.text")
                .foregroundStyle(Theme.accentDeep)
            VStack(alignment: .leading, spacing: 2) {
                Text(attachment.fileName)
                    .font(.subheadline.bold())
                    .lineLimit(1)
                Text(attachment.wasTruncated
                     ? "\(attachment.sizeDescription)・抽出 \(attachment.originalCharacters) 字，太長了，只帶前 \(attachment.characterCount) 字（截掉 \(attachment.droppedCharacters) 字）"
                     : "\(attachment.sizeDescription)・抽出 \(attachment.characterCount) 字")
                    .font(.caption)
                    .foregroundStyle(attachment.wasTruncated ? .orange : .secondary)
            }
            Spacer()
            Button {
                pendingAttachment = nil
            } label: {
                Image(systemName: "xmark.circle.fill")
                    .foregroundStyle(.secondary)
                    .frame(minWidth: 44, minHeight: 44)
            }
            .accessibilityLabel("移除附件")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 6)
        .background(Theme.ribbon.opacity(0.18))
    }

    private var inputBar: some View {
        HStack(alignment: .bottom, spacing: 6) {
            Button {
                showAttachMenu = true
            } label: {
                if isExtractingAttachment {
                    ProgressView().frame(width: 44, height: 44)
                } else {
                    Image(systemName: "paperclip")
                        .font(.system(size: 20))
                        .foregroundStyle(Theme.accentDeep)
                        .frame(width: 44, height: 44)
                }
            }
            .disabled(isExtractingAttachment || engine.isBusy)
            .accessibilityLabel("附上檔案")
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
        (!input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || pendingAttachment != nil) && !engine.isBusy && !isExtractingAttachment
    }

    // MARK: - Sending

    private func send() {
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        let attachment = pendingAttachment
        guard !text.isEmpty || attachment != nil, !engine.isBusy else { return }
        guard let model = selectedModel else {
            bannerMessage = "還沒有模型喔，先到「模型」頁下載，我才能回話。"
            selectedTab = .models
            return
        }
        input = ""
        pendingAttachment = nil
        bannerMessage = nil
        guard let conversationID = store.currentConversationID else { return }
        let assistantMessage = ChatMessage(role: .assistant, text: "")
        store.appendMessage(ChatMessage(
            role: .user,
            text: text.isEmpty ? "（傳送附件）" : text,
            attachmentName: attachment?.fileName,
            attachmentText: attachment?.text))
        store.appendMessage(assistantMessage)

        let notes = MemorySelector.select(notes: store.memoryNotes, for: text)
        let system = Persona.systemPrompt(careLevel: store.settings.careLevel, memoryNotes: notes)
        var promptMessages = [PromptMessage(role: .system, content: system)]
        for message in messages.dropLast() where !message.text.isEmpty {
            let content = message.role == .user
                ? AttachmentLogic.promptContent(
                    userText: message.text == "（傳送附件）" ? "" : message.text,
                    attachmentName: message.attachmentName,
                    attachmentText: message.attachmentText)
                : message.text
            promptMessages.append(PromptMessage(
                role: message.role == .user ? .user : .assistant,
                content: content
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
                                                 text: partial.answer, interrupted: false,
                                                 thinking: partial.thinking)
                }
                let fallback = stats.thinkingText.isEmpty
                    ? "嗯……我一時想不到怎麼說，你再跟我說一次好嗎？"
                    : "（思考到一半停下來了，上面是想到的部分）"
                store.updateAssistantMessage(
                    conversationID: conversationID,
                    messageID: assistantMessage.id,
                    text: stats.finalText.isEmpty ? fallback : stats.finalText,
                    interrupted: stats.interrupted, final: true,
                    thinking: stats.thinkingText)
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
                if let thinking = message.thinkingText, !thinking.isEmpty {
                    DisclosureGroup {
                        Text(thinking)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    } label: {
                        Label("思考過程", systemImage: "brain")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: 300)
                }
                if let attachmentName = message.attachmentName {
                    Label(attachmentName, systemImage: "paperclip")
                        .font(.caption)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(Theme.ribbon.opacity(0.35), in: Capsule())
                        .lineLimit(1)
                }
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

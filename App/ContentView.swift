import SwiftUI

enum AppTab: Hashable {
    case chat
    case models
    case memory
    case settings
}

struct ContentView: View {
    @Environment(AppStore.self) private var store
    @Environment(ModelManager.self) private var modelManager
    @Environment(EngineController.self) private var engine
    @State private var selectedTab: AppTab
    @State private var showOnboarding = false
    private let forceOnboarding: Bool

    init(initialTab: AppTab = .chat, forceOnboarding: Bool = false) {
        _selectedTab = State(initialValue: initialTab)
        self.forceOnboarding = forceOnboarding
    }

    var body: some View {
        TabView(selection: $selectedTab) {
            ChatView(selectedTab: $selectedTab)
                .tabItem { Label("聊天", systemImage: "bubble.left.and.bubble.right") }
                .tag(AppTab.chat)
            ModelsView()
                .tabItem { Label("模型", systemImage: "arrow.down.circle") }
                .tag(AppTab.models)
            MemoryView()
                .tabItem { Label("記憶", systemImage: "note.text") }
                .tag(AppTab.memory)
            SettingsView()
                .tabItem { Label("設定", systemImage: "gearshape") }
                .tag(AppTab.settings)
        }
        .tint(Theme.accent)
        .sheet(isPresented: $showOnboarding) {
            OnboardingView {
                store.settings.hasSeenOnboarding = true
                store.saveSettings()
                showOnboarding = false
                selectedTab = .models
            }
            .interactiveDismissDisabled()
        }
        .onAppear {
            if forceOnboarding || !store.settings.hasSeenOnboarding {
                showOnboarding = true
            }
        }
        .task {
            await runTinyModelSelfTestIfRequested()
        }
    }

    /// CI-only pipeline check: with `-tinytest`, load a tiny GGUF placed
    /// in the Models folder by the test harness, generate a few tokens
    /// through the real engine, and write the result to Documents so CI
    /// can assert streaming inference works end to end on the simulator.
    private func runTinyModelSelfTestIfRequested() async {
        guard ProcessInfo.processInfo.arguments.contains("-tinytest") else { return }
        let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
        let resultURL = documents?.appendingPathComponent("tinytest-result.txt")
        func writeResult(_ text: String) {
            if let resultURL {
                try? text.write(to: resultURL, atomically: true, encoding: .utf8)
            }
        }
        modelManager.refreshInstalledModels()
        guard let model = modelManager.installedModels.first(where: { $0.fileName == "stories260K.gguf" }) else {
            writeResult("FAIL model not found in \(modelManager.modelsDirectory.path)")
            return
        }
        var settings = AppSettings()
        settings.contextLength = 512
        settings.maxReplyTokens = 32
        settings.temperature = 0
        settings.quantizeKVCache = false
        do {
            var partials = 0
            let stats = try await engine.generate(
                model: model,
                messages: [
                    PromptMessage(role: .system, content: "You are a storyteller."),
                    PromptMessage(role: .user, content: "One day, Lily met a"),
                ],
                settings: settings
            ) { _ in
                partials += 1
            }
            writeResult("OK tokens=\(stats.generatedTokens) partials=\(partials) speed=\(stats.tokensPerSecond) text=\(stats.finalText)")
        } catch {
            writeResult("FAIL \(error.localizedDescription)")
        }
    }
}

struct OnboardingView: View {
    var onContinue: () -> Void

    var body: some View {
        VStack(spacing: 20) {
            Spacer()
            RibbonMark(size: 64)
            Text("本地汐音")
                .font(.largeTitle.bold())
            Text("我是住在你 iPhone 裡的小小汐音。\n第一次見面，要先下載我的「大腦」模型，\n之後聊天就完全離線，不連網、不追蹤。")
                .multilineTextAlignment(.center)
                .foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 12) {
                Label("推薦模型約 2.5GB，請預留空間並用 Wi-Fi 下載", systemImage: "wifi")
                Label("聊天與記憶只存在這支手機裡", systemImage: "lock.shield")
                Label("生成時手機會變熱、耗電，屬正常現象", systemImage: "thermometer.medium")
            }
            .font(.subheadline)
            .padding()
            .background(Theme.card, in: RoundedRectangle(cornerRadius: 16))
            Spacer()
            Button(action: onContinue) {
                Text("去下載模型")
                    .font(.headline)
                    .frame(maxWidth: .infinity, minHeight: 50)
            }
            .buttonStyle(.borderedProminent)
            .tint(Theme.accent)
        }
        .padding(24)
        .background(Theme.background)
    }
}

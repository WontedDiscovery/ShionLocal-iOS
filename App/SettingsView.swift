import SwiftUI
import UIKit

struct SettingsView: View {
    @Environment(AppStore.self) private var store
    @Environment(ModelManager.self) private var modelManager
    @Environment(EngineController.self) private var engine
    @State private var copiedDiagnostics = false
    @State private var diagnosticsTick = 0

    var body: some View {
        NavigationStack {
            Form {
                thinkingSection
                generationSection
                personaSection
                diagnosticsSection
                privacySection
            }
            .scrollDismissesKeyboard(.interactively)
            .navigationTitle("設定")
            .onAppear { diagnosticsTick += 1 }
        }
    }

    // MARK: - Thinking

    private var thinkingSection: some View {
        Section {
            Toggle("思考模式", isOn: settingsBinding(\.thinkingEnabled))
                .frame(minHeight: 44)
            Text(store.settings.thinkingEnabled
                 ? "開啟中：我會先在「思考過程」裡想一想再回答，會明顯變慢、也更耗電。思考時用 Qwen 建議的 sampling（temperature 0.6、top-p 0.95），不影響下面的滑桿設定。"
                 : "關閉時直接回答、比較快。開啟後我會先思考再回答，思考內容收在可展開的區塊裡，速度會變慢。")
                .font(.caption)
                .foregroundStyle(.secondary)
        } header: {
            Text("思考")
        }
    }

    // MARK: - Generation

    private var generationSection: some View {
        Section {
            Picker("Context 長度", selection: settingsBinding(\.contextLength)) {
                ForEach(AppSettings.contextChoices, id: \.self) { value in
                    Text("\(value)").tag(value)
                }
            }
            .frame(minHeight: 44)
            if store.settings.contextLength >= 8192 {
                Label("8192 會用更多記憶體，8GB 手機上可能閃退；不穩時請調回 4096。",
                      systemImage: "exclamationmark.triangle")
                    .font(.footnote)
                    .foregroundStyle(.orange)
            }

            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text("Temperature")
                    Spacer()
                    Text(String(format: "%.2f", store.settings.temperature))
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
                Slider(value: settingsBinding(\.temperature), in: 0...1.2, step: 0.05)
                    .frame(minHeight: 44)
                Text("越低越穩定乖巧，越高越活潑多變。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text("Top-p")
                    Spacer()
                    Text(String(format: "%.2f", store.settings.topP))
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
                Slider(value: settingsBinding(\.topP), in: 0.1...1.0, step: 0.05)
                    .frame(minHeight: 44)
            }

            Picker("最大回覆長度", selection: settingsBinding(\.maxReplyTokens)) {
                ForEach(AppSettings.maxReplyChoices, id: \.self) { value in
                    Text("\(value) tokens").tag(value)
                }
            }
            .frame(minHeight: 44)

            Toggle("KV cache 量化（q8_0）", isOn: settingsBinding(\.quantizeKVCache))
                .frame(minHeight: 44)
            Text("開啟可省下約一半 KV cache 記憶體，品質影響很小。改 context 或這個開關後，下次傳訊息會重新載入模型。")
                .font(.caption)
                .foregroundStyle(.secondary)
        } header: {
            Text("生成")
        }
    }

    // MARK: - Persona

    private var personaSection: some View {
        Section {
            Picker("關心頻率", selection: settingsBinding(\.careLevel)) {
                ForEach(CareLevel.allCases) { level in
                    Text(level.title).tag(level)
                }
            }
            .pickerStyle(.segmented)
            .frame(minHeight: 44)
            Text(store.settings.careLevel.detail)
                .font(.caption)
                .foregroundStyle(.secondary)
        } header: {
            Text("汐音的性格")
        }
    }

    // MARK: - Diagnostics

    private var diagnosticsSection: some View {
        Section {
            LabeledContent("目前模型", value: engine.loadedModelFileName ?? "尚未載入")
            LabeledContent("Context", value: "\(store.settings.contextLength)")
            LabeledContent("App 記憶體佔用", value: DeviceDiagnostics.formatted(DeviceDiagnostics.footprintBytes))
            LabeledContent("可用記憶體", value: DeviceDiagnostics.formatted(DeviceDiagnostics.availableMemoryBytes))
            LabeledContent("裝置記憶體", value: DeviceDiagnostics.formatted(DeviceDiagnostics.physicalMemoryBytes))
            LabeledContent("上次生成速度", value: engine.lastTokensPerSecond > 0
                           ? String(format: "%.1f tok/s", engine.lastTokensPerSecond) : "—")
            LabeledContent("溫度狀態", value: DeviceDiagnostics.thermalDescription)
            LabeledContent("推論引擎", value: engine.engineVersion)

            Button {
                diagnosticsTick += 1
            } label: {
                Label("重新整理診斷", systemImage: "arrow.clockwise")
                    .frame(minHeight: 44)
            }
            Button {
                UIPasteboard.general.string = diagnosticsText
                copiedDiagnostics = true
            } label: {
                Label(copiedDiagnostics ? "已複製診斷資訊" : "複製診斷資訊",
                      systemImage: copiedDiagnostics ? "checkmark" : "doc.on.doc")
                    .frame(minHeight: 44)
            }
            if engine.isModelLoaded {
                Button(role: .destructive) {
                    engine.unloadModel(reason: "手動卸載")
                } label: {
                    Label("卸載模型（釋放記憶體）", systemImage: "eject")
                        .frame(minHeight: 44)
                }
            }
            // Referenced so SwiftUI refreshes the readings above.
            Text("更新序號 \(diagnosticsTick)")
                .font(.caption2)
                .foregroundStyle(.secondary)
        } header: {
            Text("診斷")
        } footer: {
            Text("出問題時截圖這一區，或複製診斷資訊回報，就能判斷是記憶體、溫度還是模型的問題。")
        }
    }

    private var diagnosticsText: String {
        """
        本地汐音診斷
        模型: \(engine.loadedModelFileName ?? "尚未載入")
        Context: \(store.settings.contextLength)
        KV量化: \(store.settings.quantizeKVCache ? "q8_0" : "f16")
        Temperature: \(store.settings.temperature) Top-p: \(store.settings.topP)
        App記憶體佔用: \(DeviceDiagnostics.formatted(DeviceDiagnostics.footprintBytes))
        可用記憶體: \(DeviceDiagnostics.formatted(DeviceDiagnostics.availableMemoryBytes))
        裝置記憶體: \(DeviceDiagnostics.formatted(DeviceDiagnostics.physicalMemoryBytes))
        上次速度: \(String(format: "%.1f", engine.lastTokensPerSecond)) tok/s
        溫度狀態: \(DeviceDiagnostics.thermalDescription)
        引擎: \(engine.engineVersion)
        系統: iOS \(UIDevice.current.systemVersion)
        """
    }

    // MARK: - Privacy / licenses

    private var privacySection: some View {
        Section {
            Label("除下載模型外不連網；無 analytics、無追蹤", systemImage: "lock.shield")
                .frame(minHeight: 44)
            Label("對話與記憶只存在這支手機", systemImage: "iphone")
                .frame(minHeight: 44)
            NavigationLink("授權與出處") {
                LicensesView()
            }
            .frame(minHeight: 44)
            LabeledContent("版本", value: Self.appVersion)
                .frame(minHeight: 44)
        } header: {
            Text("隱私")
        }
    }

    private static var appVersion: String {
        let short = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "—"
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "—"
        return "\(short) (\(build))"
    }

    private func settingsBinding<T>(_ keyPath: WritableKeyPath<AppSettings, T>) -> Binding<T> {
        Binding(
            get: { store.settings[keyPath: keyPath] },
            set: { newValue in
                store.settings[keyPath: keyPath] = newValue
                store.saveSettings()
            }
        )
    }
}

struct LicensesView: View {
    var body: some View {
        List {
            Section("模型") {
                Text("Qwen3.5-4B 由 Alibaba Cloud 的 Qwen 團隊釋出，採 Apache License 2.0。GGUF 量化檔由 Unsloth 提供（unsloth/Qwen3.5-4B-GGUF），同為 Apache-2.0。模型在你主動下載後存放在裝置本機。")
                    .font(.subheadline)
            }
            Section("推論引擎") {
                Text("llama.cpp（ggml-org）採 MIT License。本 App 連結其 iOS／Metal 建置，未修改其授權聲明。")
                    .font(.subheadline)
            }
            Section("說明") {
                Text("本地汐音是離線的小型版本，與雲端汐音的記憶不互通，也不能操作其他 App。回覆品質受 4B 模型與量化影響，重要事情請再確認。")
                    .font(.subheadline)
            }
        }
        .navigationTitle("授權與出處")
        .navigationBarTitleDisplayMode(.inline)
    }
}

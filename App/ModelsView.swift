import SwiftUI
import UniformTypeIdentifiers

struct ModelsView: View {
    @Environment(AppStore.self) private var store
    @Environment(ModelManager.self) private var modelManager
    @Environment(EngineController.self) private var engine
    @State private var showImporter = false
    @State private var modelToDelete: InstalledModel?

    var body: some View {
        NavigationStack {
            List {
                Section {
                    ForEach(ModelCatalog.models) { model in
                        catalogRow(model)
                    }
                } header: {
                    Text("下載模型")
                } footer: {
                    Text("下載是這個 App 唯一連網的時刻。檔案來自 Hugging Face，下載後會驗證大小與 SHA-256，確認完整才會啟用。建議用 Wi-Fi 下載。")
                }

                Section("已安裝") {
                    if modelManager.installedModels.isEmpty {
                        Text("還沒有安裝任何模型。")
                            .foregroundStyle(.secondary)
                    }
                    ForEach(modelManager.installedModels) { model in
                        installedRow(model)
                    }
                    Button {
                        showImporter = true
                    } label: {
                        if modelManager.isImporting {
                            HStack(spacing: 8) {
                                ProgressView()
                                Text("匯入中…")
                            }
                            .frame(minHeight: 44)
                        } else {
                            Label("從「檔案」匯入 .gguf", systemImage: "folder")
                                .frame(minHeight: 44)
                        }
                    }
                    .disabled(modelManager.isImporting)
                    Text("匯入的模型建議用 Qwen3.5／ChatML 格式，其他格式的回覆品質可能不佳。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Section("儲存空間") {
                    LabeledContent("可用空間", value: modelManager.freeDiskDescription)
                    LabeledContent("模型佔用", value: ByteCountFormatter.string(
                        fromByteCount: modelManager.installedModels.reduce(0) { $0 + $1.byteCount },
                        countStyle: .file))
                }
            }
            .navigationTitle("模型")
            .fileImporter(
                isPresented: $showImporter,
                allowedContentTypes: [UTType(filenameExtension: "gguf") ?? .data]
            ) { result in
                switch result {
                case .success(let url):
                    Task {
                        if let imported = await modelManager.importModel(from: url) {
                            select(imported)
                        }
                    }
                case .failure(let error):
                    if (error as NSError).code != NSUserCancelledError {
                        modelManager.lastErrorMessage = "匯入失敗：\(error.localizedDescription)"
                    }
                }
            }
            .alert("出了點問題", isPresented: errorPresented) {
                Button("好", role: .cancel) { modelManager.lastErrorMessage = nil }
            } message: {
                Text(modelManager.lastErrorMessage ?? "")
            }
            .confirmationDialog(
                "刪除這個模型？",
                isPresented: deletePresented,
                titleVisibility: .visible
            ) {
                Button("刪除", role: .destructive) {
                    if let model = modelToDelete {
                        if engine.loadedModelFileName == model.fileName {
                            engine.unloadModel(reason: "模型已刪除")
                        }
                        modelManager.deleteModel(model)
                        if store.settings.selectedModelFileName == model.fileName {
                            store.settings.selectedModelFileName = modelManager.installedModels.first?.fileName
                            store.saveSettings()
                        }
                    }
                    modelToDelete = nil
                }
                Button("取消", role: .cancel) { modelToDelete = nil }
            } message: {
                Text("刪除後要重新下載才能再用，對話與記憶不會受影響。")
            }
            .onAppear { modelManager.refreshInstalledModels() }
            .onChange(of: modelManager.justInstalledFileName) { _, name in
                if let name, let model = modelManager.installedModel(fileName: name) {
                    select(model)
                    modelManager.justInstalledFileName = nil
                }
            }
        }
    }

    private var errorPresented: Binding<Bool> {
        Binding(
            get: { modelManager.lastErrorMessage != nil },
            set: { if !$0 { modelManager.lastErrorMessage = nil } }
        )
    }

    private var deletePresented: Binding<Bool> {
        Binding(
            get: { modelToDelete != nil },
            set: { if !$0 { modelToDelete = nil } }
        )
    }

    private func select(_ model: InstalledModel) {
        store.settings.selectedModelFileName = model.fileName
        store.saveSettings()
    }

    @ViewBuilder
    private func catalogRow(_ model: CatalogModel) -> some View {
        let installed = modelManager.installedModel(fileName: model.fileName)
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("\(model.displayName) \(model.quantName)")
                    .font(.headline)
                if model.isRecommended {
                    Text("推薦")
                        .font(.caption.bold())
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(Theme.ribbon.opacity(0.4), in: Capsule())
                }
                Spacer()
                Text(model.sizeDescription)
                    .foregroundStyle(.secondary)
            }
            Text(model.detail)
                .font(.subheadline)
                .foregroundStyle(.secondary)
            Text(model.sourceDescription)
                .font(.caption)
                .foregroundStyle(.secondary)

            if modelManager.downloadingFileName == model.fileName {
                ProgressView(value: modelManager.downloadProgress[model.fileName] ?? 0)
                HStack {
                    Text("下載中 \(Int((modelManager.downloadProgress[model.fileName] ?? 0) * 100))%")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("取消下載", role: .destructive) {
                        modelManager.cancelDownload()
                    }
                    .frame(minHeight: 44)
                }
            } else if modelManager.verifyingFileName == model.fileName {
                HStack(spacing: 8) {
                    ProgressView()
                    Text("驗證檔案完整性中…")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                .frame(minHeight: 44)
            } else if let installed {
                HStack {
                    Label("已下載", systemImage: "checkmark.circle.fill")
                        .foregroundStyle(.green)
                    Spacer()
                    if store.settings.selectedModelFileName == model.fileName {
                        Text("使用中")
                            .font(.footnote.bold())
                            .foregroundStyle(Theme.accentDeep)
                    } else {
                        Button("使用這個") { select(installed) }
                            .frame(minHeight: 44)
                    }
                }
            } else {
                Button {
                    modelManager.startDownload(model)
                } label: {
                    Label("下載（\(model.sizeDescription)）", systemImage: "arrow.down.circle")
                        .frame(minHeight: 44)
                }
                .disabled(modelManager.downloadingFileName != nil)
                if !modelManager.hasSpace(for: model) {
                    Text("可用空間不足（\(modelManager.freeDiskDescription)），請先清出空間。")
                        .font(.footnote)
                        .foregroundStyle(.red)
                }
            }
        }
        .padding(.vertical, 4)
    }

    @ViewBuilder
    private func installedRow(_ model: InstalledModel) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 4) {
                Text(model.displayName)
                Text("\(model.fileName)・\(model.sizeDescription)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer()
            if store.settings.selectedModelFileName == model.fileName {
                Image(systemName: "checkmark.circle.fill")
                    .foregroundStyle(Theme.accent)
                    .accessibilityLabel("使用中")
            } else {
                Button("使用") { select(model) }
                    .frame(minWidth: 44, minHeight: 44)
            }
            Button(role: .destructive) {
                modelToDelete = model
            } label: {
                Image(systemName: "trash")
                    .frame(minWidth: 44, minHeight: 44)
            }
            .accessibilityLabel("刪除模型")
        }
    }
}

import Foundation
import Observation

/// Downloads, imports, verifies and deletes GGUF model files.
/// The only network traffic in the whole app happens here, and only when
/// the user explicitly taps download.
@MainActor
@Observable
final class ModelManager: NSObject {
    private(set) var installedModels: [InstalledModel] = []
    /// fileName -> 0...1 progress for the active download.
    private(set) var downloadProgress: [String: Double] = [:]
    private(set) var downloadingFileName: String?
    private(set) var verifyingFileName: String?
    var lastErrorMessage: String?
    /// Set when a download finishes verifying; ModelsView selects it.
    var justInstalledFileName: String?
    private(set) var isImporting = false

    let modelsDirectory: URL
    private var downloadTask: URLSessionDownloadTask?
    private var downloadingModel: CatalogModel?
    /// Bumped on every start/cancel so stale delegate callbacks from a
    /// cancelled task cannot wipe a newer download's state.
    private var downloadGeneration = 0
    private var session: URLSession!

    override init() {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        self.modelsDirectory = base
            .appendingPathComponent("ShionLocal", isDirectory: true)
            .appendingPathComponent("Models", isDirectory: true)
        super.init()
        let config = URLSessionConfiguration.default
        config.allowsCellularAccess = true
        config.waitsForConnectivity = false
        self.session = URLSession(configuration: config, delegate: self, delegateQueue: nil)
        try? FileManager.default.createDirectory(at: modelsDirectory, withIntermediateDirectories: true)
        refreshInstalledModels()
    }

    // MARK: - Inventory

    func refreshInstalledModels() {
        let fm = FileManager.default
        let urls = (try? fm.contentsOfDirectory(at: modelsDirectory, includingPropertiesForKeys: [.fileSizeKey])) ?? []
        installedModels = urls
            .filter { $0.pathExtension.lowercased() == "gguf" }
            .map { url in
                let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
                return InstalledModel(
                    fileName: url.lastPathComponent,
                    url: url,
                    byteCount: Int64(size),
                    isCatalogModel: ModelCatalog.model(fileName: url.lastPathComponent) != nil
                )
            }
            .sorted { $0.fileName < $1.fileName }
    }

    func installedModel(fileName: String?) -> InstalledModel? {
        guard let fileName else { return nil }
        return installedModels.first { $0.fileName == fileName }
    }

    var freeDiskBytes: Int64 {
        let values = try? modelsDirectory.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        return values?.volumeAvailableCapacityForImportantUsage ?? 0
    }

    var freeDiskDescription: String {
        ByteCountFormatter.string(fromByteCount: freeDiskBytes, countStyle: .file)
    }

    /// Downloading needs the model size plus working room for the
    /// temporary file URLSession writes before we move it into place.
    func hasSpace(for model: CatalogModel) -> Bool {
        freeDiskBytes > model.byteCount + 300_000_000
    }

    // MARK: - Download

    func startDownload(_ model: CatalogModel) {
        guard downloadingFileName == nil else { return }
        guard hasSpace(for: model) else {
            lastErrorMessage = "儲存空間不足：下載需要約 \(model.sizeDescription)，目前可用 \(freeDiskDescription)。請先清出空間再試。"
            return
        }
        lastErrorMessage = nil
        downloadGeneration += 1
        downloadingModel = model
        downloadingFileName = model.fileName
        downloadProgress[model.fileName] = 0
        var request = URLRequest(url: model.downloadURL)
        request.setValue("ShionLocal-iOS", forHTTPHeaderField: "User-Agent")
        let task = session.downloadTask(with: request)
        downloadTask = task
        task.resume()
    }

    func cancelDownload() {
        downloadGeneration += 1
        downloadTask?.cancel()
        downloadTask = nil
        if let name = downloadingFileName {
            downloadProgress[name] = nil
        }
        downloadingFileName = nil
        downloadingModel = nil
    }

    private func finishDownload(tempURL: URL, generation: Int) {
        guard generation == downloadGeneration, let model = downloadingModel else {
            try? FileManager.default.removeItem(at: tempURL)
            return
        }
        // Verify in staging first; only a verified file ever appears in
        // Models/, so a kill mid-verification cannot leave a partial
        // model that looks installed.
        let staging = modelsDirectory.appendingPathComponent(".staging-\(model.fileName).partial")
        do {
            if FileManager.default.fileExists(atPath: staging.path) {
                try FileManager.default.removeItem(at: staging)
            }
            try FileManager.default.moveItem(at: tempURL, to: staging)
        } catch {
            lastErrorMessage = "下載完成但存檔失敗：\(error.localizedDescription)"
            cleanupDownloadState()
            return
        }
        verifyingFileName = model.fileName
        Task.detached(priority: .userInitiated) { [weak self] in
            let result = ModelFileVerifier.verify(url: staging, expectedBytes: model.byteCount, expectedSHA256: model.sha256)
            await self?.completeVerification(model: model, staging: staging, result: result)
        }
    }

    private func completeVerification(model: CatalogModel, staging: URL, result: Result<Void, ModelFileVerifier.VerifyError>) {
        verifyingFileName = nil
        let destination = modelsDirectory.appendingPathComponent(model.fileName)
        switch result {
        case .success:
            do {
                if FileManager.default.fileExists(atPath: destination.path) {
                    try FileManager.default.removeItem(at: destination)
                }
                try FileManager.default.moveItem(at: staging, to: destination)
                excludeFromBackup(destination)
                justInstalledFileName = model.fileName
            } catch {
                try? FileManager.default.removeItem(at: staging)
                lastErrorMessage = "模型存檔失敗：\(error.localizedDescription)"
            }
            refreshInstalledModels()
        case .failure(let error):
            try? FileManager.default.removeItem(at: staging)
            lastErrorMessage = "模型驗證失敗（\(error.message)），檔案已刪除，請重新下載。"
            refreshInstalledModels()
        }
        cleanupDownloadState()
    }

    private func cleanupDownloadState() {
        if let name = downloadingFileName {
            downloadProgress[name] = nil
        }
        downloadingFileName = nil
        downloadingModel = nil
        downloadTask = nil
    }

    // MARK: - Import / delete

    /// Copy a user-picked .gguf into the Models folder after checking the
    /// GGUF magic bytes. The copy runs off the main actor (it can be
    /// gigabytes, possibly from iCloud) into a .partial name, renamed
    /// only when complete. Returns the installed model on success.
    @discardableResult
    func importModel(from sourceURL: URL) async -> InstalledModel? {
        guard !isImporting else { return nil }
        isImporting = true
        defer { isImporting = false }
        let accessed = sourceURL.startAccessingSecurityScopedResource()
        defer { if accessed { sourceURL.stopAccessingSecurityScopedResource() } }

        guard ModelFileVerifier.hasGGUFMagic(url: sourceURL) else {
            lastErrorMessage = "這個檔案不是有效的 GGUF 模型（檔頭不符），沒有匯入。"
            return nil
        }
        var fileName = sourceURL.lastPathComponent
        if !fileName.lowercased().hasSuffix(".gguf") {
            fileName += ".gguf"
        }
        var destination = modelsDirectory.appendingPathComponent(fileName)
        var counter = 2
        while FileManager.default.fileExists(atPath: destination.path) {
            let stem = (fileName as NSString).deletingPathExtension
            destination = modelsDirectory.appendingPathComponent("\(stem)-\(counter).gguf")
            counter += 1
        }
        let partial = modelsDirectory.appendingPathComponent(".import-\(destination.lastPathComponent).partial")
        do {
            try await Task.detached(priority: .userInitiated) {
                if FileManager.default.fileExists(atPath: partial.path) {
                    try FileManager.default.removeItem(at: partial)
                }
                try FileManager.default.copyItem(at: sourceURL, to: partial)
                try FileManager.default.moveItem(at: partial, to: destination)
            }.value
            excludeFromBackup(destination)
        } catch {
            try? FileManager.default.removeItem(at: partial)
            lastErrorMessage = "匯入失敗：\(error.localizedDescription)"
            return nil
        }
        lastErrorMessage = nil
        refreshInstalledModels()
        return installedModel(fileName: destination.lastPathComponent)
    }

    func deleteModel(_ model: InstalledModel) {
        try? FileManager.default.removeItem(at: model.url)
        refreshInstalledModels()
    }

    private func excludeFromBackup(_ url: URL) {
        var url = url
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? url.setResourceValues(values)
    }
}

extension ModelManager: URLSessionDownloadDelegate {
    nonisolated func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                                didWriteData bytesWritten: Int64, totalBytesWritten: Int64,
                                totalBytesExpectedToWrite: Int64) {
        guard totalBytesExpectedToWrite > 0 else { return }
        let progress = Double(totalBytesWritten) / Double(totalBytesExpectedToWrite)
        let taskID = downloadTask.taskIdentifier
        Task { @MainActor [weak self] in
            guard let self, self.downloadTask?.taskIdentifier == taskID,
                  let name = self.downloadingFileName else { return }
            self.downloadProgress[name] = progress
        }
    }

    nonisolated func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                                didFinishDownloadingTo location: URL) {
        if let http = downloadTask.response as? HTTPURLResponse,
           !(200..<300).contains(http.statusCode) {
            Task { @MainActor [weak self] in
                guard let self, self.downloadTask?.taskIdentifier == downloadTask.taskIdentifier else { return }
                self.lastErrorMessage = "下載失敗（HTTP \(http.statusCode)），請稍後再試。"
                self.cleanupDownloadState()
            }
            return
        }
        // The temp file is deleted when this callback returns, so move it
        // synchronously to a staging name first.
        let staging = FileManager.default.temporaryDirectory
            .appendingPathComponent("shion-model-\(UUID().uuidString).gguf")
        do {
            try FileManager.default.moveItem(at: location, to: staging)
        } catch {
            Task { @MainActor [weak self] in
                self?.lastErrorMessage = "下載存檔失敗：\(error.localizedDescription)"
                self?.cleanupDownloadState()
            }
            return
        }
        let taskID = downloadTask.taskIdentifier
        Task { @MainActor [weak self] in
            guard let self, self.downloadTask?.taskIdentifier == taskID else {
                try? FileManager.default.removeItem(at: staging)
                return
            }
            self.finishDownload(tempURL: staging, generation: self.downloadGeneration)
        }
    }

    nonisolated func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let error else { return }
        let nsError = error as NSError
        let taskID = task.taskIdentifier
        Task { @MainActor [weak self] in
            guard let self, self.downloadTask?.taskIdentifier == taskID else { return }
            if nsError.code == NSURLErrorCancelled {
                // User cancelled; state already cleaned up.
                self.cleanupDownloadState()
            } else {
                self.lastErrorMessage = "下載失敗：\(error.localizedDescription) 請檢查網路後重試。"
                self.cleanupDownloadState()
            }
        }
    }
}

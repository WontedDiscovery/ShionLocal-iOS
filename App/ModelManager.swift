import CryptoKit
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

    let modelsDirectory: URL
    private var downloadTask: URLSessionDownloadTask?
    private var downloadingModel: CatalogModel?
    private lazy var session: URLSession = {
        let config = URLSessionConfiguration.default
        config.allowsCellularAccess = true
        config.waitsForConnectivity = false
        return URLSession(configuration: config, delegate: self, delegateQueue: nil)
    }()

    override init() {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        self.modelsDirectory = base
            .appendingPathComponent("ShionLocal", isDirectory: true)
            .appendingPathComponent("Models", isDirectory: true)
        super.init()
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
        downloadTask?.cancel()
        downloadTask = nil
        if let name = downloadingFileName {
            downloadProgress[name] = nil
        }
        downloadingFileName = nil
        downloadingModel = nil
    }

    private func finishDownload(tempURL: URL) {
        guard let model = downloadingModel else { return }
        let destination = modelsDirectory.appendingPathComponent(model.fileName)
        do {
            if FileManager.default.fileExists(atPath: destination.path) {
                try FileManager.default.removeItem(at: destination)
            }
            try FileManager.default.moveItem(at: tempURL, to: destination)
            excludeFromBackup(destination)
        } catch {
            lastErrorMessage = "下載完成但存檔失敗：\(error.localizedDescription)"
            cleanupDownloadState()
            return
        }
        verifyingFileName = model.fileName
        Task.detached(priority: .userInitiated) { [weak self] in
            let result = ModelFileVerifier.verify(url: destination, expectedBytes: model.byteCount, expectedSHA256: model.sha256)
            await self?.completeVerification(model: model, destination: destination, result: result)
        }
    }

    private func completeVerification(model: CatalogModel, destination: URL, result: Result<Void, ModelFileVerifier.VerifyError>) {
        verifyingFileName = nil
        switch result {
        case .success:
            refreshInstalledModels()
        case .failure(let error):
            try? FileManager.default.removeItem(at: destination)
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
    /// GGUF magic bytes. Returns the installed model on success.
    @discardableResult
    func importModel(from sourceURL: URL) -> InstalledModel? {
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
        do {
            try FileManager.default.copyItem(at: sourceURL, to: destination)
            excludeFromBackup(destination)
        } catch {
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
        Task { @MainActor [weak self] in
            guard let self, let name = self.downloadingFileName else { return }
            self.downloadProgress[name] = progress
        }
    }

    nonisolated func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                                didFinishDownloadingTo location: URL) {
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
        Task { @MainActor [weak self] in
            self?.finishDownload(tempURL: staging)
        }
    }

    nonisolated func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let error else { return }
        let nsError = error as NSError
        Task { @MainActor [weak self] in
            guard let self else { return }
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

/// File integrity checks that do not need the engine: GGUF magic, exact
/// size, and a streaming SHA-256 (the model is ~2.5GB, never load it whole).
enum ModelFileVerifier {
    struct VerifyError: Error {
        let message: String
    }

    static func hasGGUFMagic(url: URL) -> Bool {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? handle.close() }
        let head = (try? handle.read(upToCount: 4)) ?? Data()
        return head == Data("GGUF".utf8)
    }

    static func verify(url: URL, expectedBytes: Int64, expectedSHA256: String) -> Result<Void, VerifyError> {
        let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? -1
        guard Int64(size) == expectedBytes else {
            return .failure(VerifyError(message: "檔案大小不符（預期 \(expectedBytes) bytes，實際 \(size) bytes）"))
        }
        guard hasGGUFMagic(url: url) else {
            return .failure(VerifyError(message: "GGUF 檔頭不符"))
        }
        guard let handle = try? FileHandle(forReadingFrom: url) else {
            return .failure(VerifyError(message: "無法讀取檔案"))
        }
        defer { try? handle.close() }
        var hasher = SHA256()
        while true {
            let chunk: Data
            do {
                chunk = try handle.read(upToCount: 4 * 1024 * 1024) ?? Data()
            } catch {
                return .failure(VerifyError(message: "讀取中斷：\(error.localizedDescription)"))
            }
            if chunk.isEmpty { break }
            hasher.update(data: chunk)
        }
        let digest = hasher.finalize().map { String(format: "%02x", $0) }.joined()
        guard digest == expectedSHA256.lowercased() else {
            return .failure(VerifyError(message: "SHA-256 不符，檔案可能損壞"))
        }
        return .success(())
    }
}

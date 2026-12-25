import CryptoKit
import Foundation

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

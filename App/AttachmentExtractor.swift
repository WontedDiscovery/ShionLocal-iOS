import Foundation
import PDFKit
import UIKit
import Vision

/// On-device attachment text extraction: plain text files read
/// directly, PDFs via PDFKit, images via Vision OCR (Traditional
/// Chinese + English). The model itself is text-only, so images are
/// only ever represented by the text OCR can find in them; when OCR
/// finds nothing we say so instead of pretending to see the picture.
/// Nothing is uploaded anywhere.
enum AttachmentError: LocalizedError {
    case unsupported(String)
    case emptyFile
    case tooLarge
    case unreadableText
    case encryptedPDF
    case pdfNoText
    case ocrNoText
    case imageUnreadable

    var errorDescription: String? {
        switch self {
        case .unsupported(let ext):
            return "這個格式（.\(ext)）我還讀不了。可以附文字檔（txt、md、csv、json、程式碼）、PDF，或有文字的圖片喔。"
        case .emptyFile:
            return "這個檔案是空的，沒有內容可以讀。"
        case .tooLarge:
            return "檔案太大了（超過 20MB），我先不讀它，怕手機記憶體吃不消。"
        case .unreadableText:
            return "這個檔案讀不出文字，可能是二進位格式或編碼不支援。"
        case .encryptedPDF:
            return "這份 PDF 有加密保護，我打不開它。解除密碼後再附上來好嗎？"
        case .pdfNoText:
            return "這份 PDF 裡抽不到文字，可能是掃描圖片型的 PDF。可以把頁面截圖成圖片再附上，我用 OCR 讀。"
        case .ocrNoText:
            return "這張圖片裡我找不到文字。我的模型看不懂圖片內容，只能讀圖片裡的字喔。"
        case .imageUnreadable:
            return "這張圖片打不開，換一張試試好嗎？"
        }
    }
}

enum AttachmentExtractor {
    /// Extract from a file picked in the Files app. Handles the
    /// security-scoped resource dance for the picked URL.
    static func extract(fileURL: URL, settings: AppSettings) async throws -> PendingAttachment {
        let ext = fileURL.pathExtension
        let kind = AttachmentLogic.kind(fileExtension: ext)
        guard kind != .unsupported else {
            throw AttachmentError.unsupported(ext.isEmpty ? "?" : ext)
        }
        let scoped = fileURL.startAccessingSecurityScopedResource()
        defer { if scoped { fileURL.stopAccessingSecurityScopedResource() } }

        let values = try? fileURL.resourceValues(forKeys: [.fileSizeKey])
        let byteCount = Int64(values?.fileSize ?? 0)
        if byteCount == 0 { throw AttachmentError.emptyFile }
        if byteCount > AttachmentLogic.maxFileBytes { throw AttachmentError.tooLarge }

        let rawText: String
        var isOCR = false
        switch kind {
        case .plainText:
            let data = try Data(contentsOf: fileURL)
            guard let text = AttachmentLogic.decodeText(data),
                  !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            else { throw AttachmentError.unreadableText }
            rawText = text
        case .pdf:
            rawText = try extractPDFText(url: fileURL)
        case .image:
            let data = try Data(contentsOf: fileURL)
            guard let image = UIImage(data: data) else {
                throw AttachmentError.imageUnreadable
            }
            rawText = try await recognizeText(in: image)
            isOCR = true
        case .unsupported:
            throw AttachmentError.unsupported(ext)
        }
        return makePending(
            fileName: fileURL.lastPathComponent,
            byteCount: byteCount,
            rawText: rawText,
            isOCR: isOCR,
            settings: settings
        )
    }

    /// Extract from a photo picked in the photo library (OCR only).
    static func extract(photoData: Data, settings: AppSettings) async throws -> PendingAttachment {
        if photoData.isEmpty { throw AttachmentError.emptyFile }
        if photoData.count > AttachmentLogic.maxFileBytes { throw AttachmentError.tooLarge }
        guard let image = UIImage(data: photoData) else {
            throw AttachmentError.imageUnreadable
        }
        let text = try await recognizeText(in: image)
        return makePending(
            fileName: "照片（OCR）",
            byteCount: Int64(photoData.count),
            rawText: text,
            isOCR: true,
            settings: settings
        )
    }

    private static func makePending(
        fileName: String, byteCount: Int64, rawText: String,
        isOCR: Bool, settings: AppSettings
    ) -> PendingAttachment {
        let budget = AttachmentLogic.attachmentTokenBudget(
            contextLength: settings.contextLength,
            maxReplyTokens: settings.maxReplyTokens
        )
        let truncated = AttachmentLogic.truncate(rawText, tokenBudget: budget)
        return PendingAttachment(
            fileName: fileName,
            byteCount: byteCount,
            text: truncated.text,
            originalCharacters: truncated.originalCharacters,
            droppedCharacters: truncated.droppedCharacters,
            isImageOCR: isOCR
        )
    }

    private static func extractPDFText(url: URL) throws -> String {
        guard let document = PDFDocument(url: url) else {
            throw AttachmentError.unreadableText
        }
        if document.isEncrypted || document.isLocked {
            throw AttachmentError.encryptedPDF
        }
        var pages: [String] = []
        for index in 0..<document.pageCount {
            if let pageText = document.page(at: index)?.string,
               !pageText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                pages.append(pageText)
            }
        }
        let text = pages.joined(separator: "\n\n")
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw AttachmentError.pdfNoText
        }
        return text
    }

    private static func recognizeText(in image: UIImage) async throws -> String {
        guard let cgImage = image.cgImage else {
            throw AttachmentError.imageUnreadable
        }
        let orientation = CGImagePropertyOrientation(image.imageOrientation)
        return try await withCheckedThrowingContinuation { continuation in
            let request = VNRecognizeTextRequest { request, error in
                if let error {
                    continuation.resume(throwing: error)
                    return
                }
                let observations = request.results as? [VNRecognizedTextObservation] ?? []
                let lines = observations.compactMap {
                    $0.topCandidates(1).first?.string
                }
                let text = lines.joined(separator: "\n")
                if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    continuation.resume(throwing: AttachmentError.ocrNoText)
                } else {
                    continuation.resume(returning: text)
                }
            }
            request.recognitionLevel = .accurate
            request.recognitionLanguages = ["zh-Hant", "en-US"]
            request.usesLanguageCorrection = true
            let handler = VNImageRequestHandler(cgImage: cgImage, orientation: orientation)
            DispatchQueue.global(qos: .userInitiated).async {
                do {
                    try handler.perform([request])
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }
}

extension CGImagePropertyOrientation {
    init(_ orientation: UIImage.Orientation) {
        switch orientation {
        case .up: self = .up
        case .down: self = .down
        case .left: self = .left
        case .right: self = .right
        case .upMirrored: self = .upMirrored
        case .downMirrored: self = .downMirrored
        case .leftMirrored: self = .leftMirrored
        case .rightMirrored: self = .rightMirrored
        @unknown default: self = .up
        }
    }
}

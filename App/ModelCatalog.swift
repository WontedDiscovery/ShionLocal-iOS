import Foundation

/// A downloadable model offered in the app. URLs are pinned to an exact
/// Hugging Face revision so the SHA-256 below always matches the bytes
/// the user downloads, even if the upstream repo changes later.
struct CatalogModel: Identifiable, Equatable {
    var id: String { fileName }
    let displayName: String
    let quantName: String
    let detail: String
    let fileName: String
    let byteCount: Int64
    let sha256: String
    let downloadURL: URL
    let sourceDescription: String
    let isRecommended: Bool

    var sizeDescription: String {
        ByteCountFormatter.string(fromByteCount: byteCount, countStyle: .file)
    }
}

enum ModelCatalog {
    /// Qwen3.5-4B GGUF quantizations by Unsloth (Apache-2.0), pinned at
    /// revision e87f176479d0855a907a41277aca2f8ee7a09523.
    /// Text-only decoder files; no mmproj is needed for text chat.
    static let models: [CatalogModel] = [
        CatalogModel(
            displayName: "Qwen3.5-4B",
            quantName: "IQ4_XS",
            detail: "推薦。體積最小、記憶體最省，日常聊天品質與速度平衡得最好。",
            fileName: "Qwen3.5-4B-IQ4_XS.gguf",
            byteCount: 2_477_053_088,
            sha256: "658a9e7e406deb06d0179755e3c14f6a82915a4be4962a2f92a64d948d2e572f",
            downloadURL: URL(string: "https://huggingface.co/unsloth/Qwen3.5-4B-GGUF/resolve/e87f176479d0855a907a41277aca2f8ee7a09523/Qwen3.5-4B-IQ4_XS.gguf")!,
            sourceDescription: "Hugging Face：unsloth/Qwen3.5-4B-GGUF（Apache-2.0）",
            isRecommended: true
        ),
        CatalogModel(
            displayName: "Qwen3.5-4B",
            quantName: "Q4_K_S",
            detail: "品質略高一點，體積與記憶體也多一點。空間足夠時可以選這個。",
            fileName: "Qwen3.5-4B-Q4_K_S.gguf",
            byteCount: 2_590_430_368,
            sha256: "27caeb0e4b999d92ce0a9fdbdd1a7ba5112908d9de125645883732274be2ea77",
            downloadURL: URL(string: "https://huggingface.co/unsloth/Qwen3.5-4B-GGUF/resolve/e87f176479d0855a907a41277aca2f8ee7a09523/Qwen3.5-4B-Q4_K_S.gguf")!,
            sourceDescription: "Hugging Face：unsloth/Qwen3.5-4B-GGUF（Apache-2.0）",
            isRecommended: false
        ),
        CatalogModel(
            displayName: "Qwen3.5-4B",
            quantName: "Q5_K_M",
            detail: "高品質。回答更細膩，但檔案更大、生成較慢，記憶體也吃更多。",
            fileName: "Qwen3.5-4B-Q5_K_M.gguf",
            byteCount: 3_143_656_608,
            sha256: "8814232b85594dcd46c50e5b8b29324a7efe9e746edbe8a3d1df3d3fce7aad39",
            downloadURL: URL(string: "https://huggingface.co/unsloth/Qwen3.5-4B-GGUF/resolve/e87f176479d0855a907a41277aca2f8ee7a09523/Qwen3.5-4B-Q5_K_M.gguf")!,
            sourceDescription: "Hugging Face：unsloth/Qwen3.5-4B-GGUF（Apache-2.0）",
            isRecommended: false
        ),
        CatalogModel(
            displayName: "Qwen3.5-4B",
            quantName: "Q6_K",
            detail: "最高品質、較慢。長對話或 context 開大時可能記憶體不足，建議 context 維持 4096 以下再用。",
            fileName: "Qwen3.5-4B-Q6_K.gguf",
            byteCount: 3_525_956_768,
            sha256: "fdedd781c9ce676ab66b018ca247ff78e8a33c98098a822c1e2d5075e7718f66",
            downloadURL: URL(string: "https://huggingface.co/unsloth/Qwen3.5-4B-GGUF/resolve/e87f176479d0855a907a41277aca2f8ee7a09523/Qwen3.5-4B-Q6_K.gguf")!,
            sourceDescription: "Hugging Face：unsloth/Qwen3.5-4B-GGUF（Apache-2.0）",
            isRecommended: false
        ),
    ]

    static func model(fileName: String) -> CatalogModel? {
        models.first { $0.fileName == fileName }
    }
}

/// A model file present in the app's Models folder (downloaded or imported).
struct InstalledModel: Identifiable, Equatable {
    var id: String { fileName }
    let fileName: String
    let url: URL
    let byteCount: Int64
    let isCatalogModel: Bool

    var sizeDescription: String {
        ByteCountFormatter.string(fromByteCount: byteCount, countStyle: .file)
    }

    var displayName: String {
        if let catalog = ModelCatalog.model(fileName: fileName) {
            return "\(catalog.displayName) \(catalog.quantName)"
        }
        return (fileName as NSString).deletingPathExtension
    }
}

import Foundation

enum PatchLensError: LocalizedError {
    case imageLoadFailed
    case unsupportedImageType
    case diffFailed
    case exportFailed
    case redactionFailed
    case invalidAnnotation(String)
    case fileWriteFailed(URL)
    case projectLoadFailed(URL)
    case unsupportedSchemaVersion(String)
    case beforeAfterConversionBlocked(String)
    /// 自動退避した未保存作業を読み込めなかった。退避データは削除せず、渡した場所へ退けてある（nil は移動不能）。
    case recoveryLoadFailed(URL?)
    /// 貼り付けようとしたクリップボードに画像が無い。`nonImageFiles` は画像以外のファイルだけがコピーされていた場合。
    case clipboardHasNoImage(nonImageFiles: Bool)

    // UI 文言は全編英語のため、アラート内でタイトル（英語）と本文の言語が混在しないよう英語に揃える。
    var errorDescription: String? {
        switch self {
        case .imageLoadFailed: return "Failed to load the image."
        case .unsupportedImageType: return "The image format is not supported."
        case .diffFailed: return "Diff detection failed."
        case .exportFailed: return "Export failed."
        case .redactionFailed: return "Failed to apply redactions to the image."
        case .invalidAnnotation(let reason): return "Invalid annotation: \(reason)"
        case .fileWriteFailed(let url): return "Failed to write file: \(url.path)"
        case .projectLoadFailed(let url): return "Failed to load project: \(url.path)"
        case .unsupportedSchemaVersion(let version):
            return "This project uses schema version \(version), which this version of PatchLens cannot open."
        case .beforeAfterConversionBlocked(let message): return message
        case .recoveryLoadFailed(let setAside):
            if let setAside {
                return "The autosaved work could not be opened. It was kept at: \(setAside.path)"
            }
            return "The autosaved work could not be opened."
        case .clipboardHasNoImage(let nonImageFiles):
            if nonImageFiles {
                return "The copied files are not images. Copy a PNG, JPEG, or other image file, or a screenshot."
            }
            return "The clipboard does not contain an image. Copy a screenshot or an image, then paste again."
        }
    }
}

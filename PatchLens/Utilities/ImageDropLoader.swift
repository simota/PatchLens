import Foundation
import UniformTypeIdentifiers

/// D&D された `NSItemProvider` から画像ファイル URL を抽出する共有ヘルパー。
/// サイドバーのスロット別ドロップ（`AssetSidebarView`）とキャンバスのドロップ
/// （`CanvasEditorView`）で同じ抽出ロジックを再利用する。
enum ImageDropLoader {
    /// providers のうち画像ファイルを指す fileURL のみを順序維持で返す。
    static func imageURLs(from providers: [NSItemProvider]) async throws -> [URL] {
        var urls: [URL] = []
        for provider in providers where provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
            if let url = try await fileURL(from: provider), isImageFile(url) {
                urls.append(url)
            }
        }
        return urls
    }

    private static func fileURL(from provider: NSItemProvider) async throws -> URL? {
        try await withCheckedThrowingContinuation { continuation in
            provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, error in
                if let error {
                    continuation.resume(throwing: error)
                    return
                }
                if let url = item as? URL {
                    continuation.resume(returning: url)
                    return
                }
                guard let data = item as? Data,
                      let url = URL(dataRepresentation: data, relativeTo: nil) else {
                    continuation.resume(returning: nil)
                    return
                }
                continuation.resume(returning: url)
            }
        }
    }

    static func isImageFile(_ url: URL) -> Bool {
        guard let type = UTType(filenameExtension: url.pathExtension) else { return false }
        return type.conforms(to: .image)
    }
}

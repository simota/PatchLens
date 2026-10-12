import Foundation
import CoreGraphics
import ImageIO

extension ProjectViewModel {
    func loadImage(at url: URL) async throws {
        try await loadImage(at: url, as: .source)
    }

    func loadImage(at url: URL, as role: ImageAsset.Role) async throws {
        let generation = documentGeneration
        let result = try await imageImportService.loadImage(at: url)
        guard generation == documentGeneration else { return }
        var asset = result.asset
        asset.role = role
        applyImageImport { document in
            // baseline または比較モードの変更後に、旧画像の評価を表示・復活させない。
            if (role == .source && document.mode == .single) || role == .after
                || (role == .before && document.mode != .beforeAfter) {
                document.verdicts = []
            }
            document.images.removeAll { $0.role == role }
            document.images.append(asset)
            if role == .before || role == .after {
                // 候補の矩形・採用状態は検出した画像ペアにだけ有効。画像取り込みは履歴にも
                // 適用するため、Undo で旧画像由来の候補を新しい画像へ復活させない。
                document.diffGroups = []
                document.mode = .beforeAfter
            }
        }
        imageCache[role.rawValue] = result.image
        if role == .before || role == .after {
            setEditorMode(.beforeAfter)
        }
    }

    func importImages(at urls: [URL], as role: ImageAsset.Role) async throws {
        let generation = documentGeneration
        for url in urls {
            guard generation == documentGeneration else { return }
            try await loadImage(at: url, as: role)
        }
    }

    /// beforeAfter モードで 1 枚を空いているスロットへ取り込む。
    /// before 未設定なら before、次に after 未設定なら after、両方あれば before を置換する。
    /// 画像を 1 枚ずつ読み込む操作（before を選んでから after を選ぶ）でも after が確実に埋まる。
    func importImageIntoNextBeforeAfterSlot(at url: URL) async throws {
        let hasBefore = project.images.contains { $0.role == .before }
        let hasAfter = project.images.contains { $0.role == .after }
        let role: ImageAsset.Role = !hasBefore ? .before : (!hasAfter ? .after : .before)
        try await loadImage(at: url, as: role)
    }

    /// variant キーに対応するパネル画像。キャッシュは asset.id キー。
    func image(forVariantKey key: String) -> CGImage? {
        guard let asset = project.images.first(where: { $0.variant?.key == key }) else { return nil }
        if let cached = imageCache[asset.id] { return cached }
        let url = URL(fileURLWithPath: asset.path)
        guard FileManager.default.fileExists(atPath: url.path),
              let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
            return nil
        }
        imageCache[asset.id] = image
        return image
    }

    func image(for role: ImageAsset.Role) -> CGImage? {
        if let cachedImage = imageCache[role.rawValue] {
            return cachedImage
        }
        guard let asset = project.images.first(where: { $0.role == role }) else {
            return nil
        }
        let url = URL(fileURLWithPath: asset.path)
        guard FileManager.default.fileExists(atPath: url.path),
              let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
            return nil
        }
        imageCache[role.rawValue] = image
        return image
    }
}

import Foundation

// MARK: - 画像の取り込み規則とクリップボードからの貼り付け（docs/spec/22）
extension ProjectViewModel {
    /// キャンバスへのドロップ・Open Image・貼り付けで共通の、現在のモードに応じた取り込み規則。
    ///
    /// - variants: 枚数によらず各画像を新しいパネルとして追加する（beforeAfter へ自動変換しない）。
    /// - single に 1 枚: スクリーンショットを差し替える。
    /// - single に 2 枚以上 / beforeAfter: 2 枚なら before → after の順に一度に、1 枚なら空いているスロットへ。
    ///   single の作業が before/after で見えなくなる場合は変換せず `beforeAfterConversionBlocked` を throw する。
    func importImagesFollowingModeRules(_ urls: [URL]) async throws {
        guard !urls.isEmpty else { return }
        let generation = documentGeneration
        switch project.mode {
        case .variants:
            for url in urls {
                guard generation == documentGeneration else { return }
                try await importImageAsNewVariant(at: url)
            }
        case .single where urls.count == 1:
            try await importImages(at: urls, as: .source)
        case .single, .beforeAfter:
            if let message = beforeAfterConversionBlockMessage {
                throw PatchLensError.beforeAfterConversionBlocked(message)
            }
            if urls.count >= 2 {
                // 2 枚とも読み込めた場合だけ置き換える（片方の失敗で before だけ差し替わらない）。
                try await importBeforeAfterPair(before: urls[0], after: urls[1])
            } else {
                try await importImageIntoNextBeforeAfterSlot(at: urls[0])
            }
        }
    }

    /// `importImagesFollowingModeRules` が既存の画像を置き換えるか。置き換えは Undo で戻せないため、
    /// 1 回のキー操作で実行される貼り付けでは、事前に確認する（ドロップ・Open Image は操作自体が明示的）。
    func importReplacesExistingImages(count: Int) -> Bool {
        guard count > 0 else { return false }
        let roles = Set(project.images.map(\.role))
        switch project.mode {
        case .variants:
            return false
        case .single:
            // 1 枚は source の差し替え、2 枚以上は before/after への変換で source を外す。
            return roles.contains(.source)
        case .beforeAfter:
            if count >= 2 { return roles.contains(.before) || roles.contains(.after) }
            // 1 枚は空きスロットへ入る。両方埋まっているときだけ before を差し替える。
            return roles.contains(.before) && roles.contains(.after)
        }
    }

    /// クリップボードの内容を、取り込み元のファイル URL に解決する。
    /// 画像データは `pastedImageStore` へ PNG として書き出す。画像が無ければ throw する。
    func pastedImageURLs(from content: PasteboardImageReader.Content?) throws -> [URL] {
        switch content {
        case .fileURLs(let urls):
            return urls
        case .imageData(let data):
            return [try pastedImageStore.write(data)]
        case .nonImageFiles:
            throw PatchLensError.clipboardHasNoImage(nonImageFiles: true)
        case nil:
            throw PatchLensError.clipboardHasNoImage(nonImageFiles: false)
        }
    }
}

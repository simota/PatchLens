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
        try applyLoadedImage(result, as: role)
    }

    /// 読み込み済みの画像を指定 role で現在のドキュメントへ取り込む。
    private func applyLoadedImage(_ result: (image: CGImage, asset: ImageAsset), as role: ImageAsset.Role) throws {
        // 呼び出し側の事前確認は読み込みの await より前に行われる。待機中に描かれた single の
        // 作業も変換から守るため、履歴へ適用する直前にもう一度確認する。
        if role == .before || role == .after, let message = beforeAfterConversionBlockMessage {
            throw PatchLensError.beforeAfterConversionBlocked(message)
        }
        var asset = result.asset
        asset.role = role
        applyImageImport { document in
            // baseline または比較モードの変更後に、旧画像の評価を表示・復活させない。
            // before の画素寸法は beforeRect フォールバックを採点するかの入力なので
            // （ConformancePassRunner.beforeRectsShareBaselineFrame）、寸法が変わる差し替えも評価を無効にする。
            let previousBefore = document.images.first(where: { $0.role == .before })
            let changesBeforeFrame = role == .before
                && (previousBefore?.width != asset.width || previousBefore?.height != asset.height)
            if (role == .source && document.mode == .single) || role == .after
                || (role == .before && document.mode != .beforeAfter) || changesBeforeFrame {
                document.verdicts = []
            }
            document.images.removeAll { $0.role == role }
            if (role == .before || role == .after) && document.mode == .single {
                // single → before/after の変換。旧 source はパネルに表示されないまま残り、
                // 書き出しの画像寸法・倍率・source-images/ を決めてしまうため外す
                //（変換は注釈等の無い状態でしか許可しないので、失う作業は無い）。
                document.images.removeAll { $0.role == .source }
            }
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
            imageCache[ImageAsset.Role.source.rawValue] = nil
            setEditorMode(.beforeAfter)
        }
    }

    /// 複数画像の取り込みで single を beforeAfter へ自動変換できないときの理由。変換できるなら nil。
    /// single の注釈（targetRect）・マスク・Zoom Inset・source 側の対応は before/after パネルに描かれず、
    /// 画像取り込みは Undo 履歴全体にも適用されるため、変換すると作業が見えなくなり Undo でも戻せない。
    /// 削除済みでも Undo / Redo で戻せる作業は、変換後に見えない注釈として復活するため同じく守る。
    var beforeAfterConversionBlockMessage: String? {
        guard project.mode == .single,
              ([project] + history.states).contains(where: { state in
                  !state.annotations.isEmpty || !state.redactions.isEmpty
                      || !state.zoomInsets.isEmpty || !state.correspondences.isEmpty
              }) else { return nil }
        return "This single-image project already has annotations, including any that Undo can bring back. Open one image to replace the screenshot, or start a new Before/After project to compare two images."
    }

    func importImages(at urls: [URL], as role: ImageAsset.Role) async throws {
        let generation = documentGeneration
        for url in urls {
            guard generation == documentGeneration else { return }
            try await loadImage(at: url, as: role)
        }
    }

    /// Finder などから渡された画像で新規プロジェクトを始める。枚数でモードを決める:
    /// 1 枚は single、2 枚は before/after（ファイル名順に before → after）、3 枚以上は variants。
    /// Finder は選択順を保証しないため、ファイル名順に並べて結果を決定的にする。
    /// 全画像を読み込めてから現在のドキュメントを置き換える（openProject と同じ順序）。
    /// 1 枚でも読めなければ throw し、開いていたプロジェクトはそのまま残す。
    func newProject(fromImagesAt urls: [URL]) async throws {
        let sorted = urls.sorted {
            $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending
        }
        guard !sorted.isEmpty else { return }
        let generation = documentGeneration
        let documentBeforeLoading = project
        var loaded: [(image: CGImage, asset: ImageAsset)] = []
        for url in sorted {
            loaded.append(try await imageImportService.loadImage(at: url))
        }
        // 読み込み中に別のプロジェクトへ切り替わった、または編集された場合は置き換えない。
        // 未保存変更の確認は読み込み前に済んでおり、その後の編集は確認を経ていない。
        guard generation == documentGeneration, project == documentBeforeLoading else { return }
        switch loaded.count {
        case 1:
            newProject(mode: .single)
            try applyLoadedImage(loaded[0], as: .source)
        case 2:
            newProject(mode: .beforeAfter)
            try applyLoadedImage(loaded[0], as: .before)
            try applyLoadedImage(loaded[1], as: .after)
        default:
            newProject(mode: .variants)
            for result in loaded {
                applyLoadedVariant(result)
            }
        }
    }

    /// before / after の 2 枚を、両方の読み込みに成功してから一度に取り込む。
    ///
    /// 1 枚ずつ `loadImage` すると、after の読み込み（decode）失敗時に before だけが差し替わり、
    /// 既存の after と組み合わさった意図しない比較ペアが残る（差分候補・評価も破棄済み）。
    /// ここでは読み込みを先に済ませ、どちらかが失敗したら現在のドキュメントを一切変更せず throw する。
    /// 読み込み中に New / Open でドキュメントが切り替わった場合は何もしない。
    func importBeforeAfterPair(before beforeURL: URL, after afterURL: URL) async throws {
        let generation = documentGeneration
        let beforeResult = try await imageImportService.loadImage(at: beforeURL)
        guard generation == documentGeneration else { return }
        let afterResult = try await imageImportService.loadImage(at: afterURL)
        guard generation == documentGeneration else { return }
        // single からの変換を拒否する場合は before の適用前に throw され、何も変わらない。
        // before の適用後は beforeAfter になるため、after の適用で変換拒否は起きない。
        try applyLoadedImage(beforeResult, as: .before)
        try applyLoadedImage(afterResult, as: .after)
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

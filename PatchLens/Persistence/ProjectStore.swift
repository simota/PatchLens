import Foundation
import os

/// `.patchlens` パッケージ（project.json + images/）の保存・読み込み（docs/spec/10）。
///
/// パッケージは自己完結・可搬であることを保証する: 保存時に各画像をパッケージ内 `images/` へ
/// コピーし、`project.json` には `images/<file>` という**パッケージ相対パス**で記録する。
/// 読み込み時は相対パスをパッケージ URL 基準で絶対パスへ解決し直すため、アプリ内の画像
/// ローダ（`asset.path` を絶対パスとして開く）は従来どおり動作する。
/// 旧形式（絶対パス直書き）のパッケージも、絶対パスはそのまま使うため後方互換で読める。
struct ProjectStore {
    private static let logger = Logger(subsystem: "com.patchlens.PatchLens", category: "persistence")
    private let fileManager = FileManager.default

    // MARK: - Save

    struct SaveResult {
        var project: ProjectDocument
        /// 保存前の画像パス → 保存先での絶対パス。履歴の同一 ID が別画像を指す場合も区別する。
        var absolutePathsBySourcePath: [String: String]
    }

    /// 保存し、パスをパッケージ相対へ書き換えた複製（ディスク上の project.json と同内容）を返す。
    /// 呼び出し側はこれを `resolveAbsolutePaths` でセッション用に解決し、in-memory の参照を
    /// 保存先パッケージへ付け替えられる（元ソースが消えた後の再保存でも画像を失わないため）。
    @discardableResult
    func save(_ project: ProjectDocument, to url: URL) throws -> ProjectDocument {
        try save(project, to: url, preserving: []).project
    }

    /// Undo/Redo だけが参照する画像も保持する。JSON のモデルは変えず、履歴が消えた後の
    /// 保存で通常の orphan pruning により不要画像を削除する。
    func save(_ project: ProjectDocument, to url: URL, preserving historyImages: [ImageAsset]) throws -> SaveResult {
        // 履歴画像は project.json に入らないため、後段のモデル再デコードとは別に検証する。
        guard historyImages.allSatisfy(\.hasValidPixelDimensions),
              relativeImagePathsAreContained(in: project, additionalImages: historyImages, packageURL: url) else {
            throw PatchLensError.fileWriteFailed(url)
        }
        try fileManager.createDirectory(at: url, withIntermediateDirectories: true)
        let imagesDir = url.appendingPathComponent("images", isDirectory: true)
        // 既存の images/ がリンクなら、コピーや orphan pruning の対象がパッケージ外へ
        // 変わってしまう。リンク先を辿る createDirectory より前に拒否する（壊れたリンクも含む）。
        if (try? fileManager.destinationOfSymbolicLink(atPath: imagesDir.path)) != nil {
            throw PatchLensError.fileWriteFailed(imagesDir)
        }
        try fileManager.createDirectory(at: imagesDir, withIntermediateDirectories: true)

        // 画像をパッケージへ取り込み、パス（→ 相対）を書き換えた複製を作る。
        // 元の in-memory `project` は変更しない（実行中セッションの絶対パスを保つ）。
        // 注意: 同一パッケージへの上書き再保存では、ソース画像が当のパッケージ内 `images/` を
        // 指している。先に `images/` を消すとソースごと失われるため、コピー完了後に
        // 「今回使われなかった旧ファイル」だけを prune する順序にする。
        var packaged = project
        // 書き出す JSON はこのアプリ世代のキーを含むため、schemaVersion を現行へ正規化する
        //（旧 "1.0.0" ファイルの再保存が新キー入りのまま旧版を名乗るのを防ぐ）。
        packaged.schemaVersion = ProjectDocument.currentSchemaVersion
        // 旧 project.json が参照する画像も JSON の書き込み成功までは保持する。
        // 今回の project から外れた画像でも、同名の外部ソースで上書きすると、
        // 後続のコピー・encode・write 失敗時に旧パッケージを壊してしまう。
        let existingEntries = try fileManager.contentsOfDirectory(
            at: imagesDir, includingPropertiesForKeys: [.isRegularFileKey, .fileResourceIdentifierKey])
            .sorted { $0.lastPathComponent.utf8.lexicographicallyPrecedes($1.lastPathComponent.utf8) }
        var usedNames = Set(existingEntries.map(\.lastPathComponent))
        usedNames.formUnion(reservedPackageNames(in: project, additionalImages: historyImages,
                                                packageURL: url, imagesDir: imagesDir))
        var packagedPathsBySourcePath: [String: String] = [:]
        func packageAsset(_ asset: ImageAsset) throws -> ImageAsset {
            // 現在状態と複数の履歴エントリが同じ画像を共有してもコピーは一度だけ。
            if let path = packagedPathsBySourcePath[asset.path] {
                var copy = asset
                copy.path = path
                return copy
            }
            let copy = try copyIntoPackage(asset, packageURL: url, imagesDir: imagesDir,
                                           existingEntries: existingEntries, usedNames: &usedNames)
            packagedPathsBySourcePath[asset.path] = copy.path
            return copy
        }
        packaged.images = try project.images.map { try packageAsset($0) }
        if let verify = project.verifyImageRef {
            packaged.verifyImageRef = try packageAsset(verify)
        }
        let packagedHistoryImages = try historyImages.map { try packageAsset($0) }

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data: Data
        do {
            data = try encoder.encode(packaged)
            // UI / プログラムから作られたモデルも load と同じ検証を通す。
            // 有限だが描画不能な数値や重複 ID を保存して、次回開けない JSON に置換しない。
            _ = try JSONDecoder().decode(ProjectDocument.self, from: data)
        } catch {
            // 利用者には「書き込めない」とだけ伝わる。どの値が検証に通らなかったかは、ここで記録しないと残らない。
            Self.logger.error("Project did not pass validation before save: \(String(describing: error))")
            throw PatchLensError.fileWriteFailed(url)
        }
        // アトミック書き込み: コピー成功後に JSON 書き込みが失敗しても壊れた中間状態を残さない。
        try data.write(to: url.appendingPathComponent("project.json"), options: .atomic)
        // 破壊的な prune は project.json の書き込み成功後に行う。先に消すと、書き込み失敗時に
        // 旧 project.json が削除済みファイルを参照する壊れたパッケージが残る。
        let retainedNames = reservedPackageNames(in: packaged, additionalImages: packagedHistoryImages,
                                                packageURL: url, imagesDir: imagesDir)
        // project.json は書き込み済みなので、ここでの失敗は保存失敗として扱わない。
        // 失敗を投げると Save As の付け替えが行われず、画面の状態が保存先と食い違う。
        pruneOrphanImages(in: imagesDir, keeping: retainedNames)
        return SaveResult(project: packaged, absolutePathsBySourcePath: packagedPathsBySourcePath.mapValues {
            resolvedURL($0, packageURL: url).path
        })
    }

    /// `save` が返したパッケージ相対パスの複製を、セッションで使う絶対パスへ解決し直す。
    func resolveAbsolutePaths(_ project: ProjectDocument, packageURL: URL) -> ProjectDocument {
        var resolved = project
        resolved.images = project.images.map { resolvePath($0, packageURL: packageURL) }
        if let verify = project.verifyImageRef {
            resolved.verifyImageRef = resolvePath(verify, packageURL: packageURL)
        }
        return resolved
    }

    /// 画像 1 枚をパッケージ `images/` へコピーし、`path` をパッケージ相対へ書き換えた asset を返す。
    /// ソースが既にパッケージ内（コピー先と同一）なら再コピーしない。ソースが存在しない場合は
    /// 破壊を避けて元の path を保持する（コピーできないファイルは相対化しない）。
    private func copyIntoPackage(
        _ asset: ImageAsset,
        packageURL: URL,
        imagesDir: URL,
        existingEntries: [URL],
        usedNames: inout Set<String>
    ) throws -> ImageAsset {
        let requestedSourceURL = resolvedURL(asset.path, packageURL: packageURL)
        // FileManager.copyItem はシンボリックリンク自体をコピーする。外部画像へのリンクを
        // 持ち込まず、実ファイルを取り込んでパッケージの可搬性を保つ。
        let sourceURL = requestedSourceURL.resolvingSymlinksInPath()
        let resolvedImagesDir = imagesDir.resolvingSymlinksInPath().standardizedFileURL
        guard fileManager.fileExists(atPath: sourceURL.path) else {
            // ソースが見つからない。ただしパスが既にこのパッケージの images/ を指している場合、
            // 実体は存在し参照され続けている可能性が高い（同一パッケージへの上書き保存で、
            // サンドボックスの存在確認だけ一時的に失敗した等）。その名前を「使用中」として登録し、
            // pruneOrphanImages による誤削除を防ぐ。あわせてパスを相対化しておく。
            if sourceURL.standardizedFileURL.deletingLastPathComponent() == resolvedImagesDir {
                let name = sourceURL.lastPathComponent
                usedNames.insert(name)
                var copy = asset
                copy.path = "images/\(name)"
                return copy
            }
            // パッケージ外の欠落ソース: パスはそのまま温存（後方互換 / 既に欠落していたケース）。
            return asset
        }

        // 画像の参照がディレクトリ等に壊れていても、そのツリーを再帰コピーしない。
        let attributes = try fileManager.attributesOfItem(atPath: sourceURL.path)
        guard attributes[.type] as? FileAttributeType == .typeRegular else {
            throw PatchLensError.fileWriteFailed(sourceURL)
        }

        // 既存画像は実ファイルの同一性とディレクトリ上の実名を確認して再利用する。
        // 大小文字を区別しない volume では SHOT.PNG が shot.png を指せるが、参照表記を
        // そのまま保存すると prune が実エントリを削除する。実名は可搬性のためにも必要。
        if sourceURL.standardizedFileURL.deletingLastPathComponent() == resolvedImagesDir,
           let name = existingPackageFileName(for: sourceURL, entries: existingEntries) {
            usedNames.insert(name)
            var copy = asset
            copy.path = "images/\(name)"
            return copy
        }

        let baseName = fileName(for: asset, sourceURL: requestedSourceURL)
        let destName = uniqueName(baseName, in: imagesDir, used: &usedNames)
        let destURL = imagesDir.appendingPathComponent(destName)

        if sourceURL.standardizedFileURL != destURL.standardizedFileURL {
            try fileManager.copyItem(at: sourceURL, to: destURL)
        }

        var copy = asset
        copy.path = "images/\(destName)"
        return copy
    }

    /// 同一 inode の通常ファイルだけを再利用する。文字列の case folding では、
    /// 大小文字を区別する volume の別画像を混同してしまう。識別子を取得できない場合は
    /// nil を返し、呼び出し側で既存画像を上書きしない通常コピーへ進む。
    private func existingPackageFileName(for sourceURL: URL, entries: [URL]) -> String? {
        guard let sourceValues = try? sourceURL.resourceValues(forKeys: [.fileResourceIdentifierKey]),
              let sourceID = sourceValues.fileResourceIdentifier else { return nil }
        // Hard link が複数ある場合も、実際に存在する現在の名前を優先する。
        let exactEntry = entries.first { $0.lastPathComponent.utf8.elementsEqual(sourceURL.lastPathComponent.utf8) }
        let candidates = exactEntry.map { [$0] + entries } ?? entries
        for entry in candidates {
            guard let values = try? entry.resourceValues(forKeys: [.isRegularFileKey, .fileResourceIdentifierKey]),
                  values.isRegularFile == true,
                  let entryID = values.fileResourceIdentifier,
                  sourceID.isEqual(entryID) else { continue }
            return entry.lastPathComponent
        }
        return nil
    }

    /// `images/` 内の、今回の保存で使われなかった旧ファイルを削除する（上書き再保存時の孤児画像対策）。
    /// `keeping` はこの保存で書き込んだ有効なファイル名の集合。サブディレクトリは対象外。
    /// `.shot.png` のような隠しファイル名の画像も取り込むため、隠しファイルも整理対象にする。
    private func pruneOrphanImages(in imagesDir: URL, keeping: Set<String>) {
        guard let entries = try? fileManager.contentsOfDirectory(
            at: imagesDir, includingPropertiesForKeys: [.isRegularFileKey]) else { return }
        for entry in entries where !keeping.contains(entry.lastPathComponent) {
            guard (try? entry.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else {
                continue
            }
            // 孤児画像の整理は保存の成否に影響させない（project.json は既に書き込み済み）。
            // 失敗しても次回の保存で再試行されるが、原因を追えるよう記録だけ残す。
            do {
                try fileManager.removeItem(at: entry)
            } catch {
                Self.logger.error("Could not prune orphan image \(entry.lastPathComponent): \(error.localizedDescription)")
            }
        }
    }

    /// project が参照する画像のうち、既にこのパッケージの `images/` を指しているものの
    /// ファイル名集合。新規コピーの名前割り当てに先立ち予約し、同名上書きによる実体消失を防ぐ。
    private func reservedPackageNames(
        in project: ProjectDocument,
        additionalImages: [ImageAsset] = [],
        packageURL: URL,
        imagesDir: URL
    ) -> Set<String> {
        var assets = project.images + additionalImages
        if let verify = project.verifyImageRef { assets.append(verify) }
        var names = Set<String>()
        for asset in assets {
            let source = resolvedURL(asset.path, packageURL: packageURL)
            if source.standardizedFileURL.deletingLastPathComponent() == imagesDir.standardizedFileURL {
                names.insert(source.lastPathComponent)
            } else if isAbsolute(asset.path), !fileManager.fileExists(atPath: source.path) {
                // 旧形式の絶対パスが、移動・改名前のこのパッケージの images/ を指している場合、
                // 実体は同名で現在の images/ に残っている。保存はパスを温存するため、ここで
                // 予約しないと prune が唯一の実体を削除する。同名の別画像だった場合も、
                // 孤児が 1 枚残るだけで参照は書き換えない。
                names.insert(source.lastPathComponent)
            }
        }
        return names
    }

    // MARK: - Load

    func load(from url: URL) throws -> ProjectDocument {
        let jsonURL = url.appendingPathComponent("project.json")
        guard let data = fileManager.contents(atPath: jsonURL.path) else {
            throw PatchLensError.projectLoadFailed(url)
        }
        var project = try JSONDecoder().decode(ProjectDocument.self, from: data)
        guard relativeImagePathsAreContained(in: project, packageURL: url) else {
            throw PatchLensError.projectLoadFailed(url)
        }
        // 相対パス（images/...）をパッケージ基準で絶対パスへ解決。絶対パスは旧形式としてそのまま。
        project.images = project.images.map { resolvePath($0, packageURL: url) }
        if let verify = project.verifyImageRef {
            project.verifyImageRef = resolvePath(verify, packageURL: url)
        }
        return project
    }

    private func resolvePath(_ asset: ImageAsset, packageURL: URL) -> ImageAsset {
        guard !isAbsolute(asset.path) else { return asset }
        var copy = asset
        copy.path = packageURL.appendingPathComponent(asset.path).path
        return copy
    }

    // MARK: - Helpers

    /// 相対参照はパッケージ内で完結させる。`..` とリンクを解決してから構成要素単位で
    /// 比較し、同じ接頭辞の別ディレクトリも区別する。旧形式の絶対参照は従来どおり許容する。
    private func relativeImagePathsAreContained(
        in project: ProjectDocument,
        additionalImages: [ImageAsset] = [],
        packageURL: URL
    ) -> Bool {
        let rootComponents = packageURL.resolvingSymlinksInPath().standardizedFileURL.pathComponents
        var assets = project.images + additionalImages
        if let verify = project.verifyImageRef { assets.append(verify) }
        return assets.allSatisfy { asset in
            guard !isAbsolute(asset.path) else { return true }
            let components = resolvedURL(asset.path, packageURL: packageURL)
                .resolvingSymlinksInPath().standardizedFileURL.pathComponents
            return components.count > rootComponents.count && components.starts(with: rootComponents)
        }
    }

    /// 保存済み path をディスク上の実 URL へ解決する。絶対パスはそのまま、相対パスはパッケージ基準。
    private func resolvedURL(_ path: String, packageURL: URL) -> URL {
        isAbsolute(path) ? URL(fileURLWithPath: path) : packageURL.appendingPathComponent(path)
    }

    private func isAbsolute(_ path: String) -> Bool {
        path.hasPrefix("/")
    }

    /// コピー先のベースファイル名。ソースの拡張子を尊重し、無ければ asset.id を使う。
    private func fileName(for asset: ImageAsset, sourceURL: URL) -> String {
        let last = sourceURL.lastPathComponent
        if !last.isEmpty && last != "/" { return last }
        let ext = sourceURL.pathExtension
        return ext.isEmpty ? "\(asset.id).png" : "\(asset.id).\(ext)"
    }

    /// パッケージ内で衝突しないファイル名を返す（foo.png → foo-1.png → foo-2.png …）。
    private func uniqueName(_ base: String, in imagesDir: URL, used: inout Set<String>) -> String {
        // macOS の大文字小文字を区別しないボリュームでも既存ファイルを避ける。
        func isAvailable(_ name: String) -> Bool {
            !used.contains(name) && !fileManager.fileExists(atPath: imagesDir.appendingPathComponent(name).path)
        }
        if isAvailable(base) {
            used.insert(base)
            return base
        }
        let ns = base as NSString
        let ext = ns.pathExtension
        let stem = ns.deletingPathExtension
        var i = 1
        var candidate: String
        repeat {
            candidate = ext.isEmpty ? "\(stem)-\(i)" : "\(stem)-\(i).\(ext)"
            i += 1
        } while !isAvailable(candidate)
        used.insert(candidate)
        return candidate
    }
}

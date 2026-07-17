import Foundation

/// `.patchlens` パッケージ（project.json + images/）の保存・読み込み（docs/spec/10）。
///
/// パッケージは自己完結・可搬であることを保証する: 保存時に各画像をパッケージ内 `images/` へ
/// コピーし、`project.json` には `images/<file>` という**パッケージ相対パス**で記録する。
/// 読み込み時は相対パスをパッケージ URL 基準で絶対パスへ解決し直すため、アプリ内の画像
/// ローダ（`asset.path` を絶対パスとして開く）は従来どおり動作する。
/// 旧形式（絶対パス直書き）のパッケージも、絶対パスはそのまま使うため後方互換で読める。
struct ProjectStore {
    private let fileManager = FileManager.default

    // MARK: - Save

    /// 保存し、パスをパッケージ相対へ書き換えた複製（ディスク上の project.json と同内容）を返す。
    /// 呼び出し側はこれを `resolveAbsolutePaths` でセッション用に解決し、in-memory の参照を
    /// 保存先パッケージへ付け替えられる（元ソースが消えた後の再保存でも画像を失わないため）。
    @discardableResult
    func save(_ project: ProjectDocument, to url: URL) throws -> ProjectDocument {
        try fileManager.createDirectory(at: url, withIntermediateDirectories: true)
        let imagesDir = url.appendingPathComponent("images", isDirectory: true)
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
        // パッケージ内画像の現ファイル名を先に予約する。外部ソースの新規コピーが、
        // まだ処理していないパッケージ内画像と同名になると removeItem で実体を先に
        // 消してしまう（そのアセットの画像データが失われる）ため、名前空間を先取りする。
        var usedNames = reservedPackageNames(in: project, packageURL: url, imagesDir: imagesDir)
        packaged.images = try project.images.map {
            try copyIntoPackage($0, packageURL: url, imagesDir: imagesDir, usedNames: &usedNames)
        }
        if let verify = project.verifyImageRef {
            packaged.verifyImageRef = try copyIntoPackage(verify, packageURL: url, imagesDir: imagesDir, usedNames: &usedNames)
        }

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data: Data
        do {
            data = try encoder.encode(packaged)
        } catch {
            throw PatchLensError.fileWriteFailed(url)
        }
        // アトミック書き込み: コピー成功後に JSON 書き込みが失敗しても壊れた中間状態を残さない。
        try data.write(to: url.appendingPathComponent("project.json"), options: .atomic)
        // 破壊的な prune は project.json の書き込み成功後に行う。先に消すと、書き込み失敗時に
        // 旧 project.json が削除済みファイルを参照する壊れたパッケージが残る。
        try pruneOrphanImages(in: imagesDir, keeping: usedNames)
        return packaged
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
        usedNames: inout Set<String>
    ) throws -> ImageAsset {
        let sourceURL = resolvedURL(asset.path, packageURL: packageURL)
        guard fileManager.fileExists(atPath: sourceURL.path) else {
            // ソースが見つからない。ただしパスが既にこのパッケージの images/ を指している場合、
            // 実体は存在し参照され続けている可能性が高い（同一パッケージへの上書き保存で、
            // サンドボックスの存在確認だけ一時的に失敗した等）。その名前を「使用中」として登録し、
            // pruneOrphanImages による誤削除を防ぐ。あわせてパスを相対化しておく。
            if sourceURL.standardizedFileURL.deletingLastPathComponent() == imagesDir.standardizedFileURL {
                let name = sourceURL.lastPathComponent
                usedNames.insert(name)
                var copy = asset
                copy.path = "images/\(name)"
                return copy
            }
            // パッケージ外の欠落ソース: パスはそのまま温存（後方互換 / 既に欠落していたケース）。
            return asset
        }

        // ソースが既にパッケージ内 images/ にある場合はその名前を維持する（save() 冒頭で予約済み）。
        // uniqueName を通すと自分自身の予約名と衝突して不要なリネームコピーが発生する。
        if sourceURL.standardizedFileURL.deletingLastPathComponent() == imagesDir.standardizedFileURL {
            let name = sourceURL.lastPathComponent
            usedNames.insert(name)
            var copy = asset
            copy.path = "images/\(name)"
            return copy
        }

        let baseName = fileName(for: asset, sourceURL: sourceURL)
        let destName = uniqueName(baseName, used: &usedNames)
        let destURL = imagesDir.appendingPathComponent(destName)

        if sourceURL.standardizedFileURL != destURL.standardizedFileURL {
            if fileManager.fileExists(atPath: destURL.path) {
                try fileManager.removeItem(at: destURL)
            }
            try fileManager.copyItem(at: sourceURL, to: destURL)
        }

        var copy = asset
        copy.path = "images/\(destName)"
        return copy
    }

    /// `images/` 内の、今回の保存で使われなかった旧ファイルを削除する（上書き再保存時の孤児画像対策）。
    /// `keeping` はこの保存で書き込んだ有効なファイル名の集合。サブディレクトリは対象外。
    private func pruneOrphanImages(in imagesDir: URL, keeping: Set<String>) throws {
        let entries = try fileManager.contentsOfDirectory(
            at: imagesDir, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])
        for entry in entries where !keeping.contains(entry.lastPathComponent) {
            try? fileManager.removeItem(at: entry)
        }
    }

    /// project が参照する画像のうち、既にこのパッケージの `images/` を指しているものの
    /// ファイル名集合。新規コピーの名前割り当てに先立ち予約し、同名上書きによる実体消失を防ぐ。
    private func reservedPackageNames(
        in project: ProjectDocument,
        packageURL: URL,
        imagesDir: URL
    ) -> Set<String> {
        var assets = project.images
        if let verify = project.verifyImageRef { assets.append(verify) }
        var names = Set<String>()
        for asset in assets {
            let source = resolvedURL(asset.path, packageURL: packageURL)
            if source.standardizedFileURL.deletingLastPathComponent() == imagesDir.standardizedFileURL {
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
    private func uniqueName(_ base: String, used: inout Set<String>) -> String {
        if !used.contains(base) {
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
        } while used.contains(candidate)
        used.insert(candidate)
        return candidate
    }
}

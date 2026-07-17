import Foundation

extension ProjectViewModel {
    func newProject(mode: ProjectMode) {
        bumpDocumentGeneration()
        project = .empty(mode: mode)
        persistedSnapshot = project
        selectedAnnotationID = nil
        selectedRedactionID = nil
        pendingRelationFromID = nil
        pendingCorrespondenceReference = nil
        selectedCorrespondenceID = nil
        switch mode {
        case .beforeAfter: setEditorMode(.beforeAfter)
        case .variants:    setEditorMode(.variants)
        default:           setEditorMode(.single)
        }
        activeVariantKey = nil
        canvasState = CanvasState()
        imageCache.removeAll()
        verifyImageCache = nil
        setCurrentFile(nil)
        // ファイル境界: 別ドキュメントを跨いだ Undo を防ぐため履歴を破棄する。
        history.reset(to: project)
        refreshUndoFlags()
    }

    func saveProject(to url: URL) throws {
        let packaged = try projectStore.save(project, to: url)
        // 保存先を現在ファイルとして記録し、以後 ⌘S で上書きできるようにする。
        setCurrentFile(url, startAccessing: true)
        // in-memory の画像参照を保存先パッケージへ付け替える。元ソース（ドロップ元や旧パッケージ）
        // は以後消えたりアクセス権を失ったりし得るため、付け替えないと次の ⌘S でソース欠落
        // → prune によりパッケージ内の唯一のコピーまで失われる（Save As → ⌘S で再現）。
        // パス付け替えはドキュメント編集ではないので Undo 履歴には残さない。
        // debounce 待ちの編集を先に確定してから fold する（編集の undo エントリを巻き込まない）。
        commitUndoCheckpoint()
        history.beginSuppress()
        project = projectStore.resolveAbsolutePaths(packaged, packageURL: url)
        history.endSuppress(folding: project)
        // 保存前に積まれた undo/redo エントリは旧ソースパス（ドロップ元や旧パッケージ）を
        // 保持している。そのまま undo で復元されると、旧ソースが消えた後の再保存で
        // 「ソース欠落 → パッケージ内コピーが prune で削除」という不可逆なデータ損失になる。
        // 履歴エントリの画像参照も保存先パッケージのパスへ付け替えて封じる。
        let pathByID = Dictionary(project.images.map { ($0.id, $0.path) },
                                  uniquingKeysWith: { first, _ in first })
        let verifyRef = project.verifyImageRef
        history.remapAll { state in
            var remapped = state
            remapped.images = state.images.map { asset in
                guard let path = pathByID[asset.id] else { return asset }
                var copy = asset
                copy.path = path
                return copy
            }
            if var verify = remapped.verifyImageRef, let current = verifyRef, verify.id == current.id {
                verify.path = current.path
                remapped.verifyImageRef = verify
            }
            return remapped
        }
        refreshUndoFlags()
        persistedSnapshot = project
        // setCurrentFile(startAccessing: true) 後なので bookmark 生成権限がある。
        RecentProjectsStore().add(url)
    }

    func openProject(at url: URL) throws {
        // 先に新パッケージへの読み取りアクセスを確保してから load する（サンドボックス下で
        // package 内の project.json / images/ を読むため）。現在のドキュメントの security scope は
        // load が成功するまで触らない — 先に解放すると、破損パッケージを開こうとしただけで
        // 開いている方のプロジェクトの画像が読めなくなり ⌘S も効かなくなる。
        let didStartPreflight = url.startAccessingSecurityScopedResource()
        let loaded: ProjectDocument
        do {
            loaded = try projectStore.load(from: url)
        } catch {
            if didStartPreflight { url.stopAccessingSecurityScopedResource() }
            throw error
        }
        setCurrentFile(url, startAccessing: true)
        // setCurrentFile が保持アクセスを開始済みなので、preflight 分は解放して釣り合いを取る。
        if didStartPreflight { url.stopAccessingSecurityScopedResource() }
        bumpDocumentGeneration()
        project = loaded
        persistedSnapshot = loaded
        selectedAnnotationID = nil
        selectedRedactionID = nil
        pendingRelationFromID = nil
        pendingCorrespondenceReference = nil
        selectedCorrespondenceID = nil
        switch project.mode {
        case .beforeAfter: setEditorMode(.beforeAfter)
        case .variants:    setEditorMode(.variants)
        default:           setEditorMode(.single)
        }
        // variants は最初のパネルをアクティブにして開いた直後から内容を分かりやすく反映する。
        activeVariantKey = variantAssets.first?.variant?.key
        canvasState = CanvasState()
        imageCache.removeAll()
        verifyImageCache = nil
        // ファイル境界: 別ドキュメントを跨いだ Undo を防ぐため履歴を破棄する。
        history.reset(to: project)
        refreshUndoFlags()
        // setCurrentFile(startAccessing: true) 後なので bookmark 生成権限がある。
        RecentProjectsStore().add(url)
    }

    /// `directory` はユーザが選んだ出力先（親）。その直下に `<Title>_<timestamp>` の専用フォルダを
    /// 作り、出力一式をそこへまとめる。タイムスタンプ付きなので再エクスポートは非破壊（毎回別フォルダ）。
    func export(to directory: URL) async throws -> ExportResult {
        let folderName = ExportRenderer.exportFolderName(for: project)
        let exportDir = directory.appendingPathComponent(folderName, isDirectory: true)
        // featureFlags を渡し、フラグ ON かつ verdict ありのとき conformance.md も出力する。
        return try await ExportRenderer(featureFlags: featureFlags).exportPackage(
            project: project,
            config: project.exportConfig,
            to: exportDir
        )
    }
}

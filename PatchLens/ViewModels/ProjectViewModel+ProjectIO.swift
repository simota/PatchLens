import Foundation
import os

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
        recoveredOriginalPath = nil
        setCurrentFile(nil)
        // ファイル境界: 別ドキュメントを跨いだ Undo を防ぐため履歴を破棄する。
        history.reset(to: project)
        refreshUndoFlags()
    }

    func saveProject(to url: URL) throws {
        // 未確定編集も含め、Undo/Redo が参照する画像を先に集める。削除済みパネル等の画像は
        // 現在の project.images に無くても、保存後の Undo に必要なためコピー・保持する。
        commitUndoCheckpoint()
        let historyImages = history.states.flatMap { state -> [ImageAsset] in
            state.images + (state.verifyImageRef.map { [$0] } ?? [])
        }
        let saved = try projectStore.save(project, to: url, preserving: historyImages)
        // 保存先を現在ファイルとして記録し、以後 ⌘S で上書きできるようにする。
        setCurrentFile(url, startAccessing: true)
        // in-memory の画像参照を保存先パッケージへ付け替える。元ソース（ドロップ元や旧パッケージ）
        // は以後消えたりアクセス権を失ったりし得るため、付け替えないと次の ⌘S でソース欠落
        // → prune によりパッケージ内の唯一のコピーまで失われる（Save As → ⌘S で再現）。
        // パス付け替えはドキュメント編集ではないので Undo 履歴には残さない。
        // debounce 待ちの編集を先に確定してから fold する（編集の undo エントリを巻き込まない）。
        history.beginSuppress()
        project = projectStore.resolveAbsolutePaths(saved.project, packageURL: url)
        history.endSuppress(folding: project)
        // 保存前に積まれた undo/redo エントリは旧ソースパス（ドロップ元や旧パッケージ）を
        // 保持している。そのまま undo で復元されると、旧ソースが消えた後の再保存で
        // 「ソース欠落 → パッケージ内コピーが prune で削除」という不可逆なデータ損失になる。
        // 履歴エントリの画像参照も保存先パッケージのパスへ付け替えて封じる。
        history.remapAll { state in
            var remapped = state
            remapped.images = state.images.map { asset in
                guard let path = saved.absolutePathsBySourcePath[asset.path] else { return asset }
                var copy = asset
                copy.path = path
                return copy
            }
            if var verify = remapped.verifyImageRef,
               let path = saved.absolutePathsBySourcePath[verify.path] {
                verify.path = path
                remapped.verifyImageRef = verify
            }
            return remapped
        }
        refreshUndoFlags()
        persistedSnapshot = project
        recoveredOriginalPath = nil
        // 保存できた内容はもう退避不要。debounce を待たずに消し、直後の強制終了で古い退避を提案しない。
        discardRecoverySnapshotIfIdle()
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
        adoptLoadedProject(loaded)
        // setCurrentFile(startAccessing: true) 後なので bookmark 生成権限がある。
        RecentProjectsStore().add(url)
    }

    /// アプリ同梱の合成見本。モードごとに、変更と Do Not Change を含む最小の実装契約を 1 本ずつ持つ。
    enum SampleContract: String {
        case single = "FirstContract"
        case beforeAfter = "FirstContract-BeforeAfter"
        case variants = "FirstContract-Variants"
    }

    /// アプリ同梱の合成見本を未保存の新規ドキュメントとして開く。
    /// 保存先を持たせないので、Save は場所を尋ね、同梱物には書き戻さない。最近使った項目にも載せない。
    func openSampleProject(_ sample: SampleContract = .single) throws {
        guard let url = Bundle.main.url(forResource: sample.rawValue, withExtension: "patchlens") else {
            throw PatchLensError.projectLoadFailed(Bundle.main.bundleURL)
        }
        let loaded = try projectStore.load(from: url)
        setCurrentFile(nil)
        adoptLoadedProject(loaded)
    }

    /// 読み込んだドキュメントを現在のドキュメントとして採用する（Open と見本の共通部分）。
    func adoptLoadedProject(_ loaded: ProjectDocument) {
        bumpDocumentGeneration()
        recoveredOriginalPath = nil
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
    }

    /// `directory` はユーザが選んだ出力先（親）。その直下に `<Title>_<timestamp>` の専用フォルダを
    /// 作り、出力一式をそこへまとめる。タイムスタンプ付きなので再エクスポートは非破壊（毎回別フォルダ）。
    func export(to directory: URL) async throws -> ExportResult {
        let folderName = ExportRenderer.exportFolderName(for: project)
        let exportDir = try createExportDirectory(in: directory, folderName: folderName)
        do {
            // featureFlags を渡し、フラグ ON かつ verdict ありのとき conformance.md も出力する。
            let generation = documentGeneration
            let round = project.round
            // 書き出す内容と同じ時点の番号を控える（await 中の編集を混ぜない）。
            let exportedLabels = project.annotationDisplayLabels
            let result = try await ExportRenderer(featureFlags: featureFlags).exportPackage(
                project: project,
                config: project.exportConfig,
                to: exportDir
            )
            lastExportMarker = (generation, round)
            lastExportLabelSnapshot = (generation, exportedLabels)
            return result
        } catch {
            // 各ファイルは先頭から順に書くため、途中で失敗すると instructions.md 等だけがあり
            // manifest.json / README.md の無いフォルダが残る。エージェントは完成品と区別できない。
            // このフォルダは今回の Export 専用に新規作成したものなので、丸ごと取り除く。
            do {
                try FileManager.default.removeItem(at: exportDir)
            } catch let cleanupError {
                // 元の export エラーをそのまま利用者へ返す。片付けの失敗は記録のみ。
                Logger(subsystem: "com.patchlens.PatchLens", category: "export")
                    .error("Could not remove incomplete export folder: \(cleanupError.localizedDescription)")
            }
            throw error
        }
    }

    /// 同じ分に同名プロジェクトを再出力しても、過去の成果物を上書きしない。
    /// await より前に作成して予約し、同一アプリ内の並行 Export にも別名を割り当てる。
    func createExportDirectory(in directory: URL, folderName: String) throws -> URL {
        let fileManager = FileManager.default
        var candidate = directory.appendingPathComponent(folderName, isDirectory: true)
        var suffix = 2
        while fileManager.fileExists(atPath: candidate.path) {
            candidate = directory.appendingPathComponent("\(folderName)_\(suffix)", isDirectory: true)
            suffix += 1
        }
        try fileManager.createDirectory(at: candidate, withIntermediateDirectories: false)
        return candidate
    }
}

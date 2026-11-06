import Foundation

/// 未保存作業の自動退避と復元（docs/spec/21_crash_recovery.md）。
///
/// 状態遷移:
/// - 未保存変更あり（`hasUnsavedChanges`）→ 編集が落ち着くたびに退避を更新する。
/// - 保存成功・New/Open で未保存変更なしへ遷移 → 退避を削除する。
/// - 前回の退避が残っている（`pendingRecovery`）→ 復元か破棄を決めるまで退避を止める。
extension ProjectViewModel {
    /// 現在の状態に合わせて退避を更新する。debounce 購読とテストから呼ぶ。
    func updateRecoverySnapshot() {
        guard let recoveryStore, pendingRecovery == nil else { return }
        guard hasUnsavedChanges else {
            recoveryStore.clear()
            return
        }
        // 復元後のセッションでは Undo 履歴の画像も退避領域を指し得る。整理で消さないよう渡す。
        let historyImages = history.states.flatMap { state -> [ImageAsset] in
            state.images + (state.verifyImageRef.map { [$0] } ?? [])
        }
        recoveryStore.write(project, preserving: historyImages,
                            originalPath: currentFileURL?.path ?? recoveredOriginalPath)
    }

    /// 保存成功・終了時など、未保存変更がなくなった時点で退避を消す。未決定の退避には触れない。
    func discardRecoverySnapshotIfIdle() {
        guard let recoveryStore, pendingRecovery == nil else { return }
        recoveryStore.clear()
    }

    /// アプリ終了直前に呼ぶ。未保存変更を破棄して終了する、または未保存変更がない場合、
    /// 次回起動で不要な復元を提案しないよう退避を同期的に削除する。未決定の退避は残す。
    func finalizeRecoveryForTermination() {
        guard let recoveryStore, pendingRecovery == nil else { return }
        recoveryStore.clearAndWait()
    }

    /// 前回の退避を未保存の新規ドキュメントとして復元する。元のファイルには書き戻さない。
    /// 読み込めない退避は削除せず別名へ退け、その場所をエラーで伝える（以後の自動退避が上書きしないため）。
    func restoreRecoveredProject() throws {
        guard let recoveryStore, let info = pendingRecovery else { return }
        let loaded: ProjectDocument
        do {
            loaded = try recoveryStore.loadProject()
        } catch {
            let setAside = recoveryStore.quarantine()
            pendingRecovery = nil
            throw PatchLensError.recoveryLoadFailed(setAside)
        }
        pendingRecovery = nil
        setCurrentFile(nil)
        adoptLoadedProject(loaded)
        // 復元した内容はどこにも保存されていない。未保存として扱い、⌘N / 終了時の確認と自動退避の対象にする。
        // 空のドキュメントと同一なら失うものはないため、未保存扱いにしない。
        persistedSnapshot = ProjectDocument.empty(mode: loaded.mode)
        recoveredOriginalPath = info.originalPath
    }

    /// 前回の退避を削除し、現在のドキュメントの自動退避を再開する。
    func discardRecoveredProject() {
        guard let recoveryStore, pendingRecovery != nil else { return }
        pendingRecovery = nil
        recoveryStore.clear()
        updateRecoverySnapshot()
    }

    /// 復元したドキュメントの Save As 初期値（元のファイル名）。
    var recoveredOriginalURL: URL? {
        recoveredOriginalPath.map { URL(fileURLWithPath: $0) }
    }
}

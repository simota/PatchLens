import Foundation

// MARK: - Project-level metadata
extension ProjectViewModel {
    func updateTitle(_ title: String) {
        project.title = title
    }

    func updateGoal(_ goal: String) {
        project.goal = goal
    }

    func updateScreenName(_ screenName: String) {
        project.screenName = screenName
    }

    func updatePreparedBy(_ preparedBy: String) {
        project.preparedBy = preparedBy
    }

    /// 画面全体のコード上の手がかり（Inspector の Project 欄。1 行 = 1 件、`CodeHints`）。
    func updateProjectCodeHints(editorText text: String) {
        let hints = CodeHints.hints(fromEditorText: text)
        guard project.codeHints != hints else { return }
        project.codeHints = hints
    }

    /// 変更ごとのコード上の手がかり。正規化した結果が変わらなければ何もしない
    /// （入力途中の空白や `file:` だけの行で Undo 履歴・verdict を動かさない）。
    func updateCodeHints(editorText text: String, for id: Annotation.ID) {
        guard let index = project.annotations.firstIndex(where: { $0.id == id }) else { return }
        let hints = CodeHints.hints(fromEditorText: text)
        guard project.annotations[index].codeHints != hints else { return }
        project.annotations[index].codeHints = hints
    }

    func updateExportQuality(_ quality: ExportConfig.OutputQuality) {
        project.exportConfig.applyQuality(quality)
    }

    /// ソース画像コピーの同梱を切り替える。直前の入力とは別の Undo ステップとして扱う。
    func updateIncludeSourceImages(_ value: Bool) {
        guard project.exportConfig.includeSourceImages != value else { return }
        commitUndoCheckpoint()
        project.exportConfig.includeSourceImages = value
        commitUndoCheckpoint()
    }

    /// 人間向け並出力フラグ（`human_summary.md` / `human_annotated.png`、docs/spec/18）。
    func updateIncludeHumanReadable(_ value: Bool) {
        project.exportConfig.includeHumanReadable = value
    }
}

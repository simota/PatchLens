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

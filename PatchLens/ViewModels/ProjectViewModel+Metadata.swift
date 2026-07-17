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

    /// 人間向け並出力フラグ（`human_summary.md` / `human_annotated.png`、docs/spec/18）。
    func updateIncludeHumanReadable(_ value: Bool) {
        project.exportConfig.includeHumanReadable = value
    }
}

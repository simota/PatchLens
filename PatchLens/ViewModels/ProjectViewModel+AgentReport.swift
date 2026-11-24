import Foundation

// MARK: - Check Agent Report（docs/spec/23）
//
// instructions.md の「Report back by ID」に対するエージェントの返答を貼り、契約・Conformance Pass の判定と照合する。
// 照合は AgentReportCheck（CLI の `patchlens report` と共有）。結果はドキュメントへ書き込まない。
extension ProjectViewModel {

    /// 報告を求める項目（Included の変更・対応・Do Not Change）があるか。メニューの有効化に使う。
    var canCheckAgentReport: Bool { !AgentReportCheck.contractItems(of: project).isEmpty }

    /// 現在のプロジェクトに対する報告文の下書き（別プロジェクトの下書きは返さない）。
    var agentReportText: String {
        get { agentReportDraft?.projectID == project.id ? agentReportDraft?.text ?? "" : "" }
        set { agentReportDraft = (project.id, newValue) }
    }

    func checkAgentReport(_ text: String) -> Result<AgentReportCheck, AgentReportCheck.CheckError> {
        do {
            return .success(try AgentReportCheck.check(report: text, project: project))
        } catch let error as AgentReportCheck.CheckError {
            return .failure(error)
        } catch {
            return .failure(.emptyReport)
        }
    }

    /// 照合に使う番号が、エージェントが受け取った番号と食い違うおそれがあるときの説明。なければ nil。
    ///
    /// このセッションで Export していれば、その時点の番号と現在の番号を契約の項目について比べる
    /// （並べ替え・削除・追加で番号が動いていれば警告）。Export していなければ、照合は現在の番号で行うことを示す。
    var agentReportNumberingNote: String? {
        guard let snapshot = lastExportLabelSnapshot, snapshot.generation == documentGeneration else {
            return "IDs are checked against the current numbering. If you reordered or deleted changes after exporting, the agent's IDs may point to other items."
        }
        let current = project.annotationDisplayLabels
        let contractIDs = project.annotations.filter { $0.status == .confirmed }.map(\.id)
        let moved = contractIDs.contains { snapshot.labels[$0] != current[$0] }
        let removed = snapshot.labels.keys.contains { current[$0] == nil }
        guard moved || removed else { return nil }
        return "Changes were reordered, added or deleted since the last export, so the numbering differs from what the agent received. Export again, or read the report with that in mind."
    }
}

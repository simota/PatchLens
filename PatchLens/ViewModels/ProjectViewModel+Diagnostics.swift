import Foundation

// MARK: - Live Readability Diagnostics（著作中のリアルタイム診断）
extension ProjectViewModel {
    /// 著作中に表示する LLM Readability 診断。書き出し時（ExportPreview）と同一の
    /// `ReadabilityDiagnostics` を同一条件（exportConfig 込み）で評価した結果を返す。
    /// `project` が変わるたびに再評価され、HUD がリアルタイムに更新される（docs/spec/09）。
    ///
    /// 診断は `project`（exportConfig を含む）だけから決まる純粋計算で、シート全体のテキスト
    /// レイアウト計測を含む。HUD・Toolbar の Export ボタン・Changes 一覧・Route Bar が 1 回の
    /// 再描画で何度も参照するため、`project` が前回と同一なら直近の結果を再利用する
    /// （`exportPreviewMarkdown` と同じ方針）。
    var liveDiagnostics: [ReadabilityDiagnostics.Diagnostic] {
        if let cache = liveDiagnosticsCache, cache.project == project {
            return cache.diagnostics
        }
        let diagnostics = ReadabilityDiagnostics().run(on: project, config: project.exportConfig)
        liveDiagnosticsCache = (project: project, diagnostics: diagnostics)
        return diagnostics
    }
}

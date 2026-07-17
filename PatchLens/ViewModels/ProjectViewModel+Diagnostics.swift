import Foundation

// MARK: - Live Readability Diagnostics（著作中のリアルタイム診断）
extension ProjectViewModel {
    /// 著作中に表示する LLM Readability 診断。書き出し時（ExportPreview）と同一の
    /// `ReadabilityDiagnostics` を同一条件（exportConfig 込み）で評価し、結果を即時に返す純粋計算。
    /// `project` が変わるたびに再評価され、HUD がリアルタイムに更新される（docs/spec/09）。
    var liveDiagnostics: [ReadabilityDiagnostics.Diagnostic] {
        ReadabilityDiagnostics().run(on: project, config: project.exportConfig)
    }
}

import Foundation

/// Conformance-Driven Re-Request（収束ループ）の 1 ラウンド分のスナップショット。
/// `startFollowUpRound()` で次ラウンドへ進む直前に、確定した verdict と
/// 解決/残差の集計を `ProjectDocument.roundHistory` へ追記する。
///
/// 設計意図: 反復のたびに「何件解決し・何が残ったか」を構造化保持し、
/// rounds-to-convergence（収束までのラウンド数）を後から計測できるようにする。
/// 注釈モデル同様 single source of truth であり、UI/出力はここからレンダリングする。
struct ConformanceRound: Codable, Equatable, Identifiable {
    /// このスナップショットが表すラウンド番号（1 始まり）。`Identifiable` の id にも使う。
    var round: Int
    /// そのラウンドで確定していた領域単位 verdict（auto / human 上書き込み）。
    var verdicts: [ConformanceVerdict]
    /// `satisfied` と判定され解決した注釈の件数。
    var resolvedCount: Int
    /// 次ラウンドへ残差として繰り越した注釈 ID（`violated` + `unclear`）。昇順。
    var residualIDs: [String]

    var id: Int { round }
}

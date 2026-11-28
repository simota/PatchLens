import Foundation

/// Conformance Pass（編集後検証ループ）の領域単位の判定。
/// 注釈 ID（A1/A2 …）ごとに「修正指示が満たされたか」を表す。
enum Verdict: String, Codable {
    /// 期待どおりに変更された（change 注釈）／変更されていない（doNotChange 注釈）。
    case satisfied
    /// 期待に反する（change が未変更／doNotChange が変更された）。
    case violated
    /// 判定不能。アライメント信頼度不足、または変化比率が曖昧帯にある場合。
    /// ガードレール: 不確実なときは決して `.violated` にせず必ずこれに倒す（偽陽性防止）。
    case unclear

    /// 画面に出す名前（Verify パネルのチップ、Check Agent Report の行）。
    /// 出力ファイル・CLI・JSON は rawValue のままとし、この名前を使わない。
    var displayName: String {
        switch self {
        case .satisfied: return "Satisfied"
        case .violated:  return "Violated"
        case .unclear:   return "Unclear"
        }
    }
}

/// 判定の出所。auto=エンジン推定、human=ユーザーが手動上書き。
enum VerdictSource: String, Codable {
    case auto
    case human
}

/// 1 注釈領域の Conformance 判定結果。`ProjectDocument.verdicts` に保持し、
/// conformance.md / Verify UI でレンダリングする single source of truth。
struct ConformanceVerdict: Codable, Equatable, Identifiable {
    /// 対応する注釈 ID（A1/A2 …）。`Identifiable` の id にもこれを使う。
    var annotationID: String
    var verdict: Verdict
    /// 領域内で変化したピクセルの比率（0...1）。判定の根拠値。
    var changedPixelRatio: Double
    var source: VerdictSource

    var id: String { annotationID }
}

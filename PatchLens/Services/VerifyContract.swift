import Foundation
import CoreGraphics

/// `patchlens verify` の stdout コントラクト（`docs/schemas/verify_result.schema.json`, docs/spec/15
/// 「ヘッドレス verify コントラクト」に対応）。
///
/// GUI 内部表現（`AlignmentResult` / `ConformanceVerdict`）から独立した安定シリアライズ形式にする
/// ことで、内部型のリファクタが CLI の外部契約（他プロセス／エージェントが解釈する JSON）を
/// 暗黙に破らないようにする。
enum VerifyContract {

    /// この stdout コントラクトのバージョン（`project.json` の `schemaVersion` とは独立の軸）。
    static let version = "1.0"

    struct OffsetPayload: Codable, Equatable {
        var x: Double
        var y: Double
    }

    struct AlignmentPayload: Codable, Equatable {
        var scale: Double
        var confidence: Double
        var offset: OffsetPayload
    }

    struct SummaryPayload: Codable, Equatable {
        var satisfied: Int
        var violated: Int
        var unclear: Int
    }

    struct ResultPayload: Codable, Equatable {
        var contractVersion: String
        var alignment: AlignmentPayload
        var unclearRate: Double
        var verdicts: [ConformanceVerdict]
        var summary: SummaryPayload?
    }

    /// 終了コード（優先順位: `violated` > `unclear` > pass）。docs/spec/15「終了コードと優先順位」。
    /// `invalidContract`（3）は引数解釈・project/画像読み込みの失敗側で確定させるため、
    /// `verdicts` が確定してから見るこの enum には現れない呼び出し経路もある。
    enum ExitCode: Int32 {
        case pass = 0
        case violated = 1
        case inconclusive = 2
        case invalidContract = 3
    }

    /// `violated` が 1 件でもあれば `unclear` の有無に関わらず `.violated`（1）。
    /// 次に `unclear` があれば `.inconclusive`（2）。どちらも無ければ `.pass`（0）—
    /// `verdicts` が空（採点対象 0 件）の場合も vacuous pass として 0 になる。
    static func exitCode(for verdicts: [ConformanceVerdict]) -> ExitCode {
        if verdicts.contains(where: { $0.verdict == .violated }) { return .violated }
        if verdicts.contains(where: { $0.verdict == .unclear }) { return .inconclusive }
        return .pass
    }

    /// 注釈 ID（`A<Int>`）昇順の安定ソート。文字列辞書順だと "A10" が "A2" より前に来てしまうため、
    /// 数値接尾辞を比較する。数値化できない ID（想定外の採番方式）は数値 ID より後ろへ回し、
    /// 同格同士は文字列順で安定させる。
    static func sortedAscending(_ verdicts: [ConformanceVerdict]) -> [ConformanceVerdict] {
        verdicts.sorted { annotationIDPrecedes($0.annotationID, $1.annotationID) }
    }

    /// `sortedAscending` と同じ規則で注釈 ID そのもの（`roundHistory.residualIDs` 等）を整列する。
    static func sortedAnnotationIDs(_ annotationIDs: [String]) -> [String] {
        annotationIDs.sorted(by: annotationIDPrecedes)
    }

    private static func annotationIDPrecedes(_ lhs: String, _ rhs: String) -> Bool {
        let l = numericSuffix(lhs)
        let r = numericSuffix(rhs)
        if let l, let r, l != r { return l < r }
        if l != nil, r == nil { return true }
        if l == nil, r != nil { return false }
        return lhs < rhs
    }

    /// `"A12"` → `12`。`"A"` 接頭辞 + 整数の形でなければ nil。
    private static func numericSuffix(_ annotationID: String) -> Int? {
        guard annotationID.first == "A" else { return nil }
        return Int(annotationID.dropFirst())
    }

    /// 採点済み verdict のうち `unclear` が占める割合（0..1）。`verdicts` が空なら 0。
    static func unclearRate(_ verdicts: [ConformanceVerdict]) -> Double {
        guard !verdicts.isEmpty else { return 0 }
        let unclearCount = verdicts.filter { $0.verdict == .unclear }.count
        return Double(unclearCount) / Double(verdicts.count)
    }

    static func summary(_ verdicts: [ConformanceVerdict]) -> SummaryPayload {
        SummaryPayload(
            satisfied: verdicts.filter { $0.verdict == .satisfied }.count,
            violated: verdicts.filter { $0.verdict == .violated }.count,
            unclear: verdicts.filter { $0.verdict == .unclear }.count
        )
    }

    /// alignment + verdicts から stdout に書き出す最終ペイロードを組み立てる。
    /// `verdicts` は ID 昇順へ整列してから `unclearRate` / `summary` を導出するため、
    /// 出力される配列・件数・比率は常に相互に整合する。
    static func buildResult(alignment: AlignmentResult, verdicts: [ConformanceVerdict]) -> ResultPayload {
        let sorted = sortedAscending(verdicts)
        return ResultPayload(
            contractVersion: version,
            alignment: AlignmentPayload(
                scale: alignment.scale,
                confidence: alignment.confidence,
                offset: OffsetPayload(x: Double(alignment.offset.x), y: Double(alignment.offset.y))
            ),
            unclearRate: unclearRate(sorted),
            verdicts: sorted,
            summary: summary(sorted)
        )
    }
}

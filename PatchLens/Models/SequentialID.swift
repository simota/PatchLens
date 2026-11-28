import Foundation

/// 「接頭辞 1 文字 + 整数」の ID（A1 / Z2 / R3 / D4 / C5 / M6 と差分候補の D1 …）の解析と採番（docs/spec/07）。
///
/// 規則はここだけに置く。注釈（A）は削除済み番号を再利用しない単調増加カウンタ
/// （`ProjectDocument.annotationSeq`）で採番し、それ以外は既存最大番号 + 1 で採番する（削除済み番号の再利用を許す）。
enum SequentialID {
    /// `id` が `prefix` で始まるとき、残りを `Int(_:)` の規則で整数として読む（`"A12"` → 12）。
    /// 接頭辞が違う・整数として読めない場合は nil。正負の判定は呼び出し側が行う。
    static func number(of id: String, prefix: Character) -> Int? {
        guard id.first == prefix else { return nil }
        return Int(id.dropFirst())
    }

    /// 既存の正の番号の最大 + 1。数値でない・0 以下の既存 ID は無視する。
    /// 最大番号が Int.max の外部データでは増分できないため、存在しない最小の正整数へ退避する。
    static func nextReusable<S: Sequence>(prefix: Character, existing ids: S) -> String where S.Element == String {
        let numbers = Set(ids.compactMap { id -> Int? in
            guard let number = number(of: id, prefix: prefix), number > 0 else { return nil }
            return number
        })
        let maximum = numbers.max() ?? 0
        if maximum < Int.max { return "\(prefix)\(maximum + 1)" }
        var candidate = 1
        while numbers.contains(candidate) { candidate += 1 }
        return "\(prefix)\(candidate)"
    }
}

extension ProjectDocument {
    /// 注釈 ID をまだ発行できるか。Int.max は最後の有効番号として保持し、それ以降は発行しない。
    var canIssueAnnotationID: Bool { annotationSeq >= 0 && annotationSeq < Int.max }

    /// 次の注釈 ID（`A` + 単調増加カウンタ）を発行してカウンタを進める。発行できなければ何も変えず nil。
    mutating func issueAnnotationID() -> String? {
        guard canIssueAnnotationID else { return nil }
        annotationSeq += 1
        return "A\(annotationSeq)"
    }
}

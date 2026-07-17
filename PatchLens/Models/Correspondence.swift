import Foundation

/// 画像をまたぐ「基準→対象」の食い違い種別（docs/spec/17）。
enum ParityKind: String, Codable, CaseIterable {
    case missing      // 対象に無い（基準にはある）→ 追加せよ
    case mismatch     // 対象が基準と違う → 一致させよ
    case extra        // 対象に余計にある（基準に無い）→ 取り除け
    case shouldMatch  // 差異は明示しないが揃えたい → 揃えよ

    /// 画像バッジ / Markdown 用の短いラベル（色に依存せず文字で種別を示す）。
    var label: String {
        switch self {
        case .missing:     return "MISSING"
        case .mismatch:    return "MISMATCH"
        case .extra:       return "EXTRA"
        case .shouldMatch: return "MATCH"
        }
    }

    /// LLM が一意に解釈できる短いアクション動詞（ADD / ALIGN / REMOVE / MATCH）。
    /// `Correspondence.actionVerb` と manifest.json の glossary が同じ値を参照する単一の定義元。
    var actionVerbRawValue: String {
        switch self {
        case .missing:     return "ADD"
        case .mismatch:    return "ALIGN"
        case .extra:       return "REMOVE"
        case .shouldMatch: return "MATCH"
        }
    }
}

/// モード横断の画像参照（docs/spec/17）。
/// single = role(source) / beforeAfter = role(before|after) / variants = variant(variantKey)。
struct ImageRef: Codable, Equatable {
    enum Kind: String, Codable {
        case role
        case variant
    }
    var kind: Kind
    var value: String

    /// 出力表示用の短い参照名（"variant=web" / "role=before"）。
    /// variant は内部キー（v1/v2…）を含むため、ユーザー向け表示には `label(variantLabels:)` を使う。
    var display: String { "\(kind.rawValue)=\(value)" }

    /// ユーザー向け表示ラベル。variant はラベルマップでキー→ラベルへ解決し（未登録はキーにフォールバック）、
    /// role は値を Capitalized で返す。パネル見出し・"Applies to:" と一貫して、ユーザー設定の
    /// variant ラベルを使う（docs/spec/17）。
    func label(variantLabels: [String: String]) -> String {
        switch kind {
        case .variant: return variantLabels[value] ?? value
        case .role:    return value.capitalized
        }
    }
}

/// Correspondence の片端（基準 or 対象）。`imageRef` が指す画像の Image Coordinate で `rect` を持つ。
struct CorrespondenceEndpoint: Codable, Equatable {
    var imageRef: ImageRef
    var rect: RectValue
}

/// 画像をまたぐ「基準(reference)→対象(target)」の対応と食い違い（docs/spec/17）。
/// 画像には焼き込まず annotations.json / instructions.md に展開する（single source of truth）。
/// Relation（同一画像内・注釈間）の画像跨ぎ・差異版で、別レイヤー `ProjectDocument.correspondences` に持つ。
struct Correspondence: Codable, Identifiable, Equatable {
    var id: String                       // "C1", "C2"…（A/Z/R/M/D と衝突しない C プレフィックス）
    var reference: CorrespondenceEndpoint // 基準（こっちのこの部分）
    var target: CorrespondenceEndpoint    // 対象（こっちでは）
    var parity: ParityKind
    var instruction: String
    var priority: AnnotationPriority

    init(
        id: String,
        reference: CorrespondenceEndpoint,
        target: CorrespondenceEndpoint,
        parity: ParityKind,
        instruction: String,
        priority: AnnotationPriority = .medium
    ) {
        self.id = id
        self.reference = reference
        self.target = target
        self.parity = parity
        self.instruction = instruction
        self.priority = priority
    }
}

extension Correspondence {
    /// LLM が一意に解釈できる短いアクション動詞（ADD / ALIGN / REMOVE / MATCH）。
    /// 散文の動詞より一階先に置くアンカー語で、annotated.png / instructions.md の "What:" 行頭に出す。
    var actionVerb: String { parity.actionVerbRawValue }

    /// 命令形の基底文（parity ごとに固定）。自由文 `instruction` は含まない。
    /// 構造化レイアウト（B案）では "What:" 行に動詞 + この文を出し、自由文は "Detail:" 行に分離する。
    /// 内部キーをそのまま埋め込む素の版。表示・エクスポートには `baseSentence(variantLabels:)` を使い、
    /// variant をユーザー設定ラベルへ解決する。
    var baseSentence: String { baseSentence(variantLabels: [:]) }

    /// variant をラベルへ解決した基底文。`variantLabels` で variant キーを表示ラベルへ変換する。
    func baseSentence(variantLabels: [String: String]) -> String {
        let ref = reference.imageRef.label(variantLabels: variantLabels)
        let tgt = target.imageRef.label(variantLabels: variantLabels)
        switch parity {
        case .missing:
            return "Add to \(tgt) the element present in \(ref) — it is missing."
        case .mismatch:
            return "Make \(tgt) match \(ref) — they currently differ."
        case .extra:
            return "Remove from \(tgt) the element not present in \(ref)."
        case .shouldMatch:
            return "Align \(tgt) with \(ref)."
        }
    }

    /// 自由文 `instruction` の正規化値（前後空白除去）。空なら nil。
    /// 構造化レイアウトでは "Detail:" 行として独立表示し、基底文との連結を避ける。
    var detail: String? {
        let trimmed = instruction.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    /// 後方互換用の連結表現（旧 instructions.md / Inspector プレビュー）。
    /// 構造化レイアウト導入後は呼び出し側で `actionVerb` / `baseSentence` / `detail` を優先する。
    var humanInstruction: String { humanInstruction(variantLabels: [:]) }

    /// variant をラベルへ解決した連結表現。Inspector プレビューなどユーザー向け表示で使う。
    func humanInstruction(variantLabels: [String: String]) -> String {
        guard let detail else { return baseSentence(variantLabels: variantLabels) }
        return "\(baseSentence(variantLabels: variantLabels)) \(detail)"
    }
}

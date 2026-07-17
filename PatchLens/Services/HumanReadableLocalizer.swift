import Foundation

/// 既存モデル（`07_annotation_model.md`）の英語 enum / フィールドを、人間向け出力
/// （`human_summary.md` / `human_annotated.png`、docs/spec/18）で使う日本語ラベルへ変換する純粋関数集。
///
/// 設計方針:
/// - Foundation のみに依存（描画・I/O を含まない）し、単体テスト可能。
/// - 文体ガイド（spec/18 §文体ガイド）の表に忠実：例 `move` → 「移動」, `copy` → 「文言変更」。
/// - 元データが英語のままなら警告は Diagnostics 側に任せ、ここではフォールバックを返す（spec/18 §エラー処理）。
struct HumanReadableLocalizer {

    // MARK: - 注釈見出し（spec/18 §文体ガイド）

    /// 注釈見出し用の短い日本語ラベル（「移動」「文言変更」「保護」など）。
    /// "変更 N: <要約>" の <要約> 部分（spec/18 §文体ガイド）として使う。
    func headlineJa(for annotation: Annotation) -> String {
        let typeLabel = typeLabelJa(annotation.type)
        let trimmed = annotation.instruction.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            return typeLabel
        }
        // 本文の一行目を見出しに転記する（行内改行は除去、長文は呼び出し側で折りたたみ）。
        let firstLine = trimmed
            .split(whereSeparator: { $0.isNewline })
            .first
            .map(String.init) ?? trimmed
        return "\(typeLabel)：\(firstLine)"
    }

    // MARK: - type → 日本語ラベル

    /// 注釈 type の日本語ラベル（spec/18 §文体ガイド表の左列見出しに対応）。
    func typeLabelJa(_ type: AnnotationType) -> String {
        switch type {
        case .move:       return "移動"
        case .resize:     return "サイズ変更"
        case .spacing:    return "余白調整"
        case .copy:       return "文言変更"
        case .style:      return "見た目"
        case .layout:     return "レイアウト"
        case .add:        return "追加"
        case .remove:     return "削除"
        case .replace:    return "置換"
        case .constraint: return "保護"
        case .behavior:   return "振る舞い"
        case .note:       return "メモ"
        }
    }

    // MARK: - mode → 日本語ラベル

    /// プロジェクトモードの日本語ラベル（spec/18 §概要 章のモード行で使う）。
    func modeLabelJa(_ mode: ProjectMode) -> String {
        switch mode {
        case .single:      return "SINGLE"
        case .beforeAfter: return "BEFORE/AFTER"
        case .variants:    return "VARIANTS"
        }
    }

    // MARK: - priority → 日本語ラベル

    /// 注釈優先度の日本語ラベル（spec/18 §変更詳細 章の優先度行で使う）。
    func priorityJa(_ priority: AnnotationPriority) -> String {
        switch priority {
        case .high:   return "高"
        case .medium: return "中"
        case .low:    return "低"
        }
    }

    // MARK: - parity → 日本語ラベル

    /// Correspondence の parity 日本語表記（spec/18 §Correspondence 節）。
    /// 元の英語ラベル（`MISSING` 等）は呼び出し側で併記する想定。
    func parityLabelJa(_ parity: ParityKind) -> String {
        switch parity {
        case .missing:     return "ない"
        case .mismatch:    return "不一致"
        case .extra:       return "余分"
        case .shouldMatch: return "揃える"
        }
    }

    // MARK: - 日本語含有判定

    /// 文字列に日本語文字（ひらがな・カタカナ・CJK 統合漢字、長音符）が含まれるか判定する。
    /// Diagnostics `missing-variant-label-ja` 等の入力検査で使う（spec/18 §LLM Readability Diagnostics）。
    /// 半角英数のみの文字列は false。Foundation のスカラ範囲だけで判定する（外部辞書なし）。
    static func containsJapaneseChars(_ string: String) -> Bool {
        for scalar in string.unicodeScalars {
            let value = scalar.value
            // Hiragana (U+3040–U+309F), Katakana (U+30A0–U+30FF, U+31F0–U+31FF),
            // CJK Unified Ideographs (U+4E00–U+9FFF, ext A U+3400–U+4DBF),
            // 半角カタカナ (U+FF65–U+FF9F)。長音符 U+30FC はカタカナ域に含まれる。
            if (0x3040...0x309F).contains(value)
                || (0x30A0...0x30FF).contains(value)
                || (0x31F0...0x31FF).contains(value)
                || (0x3400...0x4DBF).contains(value)
                || (0x4E00...0x9FFF).contains(value)
                || (0xFF65...0xFF9F).contains(value) {
                return true
            }
        }
        return false
    }

    /// インスタンス経由の呼び出し互換用シム（既存 Diagnostics は `localizer.containsJapaneseChars(...)` を使う）。
    func containsJapaneseChars(_ string: String) -> Bool {
        Self.containsJapaneseChars(string)
    }
}

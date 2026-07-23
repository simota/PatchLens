import Foundation
import CoreGraphics

// MARK: - Human-readable diagnostics (docs/spec/18 §LLM Readability Diagnostics の追加表)
//
// 既存 9 章 Diagnostics 表は不変。`includeHumanReadable=true` のときだけ追加実行される診断を
// 別ファイルで定義することで、LLM 向け既存挙動と完全に分離する。
extension ReadabilityDiagnostics {

    /// 人間向け診断のみを返す。呼び出し側で run(on:) と合成する想定。
    /// 既存呼び出し（1-arg）からは触れないため、`includeHumanReadable=false` 時は既存挙動と完全同一。
    func runHumanReadable(on project: ProjectDocument, config: ExportConfig) -> [Diagnostic] {
        var diagnostics: [Diagnostic] = []
        let localizer = HumanReadableLocalizer()
        let confirmed = project.annotations.filter { $0.status == .confirmed }

        // empty-human-summary (warning): confirmed 注釈も correspondence も 0 件 = human_summary.md 本文がほぼ空。
        // correspondence は instructions.md / human_summary.md に展開される実コンテンツなので空扱いにしない。
        if confirmed.isEmpty && project.correspondences.isEmpty {
            diagnostics.append(Diagnostic(
                severity: .warning,
                code: "empty-human-summary",
                message: "No confirmed annotations — the human-readable summary will be nearly empty.",
                annotationID: nil
            ))
        }

        // missing-variant-label-ja (info, variants のみ): variant.label が空または日本語文字を含まない。
        if project.mode == .variants {
            for asset in project.images {
                guard let variant = asset.variant else { continue }
                let label = variant.label.trimmingCharacters(in: .whitespacesAndNewlines)
                if label.isEmpty || !localizer.containsJapaneseChars(label) {
                    diagnostics.append(Diagnostic(
                        severity: .info,
                        code: "missing-variant-label-ja",
                        message: "variant '\(variant.key)' label is empty or English-only — add a Japanese label for the human-readable panel.",
                        annotationID: nil
                    ))
                }
            }
        }

        // human-png-too-narrow (warning): 吹き出し本文が 2 行に収まらない注釈が 3 件以上（S9 で実装）。
        // 計測は SheetRenderer.calloutOverflowCount に集約。spec/18 §エラー処理「3 件以上」。
        // #TODO(agent): 閾値 3 は spec/18 と一致するが tune in v2 を予定（運用データを見て上げ下げ）。
        let imageSize = humanReadableImageSize(project: project)
        let overflow = SheetRenderer.calloutOverflowCount(
            project: project, config: config, imageSize: imageSize
        )
        if overflow >= 3 {
            diagnostics.append(Diagnostic(
                severity: .warning,
                code: "human-png-too-narrow",
                message: "\(overflow) annotations overflow the 2-line callout in human_annotated.png — split the annotation or raise outputWidth.",
                annotationID: nil
            ))
        }

        // correspondence-parity-label-only-english (info): Correspondence があるが日本語併記運用が無い。
        // 現実装では parity ラベル日本語併記は描画側固定（PNG）/ Markdown 側固定なので、
        // Correspondence が 1 件以上あるときに「日本語併記設定を有効化する」案内を info で出す（spec/18）。
        if !project.correspondences.isEmpty {
            diagnostics.append(Diagnostic(
                severity: .info,
                code: "correspondence-parity-label-only-english",
                message: "Correspondences are present — verify that parity labels (MISSING/MISMATCH/EXTRA/MATCH) include the Japanese reading for review.",
                annotationID: nil
            ))
        }

        return diagnostics
    }

    /// `human-png-too-narrow` 計測用の参照画像寸法。
    /// プロジェクトの images から推測する（実画像が無ければ 0、その場合 overflow 計測は 0 件相当を返す）。
    private func humanReadableImageSize(project: ProjectDocument) -> CGSize {
        if let asset = project.images.first(where: { $0.role == .source }) ?? project.images.first {
            return CGSize(width: max(1, asset.width), height: max(1, asset.height))
        }
        return .zero
    }
}

import Foundation
import CoreGraphics
import AppKit

// MARK: - Instructions column
extension SheetRenderer {
    func estimateInstructionsHeight(confirmed: [Annotation], columnWidth: CGFloat, s: CGFloat) -> CGFloat {
        estimateInstructionsHeight(confirmed: confirmed, columnWidth: columnWidth, includeAppliesTo: false, s: s)
    }

    /// 凡例ブロック（P5）の高さ。`drawLegend` と同じ行数・行高を使う single source。
    /// title(1) + 5 行（High/Medium/Low/Do not change/Move）+ 下マージン。
    func legendBlockHeight(s: CGFloat) -> CGFloat {
        let titleH: CGFloat = 20 * s
        let rowH: CGFloat = 18 * s
        let rows = 5
        let bottomGap: CGFloat = 10 * s
        return titleH + rowH * CGFloat(rows) + bottomGap
    }

    /// variants モードでは includeAppliesTo=true を渡して "Applies to:" 行分の高さを加算する。
    /// showLegend=true のとき凡例ブロック分の高さを加算する（P5）。
    func estimateInstructionsHeight(
        confirmed: [Annotation],
        columnWidth: CGFloat,
        includeAppliesTo: Bool,
        correspondences: [Correspondence] = [],
        variantLabels: [String: String] = [:],
        showLegend: Bool = false,
        s: CGFloat
    ) -> CGFloat {
        let padV: CGFloat = 16 * s
        let headerRowH: CGFloat = 26 * s
        var y: CGFloat = padV + headerRowH
        if showLegend { y += legendBlockHeight(s: s) }
        let textWidth = columnWidth - 40 * s
        let bodyFont = NSFont.systemFont(ofSize: 17 * s)
        let lineH: CGFloat = 23 * s
        let metaH: CGFloat = 16 * s   // meta row (Type / Priority)
        let idRowH: CGFloat = 24 * s
        let appliesToH: CGFloat = 16 * s
        let vSpacing: CGFloat = 12 * s
        for annotation in confirmed {
            y += idRowH
            if annotation.doNotChange {
                y += 17 * s
            }
            let lines = max(1, wrappedLineCount(annotation.instruction, font: bodyFont, maxWidth: textWidth))
            y += CGFloat(lines) * lineH
            // variants モードで variantRects を持つ注釈に "Applies to:" 行を加算する。
            if includeAppliesTo, let vr = annotation.variantRects, !vr.isEmpty {
                y += appliesToH
            }
            let variantLabelMap: [String: String]? = includeAppliesTo ? variantLabels : nil
            y += variantInstructionsHeight(annotation, variantLabelMap: variantLabelMap, maxWidth: textWidth, s: s)
            y += metaH
            // Where: 行（旧 footer per-id 座標行を body に内挿、drawInstructions と同じ算出ロジック）。
            let coordLineCount = annotationCoordLines(annotation, variantLabelMap: variantLabelMap).count
            y += CGFloat(coordLineCount) * 16 * s
            y += vSpacing + 1 * s // vSpacing + divider
        }
        // Correspondence 行（B案 構造化レイアウト, docs/spec/17）:
        //   header(idRowH) + sub-header(18*s) + What lines + Detail lines(opt) + Where×2(16*s) + Priority(metaH)
        for c in correspondences {
            y += idRowH                                  // C{id} + PARITY chip
            y += 18 * s                                  // ref→tgt subheader
            // What: 行（ACTION — baseSentence）。bodyFont で wrap 行数を計上する。
            // 描画と同じく variant をラベル解決した文で行数を見積もる（高さズレ防止）。
            let whatText = "What: \(c.actionVerb) — \(c.baseSentence(variantLabels: variantLabels))"
            let whatLines = max(1, wrappedLineCount(whatText, font: bodyFont, maxWidth: textWidth))
            y += CGFloat(whatLines) * lineH
            // Detail: 行（自由文ありのときのみ）。
            if let detail = c.detail {
                let detailText = "Detail: \(detail)"
                let detailLines = max(1, wrappedLineCount(detailText, font: bodyFont, maxWidth: textWidth))
                y += CGFloat(detailLines) * lineH
            }
            y += 16 * s                                  // Where: reference line
            y += 16 * s                                  // Where: target line
            y += metaH                                   // Priority
            y += vSpacing + 1 * s
        }
        return y + padV
    }

    func drawInstructions(_ context: CGContext, confirmed: [Annotation], card: CGRect, s: CGFloat) {
        drawInstructions(context, confirmed: confirmed, card: card, labels: [:], variantLabelMap: nil,
                         correspondences: [], showLegend: false, s: s)
    }

    /// variants モードの版別指示文（docs/spec/16 Change List: `variantInstructions[key]` > `instruction`）。
    /// instructions.md と同じく、版別 rect を持つ注釈で上書きがある版だけ "- Web: …" の箇条書きにする。
    private func variantInstructionLines(_ a: Annotation, variantLabelMap: [String: String]?) -> [String] {
        guard let lmap = variantLabelMap, let rects = a.variantRects, !rects.isEmpty,
              let vis = a.variantInstructions else { return [] }
        return vis.map { "- \(lmap[$0.variantKey] ?? $0.variantKey): \($0.instruction)" }
    }

    private func variantInstructionFont(s: CGFloat) -> NSFont { .systemFont(ofSize: 15 * s) }
    private func variantInstructionLineHeight(s: CGFloat) -> CGFloat { 20 * s }

    /// 版別指示文の高さ。drawInstructions と同じ行・フォント・折り返し幅で数える。
    private func variantInstructionsHeight(
        _ a: Annotation, variantLabelMap: [String: String]?, maxWidth: CGFloat, s: CGFloat
    ) -> CGFloat {
        let font = variantInstructionFont(s: s)
        return variantInstructionLines(a, variantLabelMap: variantLabelMap).reduce(0) { height, line in
            height + CGFloat(max(1, wrappedLineCount(line, font: font, maxWidth: maxWidth)))
                * variantInstructionLineHeight(s: s)
        }
    }

    /// Annotation 1 件の座標を Change Instructions カード内 "Where:" 行として返す。
    /// 旧 dark footer の per-id 座標行を body に内挿することで、annotated.png 単独でも
    /// LLM が rect を解決できる（前回 kaizen の Correspondence "Where:" と一貫）。
    /// 返り値: 0 行 = 座標なし、1+ 行 = 1 件目に "Where: " プレフィックス、2 件目以降は同列インデント。
    private func annotationCoordLines(_ a: Annotation, variantLabelMap: [String: String]?) -> [String] {
        let indent = String(repeating: " ", count: "Where: ".count)
        // 座標は切り捨てではなく四捨五入でピクセル整数化する。x/y/w/h ラベル付きで出力し、
        // LLM が裸タプル（x,y,w,h か x,y,x2,y2 か）を誤読しないようにする（MarkdownRenderer と一貫）。
        func fmt(_ r: RectValue) -> String {
            "x=\(Int(r.x.rounded())), y=\(Int(r.y.rounded())), w=\(Int(r.width.rounded())), h=\(Int(r.height.rounded()))"
        }
        // variants モード: 各 variant rect を 1 行ずつ。
        if let lmap = variantLabelMap, let vrs = a.variantRects, !vrs.isEmpty {
            return vrs.enumerated().map { idx, vr in
                let prefix = idx == 0 ? "Where: " : indent
                let label = lmap[vr.variantKey] ?? vr.variantKey
                return "\(prefix)\(label) @ \(fmt(vr.rect))"
            }
        }
        // beforeAfter モード: before / after を 1 行ずつ（片方のみあればその 1 行）。
        if a.beforeRect != nil || a.afterRect != nil {
            var lines: [String] = []
            if let r = a.beforeRect { lines.append("before @ \(fmt(r))") }
            if let r = a.afterRect  { lines.append("after @ \(fmt(r))") }
            return lines.enumerated().map { idx, body in
                let prefix = idx == 0 ? "Where: " : indent
                return prefix + body
            }
        }
        // single モード: targetRect 1 行。
        if let r = a.targetRect {
            return ["Where: \(fmt(r))"]
        }
        return []
    }

    /// Change Instructions カラムを描画する。
    /// variantLabelMap が non-nil のとき variants モードとして "Applies to:" 行を追加する（docs/spec/16 Change List 出力）。
    /// `labels`: 注釈の内部 ID → 表示ラベル（`A1..An`）。注釈見出しに表示ラベルを使う。
    /// 未登録 ID は内部 ID にフォールバックする。Correspondence の `c.id`（"C1"）は対象外。
    func drawInstructions(
        _ context: CGContext,
        confirmed: [Annotation],
        card: CGRect,
        labels: [Annotation.ID: String],
        variantLabelMap: [String: String]?,
        correspondences: [Correspondence] = [],
        showLegend: Bool = false,
        s: CGFloat
    ) {
        drawCard(context, rect: card, s: s)
        let padH: CGFloat = 20 * s
        let padV: CGFloat = 16 * s
        var y = card.minY + padV
        let x = card.minX + padH
        let textWidth = card.width - padH * 2

        drawText("Change Instructions", at: CGPoint(x: x, y: y),
                 font: .systemFont(ofSize: 15 * s, weight: .semibold), hex: 0x0F172A)
        y += 26 * s

        // P5: 凡例ブロック（色サンプル + ラベル）。配色は BadgeStyle と一致（不変）。色のみに依存しない。
        if showLegend {
            drawLegend(context, origin: CGPoint(x: x, y: y), s: s)
            y += legendBlockHeight(s: s)
        }

        for annotation in confirmed {
            let badgeFill = BadgeStyle.fillColor(for: annotation)
            drawText(labels[annotation.id] ?? annotation.id, at: CGPoint(x: x, y: y),
                     font: monoFont(ofSize: 19 * s, weight: .bold), cgColor: badgeFill)
            y += 24 * s

            if annotation.doNotChange {
                drawText("\u{2691} DO NOT CHANGE", at: CGPoint(x: x, y: y),
                         font: .systemFont(ofSize: 13 * s, weight: .semibold),
                         cgColor: BadgeStyle.color(0x7C3AED))
                y += 17 * s
            }

            let bodyFont = NSFont.systemFont(ofSize: 17 * s)
            let lineH: CGFloat = 23 * s
            let lines = max(1, wrappedLineCount(annotation.instruction, font: bodyFont, maxWidth: textWidth))
            drawText(annotation.instruction, at: CGPoint(x: x, y: y),
                     font: bodyFont, hex: 0x0F172A, maxWidth: textWidth)
            y += CGFloat(lines) * lineH

            // variants モード: "Applies to: Web, App" 行を追加する（docs/spec/16 Change List 出力）。
            if let lmap = variantLabelMap, let variantRects = annotation.variantRects, !variantRects.isEmpty {
                let appliesLabels = variantRects
                    .map { lmap[$0.variantKey] ?? $0.variantKey }
                    .joined(separator: ", ")
                let appliesFont = NSFont.systemFont(ofSize: 13 * s, weight: .medium)
                drawText("Applies to: \(appliesLabels)", at: CGPoint(x: x, y: y),
                         font: appliesFont, hex: 0x6366F1, maxWidth: textWidth)
                y += 16 * s
            }

            let variantFont = variantInstructionFont(s: s)
            for line in variantInstructionLines(annotation, variantLabelMap: variantLabelMap) {
                drawText(line, at: CGPoint(x: x, y: y), font: variantFont, hex: 0x0F172A, maxWidth: textWidth)
                y += CGFloat(max(1, wrappedLineCount(line, font: variantFont, maxWidth: textWidth)))
                    * variantInstructionLineHeight(s: s)
            }

            let meta = "Type: \(annotation.type.rawValue.capitalized)  Priority: \(annotation.priority.rawValue.capitalized)"
            drawText(meta, at: CGPoint(x: x, y: y),
                     font: .systemFont(ofSize: 13.5 * s), hex: 0x475569)
            y += 16 * s

            // Where: 各注釈の座標を body に内挿（旧 dark footer の per-id 座標行を本カードに移譲）。
            // mode-aware: variants は per-variant 行、BA は before/after 行、single は targetRect 1 行。
            // y 送りは固定 16*s の 1 行契約なので、長いラベルでも折り返さず … で切り詰める
            // （折り返すと次の行に重なる）。
            let coordFont = monoFont(ofSize: 13 * s)
            for coordLine in annotationCoordLines(annotation, variantLabelMap: variantLabelMap) {
                drawText(truncateToMaxLines(coordLine, font: coordFont, maxWidth: textWidth, maxLines: 1),
                         at: CGPoint(x: x, y: y),
                         font: coordFont, hex: 0x475569, maxWidth: textWidth)
                y += 16 * s
            }

            y += 12 * s
            stroke(context, from: CGPoint(x: x, y: y), to: CGPoint(x: card.maxX - padH, y: y), hex: 0xE2E8F0, width: 1 * s)
            y += 1 * s
        }

        // Correspondence（画像跨ぎの基準→対象・差異指示, docs/spec/17）。
        // 構造化レイアウト（B案 ラベル付きプロセ）:
        //   1) Header  : "C1" (amber bold) + PARITY chip (amber semibold)
        //   2) Sub     : "variant=target ← variant=reference" (subdued mono)
        //   3) What    : "What: <ACTION> — <baseSentence>"
        //   4) Detail  : "Detail: <free-text>"（自由文があるときのみ）
        //   5) Where×2 : "Where: <ref> @ x,y,w,h" / "       <tgt> @ x,y,w,h"
        //   6) Priority: "Priority: <Level>"
        // 散文中に動詞を埋めず ACTION アンカー語を先出しすることで LLM の誤読率を下げる。
        let amber = BadgeStyle.color(0xD97706)
        for c in correspondences {
            // 1) C{id} (amber mono bold) + PARITY chip を同じ行に並べる。
            let idFont = monoFont(ofSize: 19 * s, weight: .bold)
            drawText(c.id, at: CGPoint(x: x, y: y), font: idFont, cgColor: amber)
            let idWidth = measure(c.id, font: idFont).width
            drawText(c.parity.label,
                     at: CGPoint(x: x + idWidth + 12 * s, y: y + 4 * s),
                     font: .systemFont(ofSize: 13 * s, weight: .bold), cgColor: amber)
            y += 24 * s

            // 2) ref→tgt subheader（subdued, mono）。variant は内部キーでなくユーザー設定ラベルへ
            //    解決して表示する（パネル見出し・"Applies to:" と一貫、MarkdownRenderer と同じ）。
            let labelMap = variantLabelMap ?? [:]
            let refDisplay = c.reference.imageRef.label(variantLabels: labelMap)
            let tgtDisplay = c.target.imageRef.label(variantLabels: labelMap)
            drawText("\(tgtDisplay) \u{2190} \(refDisplay)",
                     at: CGPoint(x: x, y: y),
                     font: monoFont(ofSize: 13 * s), hex: 0x6B7280)
            y += 18 * s

            // 3) What: ACTION — baseSentence
            let bodyFont = NSFont.systemFont(ofSize: 17 * s)
            let lineH: CGFloat = 23 * s
            let whatText = "What: \(c.actionVerb) — \(c.baseSentence(variantLabels: labelMap))"
            let whatLines = max(1, wrappedLineCount(whatText, font: bodyFont, maxWidth: textWidth))
            drawText(whatText, at: CGPoint(x: x, y: y), font: bodyFont, hex: 0x0F172A, maxWidth: textWidth)
            y += CGFloat(whatLines) * lineH

            // 4) Detail: 自由文（あれば）。基底文との連結を避け、ユーザー差別化情報を独立化する。
            if let detail = c.detail {
                let detailText = "Detail: \(detail)"
                let detailLines = max(1, wrappedLineCount(detailText, font: bodyFont, maxWidth: textWidth))
                drawText(detailText, at: CGPoint(x: x, y: y), font: bodyFont, hex: 0x0F172A, maxWidth: textWidth)
                y += CGFloat(detailLines) * lineH
            }

            // 5) Where: 基準 / 対象座標を 2 行で表示。annotated.png 単独で座標解決できるようにする
            //    （フッターの per-id 座標行は confirmed annotation 用で Correspondence をカバーしない）。
            let refR = c.reference.rect
            let tgtR = c.target.rect
            let coordFont = monoFont(ofSize: 13 * s)
            // 座標は切り捨てではなく四捨五入でピクセル整数化する。x/y/w/h ラベル付き（MarkdownRenderer と一貫）。
            let refCoords = "Where: \(refDisplay) @ x=\(Int(refR.x.rounded())), y=\(Int(refR.y.rounded())), w=\(Int(refR.width.rounded())), h=\(Int(refR.height.rounded()))"
            let tgtIndent = String(repeating: " ", count: "Where: ".count)
            let tgtCoords = "\(tgtIndent)\(tgtDisplay) @ x=\(Int(tgtR.x.rounded())), y=\(Int(tgtR.y.rounded())), w=\(Int(tgtR.width.rounded())), h=\(Int(tgtR.height.rounded()))"
            // y 送りは固定 16*s の 1 行契約なので、長い variant ラベルでも折り返さず … で切り詰める。
            drawText(truncateToMaxLines(refCoords, font: coordFont, maxWidth: textWidth, maxLines: 1),
                     at: CGPoint(x: x, y: y), font: coordFont, hex: 0x475569, maxWidth: textWidth)
            y += 16 * s
            drawText(truncateToMaxLines(tgtCoords, font: coordFont, maxWidth: textWidth, maxLines: 1),
                     at: CGPoint(x: x, y: y), font: coordFont, hex: 0x475569, maxWidth: textWidth)
            y += 16 * s

            // 6) Priority
            let meta = "Priority: \(c.priority.rawValue.capitalized)"
            drawText(meta, at: CGPoint(x: x, y: y),
                     font: .systemFont(ofSize: 13.5 * s), hex: 0x475569)
            y += 16 * s

            y += 12 * s
            stroke(context, from: CGPoint(x: x, y: y), to: CGPoint(x: card.maxX - padH, y: y), hex: 0xE2E8F0, width: 1 * s)
            y += 1 * s
        }
    }

    /// P5: LLM 画像の凡例ブロックを描く。色サンプル（■/→）+ 英語ラベルを併記し、色のみで意味を伝えない。
    /// 配色は BadgeStyle と一致（high=橙 / medium=青 / low=灰 / constraint=紫）で変更しない。
    /// origin は最初の行の左上（top-left 座標）。高さは `legendBlockHeight` と一致させる。
    func drawLegend(_ context: CGContext, origin: CGPoint, s: CGFloat) {
        let titleH: CGFloat = 20 * s
        let rowH: CGFloat = 18 * s
        let labelFont = NSFont.systemFont(ofSize: 12.5 * s)
        let swatch: CGFloat = 11 * s

        var y = origin.y
        let x = origin.x
        drawText("Legend", at: CGPoint(x: x, y: y),
                 font: .systemFont(ofSize: 13 * s, weight: .semibold), hex: 0x475569)
        y += titleH

        // (sample, label, color)。Move は矢印グリフで表す。
        let colorRows: [(label: String, hex: UInt32)] = [
            ("High",          0xEA580C),
            ("Medium",        0x2563EB),
            ("Low",           0x6B7280),
            ("Do not change", 0x7C3AED)
        ]
        for row in colorRows {
            let swatchRect = CGRect(x: x, y: y + (rowH - swatch) / 2, width: swatch, height: swatch)
            context.saveGState()
            context.setFillColor(BadgeStyle.color(row.hex))
            context.fill(swatchRect)
            context.restoreGState()
            drawText(row.label, at: CGPoint(x: x + swatch + 8 * s, y: y),
                     font: labelFont, hex: 0x334155)
            y += rowH
        }
        // Move 行は矢印グリフ（色は中立グレー）。
        drawText("\u{2192} Move", at: CGPoint(x: x, y: y),
                 font: labelFont, hex: 0x334155)
        y += rowH
    }
}

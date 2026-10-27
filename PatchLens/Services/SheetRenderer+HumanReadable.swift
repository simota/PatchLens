import Foundation
import CoreGraphics
import AppKit

// MARK: - Human-readable variant (docs/spec/18)
//
// `human_annotated.png` の専用ルーチン。SwiftUI ビューのスナップショットではなく、ExportRenderer の
// 専用ルーチンとして実装する（spec/18 §実装メモ）。Layout Engine の数値（margin / gutter 等）と
// `CoordinateMapper` は既存と共通利用し、人間用テンプレ固有の差分（ラベル日本語化・吹き出し配置・配色）
// だけをここに集約する。

extension SheetRenderer {

    // MARK: - Layout (S4/S5 で共有、S9 の overflow 計測でも使う)

    /// 人間向け PNG レイアウト共通値。S5 本文配置と S9 overflow 計測で同じ値を参照する。
    struct HumanReadableLayout {
        let width: CGFloat
        let s: CGFloat
        let margin: CGFloat
        let headerHeight: CGFloat
        let footerHeight: CGFloat
        let gutter: CGFloat
        let summaryColWidth: CGFloat

        /// 左カラム（スクリーンショット）の幅。spec/18 ASCII レイアウト 0.6 配分（右カラムは概要のみで狭め）。
        var screenshotColWidth: CGFloat {
            let bodyWidth = width - margin * 2
            return bodyWidth - gutter - summaryColWidth
        }

        /// 吹き出し本文の最大幅（spec/18 §注釈描画の差分: 最大 2 行折り返し）。
        var calloutMaxWidth: CGFloat { 220 * s }
        /// 吹き出し本文フォント（spec/18 §配色: 印刷可読性優先で 13pt 級）。
        var calloutFont: NSFont { .systemFont(ofSize: 13 * s, weight: .semibold) }
        /// 吹き出し許容行数（spec/18: 最大 2 行、超過は省略 + Diagnostics 警告）。
        var calloutMaxLines: Int { 2 }
    }

    /// 共通レイアウトを構築する（S4/S5/S9 から呼び出される single source of truth）。
    /// outputWidth の境界テストや overflow 計測（S9）が CGContext を起こさずに値だけ取得できるよう、
    /// 純粋な値計算として独立させる。
    static func makeHumanReadableLayout(outputWidth: Int) -> HumanReadableLayout {
        let width = CGFloat(min(max(1, outputWidth), Self.maximumOutputDimension))
        let s = width / 1200.0
        let margin: CGFloat = 32 * s
        let headerHeight: CGFloat = 72 * s
        let footerHeight: CGFloat = 32 * s
        let gutter: CGFloat = 24 * s
        // 右カラム（概要）は人間用テンプレでは控えめ幅。spec/18 ASCII レイアウトに合わせ 280pt 級。
        let summaryColWidth: CGFloat = max(240 * s, min(320 * s, (width - margin * 2) * 0.28))
        return HumanReadableLayout(
            width: width, s: s,
            margin: margin,
            headerHeight: headerHeight,
            footerHeight: footerHeight,
            gutter: gutter,
            summaryColWidth: summaryColWidth
        )
    }

    // MARK: - Render entry

    /// 人間向け PNG（`human_annotated.png`、docs/spec/18）の合成エントリ。
    /// `SheetRenderer.render` と同じ前処理を ExportRenderer 側で共有し、
    /// 文体・配色・吹き出し配置のみここで切り替える。
    func renderHumanReadable(
        project: ProjectDocument,
        config: ExportConfig,
        screenshot: AnnotatedScreenshot
    ) -> CGImage? {
        guard config.outputWidth > 0, config.outputScale.isFinite else { return nil }
        let logicalWidth = min(config.outputWidth, Self.maximumOutputDimension)
        let layout = Self.makeHumanReadableLayout(outputWidth: logicalWidth)
        let s = layout.s
        let width = layout.width

        // モード解決と本文高さ計測。
        let baCapable = project.mode == .beforeAfter
            && screenshot.beforeImage != nil && screenshot.afterImage != nil
        let variantsCapable = project.mode == .variants && !screenshot.variantImages.isEmpty

        let screenshotHeight = humanReadableScreenshotHeight(
            project: project,
            screenshot: screenshot,
            layout: layout,
            baCapable: baCapable,
            variantsCapable: variantsCapable
        )

        let bodyTop = layout.headerHeight + layout.margin
        let constraintsBandHeight = humanReadableConstraintBandHeight(project: project, layout: layout)
        let summaryHeight = humanReadableSummaryHeight(project: project, layout: layout)
        let bodyHeight = max(screenshotHeight, summaryHeight) + layout.margin
        guard let measuredHeight = Int(exactly:
            (bodyTop + bodyHeight + constraintsBandHeight + layout.footerHeight).rounded(.up)
        ) else { return nil }
        let totalHeight = max(1, measuredHeight)

        // デバイスピクセル密度。<= 0 の値は 1 として扱い、最終ピクセル寸法の長辺
        // （max(pixelW, pixelH)）が 8000px を超えないようクランプする。縦長シートでは
        // totalHeight が width を超えることがあるため、totalHeight 確定後に算出する。
        let device = outputDeviceScale(requested: config.outputScale, width: width, height: CGFloat(totalHeight))

        guard let context = makeFlippedContext(width: logicalWidth, height: totalHeight, device: device) else {
            return nil
        }
        let ns = NSGraphicsContext(cgContext: context, flipped: true)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = ns

        // 背景: 印刷可読性を優先して既存より淡い背景にする。
        fill(context, rect: CGRect(x: 0, y: 0, width: width, height: CGFloat(totalHeight)), hex: 0xFFFFFF)
        drawHumanReadableHeader(
            context, project: project,
            rect: CGRect(x: 0, y: 0, width: width, height: layout.headerHeight),
            s: s
        )

        // 左カラム: スクリーンショット + 吹き出し。
        let screenshotCard = CGRect(
            x: layout.margin, y: bodyTop,
            width: layout.screenshotColWidth, height: screenshotHeight
        )
        if baCapable {
            drawHumanReadableBeforeAfter(
                context, project: project, screenshot: screenshot,
                card: screenshotCard, gutter: 16 * s, s: s
            )
        } else if variantsCapable {
            drawHumanReadableVariants(
                context, project: project, screenshot: screenshot,
                card: screenshotCard, gutter: 16 * s, s: s
            )
        } else {
            drawHumanReadableSingle(
                context, project: project, screenshot: screenshot,
                card: screenshotCard, s: s
            )
        }

        // 右カラム: サマリー（変更件数・優先度・凡例）。
        let summaryCard = CGRect(
            x: layout.margin + layout.screenshotColWidth + layout.gutter,
            y: bodyTop,
            width: layout.summaryColWidth,
            height: max(summaryHeight, screenshotHeight)
        )
        drawHumanReadableSummary(context, project: project, card: summaryCard, s: s)

        // 「変更しない範囲」バンド（constraint があるときのみ、本文の下に全幅で出す）。
        if constraintsBandHeight > 0 {
            let bandRect = CGRect(
                x: 0,
                y: bodyTop + bodyHeight,
                width: width,
                height: constraintsBandHeight
            )
            drawHumanReadableConstraintsBand(context, project: project, rect: bandRect, s: s)
        }

        // フッタ: PatchLens ／ プロジェクト名 ／ 更新日時。
        let footerRect = CGRect(
            x: 0,
            y: CGFloat(totalHeight) - layout.footerHeight,
            width: width,
            height: layout.footerHeight
        )
        drawHumanReadableFooter(context, project: project, rect: footerRect, s: s)

        NSGraphicsContext.restoreGraphicsState()
        return context.makeImage()
    }

    // MARK: - Heights

    fileprivate func humanReadableScreenshotHeight(
        project: ProjectDocument,
        screenshot: AnnotatedScreenshot,
        layout: HumanReadableLayout,
        baCapable: Bool,
        variantsCapable: Bool
    ) -> CGFloat {
        if baCapable {
            let panelGutter: CGFloat = 16 * layout.s
            let panelWidth = (layout.screenshotColWidth - panelGutter) / 2
            let beforeAspect = screenshot.beforeImageSize.height / max(1, screenshot.beforeImageSize.width)
            let afterAspect = screenshot.afterImageSize.height / max(1, screenshot.afterImageSize.width)
            return max(panelWidth * beforeAspect, panelWidth * afterAspect)
        }
        if variantsCapable {
            let panelCount = max(1, screenshot.variantImages.count)
            let panelGutter: CGFloat = 16 * layout.s
            let totalGutters = panelGutter * CGFloat(panelCount - 1)
            let panelWidth = (layout.screenshotColWidth - totalGutters) / CGFloat(panelCount)
            return screenshot.variantImages.reduce(0 as CGFloat) { acc, pair in
                let aspect = CGFloat(pair.image.height) / max(1, CGFloat(pair.image.width))
                return max(acc, panelWidth * aspect)
            }
        }
        if let img = screenshot.image {
            let aspect = CGFloat(img.height) / max(1, CGFloat(img.width))
            return layout.screenshotColWidth * aspect
        }
        if screenshot.imageSize != .zero {
            let aspect = screenshot.imageSize.height / max(1, screenshot.imageSize.width)
            return layout.screenshotColWidth * aspect
        }
        return 320 * layout.s
    }

    fileprivate func humanReadableSummaryHeight(project: ProjectDocument, layout: HumanReadableLayout) -> CGFloat {
        // 概要 + 凡例 + 変更一覧（P2）+ Conformance（あれば）。簡易見積もりで、最低 240 を保証。
        let s = layout.s
        var h: CGFloat = 16 * s   // top padding
        h += 24 * s               // section title
        h += 18 * s * 5           // 5 行の概要
        if !project.correspondences.isEmpty { h += 18 * s }
        h += 16 * s               // gap
        h += 24 * s               // legend title
        h += 18 * s * 5           // 5 行の凡例（優先度 高/中/低 + 変更しない + 移動）
        // 変更一覧（P2）: タイトル + 各変更 2 行（見出し + 本文折返し最大1行想定）。
        // 変更一覧は human_summary.md の「変更詳細」と同じく note を含めない（本文の吹き出しには残す）。
        let changes = project.annotations.filter { $0.status == .confirmed && MarkdownRenderer.isChangeRequest($0) }
        if !changes.isEmpty {
            h += 16 * s           // gap
            h += 24 * s           // 変更一覧 title
            h += 36 * s * CGFloat(changes.count)  // 1 件あたり最大 2 行ぶん
            h += 18 * s           // overflow 注記の余地
        }
        h += 16 * s               // bottom padding
        return max(h, 240 * s)
    }

    fileprivate func humanReadableConstraintBandHeight(project: ProjectDocument, layout: HumanReadableLayout) -> CGFloat {
        let constraints = project.annotations.filter { $0.status == .confirmed && $0.doNotChange }
        guard !constraints.isEmpty else { return 0 }
        let s = layout.s
        let padV: CGFloat = 16 * s
        let titleH: CGFloat = 22 * s
        let lineH: CGFloat = 18 * s
        return padV + titleH + lineH * CGFloat(constraints.count) + padV
    }

    // MARK: - Single mode

    fileprivate func drawHumanReadableSingle(
        _ context: CGContext,
        project: ProjectDocument,
        screenshot: AnnotatedScreenshot,
        card: CGRect,
        s: CGFloat
    ) {
        drawCard(context, rect: card, s: s)
        guard let image = screenshot.image else { return }
        drawHumanReadableImageBody(context, image: image, card: card)

        let scale = card.width / max(1, screenshot.imageSize.width)
        let localizer = HumanReadableLocalizer()
        // 注釈の表示ラベル（配列順 A1..An）。ループ外で1回だけ計算する。
        let labels = project.annotationDisplayLabels
        // P4: パネル単位でバッジ衝突を回避する。
        let tracker = BadgeCollisionTracker()
        for annotation in project.annotations where annotation.status == .confirmed && !annotation.doNotChange {
            let label = labels[annotation.id] ?? annotation.id
            if annotation.type == .move,
               let src = annotation.targetRect,
               let dest = annotation.destinationRect {
                drawHumanReadableMove(
                    context, source: src, dest: dest, delta: annotation.moveDelta,
                    annotation: annotation, label: label, card: card, scale: scale, s: s, tracker: tracker
                )
                continue
            }
            guard let rect = annotation.targetRect ?? annotation.afterRect ?? annotation.beforeRect else { continue }
            let rectInCard = CGRect(
                x: card.minX + rect.x * scale,
                y: card.minY + rect.y * scale,
                width: rect.width * scale,
                height: rect.height * scale
            )
            drawHumanReadableAnnotationRect(context, rect: rectInCard, annotation: annotation, s: s)
            drawHumanReadableSmallBadge(context, id: label,
                                        anchor: CGPoint(x: rectInCard.minX, y: rectInCard.minY),
                                        annotation: annotation, s: s, tracker: tracker)
            // 吹き出し本文（spec/18 §注釈描画の差分: 画像内の注釈付近に直接配置）。
            let headline = Self.humanReadableCalloutText(for: annotation, localizer: localizer)
            drawHumanReadableCallout(context, text: headline,
                                     anchor: CGPoint(x: rectInCard.maxX, y: rectInCard.minY),
                                     card: card, s: s)
        }

        // Constraint 矩形（dashed / 紫）はラベル「変更しない」を併記（spec/18 §Constraint）。
        for annotation in project.annotations where annotation.status == .confirmed && annotation.doNotChange {
            guard let rect = annotation.targetRect else { continue }
            let rectInCard = CGRect(
                x: card.minX + rect.x * scale,
                y: card.minY + rect.y * scale,
                width: rect.width * scale,
                height: rect.height * scale
            )
            drawHumanReadableConstraintRect(context, rect: rectInCard, s: s)
            drawHumanReadableSmallBadge(context, id: "\(labels[annotation.id] ?? annotation.id)（変更しない）",
                                        anchor: CGPoint(x: rectInCard.minX, y: rectInCard.minY),
                                        annotation: annotation, s: s, tracker: tracker)
        }

        // Correspondence: single モードは同一画像上に基準・対象が両方ある。日本語 parity ラベルを併記する。
        for c in project.correspondences {
            let (rc, tc) = drawCorrespondenceOnPanel(
                context, correspondence: c, imageKey: "source",
                card: card, imageSize: screenshot.imageSize, s: s
            )
            if let from = rc, let to = tc, from != to {
                drawCorrespondenceArrow(context, from: from, to: to, s: s)
            }
            drawHumanReadableParityLabel(context, parity: c.parity,
                                         anchor: tc ?? rc,
                                         s: s)
        }
    }

    // MARK: - Before/After mode

    fileprivate func drawHumanReadableBeforeAfter(
        _ context: CGContext,
        project: ProjectDocument,
        screenshot: AnnotatedScreenshot,
        card: CGRect,
        gutter: CGFloat,
        s: CGFloat
    ) {
        let panelWidth = (card.width - gutter) / 2
        let beforeCard = CGRect(x: card.minX, y: card.minY, width: panelWidth, height: card.height)
        let afterCard = CGRect(x: card.minX + panelWidth + gutter, y: card.minY,
                               width: panelWidth, height: card.height)

        drawHumanReadablePanel(
            context, label: "現状", image: screenshot.beforeImage,
            imageSize: screenshot.beforeImageSize, project: project,
            card: beforeCard, side: .before, accentHex: 0x2563EB, s: s
        )
        drawHumanReadablePanel(
            context, label: "目標", image: screenshot.afterImage,
            imageSize: screenshot.afterImageSize, project: project,
            card: afterCard, side: .after, accentHex: 0x22C55E, s: s
        )

        // Correspondence: パネル跨ぎ矢印 + 日本語 parity ラベル。
        let baPanelMap: [(key: String, card: CGRect, imageSize: CGSize)] = [
            (key: "before", card: beforeCard, imageSize: screenshot.beforeImageSize),
            (key: "after",  card: afterCard,  imageSize: screenshot.afterImageSize)
        ]
        for c in project.correspondences {
            var refCenterFinal: CGPoint? = nil
            var tgtCenterFinal: CGPoint? = nil
            for panel in baPanelMap {
                let (rc, tc) = drawCorrespondenceOnPanel(
                    context, correspondence: c, imageKey: panel.key,
                    card: panel.card, imageSize: panel.imageSize, s: s
                )
                if let p = rc { refCenterFinal = p }
                if let p = tc { tgtCenterFinal = p }
            }
            if let from = refCenterFinal, let to = tgtCenterFinal, from != to {
                drawCorrespondenceArrow(context, from: from, to: to, s: s)
            }
            drawHumanReadableParityLabel(context, parity: c.parity,
                                         anchor: tgtCenterFinal ?? refCenterFinal,
                                         s: s)
        }
    }

    // MARK: - Variants mode

    fileprivate func drawHumanReadableVariants(
        _ context: CGContext,
        project: ProjectDocument,
        screenshot: AnnotatedScreenshot,
        card: CGRect,
        gutter: CGFloat,
        s: CGFloat
    ) {
        let panels = screenshot.variantImages
        let panelCount = max(1, panels.count)
        let totalGutters = gutter * CGFloat(panelCount - 1)
        let panelWidth = (card.width - totalGutters) / CGFloat(panelCount)
        // パネルアクセント色: 2 色を交互使用（プラットフォーム間を色とラベル両方で区別）。
        let accentHexes: [UInt32] = [0x6366F1, 0x0891B2, 0xEA580C, 0x22C55E]

        var variantCardMap: [(key: String, card: CGRect, imageSize: CGSize)] = []
        for (idx, pair) in panels.enumerated() {
            let panelX = card.minX + CGFloat(idx) * (panelWidth + gutter)
            let panelCard = CGRect(x: panelX, y: card.minY, width: panelWidth, height: card.height)
            let accentHex = accentHexes[idx % accentHexes.count]
            // パネルラベルは variant.label を尊重（spec/18: 元の variant.label を尊重しつつ、
            // 空または英語のままなら警告を出す）。空のときは key + 「版」を当てる。
            let rawLabel = pair.asset.variant?.label ?? ""
            let trimmed = rawLabel.trimmingCharacters(in: .whitespacesAndNewlines)
            let label = trimmed.isEmpty ? "\(pair.asset.variant?.key ?? pair.asset.id) 版" : rawLabel
            let variantKey = pair.asset.variant?.key ?? pair.asset.id
            drawHumanReadableVariantPanel(
                context,
                label: label,
                variantKey: variantKey,
                image: pair.image,
                imageSize: CGSize(width: pair.image.width, height: pair.image.height),
                project: project,
                card: panelCard,
                accentHex: accentHex,
                s: s
            )
            variantCardMap.append((key: variantKey, card: panelCard,
                                   imageSize: CGSize(width: pair.image.width, height: pair.image.height)))
        }

        for c in project.correspondences {
            var refCenterFinal: CGPoint? = nil
            var tgtCenterFinal: CGPoint? = nil
            for panel in variantCardMap {
                let (rc, tc) = drawCorrespondenceOnPanel(
                    context, correspondence: c, imageKey: panel.key,
                    card: panel.card, imageSize: panel.imageSize, s: s
                )
                if let p = rc { refCenterFinal = p }
                if let p = tc { tgtCenterFinal = p }
            }
            if let from = refCenterFinal, let to = tgtCenterFinal, from != to {
                drawCorrespondenceArrow(context, from: from, to: to, s: s)
            }
            drawHumanReadableParityLabel(context, parity: c.parity,
                                         anchor: tgtCenterFinal ?? refCenterFinal,
                                         s: s)
        }
    }

    fileprivate func drawHumanReadablePanel(
        _ context: CGContext,
        label: String,
        image: CGImage?,
        imageSize: CGSize,
        project: ProjectDocument,
        card: CGRect,
        side: BASide,
        accentHex: UInt32,
        s: CGFloat
    ) {
        drawCard(context, rect: card, s: s)
        guard let image else { return }
        drawHumanReadableImageBody(context, image: image, card: card)

        let scale = card.width / max(1, imageSize.width)
        let localizer = HumanReadableLocalizer()
        // 注釈の表示ラベル（配列順 A1..An）。ループ外で1回だけ計算する。
        let labels = project.annotationDisplayLabels
        // P4: パネル単位でバッジ衝突を回避する。
        let tracker = BadgeCollisionTracker()
        for annotation in project.annotations where annotation.status == .confirmed {
            guard let r = side.rect(annotation) else { continue }
            let label = labels[annotation.id] ?? annotation.id
            let rectInCard = CGRect(
                x: card.minX + r.x * scale,
                y: card.minY + r.y * scale,
                width: r.width * scale,
                height: r.height * scale
            )
            if annotation.doNotChange {
                drawHumanReadableConstraintRect(context, rect: rectInCard, s: s)
                // bounds: card — パネル左端付近のバッジが隣パネル上に描かれないようカード内へ収める。
                drawHumanReadableSmallBadge(context, id: "\(label)（変更しない）",
                                            anchor: CGPoint(x: rectInCard.minX, y: rectInCard.minY),
                                            annotation: annotation, s: s, tracker: tracker, bounds: card)
            } else {
                drawHumanReadableAnnotationRect(context, rect: rectInCard, annotation: annotation, s: s)
                drawHumanReadableSmallBadge(context, id: label,
                                            anchor: CGPoint(x: rectInCard.minX, y: rectInCard.minY),
                                            annotation: annotation, s: s, tracker: tracker, bounds: card)
                if side == .after {
                    let headline = Self.humanReadableCalloutText(for: annotation, localizer: localizer)
                    drawHumanReadableCallout(context, text: headline,
                                             anchor: CGPoint(x: rectInCard.maxX, y: rectInCard.minY),
                                             card: card, s: s)
                }
            }
        }

        drawPanelLabel(context, text: label,
                       origin: CGPoint(x: card.minX + 8 * s, y: card.minY + 8 * s),
                       accentHex: accentHex, s: s)
    }

    fileprivate func drawHumanReadableVariantPanel(
        _ context: CGContext,
        label: String,
        variantKey: String,
        image: CGImage,
        imageSize: CGSize,
        project: ProjectDocument,
        card: CGRect,
        accentHex: UInt32,
        s: CGFloat
    ) {
        drawCard(context, rect: card, s: s)
        drawHumanReadableImageBody(context, image: image, card: card)

        let scale = card.width / max(1, imageSize.width)
        let localizer = HumanReadableLocalizer()
        // 注釈の表示ラベル（配列順 A1..An）。ループ外で1回だけ計算する。
        let labels = project.annotationDisplayLabels
        // P4: パネル単位でバッジ衝突を回避する。
        let tracker = BadgeCollisionTracker()
        for annotation in project.annotations where annotation.status == .confirmed {
            guard let vr = annotation.variantRects?.first(where: { $0.variantKey == variantKey }) else { continue }
            let label = labels[annotation.id] ?? annotation.id
            let r = vr.rect
            let rectInCard = CGRect(
                x: card.minX + r.x * scale,
                y: card.minY + r.y * scale,
                width: r.width * scale,
                height: r.height * scale
            )
            if annotation.doNotChange {
                drawHumanReadableConstraintRect(context, rect: rectInCard, s: s)
                // bounds: card — 2 枚目以降のパネルでバッジが左隣のパネル上に描かれないようカード内へ収める。
                drawHumanReadableSmallBadge(context, id: "\(label)（変更しない）",
                                            anchor: CGPoint(x: rectInCard.minX, y: rectInCard.minY),
                                            annotation: annotation, s: s, tracker: tracker, bounds: card)
            } else {
                drawHumanReadableAnnotationRect(context, rect: rectInCard, annotation: annotation, s: s)
                drawHumanReadableSmallBadge(context, id: label,
                                            anchor: CGPoint(x: rectInCard.minX, y: rectInCard.minY),
                                            annotation: annotation, s: s, tracker: tracker, bounds: card)
                let headline = Self.humanReadableCalloutText(for: annotation, localizer: localizer)
                drawHumanReadableCallout(context, text: headline,
                                         anchor: CGPoint(x: rectInCard.maxX, y: rectInCard.minY),
                                         card: card, s: s)
            }
        }

        drawPanelLabel(context, text: label,
                       origin: CGPoint(x: card.minX + 8 * s, y: card.minY + 8 * s),
                       accentHex: accentHex, s: s)
    }

    // MARK: - Callout / marker helpers (human-readable variant)

    /// 吹き出し本文（type ラベル：本文）を組み立てる。
    /// 描画と overflow 計測（`calloutOverflowCount`）で同一文字列を使うため static 共有する。
    static func humanReadableCalloutText(for annotation: Annotation, localizer: HumanReadableLocalizer) -> String {
        "\(localizer.typeLabelJa(annotation.type))：\(annotation.instruction)"
    }

    // MARK: - Annotation rendering primitives (human-readable variant)

    /// Image を flip した context 内でカードに正立描画する共通処理。
    /// card 高はパネル間の最大値で決まるため、カード全面に引き伸ばすとアスペクト比が異なる
    /// パネルで注釈 y がピクセルとずれる。幅基準の等倍スケール矩形（上端揃え）に限定して描く。
    fileprivate func drawHumanReadableImageBody(_ context: CGContext, image: CGImage, card: CGRect) {
        let drawH = card.width * CGFloat(image.height) / max(1, CGFloat(image.width))
        context.saveGState()
        context.translateBy(x: card.minX, y: card.minY + drawH)
        context.scaleBy(x: 1, y: -1)
        context.draw(image, in: CGRect(x: 0, y: 0, width: card.width, height: drawH))
        context.restoreGState()
    }

    /// 変更注釈の矩形（既存より塗り薄め + 細枠）。色のみで意味を伝えず吹き出し本文を主役にする（spec/18 §配色）。
    fileprivate func drawHumanReadableAnnotationRect(
        _ context: CGContext,
        rect: CGRect,
        annotation: Annotation,
        s: CGFloat
    ) {
        let fill = BadgeStyle.fillColor(for: annotation)
        context.saveGState()
        context.setFillColor(fill.copy(alpha: 0.10) ?? fill)
        context.fill(rect)
        context.setStrokeColor(fill)
        context.setLineWidth(2.5 * s)
        context.stroke(rect)
        context.restoreGState()
    }

    /// constraint 矩形（hatched 風破線 + 紫）。spec/18 §Constraint: ラベルは「変更しない」。
    fileprivate func drawHumanReadableConstraintRect(_ context: CGContext, rect: CGRect, s: CGFloat) {
        let purple = BadgeStyle.color(0x7C3AED)
        context.saveGState()
        context.setFillColor(BadgeStyle.color(0x7C3AED, alpha: 0.08))
        context.fill(rect)
        context.setStrokeColor(purple)
        context.setLineWidth(2.5 * s)
        context.setLineDash(phase: 0, lengths: [6 * s, 5 * s])
        context.stroke(rect)
        context.restoreGState()
    }

    /// 既存 drawBadge の 0.7× 縮小版（spec/18 §ID バッジ: 小さめ・控えめ）。サイズを抑えて本文を主役にし、ID の背景は不透明にして可読性を保つ。
    /// `bounds` はバッジを収めるパネル/カード矩形。beforeAfter の AFTER パネルや variants の
    /// 2 枚目以降ではパネル左端を基準にはみ出し判定しないと、隣のパネルにバッジが描かれてしまう。
    fileprivate func drawHumanReadableSmallBadge(
        _ context: CGContext,
        id: String,
        anchor: CGPoint,
        annotation: Annotation,
        s: CGFloat,
        tracker: BadgeCollisionTracker? = nil,
        bounds: CGRect? = nil
    ) {
        let scaleFactor: CGFloat = 0.7
        let font = monoFont(ofSize: 18 * s * scaleFactor, weight: .bold)
        let textSize = measure(id, font: font)
        let paddingH: CGFloat = 9 * s * scaleFactor
        let paddingV: CGFloat = 6 * s * scaleFactor
        let w = max(38 * s * scaleFactor, textSize.width + paddingH * 2)
        let h = max(30 * s * scaleFactor, textSize.height + paddingV * 2)
        let cornerR: CGFloat = 8 * s * scaleFactor
        let minX = bounds?.minX ?? 0
        let minY = bounds?.minY ?? 0
        var origin = CGPoint(x: anchor.x - 4 * s - w, y: anchor.y - 4 * s - h)
        if origin.x < minX || origin.y < minY {
            origin = CGPoint(x: anchor.x + 4 * s, y: anchor.y - 4 * s - h)
            if origin.y < minY { origin.y = anchor.y + 4 * s }
        }
        if let bounds {
            origin.x = min(max(origin.x, bounds.minX), bounds.maxX - w)
        }
        var badgeRect = CGRect(origin: origin, size: CGSize(width: w, height: h))
        if let tracker {
            // P4: 同一描画パス内で確定したバッジと交差しないよう下方向へずらす。
            badgeRect = BadgeLayout.resolvedBadgeOrigin(
                desired: badgeRect, placed: &tracker.placed, step: h + 3 * s
            )
        }
        let path = CGPath(roundedRect: badgeRect, cornerWidth: cornerR, cornerHeight: cornerR, transform: nil)

        context.saveGState()
        context.addPath(path)
        // 画像の色に左右されず ID を読めるよう、バッジの塗りは不透明にする。
        context.setFillColor(BadgeStyle.fillColor(for: annotation))
        context.fillPath()
        context.restoreGState()

        context.saveGState()
        context.addPath(path)
        context.setStrokeColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        context.setLineWidth(1.8 * s)
        context.strokePath()
        context.restoreGState()

        drawText(id,
                 at: CGPoint(x: badgeRect.minX + (w - textSize.width) / 2,
                             y: badgeRect.minY + (h - textSize.height) / 2),
                 font: font, hex: BadgeStyle.textHex(on: BadgeStyle.fillColor(for: annotation)))
    }

    /// 注釈本文の吹き出し（spec/18 §注釈描画の差分: 細い実線引き出し、最大 2 行折返し、超過は …）。
    fileprivate func drawHumanReadableCallout(
        _ context: CGContext,
        text: String,
        anchor: CGPoint,
        card: CGRect,
        s: CGFloat
    ) {
        let layout = HumanReadableLayout(
            width: 0, s: s, margin: 0, headerHeight: 0, footerHeight: 0, gutter: 0, summaryColWidth: 0
        )
        let font = layout.calloutFont
        let maxWidth = layout.calloutMaxWidth
        let maxLines = layout.calloutMaxLines

        // 改行を空白に正規化し、超過分は … で省略する。
        let normalized = text.replacingOccurrences(of: "\n", with: " ")
        let display = truncateToMaxLines(normalized, font: font, maxWidth: maxWidth, maxLines: maxLines)
        let bounding = (display as NSString).boundingRect(
            with: CGSize(width: maxWidth, height: .greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading],
            attributes: [.font: font]
        )
        let textW = min(maxWidth, ceil(bounding.width))
        let textH = ceil(bounding.height)
        let padH: CGFloat = 8 * s
        let padV: CGFloat = 6 * s
        let chipW = textW + padH * 2
        let chipH = textH + padV * 2

        // カード内に収まる位置に補正。右にはみ出すなら左へ、下にはみ出すなら上へ。
        var origin = CGPoint(x: anchor.x + 12 * s, y: anchor.y)
        if origin.x + chipW > card.maxX - 4 * s {
            origin.x = max(card.minX + 4 * s, anchor.x - chipW - 12 * s)
        }
        if origin.y + chipH > card.maxY - 4 * s {
            origin.y = max(card.minY + 4 * s, anchor.y - chipH)
        }
        let chip = CGRect(origin: origin, size: CGSize(width: chipW, height: chipH))

        // 引き出し線（細い実線、spec/18 §注釈描画の差分）。
        context.saveGState()
        context.setStrokeColor(BadgeStyle.color(0x334155, alpha: 0.9))
        context.setLineWidth(1.2 * s)
        context.move(to: anchor)
        context.addLine(to: CGPoint(x: chip.minX, y: chip.midY))
        context.strokePath()
        context.restoreGState()

        // 白地チップ（影は印刷可読性のため弱め）。
        let path = CGPath(roundedRect: chip, cornerWidth: 6 * s, cornerHeight: 6 * s, transform: nil)
        context.saveGState()
        context.setShadow(offset: CGSize(width: 0, height: -1 * s), blur: 3 * s,
                          color: CGColor(red: 0, green: 0, blue: 0, alpha: 0.15))
        context.addPath(path)
        context.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 0.96))
        context.fillPath()
        context.restoreGState()

        context.saveGState()
        context.addPath(path)
        context.setStrokeColor(BadgeStyle.color(0xCBD5E1))
        context.setLineWidth(1 * s)
        context.strokePath()
        context.restoreGState()

        drawText(display,
                 at: CGPoint(x: chip.minX + padH, y: chip.minY + padV),
                 font: font, hex: 0x0F172A, maxWidth: textW)
    }

    /// 文字列を `maxLines` 行までに切り詰める（超過分は最終行末尾の …）。
    /// 仕様 spec/18: 「最大 2 行で折り返し、超過は省略記号」。
    /// ヘッダタイトルや "Where:" 行など 1 行契約のテキストでも共用するため internal にする。
    func truncateToMaxLines(
        _ text: String,
        font: NSFont,
        maxWidth: CGFloat,
        maxLines: Int
    ) -> String {
        let actual = wrappedLineCount(text, font: font, maxWidth: maxWidth)
        guard actual > maxLines else { return text }
        // 半分に圧縮しつつ末尾を … で締める素朴な切り詰め。詳細は呼び出し側の human_summary.md に委ねる（spec/18）。
        var candidate = text
        while wrappedLineCount(candidate + "…", font: font, maxWidth: maxWidth) > maxLines, !candidate.isEmpty {
            candidate = String(candidate.dropLast())
        }
        return candidate.isEmpty ? "…" : candidate + "…"
    }

    /// Move 注釈（spec/18 §Move 表示: 既存 LLM 版の `A5`（移動元）/ `A5→`（移動先）分割ラベルを踏襲）。
    fileprivate func drawHumanReadableMove(
        _ context: CGContext,
        source: RectValue,
        dest: RectValue,
        delta: MoveDelta?,
        annotation: Annotation,
        label: String,
        card: CGRect,
        scale: CGFloat,
        s: CGFloat,
        tracker: BadgeCollisionTracker? = nil
    ) {
        let color = BadgeStyle.fillColor(for: annotation)
        let srcRect = CGRect(x: card.minX + source.x * scale, y: card.minY + source.y * scale,
                             width: source.width * scale, height: source.height * scale)
        let destRect = CGRect(x: card.minX + dest.x * scale, y: card.minY + dest.y * scale,
                              width: dest.width * scale, height: dest.height * scale)

        context.saveGState()
        context.setFillColor(color.copy(alpha: 0.10) ?? color)
        context.fill(srcRect)
        context.setStrokeColor(color)
        context.setLineWidth(2.5 * s)
        context.stroke(srcRect)
        context.restoreGState()

        context.saveGState()
        context.setFillColor(color.copy(alpha: 0.08) ?? color)
        context.fill(destRect)
        context.setStrokeColor(color)
        context.setLineWidth(2 * s)
        context.setLineDash(phase: 0, lengths: [6 * s, 4 * s])
        context.stroke(destRect)
        context.restoreGState()

        let srcCenter = CGPoint(x: srcRect.midX, y: srcRect.midY)
        let destCenter = CGPoint(x: destRect.midX, y: destRect.midY)
        drawArrow(context, start: srcCenter, end: destCenter, annotation: annotation, s: s)

        // 分割バッジ（LLM 版 drawMoveAnnotation と同じ規則: 移動元=`A5` / 移動先=`A5→`）。
        drawHumanReadableSmallBadge(context, id: label,
                                    anchor: CGPoint(x: srcRect.minX, y: srcRect.minY),
                                    annotation: annotation, s: s, tracker: tracker)
        drawHumanReadableSmallBadge(context, id: "\(label)→",
                                    anchor: CGPoint(x: destRect.minX, y: destRect.minY),
                                    annotation: annotation, s: s, tracker: tracker)
    }

    /// Correspondence の parity ラベルを日本語併記で描く（spec/18 §Variants モード / Correspondence の扱い）。
    fileprivate func drawHumanReadableParityLabel(
        _ context: CGContext,
        parity: ParityKind,
        anchor: CGPoint?,
        s: CGFloat
    ) {
        guard let anchor else { return }
        let localizer = HumanReadableLocalizer()
        let text = "\(parity.label)（\(localizer.parityLabelJa(parity))）"
        let font = monoFont(ofSize: 11 * s, weight: .semibold)
        let size = measure(text, font: font)
        let padH: CGFloat = 6 * s
        let padV: CGFloat = 3 * s
        let chip = CGRect(
            x: anchor.x - size.width / 2 - padH,
            y: anchor.y + 12 * s,
            width: size.width + padH * 2,
            height: size.height + padV * 2
        )
        let path = CGPath(roundedRect: chip, cornerWidth: 4 * s, cornerHeight: 4 * s, transform: nil)
        context.saveGState()
        context.addPath(path)
        context.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 0.94))
        context.fillPath()
        context.addPath(path)
        context.setStrokeColor(BadgeStyle.color(0xD97706))
        context.setLineWidth(1 * s)
        context.strokePath()
        context.restoreGState()
        drawText(text, at: CGPoint(x: chip.minX + padH, y: chip.minY + padV),
                 font: font, hex: 0xD97706)
    }

    // MARK: - Right column (summary)

    fileprivate func drawHumanReadableSummary(
        _ context: CGContext,
        project: ProjectDocument,
        card: CGRect,
        s: CGFloat
    ) {
        drawCard(context, rect: card, s: s)
        let padH: CGFloat = 16 * s
        let padV: CGFloat = 14 * s
        var y = card.minY + padV
        let x = card.minX + padH
        let maxWidth = card.width - padH * 2
        let localizer = HumanReadableLocalizer()

        // 概要セクション。
        drawText("概要", at: CGPoint(x: x, y: y),
                 font: .systemFont(ofSize: 14 * s, weight: .semibold), hex: 0x0F172A,
                 maxWidth: maxWidth)
        y += 22 * s

        let confirmed = project.annotations.filter { $0.status == .confirmed }
        let changes = confirmed.filter { MarkdownRenderer.isChangeRequest($0) }
        let constraints = confirmed.filter { $0.doNotChange }
        let high = changes.filter { $0.priority == .high }.count
        let medium = changes.filter { $0.priority == .medium }.count
        let low = changes.filter { $0.priority == .low }.count

        let bodyFont = NSFont.systemFont(ofSize: 12 * s)
        let lineH: CGFloat = 18 * s

        drawText("- 変更 \(changes.count) 件", at: CGPoint(x: x, y: y),
                 font: bodyFont, hex: 0x334155, maxWidth: maxWidth)
        y += lineH
        drawText("- 保護 \(constraints.count) 件", at: CGPoint(x: x, y: y),
                 font: bodyFont, hex: 0x334155, maxWidth: maxWidth)
        y += lineH
        var priorityParts: [String] = []
        if high > 0   { priorityParts.append("高 \(high)")   }
        if medium > 0 { priorityParts.append("中 \(medium)") }
        if low > 0    { priorityParts.append("低 \(low)")    }
        if !priorityParts.isEmpty {
            drawText("- 優先度: \(priorityParts.joined(separator: " / "))",
                     at: CGPoint(x: x, y: y), font: bodyFont, hex: 0x334155, maxWidth: maxWidth)
            y += lineH
        }
        if !project.correspondences.isEmpty {
            drawText("- 画像跨ぎ対応 \(project.correspondences.count) 件",
                     at: CGPoint(x: x, y: y), font: bodyFont, hex: 0x334155, maxWidth: maxWidth)
            y += lineH
        }

        // 凡例セクション（spec/18 ASCII レイアウトの凡例ブロック）。
        // 矩形・バッジの色は BadgeStyle.fillColor（優先度: 高=橙 / 中=青 / 低=灰、constraint=紫）で
        // 決まるため、凡例も実際の配色（優先度ベース）を説明する（LLM 向け凡例 drawLegend と同じ意味付け）。
        y += 12 * s
        drawText("凡例", at: CGPoint(x: x, y: y),
                 font: .systemFont(ofSize: 14 * s, weight: .semibold), hex: 0x0F172A,
                 maxWidth: maxWidth)
        y += 22 * s
        drawText("◼ 優先度 高", at: CGPoint(x: x, y: y),
                 font: bodyFont, hex: 0xEA580C, maxWidth: maxWidth)
        y += lineH
        drawText("◼ 優先度 中", at: CGPoint(x: x, y: y),
                 font: bodyFont, hex: 0x2563EB, maxWidth: maxWidth)
        y += lineH
        drawText("◼ 優先度 低", at: CGPoint(x: x, y: y),
                 font: bodyFont, hex: 0x6B7280, maxWidth: maxWidth)
        y += lineH
        drawText("◇ 変更しない範囲", at: CGPoint(x: x, y: y),
                 font: bodyFont, hex: 0x7C3AED, maxWidth: maxWidth)
        y += lineH
        drawText("→ 移動（矢印）", at: CGPoint(x: x, y: y),
                 font: bodyFont, hex: 0x334155, maxWidth: maxWidth)
        y += lineH

        // 変更一覧セクション（P2）: PNG 単体で全変更を読めるよう、番号付きで列挙する。
        // 優先度は色ドット + [高]/[中]/[低] テキストで先頭表示（色のみに依存しない）。
        // 列の縦スペースを超える場合は入る件数だけ描き、残りは human_summary.md 参照と注記する。
        if !changes.isEmpty {
            y += 12 * s
            drawText("変更一覧", at: CGPoint(x: x, y: y),
                     font: .systemFont(ofSize: 14 * s, weight: .semibold), hex: 0x0F172A,
                     maxWidth: maxWidth)
            y += 22 * s

            let sorted = MarkdownRenderer.sortedChangeAnnotations(changes)
            // 注釈の表示ラベル（配列順 A1..An）。ループ外で1回だけ計算する。
            let labels = project.annotationDisplayLabels
            let itemFont = NSFont.systemFont(ofSize: 12 * s)
            let dot: CGFloat = 8 * s
            // 末尾の overflow 注記と bottom padding ぶんの余地を残して描画上限を決める。
            let reserveForNote: CGFloat = 18 * s + 16 * s
            let bottomLimit = card.maxY - reserveForNote

            var drawn = 0
            for (idx, annotation) in sorted.enumerated() {
                // この 1 件で消費する最大高さ（見出し 1 行 + 本文 1 行）。
                let itemHeight = lineH + lineH
                if y + itemHeight > bottomLimit {
                    break
                }
                // 1) 番号 + 優先度色ドット + [優先度] + type ラベル + ID。
                let priorityTag = "[\(localizer.priorityJa(annotation.priority))]"
                let dotColor = BadgeStyle.fillColor(for: annotation)
                let dotRect = CGRect(x: x, y: y + (lineH - dot) / 2, width: dot, height: dot)
                context.saveGState()
                context.setFillColor(dotColor)
                context.fillEllipse(in: dotRect)
                context.restoreGState()
                let header = "\(idx + 1). \(priorityTag) \(localizer.typeLabelJa(annotation.type)) (\(labels[annotation.id] ?? annotation.id))"
                drawText(header, at: CGPoint(x: x + dot + 6 * s, y: y),
                         font: NSFont.systemFont(ofSize: 12 * s, weight: .semibold),
                         hex: 0x0F172A, maxWidth: maxWidth - dot - 6 * s)
                y += lineH
                // 2) 本文（instruction を 1 行に収め、超過は … 省略）。
                let body = annotation.instruction
                    .replacingOccurrences(of: "\n", with: " ")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                if !body.isEmpty {
                    let oneLine = truncateToMaxLines(body, font: itemFont,
                                                     maxWidth: maxWidth - 10 * s, maxLines: 1)
                    drawText(oneLine, at: CGPoint(x: x + 10 * s, y: y),
                             font: itemFont, hex: 0x475569, maxWidth: maxWidth - 10 * s)
                }
                y += lineH
                drawn += 1
            }
            let remaining = sorted.count - drawn
            if remaining > 0 {
                drawText("他 \(remaining) 件は human_summary.md を参照",
                         at: CGPoint(x: x, y: y), font: itemFont, hex: 0x94A3B8, maxWidth: maxWidth)
                y += lineH
            }
        }

        // 補足: 変更が無く保護のみのときの案内（spec/18 §エラー処理 confirmed 注釈が 0 件）。
        if changes.isEmpty && constraints.isEmpty {
            y += 8 * s
            drawText("（変更項目はありません）",
                     at: CGPoint(x: x, y: y), font: bodyFont, hex: 0x64748B, maxWidth: maxWidth)
        }
    }

    // MARK: - Constraint band

    fileprivate func drawHumanReadableConstraintsBand(
        _ context: CGContext,
        project: ProjectDocument,
        rect: CGRect,
        s: CGFloat
    ) {
        // 淡い紫帯 + 左アクセントバー（Constraint 注釈は常に「変更しない」として強調）。
        fill(context, rect: rect, hex: 0xF5F3FF)
        fill(context, rect: CGRect(x: rect.minX, y: rect.minY, width: 6 * s, height: rect.height), hex: 0x7C3AED)
        let padH: CGFloat = 32 * s
        let padV: CGFloat = 14 * s
        var y = rect.minY + padV
        let x = rect.minX + padH
        drawText("変更しない範囲", at: CGPoint(x: x, y: y),
                 font: .systemFont(ofSize: 15 * s, weight: .semibold), hex: 0x5B21B6,
                 maxWidth: rect.width - padH * 2)
        y += 22 * s
        let bodyFont = NSFont.systemFont(ofSize: 13 * s)
        let lineH: CGFloat = 18 * s
        let constraints = project.annotations.filter { $0.status == .confirmed && $0.doNotChange }
        // 注釈の表示ラベル（配列順 A1..An）。ループ外で1回だけ計算する。
        let labels = project.annotationDisplayLabels
        for c in constraints {
            let cLabel = labels[c.id] ?? c.id
            let body = c.instruction.trimmingCharacters(in: .whitespacesAndNewlines)
            let reason = c.constraintReason.map { reasonJa($0) }
            let line: String
            switch (body.isEmpty, reason) {
            case (true, .some(let r)): line = "・\(cLabel)：\(r)"
            case (true, .none):        line = "・\(cLabel)：（理由未設定）"
            case (false, .some(let r)): line = "・\(cLabel)：\(r) — \(body)"
            case (false, .none):       line = "・\(cLabel)：\(body)"
            }
            drawText(line, at: CGPoint(x: x, y: y),
                     font: bodyFont, hex: 0x4338CA, maxWidth: rect.width - padH * 2)
            y += lineH
        }
    }

    private func reasonJa(_ r: ConstraintReason) -> String {
        switch r {
        case .brandLock:     return "ブランド要件"
        case .legalLock:     return "法務要件"
        case .layoutLock:    return "レイアウト固定"
        case .accessibility: return "アクセシビリティ"
        case .dataIntegrity: return "データ整合性"
        case .other:         return "その他"
        }
    }

    // MARK: - Header / Footer

    fileprivate func drawHumanReadableHeader(
        _ context: CGContext,
        project: ProjectDocument,
        rect: CGRect,
        s: CGFloat
    ) {
        fill(context, rect: rect, hex: 0x0F172A)

        // ヘッダ帯は 72*s の固定高なので、タイトル・ゴール行とも折り返さず 1 行 + … で切り詰める
        // （折り返すと下段の行に重なり帯からあふれる）。
        let textWidth = rect.width - 64 * s
        let title = project.title.trimmingCharacters(in: .whitespacesAndNewlines)
        let titleText = (title.isEmpty ? "UI 修正依頼" : title)
            .replacingOccurrences(of: "\n", with: " ")
        let titleFont = NSFont.systemFont(ofSize: 24 * s, weight: .bold)
        drawText(truncateToMaxLines(titleText, font: titleFont, maxWidth: textWidth, maxLines: 1),
                 at: CGPoint(x: 32 * s, y: 14 * s),
                 font: titleFont, hex: 0xF8FAFC,
                 maxWidth: textWidth)

        let goal = project.goal.trimmingCharacters(in: .whitespacesAndNewlines)
        let screen = project.screenName.trimmingCharacters(in: .whitespacesAndNewlines)
        var parts: [String] = []
        if !goal.isEmpty { parts.append(goal) }
        if !screen.isEmpty { parts.append("画面：\(screen)") }
        parts.append("更新日時：\(formatHumanReadableTimestamp())")
        let metaFont = NSFont.systemFont(ofSize: 14 * s, weight: .regular)
        let metaLine = parts.joined(separator: " ／ ").replacingOccurrences(of: "\n", with: " ")
        drawText(truncateToMaxLines(metaLine, font: metaFont, maxWidth: textWidth, maxLines: 1),
                 at: CGPoint(x: 32 * s, y: 44 * s),
                 font: metaFont, hex: 0x94A3B8,
                 maxWidth: textWidth)
    }

    fileprivate func drawHumanReadableFooter(
        _ context: CGContext,
        project: ProjectDocument,
        rect: CGRect,
        s: CGFloat
    ) {
        fill(context, rect: rect, hex: 0x0F172A)
        let title = project.title.trimmingCharacters(in: .whitespacesAndNewlines)
        let parts = ["PatchLens", title.isEmpty ? "Untitled" : title, formatHumanReadableTimestamp()]
        drawText(parts.joined(separator: " ／ "),
                 at: CGPoint(x: 32 * s, y: rect.minY + 8 * s),
                 font: .systemFont(ofSize: 12 * s, weight: .regular), hex: 0x94A3B8,
                 maxWidth: rect.width - 64 * s)
    }

    private func formatHumanReadableTimestamp(date: Date = Date()) -> String {
        let fmt = DateFormatter()
        fmt.locale = Locale(identifier: "ja_JP")
        fmt.dateFormat = "yyyy-MM-dd HH:mm"
        return fmt.string(from: date)
    }

    // MARK: - Callout overflow measurement (S9, docs/spec/18 §LLM Readability Diagnostics)

    /// 人間向け PNG の吹き出し本文が 2 行を超えてしまう注釈の件数を返す。
    /// `ReadabilityDiagnostics+HumanReadable` の `human-png-too-narrow` 警告で使う。
    ///
    /// 計測対象: status=confirmed かつ doNotChange=false の注釈。`instruction` を吹き出し本文として
    /// `HumanReadableLayout.calloutMaxWidth` で wrap 行数を計測し、`calloutMaxLines`(=2) 超で 1 件カウント。
    ///
    /// imageSize は変換に影響しない（吹き出し幅は出力幅で決まる）が、シグネチャは spec/18 §計測ヘルパー
    /// に合わせて受け取る（将来の拡張で使う場合がある）。
    ///
    /// #TODO(agent): 閾値 3 は spec/18 と一致するが tune in v2（運用データを見て上げ下げ）。
    static func calloutOverflowCount(
        project: ProjectDocument,
        config: ExportConfig,
        imageSize: CGSize
    ) -> Int {
        let layout = makeHumanReadableLayout(outputWidth: config.outputWidth)
        let measure = SheetRenderer()
        let localizer = HumanReadableLocalizer()
        var count = 0
        for annotation in project.annotations where annotation.status == .confirmed && !annotation.doNotChange {
            let body = annotation.instruction
                .trimmingCharacters(in: .whitespacesAndNewlines)
            // 空の場合は overflow 対象外（empty-instruction として既存 Diagnostics が拾う）。
            guard !body.isEmpty else { continue }
            // 描画側（drawHumanReadableCallout）と同じく改行を空白へ正規化してから計測する。
            // 生テキストの "\n" をそのまま数えると描画と行数がずれ、誤検知/見逃しが起きる。
            let headline = Self.humanReadableCalloutText(for: annotation, localizer: localizer)
                .replacingOccurrences(of: "\n", with: " ")
            let lines = measure.wrappedLineCount(
                headline,
                font: layout.calloutFont,
                maxWidth: layout.calloutMaxWidth
            )
            if lines > layout.calloutMaxLines {
                count += 1
            }
        }
        _ = imageSize  // 将来拡張のシグネチャ整合用に保持
        return count
    }
}

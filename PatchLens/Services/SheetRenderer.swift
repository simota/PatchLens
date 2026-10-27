import Foundation
import CoreGraphics
import AppKit

/// docs/spec/05 の「修正依頼シート」を CGContext で合成する。
///
/// 座標系: 本レンダラ内は **左上原点・y は下方向** で統一する。
/// CGContext は既定で左下原点なので、生成直後に CTM を 1 回反転（top-left flip）し、
/// 以降の矩形・テキスト・画像はすべて top-left 座標で扱う。
/// - テキストは `NSGraphicsContext(cgContext:flipped: true)` 経由で `NSAttributedString.draw`
///   するため、flip 済み座標系でも正立する。
/// - 画像は flip 下では上下反転するので、描画対象矩形ごとにローカルで再反転して正立させる。
///
/// 実装は責務分離のため Swift extension で機能別ファイルに分割している:
/// - `+HeaderFooter`    Header / Footer / Design Direction バンド
/// - `+Screenshot`      single / beforeAfter / variants パネル
/// - `+Correspondence`  画像跨ぎ Correspondence 描画（docs/spec/17）
/// - `+Annotations`     arrow / textChip / targetRect / Move / ID バッジ
/// - `+Instructions`    右カラム（Change Instructions / Correspondence カード）
/// - `+Layout`          描画と可読性診断が共有するシート高さ・倍率の計測
/// - `+ZoomedDetails`   Zoomed Details セクション（docs/spec/05）
/// - `+Primitives`      drawCard / fill / stroke
/// - `+Text`            drawText / measure / wrappedLineCount / monoFont / makeFlippedContext
struct SheetRenderer {
    /// 画像の長辺上限。レイアウト幅も制限し、巨大な入力で CoreText に過大なフォントを渡さない。
    static let maximumOutputDimension = 8000

    struct AnnotatedScreenshot {
        let image: CGImage?
        /// 画像実ピクセル寸法（注釈座標のスケール基準）。
        let imageSize: CGSize
        /// beforeAfter モード時の before 画像とその実ピクセル寸法（single モードでは nil）。
        let beforeImage: CGImage?
        let beforeImageSize: CGSize
        /// beforeAfter モード時の after 画像とその実ピクセル寸法（single モードでは nil）。
        let afterImage: CGImage?
        let afterImageSize: CGSize
        /// variants モード時の各パネル画像（ImageAsset の variant 順）。単一/BA モードでは空。
        let variantImages: [(asset: ImageAsset, image: CGImage)]

        init(
            image: CGImage?,
            imageSize: CGSize,
            beforeImage: CGImage? = nil,
            beforeImageSize: CGSize = .zero,
            afterImage: CGImage? = nil,
            afterImageSize: CGSize = .zero,
            variantImages: [(asset: ImageAsset, image: CGImage)] = []
        ) {
            self.image = image
            self.imageSize = imageSize
            self.beforeImage = beforeImage
            self.beforeImageSize = beforeImageSize
            self.afterImage = afterImage
            self.afterImageSize = afterImageSize
            self.variantImages = variantImages
        }
    }

    /// Change Instructions カラムの表示順を instructions.md（MarkdownRenderer）と同じ
    /// 決定的順序に揃える（M-2）: changes を priority 降順（high→medium→low、同 priority は
    /// 配列＝表示ラベル順）で並べ、doNotChange constraints、文脈だけの note の順に分離する
    /// （## Changes → ## Do not change → ## Notes）。画像とテキストの読み順を ID だけでなく順序でも同期させる。
    static func orderedInstructionAnnotations(_ confirmed: [Annotation]) -> [Annotation] {
        MarkdownRenderer.sortedChangeAnnotations(confirmed.filter(MarkdownRenderer.isChangeRequest))
            + confirmed.filter { $0.doNotChange }
            + confirmed.filter(MarkdownRenderer.isContextNote)
    }

    /// シート全体を描画して CGImage を返す。
    /// 論理レイアウト幅は min(config.outputWidth, maximumOutputDimension) pt。
    /// 最終ピクセル寸法には、シート長辺の上限で制限したデバイス倍率を適用する。
    func render(project: ProjectDocument, config: ExportConfig, screenshot: AnnotatedScreenshot) -> CGImage? {
        let input = ScreenshotLayoutInput(screenshot: screenshot)
        guard let layout = makeLayout(project: project, config: config, screenshot: input) else { return nil }
        let logicalWidth = layout.logicalWidth
        let width = layout.width
        let s = layout.s
        let margin = layout.margin
        let headerHeight = layout.headerHeight
        let footerHeight = layout.footerHeight
        let gutter = layout.gutter
        let confirmed = layout.confirmed
        let bodyWidth = layout.bodyWidth
        let screenshotColWidth = layout.screenshotColWidth
        let instructionsColWidth = layout.instructionsColWidth
        let baCapable = layout.baCapable
        let variantPanels = screenshot.variantImages
        let variantsCapable = layout.variantsCapable
        let baPanelGutter = layout.baPanelGutter
        let baPanelWidth = layout.baPanelWidth
        let screenshotHeight = layout.screenshotHeight
        let instructionsHeight = layout.instructionsHeight
        let bodyHeight = layout.bodyHeight
        let directive = project.directives.first
        let directiveHeight = layout.directiveHeight
        let contentTop = layout.contentTop
        let zoomInsets = layout.zoomInsets
        let totalHeight = layout.totalHeight
        let device = layout.device

        guard let context = makeFlippedContext(width: logicalWidth, height: totalHeight, device: device) else {
            return nil
        }
        let ns = NSGraphicsContext(cgContext: context, flipped: true)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = ns

        // 背景。
        fill(context, rect: CGRect(x: 0, y: 0, width: width, height: CGFloat(totalHeight)), hex: 0xF8FAFC)

        drawHeader(context, project: project, rect: CGRect(x: 0, y: 0, width: width, height: headerHeight), s: s)

        // Design Direction バンド（ヘッダ直下、全幅）。
        if let directive {
            drawDirectiveBand(context, directive: directive, project: project,
                              rect: CGRect(x: 0, y: headerHeight, width: width, height: directiveHeight), s: s)
        }

        let bodyTop = contentTop + margin
        if baCapable {
            // 左: BEFORE | AFTER の 2 サブパネル（spec 06 の 3 ゾーンレイアウト）。
            let beforeCard = CGRect(x: margin, y: bodyTop, width: baPanelWidth, height: screenshotHeight)
            let afterCard = CGRect(x: margin + baPanelWidth + baPanelGutter, y: bodyTop,
                                   width: baPanelWidth, height: screenshotHeight)
            drawBeforeAfterPanel(
                context, label: "BEFORE",
                image: screenshot.beforeImage, imageSize: screenshot.beforeImageSize,
                project: project, card: beforeCard, side: .before, accentHex: 0x2563EB,
                zoomInsets: zoomInsets, s: s
            )
            drawBeforeAfterPanel(
                context, label: "AFTER",
                image: screenshot.afterImage, imageSize: screenshot.afterImageSize,
                project: project, card: afterCard, side: .after, accentHex: 0x22C55E,
                zoomInsets: zoomInsets, s: s
            )
            // beforeAfter モード: correspondence をサブパネルに描き、パネル跨ぎ矢印を引く。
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
                        card: panel.card, imageSize: panel.imageSize, s: s)
                    if let p = rc { refCenterFinal = p }
                    if let p = tc { tgtCenterFinal = p }
                }
                // 両端が異なるパネル上に取得できた場合のみ矢印を描く。
                if let from = refCenterFinal, let to = tgtCenterFinal, from != to {
                    drawCorrespondenceArrow(context, from: from, to: to, s: s)
                }
            }
        } else if variantsCapable {
            // 左: variants パネル群（spec 16 の推奨レイアウト）。
            let panelCount = max(1, variantPanels.count)
            let variantPanelGutter = baPanelGutter
            let totalGutters = variantPanelGutter * CGFloat(panelCount - 1)
            let singlePanelW = (screenshotColWidth - totalGutters) / CGFloat(panelCount)
            // パネルアクセント色: 2色を交互使用（プラットフォーム間を色とラベル両方で区別）。
            let accentHexes: [UInt32] = [0x6366F1, 0x0891B2, 0xEA580C, 0x22C55E]
            // variant の card 情報をキャッシュして correspondence 矢印描画で再利用する。
            var variantCardMap: [(key: String, card: CGRect, imageSize: CGSize)] = []
            for (idx, pair) in variantPanels.enumerated() {
                let panelX = margin + CGFloat(idx) * (singlePanelW + variantPanelGutter)
                let panelCard = CGRect(x: panelX, y: bodyTop, width: singlePanelW, height: screenshotHeight)
                let accentHex = accentHexes[idx % accentHexes.count]
                let label = pair.asset.variant?.label ?? pair.asset.id
                let variantKey = pair.asset.variant?.key ?? pair.asset.id
                drawVariantPanel(
                    context,
                    label: label,
                    variantKey: variantKey,
                    image: pair.image,
                    imageSize: CGSize(width: pair.image.width, height: pair.image.height),
                    project: project,
                    card: panelCard,
                    accentHex: accentHex,
                    zoomInsets: zoomInsets,
                    s: s
                )
                variantCardMap.append((key: variantKey, card: panelCard,
                                       imageSize: CGSize(width: pair.image.width, height: pair.image.height)))
            }
            // variants モード: 各 correspondence を各パネルに描き、パネル跨ぎ矢印を引く。
            for c in project.correspondences {
                var refCenterFinal: CGPoint? = nil
                var tgtCenterFinal: CGPoint? = nil
                for panel in variantCardMap {
                    let (rc, tc) = drawCorrespondenceOnPanel(
                        context, correspondence: c, imageKey: panel.key,
                        card: panel.card, imageSize: panel.imageSize, s: s)
                    if let p = rc { refCenterFinal = p }
                    if let p = tc { tgtCenterFinal = p }
                }
                // 両端が異なる座標に取得できた場合のみパネル跨ぎ矢印を描く。
                if let from = refCenterFinal, let to = tgtCenterFinal, from != to {
                    drawCorrespondenceArrow(context, from: from, to: to, s: s)
                }
            }
        } else {
            // 左: スクリーンショットカード。
            let screenshotCard = CGRect(x: margin, y: bodyTop, width: screenshotColWidth, height: screenshotHeight)
            drawScreenshotCard(context, screenshot: screenshot, project: project, card: screenshotCard, zoomInsets: zoomInsets, s: s)
            // single モード: reference と target が同一画像上に描かれる（両矩形 + 矢印）。
            // screenshot.image が nil の場合はパネル自体が空なので correspondence も描画しない。
            if screenshot.image != nil {
                for c in project.correspondences {
                    // single では role=source のみ。両端とも同一パネルなので矢印も同パネル内。
                    let (rc, tc) = drawCorrespondenceOnPanel(
                        context, correspondence: c, imageKey: "source",
                        card: screenshotCard, imageSize: screenshot.imageSize, s: s)
                    if let from = rc, let to = tc, from != to {
                        drawCorrespondenceArrow(context, from: from, to: to, s: s)
                    }
                }
            }
        }

        // 右: instructions カード。
        let instructionsCard = CGRect(
            x: margin + screenshotColWidth + gutter,
            y: bodyTop,
            width: instructionsColWidth,
            height: max(instructionsHeight, screenshotHeight)
        )
        // variants モード: variant key → label マップを渡して "Applies to:" 行を有効にする。
        if variantsCapable {
            let variantLabelMap = Dictionary(
                variantPanels.compactMap { pair -> (String, String)? in
                    guard let v = pair.asset.variant else { return nil }
                    return (v.key, v.label)
                }, uniquingKeysWith: { _, latest in latest }
            )
            drawInstructions(context, confirmed: confirmed, card: instructionsCard,
                             labels: project.annotationDisplayLabels,
                             variantLabelMap: variantLabelMap, correspondences: project.correspondences,
                             showLegend: config.showLegend, s: s)
        } else {
            drawInstructions(context, confirmed: confirmed, card: instructionsCard,
                             labels: project.annotationDisplayLabels,
                             variantLabelMap: nil, correspondences: project.correspondences,
                             showLegend: config.showLegend, s: s)
        }

        if !zoomInsets.isEmpty {
            let bodyBottom = contentTop + bodyHeight
            if variantsCapable {
                // variants モード: variantCropRects を使って版ごとの crop を描画する。
                let variantImageMap = Dictionary(
                    variantPanels.compactMap { pair -> (String, CGImage)? in
                        guard let key = pair.asset.variant?.key else { return nil }
                        return (key, pair.image)
                    }, uniquingKeysWith: { _, latest in latest }
                )
                drawZoomedDetailsVariants(
                    context,
                    insets: zoomInsets,
                    variantImageMap: variantImageMap,
                    variantPanels: variantPanels,
                    origin: CGPoint(x: margin, y: bodyBottom),
                    contentWidth: bodyWidth,
                    s: s
                )
            } else if baCapable {
                // beforeAfter モード: beforeCropRect は before 画像、afterCropRect は after 画像から
                // crop する（単一画像から crop すると before/after を取り違える）。
                drawZoomedDetailsBeforeAfter(
                    context,
                    insets: zoomInsets,
                    beforeImage: screenshot.beforeImage,
                    afterImage: screenshot.afterImage,
                    origin: CGPoint(x: margin, y: bodyBottom),
                    contentWidth: bodyWidth,
                    s: s
                )
            } else {
                drawZoomedDetails(
                    context,
                    insets: zoomInsets,
                    source: screenshot.image,
                    origin: CGPoint(x: margin, y: bodyBottom),
                    contentWidth: bodyWidth,
                    s: s
                )
            }
        }

        // dark slate-900 薄帯のみの footer。情報は載せない（座標は body カードの "Where:" 行が SoT）。
        let footerRect = CGRect(
            x: 0,
            y: CGFloat(totalHeight) - footerHeight,
            width: width,
            height: footerHeight
        )
        drawFooter(context, rect: footerRect)

        NSGraphicsContext.restoreGraphicsState()
        return context.makeImage()
    }
}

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
    /// 配列＝表示ラベル順）で並べ、doNotChange constraints を末尾へ分離する。
    /// 画像とテキストの読み順を ID だけでなく順序でも同期させる。
    static func orderedInstructionAnnotations(_ confirmed: [Annotation]) -> [Annotation] {
        MarkdownRenderer.sortedChangeAnnotations(confirmed.filter { !$0.doNotChange })
            + confirmed.filter { $0.doNotChange }
    }

    /// シート全体を描画して CGImage を返す。
    /// 論理レイアウト幅は config.outputWidth pt。最終ピクセル寸法は
    /// round(outputWidth * outputScale) × round(totalHeight * outputScale)。
    func render(project: ProjectDocument, config: ExportConfig, screenshot: AnnotatedScreenshot) -> CGImage? {
        guard config.outputWidth > 0, config.outputScale.isFinite else { return nil }
        let logicalWidth = min(config.outputWidth, Self.maximumOutputDimension)
        let width = CGFloat(logicalWidth)
        // 比例スケール係数: 1200pt をベースライン (s=1.0) として全サイズリテラルに掛ける。
        let s = width / 1200.0

        let margin: CGFloat = 32 * s
        // 上下の dark slate-900 帯は body との「メリハリ」を出すため残す。
        // ただし帯に詰めていたメタ情報（Mode/Version/Date/Prepared by, File/Canvas/Origin/Grid/Legend,
        // per-id 座標）は LLM 視認性のノイズになるため削除し、body 側カードへ移譲する。
        //   - Title / Goal: header に残す（プロジェクト同定の最小情報）
        //   - per-annotation 座標: 各カードの "Where:" 行に内挿（前回 kaizen 完了）
        //   - footer: 視覚的な閉じとして dark 薄帯のみ（情報ゼロ）
        let headerHeight: CGFloat = 72 * s
        let footerHeight: CGFloat = 24 * s
        let gutter: CGFloat = 24 * s

        // M-2: instructions.md と同順（priority 降順の changes → constraints 末尾）で指示カラムを描く。
        let confirmed = SheetRenderer.orderedInstructionAnnotations(
            project.annotations.filter { $0.status == .confirmed }
        )

        // ボディ幅配分（screenshot 0.56 / instructions 0.44）。指示エリアを広げ可読性を上げる。
        let bodyWidth = width - margin * 2
        let screenshotColWidth = (bodyWidth - gutter) * 0.56
        let instructionsColWidth = (bodyWidth - gutter) * 0.44

        // beforeAfter モード判定: mode が beforeAfter かつ before/after 両画像が揃っている。
        let baCapable = project.mode == .beforeAfter
            && screenshot.beforeImage != nil && screenshot.afterImage != nil

        // variants モード判定: mode が variants かつ variant 画像が 1 枚以上ある。
        let variantPanels = screenshot.variantImages
        let variantsCapable = project.mode == .variants && !variantPanels.isEmpty

        // 左カラムの画像表示高さを算出。BA 時は 2 サブパネルに分割し、各々のアスペクト比から
        // パネル高を求めて高い方を採用する。variants 時はパネル横幅から各アスペクト比を算出し最大高を採用。
        // single 時は従来どおり 1 枚分。
        let baPanelGutter: CGFloat = 16 * s
        let baPanelWidth = (screenshotColWidth - baPanelGutter) / 2
        let screenshotHeight: CGFloat
        if baCapable {
            let beforeAspect = screenshot.beforeImageSize.height / max(1, screenshot.beforeImageSize.width)
            let afterAspect = screenshot.afterImageSize.height / max(1, screenshot.afterImageSize.width)
            screenshotHeight = max(baPanelWidth * beforeAspect, baPanelWidth * afterAspect)
        } else if variantsCapable {
            // variants: パネル数で等分し、各パネルのアスペクト比から最大高を採用する。
            let panelCount = max(1, variantPanels.count)
            let variantPanelGutter = baPanelGutter
            let totalGutters = variantPanelGutter * CGFloat(panelCount - 1)
            let singlePanelW = (screenshotColWidth - totalGutters) / CGFloat(panelCount)
            screenshotHeight = variantPanels.reduce(0 as CGFloat) { maxH, pair in
                let aspect = CGFloat(pair.image.height) / max(1, CGFloat(pair.image.width))
                return max(maxH, singlePanelW * aspect)
            }
        } else {
            let imgAspect = screenshot.imageSize.height / max(1, screenshot.imageSize.width)
            screenshotHeight = screenshotColWidth * imgAspect
        }

        // 右側 instructions の高さを見積もる。variants モードは "Applies to:" 行分も加算する。
        let instructionsHeight = estimateInstructionsHeight(
            confirmed: confirmed,
            columnWidth: instructionsColWidth,
            includeAppliesTo: project.mode == .variants,
            correspondences: project.correspondences,
            variantLabels: project.variantLabelsByKey,
            showLegend: config.showLegend,
            s: s
        )

        let bodyHeight = max(screenshotHeight, instructionsHeight) + margin * 2

        // Design Direction バンドの高さを事前に見積もる（ヘッダ直下、context 生成前に折り込む）。
        let directive = project.directives.first
        let directiveHeight = directive.map { directiveBandHeight($0, width: width, s: s) } ?? 0
        let contentTop = headerHeight + directiveHeight

        // Zoomed Details セクションの高さを事前に見積もる（context 生成前に totalHeight へ折り込む）。
        let zoomInsets = zoomInsetsToRender(project: project, screenshot: screenshot, config: config)
        let zoomSectionHeight = zoomSectionHeight(insets: zoomInsets, contentWidth: bodyWidth, baCapable: baCapable, s: s)

        guard let measuredHeight = Int(exactly: (contentTop + bodyHeight + zoomSectionHeight + footerHeight).rounded(.up)) else {
            return nil
        }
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

        // 背景。
        fill(context, rect: CGRect(x: 0, y: 0, width: width, height: CGFloat(totalHeight)), hex: 0xF8FAFC)

        drawHeader(context, project: project, rect: CGRect(x: 0, y: 0, width: width, height: headerHeight), s: s)

        // Design Direction バンド（ヘッダ直下、全幅）。
        if let directive {
            drawDirectiveBand(context, directive: directive,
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

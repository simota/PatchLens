import Foundation
import CoreGraphics
import AppKit

// MARK: - Zoomed Details
extension SheetRenderer {
    /// 1 パネル分の描画プラン。crop 済み画像と、パネル内に描く画像領域の寸法を持つ。
    private struct ZoomPanel {
        let id: String
        let cropImage: CGImage
        let imageDrawW: CGFloat
        let imageDrawH: CGFloat
        let caption: String
    }

    fileprivate static let zoomPanelImageWidth: CGFloat = 240   // ×s
    fileprivate static let zoomPanelImageMaxHeight: CGFloat = 200 // ×s
    fileprivate static let zoomPanelPadH: CGFloat = 12           // ×s
    fileprivate static let zoomPanelPadV: CGFloat = 10           // ×s
    fileprivate static let zoomCaptionHeight: CGFloat = 18       // ×s
    fileprivate static let zoomGutter: CGFloat = 16              // ×s
    fileprivate static let zoomPanelsPerRow = 3

    /// config と画像の有無を踏まえて描画対象の ZoomInset を返す。
    /// includeZoomedDetails が false の場合は空配列。
    /// variants モードでは variantCropRects を持つ ZoomInset を対象とし、
    /// single/beforeAfter では beforeCropRect か afterCropRect を持つものを対象とする。
    func zoomInsetsToRender(
        project: ProjectDocument,
        screenshot: AnnotatedScreenshot,
        config: ExportConfig
    ) -> [ZoomInset] {
        zoomInsetsToRender(project: project, screenshot: ScreenshotLayoutInput(screenshot: screenshot), config: config)
    }

    /// 画像を必要としないレイアウト計測と、実描画で同じ採用条件を使う。
    func zoomInsetsToRender(
        project: ProjectDocument,
        screenshot: ScreenshotLayoutInput,
        config: ExportConfig
    ) -> [ZoomInset] {
        guard config.includeZoomedDetails else { return [] }
        let confirmedIDs = Set(project.annotations.filter { $0.status == .confirmed }.map { $0.id })
        let includedInsets = project.zoomInsets.filter { confirmedIDs.contains($0.annotationId) }
        if project.mode == .variants {
            guard !screenshot.variantImageSizes.isEmpty else { return [] }
            return includedInsets.filter { !($0.variantCropRects ?? []).isEmpty }
        } else {
            guard screenshot.hasImage else { return [] }
            return includedInsets.filter { ($0.afterCropRect ?? $0.beforeCropRect) != nil }
        }
    }

    /// 画像外の部分を切り落とす。原点だけを 0 へ移すと、左/上にはみ出した分だけ
    /// 別のピクセルを余分に取り込むため、元の矩形と画像境界の交差を使う。
    static func clippedZoomCrop(_ crop: RectValue, imageSize: CGSize) -> CGRect? {
        guard crop.x.isFinite, crop.y.isFinite, crop.width.isFinite, crop.height.isFinite,
              crop.width > 0, crop.height > 0,
              imageSize.width.isFinite, imageSize.height.isFinite,
              imageSize.width > 0, imageSize.height > 0 else { return nil }
        let rect = CGRect(x: crop.x, y: crop.y, width: crop.width, height: crop.height)
            .intersection(CGRect(origin: .zero, size: imageSize))
        guard !rect.isNull, rect.width >= 1, rect.height >= 1 else { return nil }
        return rect
    }

    /// source 画像から crop して描画可能なパネル列を構築する。
    /// crop rect は画像座標（左上原点・実ピクセル）であり、CGImage.cropping も左上原点ピクセル系のため
    /// Y 反転は不要。crop 後は flip 済み context 内でローカル再反転して正立描画する。
    private func buildZoomPanels(insets: [ZoomInset], source: CGImage?, s: CGFloat) -> [ZoomPanel] {
        guard let source else { return [] }
        var panels: [ZoomPanel] = []
        for inset in insets {
            guard let crop = inset.afterCropRect ?? inset.beforeCropRect else { continue }
            guard let cropRect = Self.clippedZoomCrop(crop, imageSize: CGSize(width: source.width, height: source.height)),
                  let cropImage = source.cropping(to: cropRect) else { continue }

            let mag = CGFloat(inset.magnification)
            let availW = Self.zoomPanelImageWidth * s
            let availH = Self.zoomPanelImageMaxHeight * s
            // 拡大後ピクセル寸法をパネル枠に収め、アスペクト比を保つ。
            let targetW = cropRect.width * mag
            let targetH = cropRect.height * mag
            let fit = min(availW / max(1, targetW), availH / max(1, targetH))
            let drawW = targetW * fit
            let drawH = targetH * fit
            // Z-id を常に前置し、スクショ上の同 ID マーカーと対応付ける。
            let magText = "\(String(format: "%.1f", inset.magnification))×"
            let tail = (inset.caption?.isEmpty == false) ? "\(inset.caption!)  ·  \(magText)" : magText
            let caption = "\(inset.id)  \(tail)"
            panels.append(ZoomPanel(id: inset.id, cropImage: cropImage,
                                    imageDrawW: drawW, imageDrawH: drawH, caption: caption))
        }
        return panels
    }

    /// セクション総高（ヘッダ + パネル行群）。context 生成前の totalHeight 計算で使う。
    /// variants モードでは variantCropRects の合計件数でパネル数を算出する（1 ZoomInset が複数パネル）。
    /// beforeAfter モード（baCapable=true）では before/after の存在する側ごとに 1 パネル生成するため、
    /// その合計件数で算出する。
    func zoomSectionHeight(insets: [ZoomInset], contentWidth: CGFloat, baCapable: Bool = false, s: CGFloat) -> CGFloat {
        guard !insets.isEmpty else { return 0 }
        let headerBlock: CGFloat = 24 * s + 16 * s + 12 * s // 上余白 + ヘッダ高 + 下余白
        // variants モード ZoomInset は variantCropRects 単位でパネルを生成する。
        let panelCount: Int = {
            let variantPanelCount = insets.reduce(0) { $0 + ($1.variantCropRects?.count ?? 0) }
            // variantCropRects を持つなら variants カウント。
            if variantPanelCount > 0 { return variantPanelCount }
            // beforeAfter は side（before/after）単位でパネルを生成する。
            if baCapable {
                return insets.reduce(0) {
                    $0 + ($1.beforeCropRect != nil ? 1 : 0) + ($1.afterCropRect != nil ? 1 : 0)
                }
            }
            return insets.count
        }()
        // パネル高は固定上限（画像最大高 + caption + 余白）で見積もる（行高は一定）。
        let panelH = Self.zoomPanelPadV * s * 2 + Self.zoomPanelImageMaxHeight * s + Self.zoomCaptionHeight * s
        let rowCount = Int((Double(panelCount) / Double(Self.zoomPanelsPerRow)).rounded(.up))
        let rowsHeight = CGFloat(rowCount) * panelH + CGFloat(max(0, rowCount - 1)) * (Self.zoomGutter * s)
        return headerBlock + rowsHeight + 8 * s
    }

    func drawZoomedDetails(
        _ context: CGContext,
        insets: [ZoomInset],
        source: CGImage?,
        origin: CGPoint,
        contentWidth: CGFloat,
        s: CGFloat
    ) {
        let panels = buildZoomPanels(insets: insets, source: source, s: s)
        guard !panels.isEmpty else { return }

        var y = origin.y + 24 * s
        drawText("Zoomed Details", at: CGPoint(x: origin.x, y: y),
                 font: .systemFont(ofSize: 16 * s, weight: .semibold), hex: 0x0F172A)
        y += 16 * s + 12 * s

        let panelW = Self.zoomPanelImageWidth * s + Self.zoomPanelPadH * s * 2
        let panelH = Self.zoomPanelPadV * s * 2 + Self.zoomPanelImageMaxHeight * s + Self.zoomCaptionHeight * s
        let gutter = Self.zoomGutter * s

        for (index, panel) in panels.enumerated() {
            let col = index % Self.zoomPanelsPerRow
            let row = index / Self.zoomPanelsPerRow
            let px = origin.x + CGFloat(col) * (panelW + gutter)
            let py = y + CGFloat(row) * (panelH + gutter)
            drawZoomPanel(context, panel: panel, rect: CGRect(x: px, y: py, width: panelW, height: panelH), s: s)
        }
    }

    /// variants モード用 Zoomed Details: ZoomInset.variantCropRects から版ごとのパネルを構築して描画する。
    /// 各 ZoomInset に版が複数あるとき「inset×variant」単位でパネルを列挙する。
    /// buildZoomPanels / drawZoomedDetails のロジックを踏襲し、重複実装を最小化する。
    func drawZoomedDetailsVariants(
        _ context: CGContext,
        insets: [ZoomInset],
        variantImageMap: [String: CGImage],
        variantPanels: [(asset: ImageAsset, image: CGImage)],
        origin: CGPoint,
        contentWidth: CGFloat,
        s: CGFloat
    ) {
        // (ZoomInset, variantKey, label) の組を展開してパネルリストを構築する。
        var panels: [ZoomPanel] = []
        for inset in insets {
            guard let cropEntries = inset.variantCropRects, !cropEntries.isEmpty else { continue }
            for entry in cropEntries {
                guard let source = variantImageMap[entry.variantKey] else { continue }
                guard let cropRect = Self.clippedZoomCrop(entry.cropRect, imageSize: CGSize(width: source.width, height: source.height)),
                      let cropImage = source.cropping(to: cropRect) else { continue }

                let mag = CGFloat(inset.magnification)
                let availW = Self.zoomPanelImageWidth * s
                let availH = Self.zoomPanelImageMaxHeight * s
                let targetW = cropRect.width * mag
                let targetH = cropRect.height * mag
                let fit = min(availW / max(1, targetW), availH / max(1, targetH))
                let drawW = targetW * fit
                let drawH = targetH * fit

                // パネルラベル: "Z1 (Web)  2.0×  CTA width" のように variant ラベルを前置する。
                let variantLabel = variantPanels.first { $0.asset.variant?.key == entry.variantKey }?.asset.variant?.label ?? entry.variantKey
                let magText = "\(String(format: "%.1f", inset.magnification))×"
                let tail = (inset.caption?.isEmpty == false) ? "\(inset.caption!)  ·  \(magText)" : magText
                let caption = "\(inset.id) (\(variantLabel))  \(tail)"
                panels.append(ZoomPanel(id: "\(inset.id)", cropImage: cropImage,
                                        imageDrawW: drawW, imageDrawH: drawH, caption: caption))
            }
        }
        guard !panels.isEmpty else { return }

        var y = origin.y + 24 * s
        drawText("Zoomed Details", at: CGPoint(x: origin.x, y: y),
                 font: .systemFont(ofSize: 16 * s, weight: .semibold), hex: 0x0F172A)
        y += 16 * s + 12 * s

        let panelW = Self.zoomPanelImageWidth * s + Self.zoomPanelPadH * s * 2
        let panelH = Self.zoomPanelPadV * s * 2 + Self.zoomPanelImageMaxHeight * s + Self.zoomCaptionHeight * s
        let gutter = Self.zoomGutter * s

        for (index, panel) in panels.enumerated() {
            let col = index % Self.zoomPanelsPerRow
            let row = index / Self.zoomPanelsPerRow
            let px = origin.x + CGFloat(col) * (panelW + gutter)
            let py = y + CGFloat(row) * (panelH + gutter)
            drawZoomPanel(context, panel: panel, rect: CGRect(x: px, y: py, width: panelW, height: panelH), s: s)
        }
    }

    /// beforeAfter モード用 Zoomed Details: beforeCropRect は before 画像から、afterCropRect は
    /// after 画像から crop する（存在する側ごとに 1 パネル）。単一画像から crop すると
    /// before/after の取り違えが起きるため、variants パスと同様に側ごとのソース画像を使う。
    func drawZoomedDetailsBeforeAfter(
        _ context: CGContext,
        insets: [ZoomInset],
        beforeImage: CGImage?,
        afterImage: CGImage?,
        origin: CGPoint,
        contentWidth: CGFloat,
        s: CGFloat
    ) {
        // (side ラベル, ソース画像, crop rect) の組を side 単位で展開してパネルリストを構築する。
        var panels: [ZoomPanel] = []
        for inset in insets {
            let sides: [(label: String, source: CGImage?, crop: RectValue?)] = [
                ("Before", beforeImage, inset.beforeCropRect),
                ("After",  afterImage,  inset.afterCropRect)
            ]
            for side in sides {
                guard let source = side.source, let crop = side.crop else { continue }
                guard let cropRect = Self.clippedZoomCrop(crop, imageSize: CGSize(width: source.width, height: source.height)),
                      let cropImage = source.cropping(to: cropRect) else { continue }

                let mag = CGFloat(inset.magnification)
                let availW = Self.zoomPanelImageWidth * s
                let availH = Self.zoomPanelImageMaxHeight * s
                let targetW = cropRect.width * mag
                let targetH = cropRect.height * mag
                let fit = min(availW / max(1, targetW), availH / max(1, targetH))
                let drawW = targetW * fit
                let drawH = targetH * fit

                // パネルラベル: "Z1 (After)  2.0×  CTA width" のように side を前置する。
                let magText = "\(String(format: "%.1f", inset.magnification))×"
                let tail = (inset.caption?.isEmpty == false) ? "\(inset.caption!)  ·  \(magText)" : magText
                let caption = "\(inset.id) (\(side.label))  \(tail)"
                panels.append(ZoomPanel(id: inset.id, cropImage: cropImage,
                                        imageDrawW: drawW, imageDrawH: drawH, caption: caption))
            }
        }
        guard !panels.isEmpty else { return }

        var y = origin.y + 24 * s
        drawText("Zoomed Details", at: CGPoint(x: origin.x, y: y),
                 font: .systemFont(ofSize: 16 * s, weight: .semibold), hex: 0x0F172A)
        y += 16 * s + 12 * s

        let panelW = Self.zoomPanelImageWidth * s + Self.zoomPanelPadH * s * 2
        let panelH = Self.zoomPanelPadV * s * 2 + Self.zoomPanelImageMaxHeight * s + Self.zoomCaptionHeight * s
        let gutter = Self.zoomGutter * s

        for (index, panel) in panels.enumerated() {
            let col = index % Self.zoomPanelsPerRow
            let row = index / Self.zoomPanelsPerRow
            let px = origin.x + CGFloat(col) * (panelW + gutter)
            let py = y + CGFloat(row) * (panelH + gutter)
            drawZoomPanel(context, panel: panel, rect: CGRect(x: px, y: py, width: panelW, height: panelH), s: s)
        }
    }

    private func drawZoomPanel(_ context: CGContext, panel: ZoomPanel, rect: CGRect, s: CGFloat) {
        // 白カード（角丸 + 枠 + 影）。
        let cornerR = 10 * s
        let path = CGPath(roundedRect: rect, cornerWidth: cornerR, cornerHeight: cornerR, transform: nil)
        context.saveGState()
        context.setShadow(offset: CGSize(width: 0, height: -2 * s), blur: 6 * s,
                          color: CGColor(red: 0, green: 0, blue: 0, alpha: 0.12))
        context.addPath(path)
        context.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        context.fillPath()
        context.restoreGState()
        context.saveGState()
        context.addPath(path)
        context.setStrokeColor(BadgeStyle.color(0xE2E8F0))
        context.setLineWidth(1.5 * s)
        context.strokePath()
        context.restoreGState()

        // 画像領域（パネル上部・中央寄せ）。flip 済み context のためローカル再反転して正立描画。
        let imageAreaW = Self.zoomPanelImageWidth * s
        let imageAreaH = Self.zoomPanelImageMaxHeight * s
        let areaX = rect.minX + Self.zoomPanelPadH * s
        let areaY = rect.minY + Self.zoomPanelPadV * s
        let drawX = areaX + (imageAreaW - panel.imageDrawW) / 2
        let drawY = areaY + (imageAreaH - panel.imageDrawH) / 2
        context.saveGState()
        context.translateBy(x: drawX, y: drawY + panel.imageDrawH)
        context.scaleBy(x: 1, y: -1)
        context.draw(panel.cropImage, in: CGRect(x: 0, y: 0, width: panel.imageDrawW, height: panel.imageDrawH))
        context.restoreGState()

        // キャプション（画像領域下）。高さは zoomCaptionHeight の 1 行契約なので、
        // 長いキャプションは折り返さず … で切り詰める（折り返すとカード外へあふれる）。
        let captionY = rect.minY + Self.zoomPanelPadV * s + imageAreaH
        let captionFont = NSFont.systemFont(ofSize: 12 * s)
        drawText(truncateToMaxLines(panel.caption, font: captionFont, maxWidth: imageAreaW, maxLines: 1),
                 at: CGPoint(x: rect.minX + Self.zoomPanelPadH * s, y: captionY),
                 font: captionFont, hex: 0x475569, maxWidth: imageAreaW)
    }
}

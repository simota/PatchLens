import Foundation
import CoreGraphics

// MARK: - Shared sheet measurement
extension SheetRenderer {
    /// レイアウトに必要な画像の寸法と有無。画像デコードや CGContext を必要としない。
    struct ScreenshotLayoutInput {
        let imageSize: CGSize
        let hasImage: Bool
        let beforeImageSize: CGSize?
        let afterImageSize: CGSize?
        let variantImageSizes: [CGSize]

        /// 実描画では、読み込めた画像と既存のフォールバックをそのまま反映する。
        init(screenshot: AnnotatedScreenshot) {
            imageSize = screenshot.imageSize
            hasImage = screenshot.image != nil
            beforeImageSize = screenshot.beforeImage == nil ? nil : screenshot.beforeImageSize
            afterImageSize = screenshot.afterImage == nil ? nil : screenshot.afterImageSize
            variantImageSizes = screenshot.variantImages.map {
                CGSize(width: $0.image.width, height: $0.image.height)
            }
        }

        /// 著作中の診断は保存済みの画像メタデータから、画像が読み込める場合の高さを見積もる。
        /// ファイルの欠落・外部変更はこの計測では検出せず、画像の再デコードも行わない。
        init(project: ProjectDocument, config: ExportConfig) {
            func size(_ asset: ImageAsset) -> CGSize {
                CGSize(width: max(1, asset.width), height: max(1, asset.height))
            }
            let source = project.images.first(where: { $0.role == .source }) ?? project.images.first
            let variants = project.images.filter { $0.variant != nil }.map(size)
            variantImageSizes = variants
            beforeImageSize = project.images.first(where: { $0.role == .before }).map(size)
            afterImageSize = project.images.first(where: { $0.role == .after }).map(size)
            if project.mode == .variants, let first = variants.first {
                imageSize = first
                hasImage = true
            } else {
                imageSize = source.map(size) ?? CGSize(width: config.outputWidth, height: config.outputWidth)
                hasImage = source != nil
            }
        }
    }

    /// シート描画と文字サイズ診断が共有する、画像を生成しないレイアウト計測結果。
    struct Layout {
        let logicalWidth: Int
        let s: CGFloat
        let margin: CGFloat
        let headerHeight: CGFloat
        let footerHeight: CGFloat
        let gutter: CGFloat
        let bodyWidth: CGFloat
        let screenshotColWidth: CGFloat
        let instructionsColWidth: CGFloat
        let baPanelGutter: CGFloat
        let baPanelWidth: CGFloat
        let baCapable: Bool
        let variantsCapable: Bool
        let screenshotHeight: CGFloat
        let instructionsHeight: CGFloat
        let bodyHeight: CGFloat
        let directiveHeight: CGFloat
        let contentTop: CGFloat
        let totalHeight: Int
        let device: CGFloat
        let confirmed: [Annotation]
        let zoomInsets: [ZoomInset]

        var width: CGFloat { CGFloat(logicalWidth) }
    }

    /// 注釈の折り返し、画像、Design Direction、Zoomed Details を含む最終高さを計測する。
    /// render と診断が別々に高さを見積もると、長辺制限後の文字サイズが食い違うため共用する。
    func makeLayout(project: ProjectDocument, config: ExportConfig, screenshot: ScreenshotLayoutInput) -> Layout? {
        guard config.outputWidth > 0, config.outputScale.isFinite else { return nil }
        let logicalWidth = min(config.outputWidth, Self.maximumOutputDimension)
        let width = CGFloat(logicalWidth)
        let s = width / 1200.0
        let margin: CGFloat = 32 * s
        let headerHeight: CGFloat = 72 * s
        let footerHeight: CGFloat = 24 * s
        let gutter: CGFloat = 24 * s
        let confirmed = Self.orderedInstructionAnnotations(
            project.annotations.filter { $0.status == .confirmed }
        )
        let bodyWidth = width - margin * 2
        let screenshotColWidth = (bodyWidth - gutter) * 0.56
        let instructionsColWidth = (bodyWidth - gutter) * 0.44
        let baCapable = project.mode == .beforeAfter
            && screenshot.beforeImageSize != nil && screenshot.afterImageSize != nil
        let variantsCapable = project.mode == .variants && !screenshot.variantImageSizes.isEmpty
        let baPanelGutter: CGFloat = 16 * s
        let baPanelWidth = (screenshotColWidth - baPanelGutter) / 2
        let screenshotHeight: CGFloat
        if baCapable, let beforeSize = screenshot.beforeImageSize, let afterSize = screenshot.afterImageSize {
            let beforeAspect = beforeSize.height / max(1, beforeSize.width)
            let afterAspect = afterSize.height / max(1, afterSize.width)
            screenshotHeight = max(baPanelWidth * beforeAspect, baPanelWidth * afterAspect)
        } else if variantsCapable {
            let panelCount = screenshot.variantImageSizes.count
            let totalGutters = baPanelGutter * CGFloat(panelCount - 1)
            let singlePanelW = (screenshotColWidth - totalGutters) / CGFloat(panelCount)
            screenshotHeight = screenshot.variantImageSizes.reduce(0 as CGFloat) { height, size in
                let aspect = size.height / max(1, size.width)
                return max(height, singlePanelW * aspect)
            }
        } else {
            let aspect = screenshot.imageSize.height / max(1, screenshot.imageSize.width)
            screenshotHeight = screenshotColWidth * aspect
        }

        let variantLabelMap = Self.instructionsVariantLabelMap(for: project)
        let instructionsHeight = estimateInstructionsHeight(
            confirmed: confirmed,
            columnWidth: instructionsColWidth,
            includeAppliesTo: variantLabelMap != nil,
            correspondences: project.correspondences,
            variantLabels: variantLabelMap ?? [:],
            showLegend: config.showLegend,
            s: s
        )
        let bodyHeight = max(screenshotHeight, instructionsHeight) + margin * 2
        let directiveHeight = project.directives.first.map { directiveBandHeight($0, project: project, width: width, s: s) } ?? 0
        let contentTop = headerHeight + directiveHeight
        let zoomInsets = zoomInsetsToRender(project: project, screenshot: screenshot, config: config)
        let zoomHeight = zoomSectionHeight(insets: zoomInsets, contentWidth: bodyWidth, baCapable: baCapable, s: s)
        guard let measuredHeight = Int(exactly: (contentTop + bodyHeight + zoomHeight + footerHeight).rounded(.up)) else {
            return nil
        }
        let totalHeight = max(1, measuredHeight)
        let device = outputDeviceScale(requested: config.outputScale, width: width, height: CGFloat(totalHeight))
        return Layout(
            logicalWidth: logicalWidth, s: s, margin: margin,
            headerHeight: headerHeight, footerHeight: footerHeight, gutter: gutter,
            bodyWidth: bodyWidth, screenshotColWidth: screenshotColWidth, instructionsColWidth: instructionsColWidth,
            baPanelGutter: baPanelGutter, baPanelWidth: baPanelWidth,
            baCapable: baCapable, variantsCapable: variantsCapable,
            screenshotHeight: screenshotHeight, instructionsHeight: instructionsHeight, bodyHeight: bodyHeight,
            directiveHeight: directiveHeight, contentTop: contentTop, totalHeight: totalHeight, device: device,
            confirmed: confirmed, zoomInsets: zoomInsets
        )
    }
}

import Foundation
import CoreGraphics

// MARK: - Screenshot
extension SheetRenderer {
    /// beforeAfter モードのサブパネル side 種別。各 side が参照する RectValue を選ぶ。
    enum BASide {
        case before
        case after
        func rect(_ annotation: Annotation) -> RectValue? {
            switch self {
            case .before: return annotation.beforeRect
            case .after: return annotation.afterRect
            }
        }
    }

    func drawScreenshotCard(
        _ context: CGContext,
        screenshot: AnnotatedScreenshot,
        project: ProjectDocument,
        card: CGRect,
        zoomInsets: [ZoomInset],
        s: CGFloat
    ) {
        drawCard(context, rect: card, s: s)
        guard let image = screenshot.image else { return }

        // 画像は flip 済み context では上下反転するため、ローカルに再反転して正立描画。
        context.saveGState()
        context.translateBy(x: card.minX, y: card.maxY)
        context.scaleBy(x: 1, y: -1)
        context.draw(image, in: CGRect(x: 0, y: 0, width: card.width, height: card.height))
        context.restoreGState()

        // 画像座標 → カード座標スケール。
        let scale = card.width / max(1, screenshot.imageSize.width)
        let toCard: (CGFloat, CGFloat) -> CGPoint = { x, y in
            CGPoint(x: card.minX + x * scale, y: card.minY + y * scale)
        }
        // P4: パネル単位でバッジ衝突を回避する（同一/近接 rect の複数バッジが重ならないようにする）。
        let tracker = BadgeCollisionTracker()
        // 注釈の表示ラベル（配列順 A1..An）。ループ外で1回だけ計算する。
        let labels = project.annotationDisplayLabels
        for annotation in project.annotations where annotation.status == .confirmed {
            let label = labels[annotation.id] ?? annotation.id
            switch annotation.shape {
            case .arrow:
                guard let callout = annotation.callout else { continue }
                let start = toCard(callout.arrowStart.x, callout.arrowStart.y)
                let end = toCard(callout.arrowEnd.x, callout.arrowEnd.y)
                drawArrow(context, start: start, end: end, annotation: annotation, s: s)
                drawBadge(context, id: label, anchor: start, annotation: annotation, s: s, tracker: tracker)
            case .text:
                guard let r = annotation.targetRect else { continue }
                let anchor = toCard(r.x, r.y)
                // instruction があるときだけチップを描く（空ならバッジのみ）。
                // card を渡してチップがカード外へあふれないよう位置補正する。
                if !annotation.instruction.isEmpty {
                    drawTextChip(context, text: annotation.instruction, anchor: anchor, card: card, s: s)
                }
                // 他形状と同じく必ず ID バッジを併記する（annotated.png と instructions.md を ID で同期、docs/spec/05）。
                drawBadge(context, id: label, anchor: anchor, annotation: annotation, s: s, tracker: tracker)
            case .freehand:
                guard let pts = annotation.pathPoints, pts.count >= 2 else { continue }
                let cardPoints = pts.map { toCard($0.x, $0.y) }
                drawFreehand(context, points: cardPoints, annotation: annotation, s: s)
                // バッジは bbox 左上角（キャンバス描画と対応）。
                let anchor = toCard(annotation.targetRect?.x ?? pts[0].x, annotation.targetRect?.y ?? pts[0].y)
                drawBadge(context, id: label, anchor: anchor, annotation: annotation, s: s, tracker: tracker)
            case .rect:
                // move 注釈（single モード）は移動元 + 移動先 ghost + 方向矢印 + Δ で描く（docs/spec/05）。
                if annotation.type == .move,
                   let src = annotation.targetRect,
                   let dest = annotation.destinationRect {
                    drawMoveAnnotation(
                        context, source: src, dest: dest, delta: annotation.moveDelta,
                        annotation: annotation, label: label, card: card, scale: scale, s: s, tracker: tracker
                    )
                    continue
                }
                guard let r = annotation.targetRect ?? annotation.afterRect ?? annotation.beforeRect else { continue }
                let rectInCard = CGRect(
                    x: card.minX + r.x * scale,
                    y: card.minY + r.y * scale,
                    width: r.width * scale,
                    height: r.height * scale
                )
                drawTargetRect(context, rect: rectInCard, annotation: annotation, s: s)
                drawBadge(context, id: label, anchor: CGPoint(x: rectInCard.minX, y: rectInCard.minY),
                          annotation: annotation, s: s, tracker: tracker)
            }
        }

        // ZoomInset の元領域をスクショ上にマーク（Zoomed Details パネルの Z-id と対応付ける）。
        for inset in zoomInsets {
            guard let crop = inset.afterCropRect ?? inset.beforeCropRect else { continue }
            let rectInCard = CGRect(
                x: card.minX + crop.x * scale,
                y: card.minY + crop.y * scale,
                width: crop.width * scale,
                height: crop.height * scale
            )
            drawZoomCropMarker(context, rect: rectInCard, id: inset.id, s: s)
        }
    }

    /// BEFORE / AFTER サブパネルを描画する。drawScreenshotCard を踏襲し、画像を flip 済み
    /// context 内でローカル再反転して正立描画し、side ごとの rect（before=青 / after=緑）に
    /// 注釈枠 + ID バッジを描く。同一 ID は両パネルで対応する（spec 06「ID 対応ルール」）。
    func drawBeforeAfterPanel(
        _ context: CGContext,
        label: String,
        image: CGImage?,
        imageSize: CGSize,
        project: ProjectDocument,
        card: CGRect,
        side: BASide,
        accentHex: UInt32,
        zoomInsets: [ZoomInset] = [],
        s: CGFloat
    ) {
        drawCard(context, rect: card, s: s)
        guard let image else { return }

        // 画像は flip 済み context では上下反転するため、ローカルに再反転して正立描画。
        // card 高は before/after の最大値なので、カード全面に引き伸ばすとアスペクト比が異なる側で
        // 注釈 y がピクセルとずれる。幅基準の等倍スケール矩形（上端揃え）に限定して描く。
        let drawH = card.width * imageSize.height / max(1, imageSize.width)
        context.saveGState()
        context.translateBy(x: card.minX, y: card.minY + drawH)
        context.scaleBy(x: 1, y: -1)
        context.draw(image, in: CGRect(x: 0, y: 0, width: card.width, height: drawH))
        context.restoreGState()

        // 画像座標 → カード座標スケール（描画矩形と同じ幅基準の等倍スケール）。
        let scale = card.width / max(1, imageSize.width)
        // P4: パネル単位でバッジ衝突を回避する。
        let tracker = BadgeCollisionTracker()
        // 注釈の表示ラベル（配列順 A1..An）。ループ外で1回だけ計算する。
        let labels = project.annotationDisplayLabels
        for annotation in project.annotations where annotation.status == .confirmed {
            guard let r = side.rect(annotation) else { continue }
            let rectInCard = CGRect(
                x: card.minX + r.x * scale,
                y: card.minY + r.y * scale,
                width: r.width * scale,
                height: r.height * scale
            )
            drawBeforeAfterRect(context, rect: rectInCard, annotation: annotation, accentHex: accentHex, s: s)
            // bounds: card — パネル左端付近のバッジが隣パネル上に描かれないようカード内へ収める。
            drawBadge(context, id: labels[annotation.id] ?? annotation.id,
                      anchor: CGPoint(x: rectInCard.minX, y: rectInCard.minY), annotation: annotation, s: s,
                      tracker: tracker, bounds: card)
        }

        // ZoomInset の元領域を side 対応の crop rect でマークする（Zoomed Details パネルの
        // Z-id と対応付ける。single モードの drawScreenshotCard と同じ役割）。
        for inset in zoomInsets {
            guard let crop = side == .before ? inset.beforeCropRect : inset.afterCropRect else { continue }
            let rectInCard = CGRect(
                x: card.minX + crop.x * scale,
                y: card.minY + crop.y * scale,
                width: crop.width * scale,
                height: crop.height * scale
            )
            drawZoomCropMarker(context, rect: rectInCard, id: inset.id, s: s)
        }

        // パネルラベル（左上のチップ）。color のみで意味を伝えないよう必ずテキストを併記する。
        drawPanelLabel(context, text: label, origin: CGPoint(x: card.minX + 8 * s, y: card.minY + 8 * s),
                       accentHex: accentHex, s: s)
    }

    /// variants モード（docs/spec/16）の 1 パネルを描画する。
    /// drawBeforeAfterPanel を踏襲し、variantKey に対応する variantRects を描く。
    func drawVariantPanel(
        _ context: CGContext,
        label: String,
        variantKey: String,
        image: CGImage,
        imageSize: CGSize,
        project: ProjectDocument,
        card: CGRect,
        accentHex: UInt32,
        zoomInsets: [ZoomInset] = [],
        s: CGFloat
    ) {
        drawCard(context, rect: card, s: s)

        // 画像は flip 済み context では上下反転するため、ローカルに再反転して正立描画。
        // card 高は全 variant パネルの最大値なので、カード全面に引き伸ばすとアスペクト比が異なる版で
        // 注釈 y がピクセルとずれる。幅基準の等倍スケール矩形（上端揃え）に限定して描く。
        let drawH = card.width * imageSize.height / max(1, imageSize.width)
        context.saveGState()
        context.translateBy(x: card.minX, y: card.minY + drawH)
        context.scaleBy(x: 1, y: -1)
        context.draw(image, in: CGRect(x: 0, y: 0, width: card.width, height: drawH))
        context.restoreGState()

        // 画像座標 → カード座標スケール（描画矩形と同じ幅基準の等倍スケール）。
        let scale = card.width / max(1, imageSize.width)
        // P4: パネル単位でバッジ衝突を回避する。
        let tracker = BadgeCollisionTracker()
        // 注釈の表示ラベル（配列順 A1..An）。ループ外で1回だけ計算する。
        let labels = project.annotationDisplayLabels
        for annotation in project.annotations where annotation.status == .confirmed {
            guard let vr = annotation.variantRects?.first(where: { $0.variantKey == variantKey }) else { continue }
            let r = vr.rect
            let rectInCard = CGRect(
                x: card.minX + r.x * scale,
                y: card.minY + r.y * scale,
                width: r.width * scale,
                height: r.height * scale
            )
            // callout が版ごとに指定されていれば使い、無ければ注釈共通 callout を参照（仕様 §注釈モデル）。
            drawBeforeAfterRect(context, rect: rectInCard, annotation: annotation, accentHex: accentHex, s: s)
            // bounds: card — 2 枚目以降のパネルでバッジが左隣のパネル上に描かれないようカード内へ収める。
            drawBadge(context, id: labels[annotation.id] ?? annotation.id, anchor: CGPoint(x: rectInCard.minX, y: rectInCard.minY),
                      annotation: annotation, s: s, tracker: tracker, bounds: card)
        }

        // ZoomInset の元領域をこのパネルの variantKey に対応する crop rect でマークする
        // （Zoomed Details パネルの Z-id と対応付ける。drawScreenshotCard と同じ役割）。
        for inset in zoomInsets {
            for entry in inset.variantCropRects ?? [] where entry.variantKey == variantKey {
                let crop = entry.cropRect
                let rectInCard = CGRect(
                    x: card.minX + crop.x * scale,
                    y: card.minY + crop.y * scale,
                    width: crop.width * scale,
                    height: crop.height * scale
                )
                drawZoomCropMarker(context, rect: rectInCard, id: inset.id, s: s)
            }
        }

        // パネルラベル（左上チップ）。色のみに依存しないようラベル文字を必ず表示する（プロダクト原則）。
        drawPanelLabel(context, text: label, origin: CGPoint(x: card.minX + 8 * s, y: card.minY + 8 * s),
                       accentHex: accentHex, s: s)
    }
}

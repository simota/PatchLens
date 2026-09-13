import Foundation
import CoreGraphics

// MARK: - Correspondence（画像をまたぐ基準→対象、docs/spec/17）
extension SheetRenderer {
    /// 基準色（amber）と対象色（violet）を correspondence 描画で使う。
    private static let correspondenceReferenceHex: UInt32 = 0xD97706   // amber-600: 基準（実線）
    private static let correspondenceTargetHex: UInt32   = 0x7C3AED    // violet-700: 対象（破線）

    /// 1 つの Correspondence について、reference/target それぞれの矩形を指定カード上に描く。
    /// 対応する ImageRef の variantKey/role が `imageKey` と一致するエンドポイントのみ描画する。
    /// 描画した端点のカード座標（矩形中心）を返す（パネル跨ぎ矢印の始終点に使う）。
    func drawCorrespondenceOnPanel(
        _ context: CGContext,
        correspondence: Correspondence,
        imageKey: String,           // このパネルが担う variant.key or role.rawValue
        card: CGRect,
        imageSize: CGSize,
        s: CGFloat
    ) -> (referenceCenter: CGPoint?, targetCenter: CGPoint?) {
        let scale = card.width / max(1, imageSize.width)
        var refCenter: CGPoint? = nil
        var tgtCenter: CGPoint? = nil

        // reference 端点
        let refRef = correspondence.reference.imageRef
        let refMatches = (refRef.kind == .variant && refRef.value == imageKey)
                      || (refRef.kind == .role    && refRef.value == imageKey)
        if refMatches {
            let r = correspondence.reference.rect
            let rectInCard = CGRect(x: card.minX + r.x * scale, y: card.minY + r.y * scale,
                                    width: r.width * scale, height: r.height * scale)
            // 基準: 実線・amber
            drawCorrespondenceRect(context, rect: rectInCard, hex: Self.correspondenceReferenceHex, dashed: false, s: s)
            let cid = "\(correspondence.id)"
            drawCorrespondenceBadge(context, id: cid, label: correspondence.parity.label,
                                    targetRect: rectInCard,
                                    bounds: card,
                                    hex: Self.correspondenceReferenceHex, s: s)
            refCenter = CGPoint(x: rectInCard.midX, y: rectInCard.midY)
        }

        // target 端点
        let tgtRef = correspondence.target.imageRef
        let tgtMatches = (tgtRef.kind == .variant && tgtRef.value == imageKey)
                      || (tgtRef.kind == .role    && tgtRef.value == imageKey)
        if tgtMatches {
            let r = correspondence.target.rect
            let rectInCard = CGRect(x: card.minX + r.x * scale, y: card.minY + r.y * scale,
                                    width: r.width * scale, height: r.height * scale)
            // 対象: 破線・violet
            drawCorrespondenceRect(context, rect: rectInCard, hex: Self.correspondenceTargetHex, dashed: true, s: s)
            let cid = "\(correspondence.id)"
            drawCorrespondenceBadge(context, id: cid, label: correspondence.parity.label,
                                    targetRect: rectInCard,
                                    bounds: card,
                                    hex: Self.correspondenceTargetHex, s: s)
            tgtCenter = CGPoint(x: rectInCard.midX, y: rectInCard.midY)
        }

        return (refCenter, tgtCenter)
    }

    /// Correspondence 矩形（塗り薄め + 枠）を描く。dashed=true のとき破線（対象）。
    private func drawCorrespondenceRect(_ context: CGContext, rect: CGRect, hex: UInt32, dashed: Bool, s: CGFloat) {
        let color = BadgeStyle.color(hex)
        context.saveGState()
        context.setFillColor(BadgeStyle.color(hex, alpha: 0.12))
        context.fill(rect)
        context.setStrokeColor(color)
        context.setLineWidth(3.5 * s)
        if dashed {
            context.setLineDash(phase: 0, lengths: [8 * s, 5 * s])
        }
        context.stroke(rect)
        context.restoreGState()
    }

    /// Correspondence バッジ: `C{n}` と parity ラベル（二行チップ）を描く。
    private func drawCorrespondenceBadge(
        _ context: CGContext,
        id: String,
        label: String,
        targetRect: CGRect,
        bounds: CGRect,
        hex: UInt32,
        s: CGFloat
    ) {
        let idFont = monoFont(ofSize: 15 * s, weight: .bold)
        let lblFont = monoFont(ofSize: 11 * s, weight: .semibold)
        let idSize  = measure(id, font: idFont)
        let lblSize = measure(label, font: lblFont)
        let padH: CGFloat = 6 * s
        let padV: CGFloat = 4 * s
        let chipW = max(idSize.width, lblSize.width) + padH * 2
        let chipH = idSize.height + lblSize.height + padV * 2 + 2 * s
        // 対象矩形の外側に配置し、可能な限りパネルカード内に収める。
        let chip = BadgeLayout.outsideBadgeRect(
            target: targetRect,
            badgeSize: CGSize(width: chipW, height: chipH),
            gap: 4 * s,
            bounds: bounds
        )
        let path = CGPath(roundedRect: chip, cornerWidth: 6 * s, cornerHeight: 6 * s, transform: nil)
        context.saveGState()
        context.setShadow(offset: CGSize(width: 0, height: -1 * s), blur: 3 * s,
                          color: CGColor(red: 0, green: 0, blue: 0, alpha: 0.3))
        context.addPath(path)
        context.setFillColor(BadgeStyle.color(hex))
        context.fillPath()
        context.restoreGState()
        // id テキスト
        drawText(id, at: CGPoint(x: chip.minX + padH, y: chip.minY + padV), font: idFont, hex: BadgeStyle.textHex(on: BadgeStyle.color(hex)))
        // parity ラベル
        drawText(label, at: CGPoint(x: chip.minX + padH, y: chip.minY + padV + idSize.height + 2 * s), font: lblFont, hex: BadgeStyle.textHex(on: BadgeStyle.color(hex)))
    }

    /// side 固有のアクセント色（before=青 / after=緑）で注釈矩形を描く。
    func drawBeforeAfterRect(_ context: CGContext, rect: CGRect, annotation: Annotation, accentHex: UInt32, s: CGFloat) {
        let accent = BadgeStyle.color(accentHex)
        context.saveGState()
        context.setFillColor(BadgeStyle.color(accentHex, alpha: 0.14))
        context.fill(rect)
        context.setStrokeColor(accent)
        context.setLineWidth(4 * s)
        // 通常注釈は実線で目立たせ、constraint のみ破線で区別する。
        let isConstraint = annotation.doNotChange || annotation.type == .constraint
        context.setLineDash(phase: 0, lengths: isConstraint ? [6 * s, 5 * s] : [])
        context.stroke(rect)
        context.restoreGState()
    }

    /// BEFORE / AFTER のパネルラベルチップ（アクセント色地 + 白文字）。
    func drawPanelLabel(_ context: CGContext, text: String, origin: CGPoint, accentHex: UInt32, s: CGFloat) {
        let font = monoFont(ofSize: 13 * s, weight: .bold)
        let size = measure(text, font: font)
        let padH: CGFloat = 8 * s
        let padV: CGFloat = 4 * s
        let chip = CGRect(x: origin.x, y: origin.y, width: size.width + padH * 2, height: size.height + padV * 2)
        let path = CGPath(roundedRect: chip, cornerWidth: 6 * s, cornerHeight: 6 * s, transform: nil)
        context.saveGState()
        context.addPath(path)
        context.setFillColor(BadgeStyle.color(accentHex))
        context.fillPath()
        context.restoreGState()
        drawText(text, at: CGPoint(x: chip.minX + padH, y: chip.minY + padV), font: font, hex: BadgeStyle.textHex(on: BadgeStyle.color(accentHex)))
    }

    /// ZoomInset の元領域マーカー: 緑の破線枠 + 拡大鏡グリフ + Z-id ラベル（ZoomInsetLayerView と対応）。
    func drawZoomCropMarker(_ context: CGContext, rect: CGRect, id: String, s: CGFloat) {
        let green = BadgeStyle.color(0x22C55E)
        context.saveGState()
        context.setFillColor(green.copy(alpha: 0.08) ?? green)
        context.fill(rect)
        context.setStrokeColor(green)
        context.setLineWidth(2.5 * s)
        context.setLineDash(phase: 0, lengths: [8 * s, 5 * s])
        context.stroke(rect)
        context.restoreGState()

        // Z-id ラベル（枠の左上外側）。
        let font = monoFont(ofSize: 12 * s, weight: .bold)
        let size = measure(id, font: font)
        let pad: CGFloat = 4 * s
        let chip = CGRect(x: rect.minX, y: max(0, rect.minY - size.height - pad * 2),
                          width: size.width + pad * 2, height: size.height + pad)
        context.saveGState()
        context.setFillColor(green)
        context.fill(chip)
        context.restoreGState()
        drawText(id, at: CGPoint(x: chip.minX + pad, y: chip.minY + pad / 2),
                 font: font, hex: BadgeStyle.textHex(on: green))
    }

    /// Correspondence 用パネル跨ぎ矢印: 白ハロー + amber 軸 + 矢じり。
    /// 既存の drawArrow は Annotation を必須とするため、correspondence 専用に独立させる。
    func drawCorrespondenceArrow(_ context: CGContext, from: CGPoint, to: CGPoint, s: CGFloat) {
        let color = BadgeStyle.color(0xD97706)  // amber-600（基準色）
        let dx = to.x - from.x
        let dy = to.y - from.y
        let theta = atan2(dy, dx)
        let headLen: CGFloat = 14 * s
        let headAngle: CGFloat = 28 * .pi / 180
        let p1 = CGPoint(x: to.x - headLen * cos(theta - headAngle), y: to.y - headLen * sin(theta - headAngle))
        let p2 = CGPoint(x: to.x - headLen * cos(theta + headAngle), y: to.y - headLen * sin(theta + headAngle))

        // 白ハロー（軸）。
        context.saveGState()
        context.setStrokeColor(CGColor(red: 1, green: 1, blue: 1, alpha: 0.70))
        context.setLineWidth(5 * s)
        context.setLineCap(.round)
        context.move(to: from)
        context.addLine(to: to)
        context.strokePath()
        context.restoreGState()

        // amber 軸（破線でパネル跨ぎと分かりやすくする）。
        context.saveGState()
        context.setStrokeColor(color)
        context.setLineWidth(3 * s)
        context.setLineCap(.round)
        context.setLineDash(phase: 0, lengths: [10 * s, 5 * s])
        context.move(to: from)
        context.addLine(to: to)
        context.strokePath()
        context.restoreGState()

        // 矢じり（塗りつぶし三角）。
        context.saveGState()
        context.setFillColor(color)
        context.move(to: to)
        context.addLine(to: p1)
        context.addLine(to: p2)
        context.closePath()
        context.fillPath()
        context.restoreGState()
    }
}

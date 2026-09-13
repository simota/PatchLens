import Foundation
import CoreGraphics
import AppKit

// MARK: - Annotation overlays (arrow / text chip / target rect / move / badge)
extension SheetRenderer {
    /// 矢印（白ハロー + 本体色の軸 + 塗りつぶし三角の矢じり）を描画する。
    func drawArrow(_ context: CGContext, start: CGPoint, end: CGPoint, annotation: Annotation, s: CGFloat) {
        let color = BadgeStyle.fillColor(for: annotation)
        let dx = end.x - start.x
        let dy = end.y - start.y
        let theta = atan2(dy, dx)
        let headLen: CGFloat = 14 * s
        let headAngle: CGFloat = 28 * .pi / 180
        let p1 = CGPoint(x: end.x - headLen * cos(theta - headAngle), y: end.y - headLen * sin(theta - headAngle))
        let p2 = CGPoint(x: end.x - headLen * cos(theta + headAngle), y: end.y - headLen * sin(theta + headAngle))

        // 白ハロー（軸）。
        context.saveGState()
        context.setStrokeColor(CGColor(red: 1, green: 1, blue: 1, alpha: 0.70))
        context.setLineWidth(5 * s)
        context.setLineCap(.round)
        context.move(to: start)
        context.addLine(to: end)
        context.strokePath()
        context.restoreGState()

        // 本体色（軸）。
        context.saveGState()
        context.setStrokeColor(color)
        context.setLineWidth(3 * s)
        context.setLineCap(.round)
        context.move(to: start)
        context.addLine(to: end)
        context.strokePath()
        context.restoreGState()

        // 矢じり（塗りつぶし三角）。
        context.saveGState()
        context.setFillColor(color)
        context.move(to: end)
        context.addLine(to: p1)
        context.addLine(to: p2)
        context.closePath()
        context.fillPath()
        context.restoreGState()
    }

    /// 自由曲線（白ハロー + 本体色の折れ線）を描画する。点列はカード座標。arrow と統一の 2 パス。
    func drawFreehand(_ context: CGContext, points: [CGPoint], annotation: Annotation, s: CGFloat) {
        guard let first = points.first, points.count >= 2 else { return }
        let color = BadgeStyle.fillColor(for: annotation)

        func strokePath(width: CGFloat, color strokeColor: CGColor) {
            context.saveGState()
            context.setStrokeColor(strokeColor)
            context.setLineWidth(width)
            context.setLineCap(.round)
            context.setLineJoin(.round)
            context.move(to: first)
            for p in points.dropFirst() { context.addLine(to: p) }
            context.strokePath()
            context.restoreGState()
        }

        strokePath(width: 6 * s, color: CGColor(red: 1, green: 1, blue: 1, alpha: 0.70))
        strokePath(width: 4 * s, color: color)
    }

    /// テキストラベルのチップ（白地 + 青枠 + 影）を描画し、instruction を内部に描く。
    /// `card` が渡されたとき、チップがカード外へあふれないよう右端/下端で位置を補正する
    /// （+HumanReadable の吹き出し配置と同じ補正規則）。
    func drawTextChip(_ context: CGContext, text: String, anchor: CGPoint, card: CGRect? = nil, s: CGFloat) {
        let font = NSFont.systemFont(ofSize: 15 * s, weight: .medium)
        let maxTextWidth: CGFloat = 280 * s
        let padH: CGFloat = 10 * s
        let padV: CGFloat = 6 * s
        let bounds = (text as NSString).boundingRect(
            with: CGSize(width: maxTextWidth, height: .greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading],
            attributes: [.font: font]
        )
        let textW = min(maxTextWidth, ceil(bounds.width))
        let textH = ceil(bounds.height)
        let chipW = textW + padH * 2
        let chipH = textH + padV * 2
        var origin = CGPoint(x: anchor.x + 4 * s, y: anchor.y + 4 * s)
        if let card {
            // カード内に収まる位置に補正。右にはみ出すなら左へ、下にはみ出すなら上へ。
            if origin.x + chipW > card.maxX - 4 * s {
                origin.x = max(card.minX + 4 * s, anchor.x - chipW - 4 * s)
            }
            if origin.y + chipH > card.maxY - 4 * s {
                origin.y = max(card.minY + 4 * s, anchor.y - chipH - 4 * s)
            }
        }
        let chipRect = CGRect(origin: origin, size: CGSize(width: chipW, height: chipH))
        let cornerR: CGFloat = 10 * s
        let path = CGPath(roundedRect: chipRect, cornerWidth: cornerR, cornerHeight: cornerR, transform: nil)

        // 影 + 白地。
        context.saveGState()
        context.setShadow(offset: CGSize(width: 0, height: -2 * s), blur: 6 * s,
                          color: CGColor(red: 0, green: 0, blue: 0, alpha: 0.30))
        context.addPath(path)
        context.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 0.92))
        context.fillPath()
        context.restoreGState()

        // 青枠。
        context.saveGState()
        context.addPath(path)
        context.setStrokeColor(BadgeStyle.color(0x2563EB))
        context.setLineWidth(1.5 * s)
        context.strokePath()
        context.restoreGState()

        drawText(text, at: CGPoint(x: origin.x + padH, y: origin.y + padV),
                 font: font, hex: 0x0F172A, maxWidth: textW)
    }

    func drawTargetRect(_ context: CGContext, rect: CGRect, annotation: Annotation, s: CGFloat) {
        let fill = BadgeStyle.fillColor(for: annotation)
        context.saveGState()
        context.setFillColor(fill.copy(alpha: 0.14) ?? fill)
        context.fill(rect)
        context.setStrokeColor(fill)
        context.setLineWidth(4 * s)
        // 通常注釈は実線で目立たせ、constraint のみ破線で区別する（色だけに依存しない）。
        let isConstraint = annotation.doNotChange || annotation.type == .constraint
        context.setLineDash(phase: 0, lengths: isConstraint ? [6 * s, 5 * s] : [])
        context.stroke(rect)
        context.restoreGState()
    }

    /// move 注釈を出力シートに描く: 移動元（実線）+ 移動先 ghost（破線・同寸）+ 中心を結ぶ方向矢印
    /// + Δ ラベル + バッジ（移動元 `A5` / 移動先 `A5→`）。座標はすべてカード座標（top-left）。
    func drawMoveAnnotation(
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

        // 移動元: 実線 + 塗り薄め。
        context.saveGState()
        context.setFillColor(color.copy(alpha: 0.14) ?? color)
        context.fill(srcRect)
        context.setStrokeColor(color)
        context.setLineWidth(4 * s)
        context.stroke(srcRect)
        context.restoreGState()

        // 移動先: ghost（破線 + ごく薄い塗り）。
        context.saveGState()
        context.setFillColor(color.copy(alpha: 0.10) ?? color)
        context.fill(destRect)
        context.setStrokeColor(color)
        context.setLineWidth(3 * s)
        context.setLineDash(phase: 0, lengths: [6 * s, 4 * s])
        context.stroke(destRect)
        context.restoreGState()

        // 方向矢印（移動元中心 → 移動先中心）。
        let srcCenter = CGPoint(x: srcRect.midX, y: srcRect.midY)
        let destCenter = CGPoint(x: destRect.midX, y: destRect.midY)
        drawArrow(context, start: srcCenter, end: destCenter, annotation: annotation, s: s)

        // Δ ラベル（矢印中点）。
        if let delta {
            let mid = CGPoint(x: (srcCenter.x + destCenter.x) / 2, y: (srcCenter.y + destCenter.y) / 2)
            drawDeltaChip(context, delta: delta, center: mid, s: s)
        }

        // バッジ: 移動元 / 移動先（→ サフィックス）。衝突回避は tracker 共有で行う。
        drawBadge(context, id: label, anchor: CGPoint(x: srcRect.minX, y: srcRect.minY),
                  annotation: annotation, s: s, tracker: tracker)
        drawBadge(context, id: "\(label)\u{2192}", anchor: CGPoint(x: destRect.minX, y: destRect.minY),
                  annotation: annotation, s: s, tracker: tracker)
    }

    /// Δ ラベルチップ（白地 + 影）。center を中心に配置する。
    private func drawDeltaChip(_ context: CGContext, delta: MoveDelta, center: CGPoint, s: CGFloat) {
        let text = "\u{0394} \(signed(delta.dx)), \(signed(delta.dy))"
        let font = monoFont(ofSize: 12 * s, weight: .semibold)
        let size = measure(text, font: font)
        let padH: CGFloat = 6 * s
        let padV: CGFloat = 3 * s
        let chip = CGRect(x: center.x - size.width / 2 - padH, y: center.y - size.height / 2 - padV,
                          width: size.width + padH * 2, height: size.height + padV * 2)
        let path = CGPath(roundedRect: chip, cornerWidth: 6 * s, cornerHeight: 6 * s, transform: nil)
        context.saveGState()
        context.setShadow(offset: CGSize(width: 0, height: -1 * s), blur: 3 * s,
                          color: CGColor(red: 0, green: 0, blue: 0, alpha: 0.25))
        context.addPath(path)
        context.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 0.92))
        context.fillPath()
        context.restoreGState()
        drawText(text, at: CGPoint(x: chip.minX + padH, y: chip.minY + padV), font: font, hex: 0x0F172A)
    }

    private func signed(_ value: CGFloat) -> String {
        let v = Int(value.rounded())
        return v >= 0 ? "+\(v)" : "\(v)"
    }

    /// ID バッジを描画する共有ヘルパー。anchor は矩形左上角（top-left 座標）。
    /// `tracker` を渡すと、同一描画パス内で既に確定したバッジと交差しないよう下方向へずらして
    /// 衝突を回避する（P4: 同一/近接 rect の複数バッジが重ならないようにする）。
    /// `bounds` はバッジを収めるパネル/カード矩形。beforeAfter の AFTER パネルや variants の
    /// 2 枚目以降ではシート原点（0,0）ではなくパネル左端を基準にはみ出し判定しないと、
    /// 隣のパネルにバッジが描かれてしまう（Correspondence バッジの bounds: card と同じ考え方）。
    func drawBadge(
        _ context: CGContext,
        id: String,
        anchor: CGPoint,
        annotation: Annotation,
        s: CGFloat,
        tracker: BadgeCollisionTracker? = nil,
        bounds: CGRect? = nil
    ) {
        let font = monoFont(ofSize: 18 * s, weight: .bold)
        let textSize = measure(id, font: font)
        let paddingH: CGFloat = 9 * s
        let paddingV: CGFloat = 6 * s
        let w = max(38 * s, textSize.width + paddingH * 2)
        let h = max(30 * s, textSize.height + paddingV * 2)
        let cornerR: CGFloat = 8 * s
        // 左上角の外側へオフセット (-4,-4)、はみ出す場合は右上 (+4,-4)。
        // bounds があるときはパネル左端/上端を基準に判定し、最後に右端へもクランプする。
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
            // step = バッジ高さ + gap。最初の空き位置で停止し、元アンカー近傍に留める。
            badgeRect = BadgeLayout.resolvedBadgeOrigin(
                desired: badgeRect, placed: &tracker.placed, step: h + 4 * s
            )
        }

        context.saveGState()
        let path = CGPath(roundedRect: badgeRect, cornerWidth: cornerR, cornerHeight: cornerR, transform: nil)
        // 影。
        context.setShadow(offset: CGSize(width: 0, height: -1 * s), blur: 4 * s,
                          color: CGColor(red: 0, green: 0, blue: 0, alpha: 0.35))
        context.addPath(path)
        context.setFillColor(BadgeStyle.fillColor(for: annotation))
        context.fillPath()
        context.restoreGState()

        // 白アウトライン。
        context.saveGState()
        context.addPath(path)
        context.setStrokeColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        context.setLineWidth(2.5 * s)
        context.strokePath()
        context.restoreGState()

        drawText(id,
                 at: CGPoint(x: badgeRect.minX + (w - textSize.width) / 2,
                             y: badgeRect.minY + (h - textSize.height) / 2),
                 font: font, hex: BadgeStyle.textHex(on: BadgeStyle.fillColor(for: annotation)))
    }
}

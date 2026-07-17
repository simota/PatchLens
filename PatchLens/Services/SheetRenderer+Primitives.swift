import CoreGraphics

// MARK: - Primitives
extension SheetRenderer {
    func drawCard(_ context: CGContext, rect: CGRect, s: CGFloat) {
        context.saveGState()
        let cornerR = 8 * s
        let path = CGPath(roundedRect: rect, cornerWidth: cornerR, cornerHeight: cornerR, transform: nil)
        context.addPath(path)
        context.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        context.fillPath()
        context.addPath(path)
        context.setStrokeColor(BadgeStyle.color(0xE2E8F0))
        context.setLineWidth(1 * s)
        context.strokePath()
        context.restoreGState()
    }

    func fill(_ context: CGContext, rect: CGRect, hex: UInt32) {
        context.saveGState()
        context.setFillColor(BadgeStyle.color(hex))
        context.fill(rect)
        context.restoreGState()
    }

    func stroke(_ context: CGContext, from: CGPoint, to: CGPoint, hex: UInt32, width: CGFloat) {
        context.saveGState()
        context.setStrokeColor(BadgeStyle.color(hex))
        context.setLineWidth(width)
        context.move(to: from)
        context.addLine(to: to)
        context.strokePath()
        context.restoreGState()
    }
}

import Foundation
import CoreGraphics
import AppKit

// MARK: - Text (NSAttributedString in flipped context)
extension SheetRenderer {
    func drawText(_ string: String, at point: CGPoint, font: NSFont, hex: UInt32,
                  maxWidth: CGFloat? = nil, alignment: NSTextAlignment = .left) {
        drawText(string, at: point, font: font, cgColor: BadgeStyle.color(hex),
                 maxWidth: maxWidth, alignment: alignment)
    }

    func drawText(_ string: String, at point: CGPoint, font: NSFont, cgColor: CGColor,
                  maxWidth: CGFloat? = nil, alignment: NSTextAlignment = .left) {
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = alignment
        paragraph.lineBreakMode = .byWordWrapping
        let attrs: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: NSColor(cgColor: cgColor) ?? .white,
            .paragraphStyle: paragraph
        ]
        let attributed = NSAttributedString(string: string, attributes: attrs)
        if let maxWidth {
            attributed.draw(with: CGRect(x: point.x, y: point.y, width: maxWidth, height: 10_000),
                            options: [.usesLineFragmentOrigin], context: nil)
        } else {
            attributed.draw(at: point)
        }
    }

    func measure(_ string: String, font: NSFont) -> CGSize {
        (string as NSString).size(withAttributes: [.font: font])
    }

    func wrappedLineCount(_ string: String, font: NSFont, maxWidth: CGFloat) -> Int {
        guard maxWidth > 0 else { return 1 }
        let bounding = (string as NSString).boundingRect(
            with: CGSize(width: maxWidth, height: .greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading],
            attributes: [.font: font]
        )
        let lineHeight = font.ascender - font.descender + font.leading
        return max(1, Int((bounding.height / max(1, lineHeight)).rounded(.up)))
    }

    func monoFont(ofSize size: CGFloat, weight: NSFont.Weight = .regular) -> NSFont {
        NSFont.monospacedSystemFont(ofSize: size, weight: weight)
    }

    /// 左上原点・y 下方向の flip 済み CGContext を作る。
    /// ビットマップは logical ×  device 倍のピクセル数で確保し、CTM を設定して
    /// 論理座標（0…width, 0…height）でのすべての描画が高密度ビットマップに正しく落ちるようにする。
    ///
    /// CTM の詳細:
    ///   1. translateBy(0, pixelH)  — CGContext 既定の左下原点を上端にずらす
    ///   2. scaleBy(1, -1)          — y 軸を反転して top-left 座標系にする
    ///   3. scaleBy(device, device) — 論理ポイントをデバイスピクセルに拡大
    ///
    /// ステップ 3 の後、論理点 (lx, ly) は実ピクセル (lx*device, ly*device) に対応する。
    /// drawScreenshotCard のローカル再反転（translateBy(card.minX, card.maxY) + scaleBy(1,-1)）は
    /// 論理座標内で行われるため、device 倍率は既に CTM に折り込まれており正しく動作する。
    func makeFlippedContext(width: Int, height: Int, device: CGFloat = 1.0) -> CGContext? {
        let pixelW = Int((CGFloat(width)  * device).rounded())
        let pixelH = Int((CGFloat(height) * device).rounded())
        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        guard let context = CGContext(
            data: nil,
            width: pixelW,
            height: pixelH,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        // top-left flip（スケール済みピクセル高さ基準）
        context.translateBy(x: 0, y: CGFloat(pixelH))
        context.scaleBy(x: 1, y: -1)
        // 論理座標 → ピクセル座標へのスケール
        context.scaleBy(x: device, y: device)
        return context
    }
}

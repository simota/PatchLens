import Foundation
import CoreGraphics

/// 注釈 ID バッジ／対象矩形の配色トークン（Muse 由来・docs/spec/05）。
/// キャンバスと書き出しで同じ意味色を共有し、色のみで意味を表さず必ず ID テキストを併用する。
enum BadgeStyle {
    /// sRGB 16進数から CGColor を生成する。
    /// `CGColor(red:green:blue:alpha:)` は Generic RGB になり、sRGB の描画先で別の色へ変換されるため使わない。
    static func color(_ hex: UInt32, alpha: CGFloat = 1.0) -> CGColor {
        CGColor(
            srgbRed: CGFloat((hex >> 16) & 0xFF) / 255.0,
            green: CGFloat((hex >> 8) & 0xFF) / 255.0,
            blue: CGFloat(hex & 0xFF) / 255.0,
            alpha: alpha
        )
    }

    /// 不透明なバッジ背景に対し、sRGB 相対輝度から高い方の白/黒コントラストを選ぶ。
    /// 半透明の背景は背後の画像に依存するため、ID バッジは不透明で描画する。
    static func textHex(on background: CGColor) -> UInt32 {
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let converted = background.converted(to: space, intent: .defaultIntent, options: nil),
              let components = converted.components, components.count >= 3 else {
            return 0xFFFFFF
        }
        func linear(_ value: CGFloat) -> Double {
            let channel = Double(min(1, max(0, value)))
            return channel <= 0.04045 ? channel / 12.92 : pow((channel + 0.055) / 1.055, 2.4)
        }
        let luminance = 0.2126 * linear(components[0])
            + 0.7152 * linear(components[1])
            + 0.0722 * linear(components[2])
        let blackContrast = (luminance + 0.05) / 0.05
        let whiteContrast = 1.05 / (luminance + 0.05)
        return blackContrast >= whiteContrast ? 0x000000 : 0xFFFFFF
    }

    static func textColor(on background: CGColor) -> CGColor {
        color(textHex(on: background))
    }

    /// バッジ塗り色。constraint / doNotChange は紫、それ以外は優先度色。
    static func fillColor(for annotation: Annotation) -> CGColor {
        if annotation.doNotChange || annotation.type == .constraint {
            return color(0x7C3AED)
        }
        switch annotation.priority {
        case .high: return color(0xEA580C)
        case .medium: return color(0x2563EB)
        case .low: return color(0x6B7280)
        }
    }

    /// バッジ枠線色。
    static func strokeColor(for annotation: Annotation) -> CGColor {
        if annotation.doNotChange || annotation.type == .constraint {
            return color(0x5B21B6)
        }
        switch annotation.priority {
        case .high: return color(0xC2410C)
        case .medium: return color(0x1D4ED8)
        case .low: return color(0x4B5563)
        }
    }
}

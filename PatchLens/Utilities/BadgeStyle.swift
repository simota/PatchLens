import CoreGraphics

/// 注釈 ID バッジ／対象矩形の配色トークン（Muse 由来・docs/spec/05）。
/// キャンバスと書き出しで同じ意味色を共有し、色のみで意味を表さず必ず ID テキストを併用する。
enum BadgeStyle {
    /// sRGB 16進数から CGColor を生成する。
    static func color(_ hex: UInt32, alpha: CGFloat = 1.0) -> CGColor {
        CGColor(
            red: CGFloat((hex >> 16) & 0xFF) / 255.0,
            green: CGFloat((hex >> 8) & 0xFF) / 255.0,
            blue: CGFloat(hex & 0xFF) / 255.0,
            alpha: alpha
        )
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

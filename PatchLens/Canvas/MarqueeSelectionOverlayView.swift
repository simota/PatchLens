import SwiftUI

/// ラバーバンド（囲み選択 / Marquee selection）のビュー
public struct MarqueeSelectionOverlayView: View {
    public let rect: CGRect

    public init(rect: CGRect) {
        self.rect = rect
    }

    public var body: some View {
        ZStack(alignment: .topLeading) {
            Rectangle()
                .fill(Color.accentColor.opacity(0.15))
            Rectangle()
                .stroke(Color.accentColor, style: StrokeStyle(lineWidth: 1, dash: [4, 4]))
        }
        .frame(width: rect.width, height: rect.height)
        .position(x: rect.midX, y: rect.midY)
        .allowsHitTesting(false)
    }
}

import SwiftUI

/// スマートスナップのガイド線を表示するオーバーレイレイヤー
public struct SnapGuideLayerView: View {
    public let guides: [SnapGuide]

    public init(guides: [SnapGuide]) {
        self.guides = guides
    }

    public var body: some View {
        GeometryReader { proxy in
            Path { path in
                for guide in guides {
                    switch guide.orientation {
                    case .vertical:
                        let startY = guide.start ?? 0
                        let endY = guide.end ?? proxy.size.height
                        path.move(to: CGPoint(x: guide.position, y: startY))
                        path.addLine(to: CGPoint(x: guide.position, y: endY))
                    case .horizontal:
                        let startX = guide.start ?? 0
                        let endX = guide.end ?? proxy.size.width
                        path.move(to: CGPoint(x: startX, y: guide.position))
                        path.addLine(to: CGPoint(x: endX, y: guide.position))
                    }
                }
            }
            .stroke(
                Color.accentColor,
                style: StrokeStyle(lineWidth: 1.5, dash: [4, 3])
            )
        }
        .allowsHitTesting(false)
    }
}

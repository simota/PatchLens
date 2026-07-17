import SwiftUI

/// ドラッグ中の軌跡をビュー座標で重ねる一時プレビュー。確定前に終点・形状を示す（docs/spec/05）。
/// 形は確定描画と揃え、半透明＋破線で「未確定」を示す。ヒットテストは透過。
struct DragPreviewLayer: View {
    let tool: CanvasTool
    let start: CGPoint
    let current: CGPoint

    private var viewRect: CGRect {
        CGRect(
            x: min(start.x, current.x),
            y: min(start.y, current.y),
            width: abs(current.x - start.x),
            height: abs(current.y - start.y)
        )
    }

    var body: some View {
        ZStack(alignment: .topLeading) {
            switch tool {
            case .rectangle:
                rectPreview(color: Color(cgColor: BadgeStyle.color(0x2563EB)))
            case .zoomInset:
                rectPreview(color: Color(cgColor: BadgeStyle.color(0x22C55E)))
            case .constraint:
                rectPreview(color: Color(cgColor: BadgeStyle.color(0x7C3AED)))
            case .redaction:
                // RedactionLayerView がドラッグ中プレビューを描くため DragPreviewLayer では省略する。
                EmptyView()
            case .arrow:
                arrowPreview(color: Color(cgColor: BadgeStyle.color(0x2563EB)))
            case .move:
                arrowPreview(color: Color(cgColor: BadgeStyle.color(0x2563EB)))
            case .correspondence:
                // correspondence ツール: 1段階目/2段階目共に矩形プレビューをオレンジで表示する。
                rectPreview(color: Color(cgColor: BadgeStyle.color(0xF97316)))
            case .freehand:
                // ライブ軌跡は点列を必要とするため AnnotatedCanvasView 側のオーバーレイで描く。
                EmptyView()
            case .select, .pin, .text, .pan, .relation:
                EmptyView()
            }
        }
        .allowsHitTesting(false)
    }

    @ViewBuilder
    private func rectPreview(color: Color) -> some View {
        Rectangle()
            .stroke(color, style: StrokeStyle(lineWidth: 2, dash: [6, 4]))
            .background(Rectangle().fill(color.opacity(0.10)))
            .frame(width: viewRect.width, height: viewRect.height)
            .position(x: viewRect.midX, y: viewRect.midY)
    }

    @ViewBuilder
    private func arrowPreview(color: Color) -> some View {
        ArrowShaft(start: start, end: current)
            .stroke(.white.opacity(0.70), style: StrokeStyle(lineWidth: 5, lineCap: .round))
        ArrowHead(start: start, end: current, length: 14, angle: 28)
            .fill(.white.opacity(0.70))
        ArrowShaft(start: start, end: current)
            .stroke(color, style: StrokeStyle(lineWidth: 3, lineCap: .round, dash: [7, 4]))
        ArrowHead(start: start, end: current, length: 14, angle: 28)
            .fill(color)
    }
}

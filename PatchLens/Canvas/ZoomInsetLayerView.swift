import SwiftUI

/// ZoomInset（拡大表示の切り出し領域）をキャンバス上にマーカー表示するレイヤー。
/// 切り出し矩形を緑の破線枠 + 半透明塗り + 虫眼鏡グリフ + Z-ID で示す（docs/spec/05）。
struct ZoomInsetLayerView: View {
    @EnvironmentObject private var viewModel: ProjectViewModel
    let mapper: CoordinateMapper
    /// このレイヤーが属するパネルの役割。座標系はパネルごとに独立しているため、
    /// before パネルに afterCropRect を描いてはならない（addZoomInset の格納規則と対応）。
    let rectRole: AnnotationRectRole

    init(mapper: CoordinateMapper = CoordinateMapper(), rectRole: AnnotationRectRole = .target) {
        self.mapper = mapper
        self.rectRole = rectRole
    }

    private static let markerColor = Color(cgColor: BadgeStyle.color(0x22C55E))

    var body: some View {
        ZStack(alignment: .topLeading) {
            ForEach(viewModel.project.zoomInsets) { inset in
                if let rect = cropRect(for: inset) {
                    marker(for: inset, rect: mapper.imageToView(rect))
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .allowsHitTesting(false)
    }

    private func cropRect(for inset: ZoomInset) -> RectValue? {
        switch rectRole {
        case .before: return inset.beforeCropRect
        case .after: return inset.afterCropRect
        case .target: return inset.afterCropRect ?? inset.beforeCropRect
        case .variant(let key):
            return inset.variantCropRects?.first(where: { $0.variantKey == key })?.cropRect
        }
    }

    @ViewBuilder
    private func marker(for inset: ZoomInset, rect: CGRect) -> some View {
        Rectangle()
            .stroke(Self.markerColor, style: StrokeStyle(lineWidth: 2.5, dash: [8, 5]))
            .background(Rectangle().fill(Self.markerColor.opacity(0.08)))
            .frame(width: rect.width, height: rect.height)
            .position(x: rect.midX, y: rect.midY)

        // 小さな crop でもグリフと ID が衝突しないよう、固定 pt の 1 チップへまとめる。
        let label = "⊕ " + inset.id
        let badgeRect = BadgeLayout.canvasBadgeRect(target: rect, label: label, bounds: mapper.viewBounds)
        Label(inset.id, systemImage: "plus.magnifyingglass")
            .font(.system(size: 12, weight: .semibold, design: .monospaced))
            .foregroundStyle(Color(cgColor: BadgeStyle.textColor(on: BadgeStyle.color(0x22C55E))))
            .frame(width: badgeRect.width, height: badgeRect.height)
            .background(Self.markerColor, in: RoundedRectangle(cornerRadius: 6))
            .overlay(RoundedRectangle(cornerRadius: 6).stroke(.white, lineWidth: 1))
            .position(x: badgeRect.midX, y: badgeRect.midY)
    }
}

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

        Image(systemName: "plus.magnifyingglass")
            .font(.system(size: 16, weight: .semibold))
            .foregroundStyle(Self.markerColor)
            .position(x: rect.minX + 12, y: rect.minY + 12)

        Text(inset.id)
            .font(.system(size: 12, weight: .semibold, design: .monospaced))
            .foregroundStyle(Self.markerColor)
            .position(x: rect.maxX - 16, y: rect.minY + 10)
    }
}

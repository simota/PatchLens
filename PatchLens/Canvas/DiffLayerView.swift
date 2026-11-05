import SwiftUI

/// DiffEngine が抽出した差分候補をハイライト表示するレイヤー。
/// `single` モードは `afterRect ?? beforeRect`、`beforeAfter` モードは before/after
/// パネルでそれぞれ `beforeRect` / `afterRect` を描画する（docs/spec/06）。
struct DiffLayerView: View {
    @EnvironmentObject private var viewModel: ProjectViewModel
    let mapper: CoordinateMapper
    /// 描画対象の矩形役割。既定は single モードの fallback（after 優先）。
    let rectRole: AnnotationRectRole

    init(mapper: CoordinateMapper = CoordinateMapper(), rectRole: AnnotationRectRole = .target) {
        self.mapper = mapper
        self.rectRole = rectRole
    }

    var body: some View {
        ZStack(alignment: .topLeading) {
            ForEach(viewModel.project.diffGroups) { group in
                if group.status == .candidate, let rect = rect(for: group) {
                    let viewRect = mapper.imageToView(rect)
                    // 統合対象として選択中の候補は実線・太線にし、色の濃淡だけに頼らず選択を示す。
                    let isSelectedForMerge = viewModel.selectedDiffGroupIDs.contains(group.id)
                    Rectangle()
                        .stroke(
                            Color.yellow.opacity(isSelectedForMerge ? 1 : max(0.35, group.confidence)),
                            style: isSelectedForMerge
                                ? StrokeStyle(lineWidth: 3)
                                : StrokeStyle(lineWidth: 2, dash: [5, 4])
                        )
                        .frame(width: viewRect.width, height: viewRect.height)
                        .position(x: viewRect.midX, y: viewRect.midY)

                    // 左上端でも ID 全体を表示し、候補領域そのものを覆わない。
                    let badgeRect = BadgeLayout.canvasBadgeRect(target: viewRect, label: group.id, bounds: mapper.viewBounds)
                    diffBadge(group.id)
                        .position(x: badgeRect.midX, y: badgeRect.midY)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .allowsHitTesting(false)
    }

    /// 差分候補の ID チップ（黄色地・黒文字）。
    private func diffBadge(_ id: String) -> some View {
        Text(id)
            .font(.system(size: 12, weight: .bold, design: .monospaced))
            .foregroundStyle(.black)
            .frame(width: BadgeLayout.estimatedBadgeSize(for: id).width,
                   height: BadgeLayout.estimatedBadgeSize(for: id).height)
            .background(
                RoundedRectangle(cornerRadius: 4)
                    .fill(Color.yellow)
                    .overlay(RoundedRectangle(cornerRadius: 4).stroke(.black.opacity(0.5), lineWidth: 1))
            )
    }

    /// このパネルで差分候補が描画に使う矩形（役割に応じて選択）。
    private func rect(for group: DiffGroup) -> RectValue? {
        switch rectRole {
        case .target: return group.afterRect ?? group.beforeRect
        case .before: return group.beforeRect
        case .after: return group.afterRect
        case .variant: return nil  // variants パネルでは DiffGroup は使わない（docs/spec/16）。
        }
    }
}

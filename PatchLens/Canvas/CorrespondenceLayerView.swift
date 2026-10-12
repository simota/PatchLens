import SwiftUI

/// 確定済み Correspondence の reference/target 矩形をパネルに薄くオーバーレイするレイヤー。
/// reference はオレンジ実線、target は破線で描き、色だけに依存せず ID バッジで種別を示す
/// （矢印は出力 PNG 側が担当するため UI 層では簡素表示にとどめる）。
/// `imageRefFilter` に一致するエンドポイントの矩形のみ描く（パネルごとに独立して呼ぶ想定）。
struct CorrespondenceLayerView: View {
    @EnvironmentObject private var viewModel: ProjectViewModel
    let mapper: CoordinateMapper
    /// このパネルが対応する ImageRef。nil のときは全 Correspondence を描く（single モード想定）。
    let imageRefFilter: ImageRef?

    init(mapper: CoordinateMapper = CoordinateMapper(), imageRefFilter: ImageRef? = nil) {
        self.mapper = mapper
        self.imageRefFilter = imageRefFilter
    }

    /// reference エンドポイント色（オレンジ）。
    private static let referenceColor = BadgeStyle.color(0xF97316)
    /// target エンドポイント色（紫）。
    private static let targetColor    = BadgeStyle.color(0x8B5CF6)

    var body: some View {
        ZStack(alignment: .topLeading) {
            ForEach(viewModel.project.correspondences) { correspondence in
                let isSelected = viewModel.selectedCorrespondenceID == correspondence.id
                // reference をこのパネルで描くか判定する。
                if matches(correspondence.reference.imageRef) {
                    endpointRect(
                        rect: correspondence.reference.rect,
                        color: Self.referenceColor,
                        label: "\(correspondence.id)ref",
                        dashed: false,
                        isSelected: isSelected
                    )
                }
                // target をこのパネルで描くか判定する。
                if matches(correspondence.target.imageRef) {
                    endpointRect(
                        rect: correspondence.target.rect,
                        color: Self.targetColor,
                        label: "\(correspondence.id)",
                        dashed: true,
                        isSelected: isSelected
                    )
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .allowsHitTesting(false)
    }

    /// `imageRefFilter` が nil ならすべてを通す、非 nil なら一致する ImageRef のみ描く。
    private func matches(_ ref: ImageRef) -> Bool {
        guard let filter = imageRefFilter else { return true }
        return ref == filter
    }

    @ViewBuilder
    private func endpointRect(
        rect: RectValue,
        color backgroundColor: CGColor,
        label: String,
        dashed: Bool,
        isSelected: Bool
    ) -> some View {
        let viewRect = mapper.imageToView(rect)
        let color = Color(cgColor: backgroundColor)
        let lineWidth: CGFloat = isSelected ? 3 : 2
        let fillOpacity: Double = isSelected ? 0.15 : 0.08
        let strokeStyle: StrokeStyle = dashed
            ? StrokeStyle(lineWidth: lineWidth, dash: [6, 4])
            : StrokeStyle(lineWidth: lineWidth)

        Rectangle()
            .stroke(color, style: strokeStyle)
            .background(Rectangle().fill(color.opacity(fillOpacity)))
            .frame(width: max(viewRect.width, 4), height: max(viewRect.height, 4))
            .position(x: viewRect.midX, y: viewRect.midY)

        let badgeSize = correspondenceBadgeSize(for: label)
        let badgeRect = BadgeLayout.outsideBadgeRect(
            target: viewRect,
            badgeSize: badgeSize,
            gap: 4,
            bounds: mapper.viewBounds ?? BadgeLayout.nonNegativeBounds
        )

        // 小さな ID チップを対象矩形の外側に配置する。
        Text(label)
            .font(.system(size: 10, weight: .bold, design: .monospaced))
            .foregroundStyle(Color(cgColor: BadgeStyle.textColor(on: backgroundColor)))
            .padding(.horizontal, 5)
            .padding(.vertical, 2)
            .frame(width: badgeSize.width, height: badgeSize.height)
            .background(
                RoundedRectangle(cornerRadius: 4)
                    .fill(color)
                    .overlay(
                        RoundedRectangle(cornerRadius: 4)
                            .strokeBorder(.white, lineWidth: isSelected ? 2 : 1)
                    )
            )
            .position(x: badgeRect.midX, y: badgeRect.midY)
    }

    private func correspondenceBadgeSize(for label: String) -> CGSize {
        let estimatedTextWidth = CGFloat(label.count) * 6.2
        return CGSize(width: max(22, estimatedTextWidth + 10), height: 16)
    }
}

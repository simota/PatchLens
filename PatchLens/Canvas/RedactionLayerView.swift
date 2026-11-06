import SwiftUI

/// ぼかしマスク領域（Redaction）をキャンバス上にプレビュー描画するレイヤー。
/// エクスポート時のガウシアンブラーは ExportRenderer が担うため、ここは視覚的な
/// 「マスクがかかっている」インジケーターを提供するに留める（docs/spec/07）。
/// 色のみで意味を伝えず、必ず M プレフィックスの ID バッジを併記する（docs/spec/05）。
struct RedactionLayerView: View {
    @EnvironmentObject private var viewModel: ProjectViewModel
    let mapper: CoordinateMapper
    /// ドラッグ中の in-progress 矩形（ビュー座標）。nil のとき非表示。
    let inProgressRect: CGRect?
    /// このパネルが表す画像。そのパネルに向けたマスクと、画像指定の無いマスクだけを描く
    /// （nil = single のキャンバスで、全マスクを描く）。
    let panel: ImageRef?

    /// マスク色: ダーク系グレー（`BadgeStyle.color` で生成）。
    private static let maskColor = Color(cgColor: BadgeStyle.color(0x1E293B))

    init(mapper: CoordinateMapper = CoordinateMapper(), inProgressRect: CGRect? = nil, panel: ImageRef? = nil) {
        self.mapper = mapper
        self.inProgressRect = inProgressRect
        self.panel = panel
    }

    var body: some View {
        ZStack(alignment: .topLeading) {
            ForEach(viewModel.redactions(visibleOn: panel)) { redaction in
                redactionView(redaction)
            }
            // ドラッグ中プレビュー（半透明破線）
            if let rect = inProgressRect {
                inProgressView(rect)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .allowsHitTesting(false)
    }

    // MARK: - 確定済みマスク

    @ViewBuilder
    private func redactionView(_ redaction: Redaction) -> some View {
        let viewRect = mapper.imageToView(redaction.rect)
        let isSelected = viewModel.selectedRedactionID == redaction.id

        // フロスト風オーバーレイ: 薄い素材色 + 境界矩形
        Rectangle()
            .fill(.ultraThinMaterial)
            .frame(width: viewRect.width, height: viewRect.height)
            .position(x: viewRect.midX, y: viewRect.midY)

        Rectangle()
            .stroke(
                Self.maskColor.opacity(isSelected ? 1.0 : 0.75),
                style: StrokeStyle(lineWidth: isSelected ? 3 : 2, dash: isSelected ? [] : [6, 3])
            )
            .frame(width: viewRect.width, height: viewRect.height)
            .position(x: viewRect.midX, y: viewRect.midY)

        // 余裕のあるマスクだけ中央ラベルを表示し、小さな領域から文字がはみ出さないようにする。
        if viewRect.width >= 64, viewRect.height >= 24 {
            Label("Blur", systemImage: "eye.slash")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.primary)
                .position(x: viewRect.midX, y: viewRect.midY)
        }

        // ヒットテストと共有する外側配置。左上端のマスクでも ID が欠けない。
        let badgeRect = BadgeLayout.canvasBadgeRect(target: viewRect, label: redaction.id, bounds: mapper.viewBounds)
        maskBadge(id: redaction.id, isSelected: isSelected)
            .position(x: badgeRect.midX, y: badgeRect.midY)
    }

    // MARK: - ドラッグ中プレビュー

    @ViewBuilder
    private func inProgressView(_ rect: CGRect) -> some View {
        Rectangle()
            .stroke(
                Self.maskColor.opacity(0.6),
                style: StrokeStyle(lineWidth: 2, dash: [6, 4])
            )
            .background(Rectangle().fill(Self.maskColor.opacity(0.08)))
            .frame(width: rect.width, height: rect.height)
            .position(x: rect.midX, y: rect.midY)
    }

    // MARK: - バッジ（AnnotationLayerView.badge(for:) と同構造）

    private func maskBadge(id: String, isSelected: Bool) -> some View {
        Text(id)
            .font(.system(size: 14, weight: .bold, design: .monospaced))
            .foregroundStyle(.white)
            .frame(width: BadgeLayout.estimatedBadgeSize(for: id).width,
                   height: BadgeLayout.estimatedBadgeSize(for: id).height)
            .background(
                RoundedRectangle(cornerRadius: 6)
                    .fill(Self.maskColor)
                    .overlay(
                        RoundedRectangle(cornerRadius: 6)
                            .stroke(.white, lineWidth: 1.5)
                    )
            )
            .shadow(color: .black.opacity(0.35), radius: 3, x: 0, y: 1)
            .overlay(
                RoundedRectangle(cornerRadius: 6)
                    .stroke(Color(cgColor: BadgeStyle.color(0x64748B)), lineWidth: isSelected ? 2 : 0)
            )
    }
}

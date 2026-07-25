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

    /// マスク色: ダーク系グレー（`BadgeStyle.color` で生成）。
    private static let maskColor = Color(cgColor: BadgeStyle.color(0x1E293B))

    init(mapper: CoordinateMapper = CoordinateMapper(), inProgressRect: CGRect? = nil) {
        self.mapper = mapper
        self.inProgressRect = inProgressRect
    }

    var body: some View {
        ZStack(alignment: .topLeading) {
            ForEach(viewModel.project.redactions) { redaction in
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

        // ぼかし記号（波線アイコンの代替として "blur" テキストを薄く描く）
        Text("blur")
            .font(.system(size: 11, weight: .semibold, design: .monospaced))
            .foregroundStyle(Self.maskColor.opacity(0.5))
            .position(x: viewRect.midX, y: viewRect.midY)

        // ID バッジ（左上角に配置 — AnnotationLayerView と同じ convention）
        maskBadge(id: redaction.id, isSelected: isSelected)
            .position(x: viewRect.minX, y: viewRect.minY)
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
            .padding(.horizontal, 7)
            .padding(.vertical, 4)
            .frame(minWidth: 28, minHeight: 22)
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

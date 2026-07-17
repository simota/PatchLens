import SwiftUI

// MARK: - Redactions（ぼかしマスク）
extension InspectorView {
    /// Redaction 1 件の行。ID / 座標サマリー・blur radius スライダー・削除ボタンを提供する。
    /// ZoomInset の magnification 編集と同じ Stepper パターンに揃える。
    @ViewBuilder
    func redactionRows(for redaction: Redaction) -> some View {
        HStack {
            // マスク色（ほぼ黒）を文字前景に使うとダークモードで判読不能になるため、
            // キャンバスのバッジと同じ「塗り背景＋白文字」のチップにする。
            Text(redaction.id)
                .font(.system(.subheadline, design: .monospaced))
                .foregroundStyle(.white)
                .padding(.horizontal, 5)
                .padding(.vertical, 1)
                .background(
                    RoundedRectangle(cornerRadius: 4)
                        .fill(Color(cgColor: BadgeStyle.color(0x1E293B)))
                )
            let r = currentRedaction(for: redaction.id) ?? redaction
            Text("x=\(Int(r.rect.x)), y=\(Int(r.rect.y))")
                .font(.caption)
                .foregroundStyle(.secondary)
            Spacer()
            Button(role: .destructive) {
                viewModel.removeRedaction(id: redaction.id)
            } label: {
                Image(systemName: "trash")
            }
            .buttonStyle(.borderless)
            .help("Delete \(redaction.id)")
            .accessibilityLabel("Delete \(redaction.id)")
        }
        .contentShape(Rectangle())
        .onTapGesture { viewModel.selectedRedactionID = redaction.id }
        let radius = redactionRadiusBinding(for: redaction)
        Stepper(
            "Blur radius: \(Int(radius.wrappedValue)) px",
            value: radius,
            in: 2...64,
            step: 1
        )
    }

    private func redactionRadiusBinding(for redaction: Redaction) -> Binding<Double> {
        Binding {
            currentRedaction(for: redaction.id)?.radius ?? redaction.radius
        } set: { radius in
            viewModel.updateRedaction(id: redaction.id, radius: radius)
        }
    }

    private func currentRedaction(for id: String) -> Redaction? {
        viewModel.project.redactions.first { $0.id == id }
    }
}

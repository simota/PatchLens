import SwiftUI

// MARK: - Redactions（ぼかしマスク）
extension InspectorView {
    /// Redaction 1 件の行。ID / 座標サマリー・blur radius スライダー・削除ボタンを提供する。
    /// ZoomInset の magnification 編集と同じ Stepper パターンに揃える。
    @ViewBuilder
    func redactionRows(for redaction: Redaction) -> some View {
        HStack {
            let r = currentRedaction(for: redaction.id) ?? redaction
            Button {
                viewModel.selectedRedactionID = redaction.id
            } label: {
                VStack(alignment: .leading, spacing: 4) {
                    Label(redaction.id, systemImage: "eye.slash")
                        .font(.system(.subheadline, design: .monospaced))
                    Text("x=\(Int(r.rect.x)), y=\(Int(r.rect.y))")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                    // before/after・variants では、マスクを描いた画像だけに適用されることを文字で示す。
                    if viewModel.project.mode != .single || r.imageRef != nil {
                        Text("Applies to: \(viewModel.maskTargetLabel(for: r))")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Select mask \(redaction.id), applies to \(viewModel.maskTargetLabel(for: r))")
            .accessibilityAddTraits(viewModel.selectedRedactionID == redaction.id ? .isSelected : [])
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

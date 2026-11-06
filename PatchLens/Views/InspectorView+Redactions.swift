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
                    // before/after・variants では下の Applies to で示す。single に残った画像指定付きのマスクだけ文字で示す。
                    if viewModel.project.mode == .single, r.imageRef != nil {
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
        // before/after・variants では適用先を選び直せる（全画像へ広げる・別のパネルへ移す）。
        let targetOptions = viewModel.maskTargetOptions()
        if !targetOptions.isEmpty {
            Picker("Applies to", selection: redactionTargetBinding(for: redaction, options: targetOptions)) {
                ForEach(targetOptions.indices, id: \.self) { index in
                    Text(targetOptions[index].label).tag(Self.maskTargetTag(targetOptions[index].imageRef))
                }
            }
            .help("Choose which image this mask is burned into on export")
            .accessibilityLabel("Mask \(redaction.id) applies to")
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

    /// Picker の tag。ImageRef は Hashable ではないため文字列にする（nil = 全画像）。
    static func maskTargetTag(_ imageRef: ImageRef?) -> String {
        guard let imageRef else { return "all" }
        return "\(imageRef.kind.rawValue):\(imageRef.value)"
    }

    private func redactionTargetBinding(
        for redaction: Redaction,
        options: [(label: String, imageRef: ImageRef?)]
    ) -> Binding<String> {
        Binding {
            Self.maskTargetTag(currentRedaction(for: redaction.id)?.imageRef)
        } set: { tag in
            guard let option = options.first(where: { Self.maskTargetTag($0.imageRef) == tag }) else { return }
            viewModel.setRedactionImageRef(id: redaction.id, to: option.imageRef)
        }
    }

    private func currentRedaction(for id: String) -> Redaction? {
        viewModel.project.redactions.first { $0.id == id }
    }
}

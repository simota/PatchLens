import SwiftUI

// MARK: - Variant Panels セクション（docs/spec/16）
extension InspectorView {
    @ViewBuilder
    var variantPanelsSectionBody: some View {
        ForEach(viewModel.variantAssets) { asset in
            if let key = asset.variant?.key {
                VStack(alignment: .leading, spacing: 6) {
                    Button {
                        viewModel.activeVariantKey = key
                    } label: {
                        Label(asset.variant?.label ?? key, systemImage: viewModel.activeVariantKey == key ? "checkmark.circle.fill" : "square.on.square")
                            .font(.subheadline.weight(.medium))
                            .lineLimit(2)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Select \(asset.variant?.label ?? key) panel")
                    .accessibilityAddTraits(viewModel.activeVariantKey == key ? .isSelected : [])
                    .help(asset.variant?.label ?? key)
                    // ラベル編集フィールド。
                    IMEStableTextField("Label", text: variantLabelBinding(key: key, currentLabel: asset.variant?.label ?? key))
                        .textFieldStyle(.roundedBorder)
                        .accessibilityLabel("Label for panel \(key)")
                }
                .padding(.vertical, 4)
            }
        }
        if viewModel.variantAssets.isEmpty {
            Label("Drop images on the canvas to add variant panels.", systemImage: "square.on.square.dashed")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private func variantLabelBinding(key: String, currentLabel: String) -> Binding<String> {
        Binding {
            viewModel.project.images
                .first(where: { $0.variant?.key == key })?.variant?.label ?? currentLabel
        } set: { value in
            viewModel.updateVariantLabel(value, forKey: key)
        }
    }
}

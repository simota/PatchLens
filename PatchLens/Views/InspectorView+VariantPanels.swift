import SwiftUI

// MARK: - Variant Panels セクション（docs/spec/16）
extension InspectorView {
    @ViewBuilder
    var variantPanelsSectionBody: some View {
        ForEach(viewModel.variantAssets) { asset in
            if let key = asset.variant?.key {
                HStack {
                    Text(asset.variant?.label ?? key)
                        .font(.system(.subheadline, design: .rounded))
                        .foregroundStyle(
                            viewModel.activeVariantKey == key ? Color.accentColor : Color.primary
                        )
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .help(asset.variant?.label ?? key)
                    Spacer()
                    // ラベル編集フィールド。
                    IMEStableTextField("Label", text: variantLabelBinding(key: key, currentLabel: asset.variant?.label ?? key))
                        .frame(width: 100)
                        .textFieldStyle(.roundedBorder)
                        .font(.system(size: 11))
                        .accessibilityLabel("Label for panel \(key)")
                }
                .contentShape(Rectangle())
                .onTapGesture { viewModel.activeVariantKey = key }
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

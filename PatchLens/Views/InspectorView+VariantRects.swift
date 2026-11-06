import SwiftUI

// MARK: - Variant Rects（variants 注釈の版別矩形と指示文）
extension InspectorView {
    @ViewBuilder
    func variantRectsRows(for annotation: Annotation) -> some View {
        let current = currentAnnotation(for: annotation.id) ?? annotation
        let rects = current.variantRects ?? []
        let annotationLabel = viewModel.project.annotationDisplayLabel(for: annotation.id)

        if rects.isEmpty {
            Text("Draw on a panel to add variant rects.")
                .font(.caption)
                .foregroundStyle(.secondary)
        } else {
            // 各 variant の rect サマリーと版別指示文の編集欄を表示する。
            ForEach(rects, id: \.variantKey) { vr in
                let variantLabel = viewModel.project.images
                    .first(where: { $0.variant?.key == vr.variantKey })?.variant?.label ?? vr.variantKey
                VStack(alignment: .leading, spacing: 4) {
                    HStack(alignment: .top) {
                        Text(variantLabel)
                            .font(.subheadline.weight(.medium))
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer()
                        Button(role: .destructive) {
                            viewModel.removeVariantRect(annotationID: annotation.id, variantKey: vr.variantKey)
                        } label: {
                            Image(systemName: "minus.circle")
                        }
                        .buttonStyle(.borderless)
                        .help("Remove \(variantLabel) rect from \(annotationLabel)")
                        .accessibilityLabel("Remove \(variantLabel) rect from \(annotationLabel)")
                    }
                    // 版別矩形を画像座標（px）で精密に指定する。single / before-after の Target Rect と同じ欄・規則
                    // （1px 未満・保存不能な値は無視、Move の移動元なら移動量を再計算）。
                    let rectTitle = "\(variantLabel) Rect (px)"
                    HStack(spacing: 6) {
                        rectField("x", \.x, title: rectTitle, role: .variant(key: vr.variantKey), id: annotation.id)
                        rectField("y", \.y, title: rectTitle, role: .variant(key: vr.variantKey), id: annotation.id)
                        rectField("w", \.width, title: rectTitle, role: .variant(key: vr.variantKey), id: annotation.id)
                        rectField("h", \.height, title: rectTitle, role: .variant(key: vr.variantKey), id: annotation.id)
                    }
                    // 版別指示文オーバーライド（任意。共通 instruction と異なる場合のみ入力）。
                    Text("Override instruction (optional)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    IMEStableTextField(
                        "Override instruction",
                        text: variantInstructionBinding(annotationID: annotation.id, variantKey: vr.variantKey),
                        axis: .vertical,
                        lineLimit: 1...3
                    )
                    .labelsHidden()
                    .textFieldStyle(.roundedBorder)
                    .accessibilityLabel("Override instruction for \(variantLabel), optional")
                }
                .padding(.vertical, 4)
            }
            Text("Applies to: \(appliesTo(rects: rects))")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private func variantInstructionBinding(annotationID: Annotation.ID, variantKey: String) -> Binding<String> {
        Binding {
            let ann = viewModel.project.annotations.first { $0.id == annotationID }
            return ann?.variantInstructions?.first(where: { $0.variantKey == variantKey })?.instruction ?? ""
        } set: { value in
            viewModel.updateVariantInstruction(value, variantKey: variantKey, for: annotationID)
        }
    }

    /// variants 注釈が適用されるプラットフォームラベルをカンマ区切りで返す。
    private func appliesTo(rects: [VariantRect]) -> String {
        rects.compactMap { vr in
            viewModel.project.images
                .first(where: { $0.variant?.key == vr.variantKey })?.variant?.label ?? vr.variantKey
        }.joined(separator: ", ")
    }
}

import SwiftUI

// MARK: - Correspondences（docs/spec/17）
extension InspectorView {
    /// Correspondence 1 件の行。parity / instruction / priority 編集と reference・target の表示。
    @ViewBuilder
    func correspondenceRows(for correspondence: Correspondence) -> some View {
        let current = currentCorrespondence(for: correspondence.id) ?? correspondence
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(correspondence.id)
                    .font(.system(.subheadline, design: .monospaced))
                    .foregroundStyle(Color(cgColor: BadgeStyle.color(0xF97316)))
                Picker("Parity", selection: correspondenceParityBinding(for: correspondence)) {
                    ForEach(ParityKind.allCases, id: \.self) { kind in
                        Text(kind.label).tag(kind)
                    }
                }
                .labelsHidden()
                .frame(maxWidth: 110)
                Spacer()
                Button(role: .destructive) {
                    viewModel.deleteCorrespondence(id: correspondence.id)
                } label: {
                    Image(systemName: "trash")
                }
                .buttonStyle(.borderless)
                .help("Delete \(correspondence.id)")
                .accessibilityLabel("Delete \(correspondence.id)")
            }
            .contentShape(Rectangle())
            .onTapGesture { viewModel.selectedCorrespondenceID = correspondence.id }

            // reference / target の imageRef + rect サマリー（読み取り専用）。
            VStack(alignment: .leading, spacing: 4) {
                Text("ref: \(current.reference.imageRef.label(variantLabels: viewModel.project.variantLabelsByKey))  x=\(Int(current.reference.rect.x)), y=\(Int(current.reference.rect.y)), \(Int(current.reference.rect.width))×\(Int(current.reference.rect.height))")
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(.secondary)
                Text("tgt: \(current.target.imageRef.label(variantLabels: viewModel.project.variantLabelsByKey))  x=\(Int(current.target.rect.x)), y=\(Int(current.target.rect.y)), \(Int(current.target.rect.width))×\(Int(current.target.rect.height))")
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(.secondary)
            }

            // instruction（必須）。表示領域が狭いため required はラベル文言ではなくアイコン + 色で示す。
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                IMEStableTextField(
                    "Instruction",
                    text: correspondenceInstructionBinding(for: correspondence),
                    axis: .vertical,
                    lineLimit: 1...4
                )
                .accessibilityLabel("Instruction (required for export)")
                if current.instruction.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    Image(systemName: "asterisk.circle.fill")
                        .foregroundStyle(.orange)
                        .help("Required for export — describe what needs to change.")
                        .accessibilityLabel("Required for export")
                }
            }

            Picker("Priority", selection: correspondencePriorityBinding(for: correspondence)) {
                ForEach(AnnotationPriority.allCases, id: \.self) { priority in
                    Text(priority.rawValue.capitalized).tag(priority)
                }
            }

            // humanInstruction のプレビュー（出力 instructions.md の基文）。variant はラベル解決。
            Text(current.humanInstruction(variantLabels: viewModel.project.variantLabelsByKey))
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .padding(.vertical, 4)
    }

    private func correspondenceParityBinding(for correspondence: Correspondence) -> Binding<ParityKind> {
        Binding {
            currentCorrespondence(for: correspondence.id)?.parity ?? correspondence.parity
        } set: { parity in
            viewModel.updateCorrespondenceParity(parity, for: correspondence.id)
        }
    }

    private func correspondenceInstructionBinding(for correspondence: Correspondence) -> Binding<String> {
        Binding {
            currentCorrespondence(for: correspondence.id)?.instruction ?? correspondence.instruction
        } set: { instruction in
            viewModel.updateCorrespondenceInstruction(instruction, for: correspondence.id)
        }
    }

    private func correspondencePriorityBinding(for correspondence: Correspondence) -> Binding<AnnotationPriority> {
        Binding {
            currentCorrespondence(for: correspondence.id)?.priority ?? correspondence.priority
        } set: { priority in
            viewModel.updateCorrespondencePriority(priority, for: correspondence.id)
        }
    }

    private func currentCorrespondence(for id: String) -> Correspondence? {
        viewModel.project.correspondences.first { $0.id == id }
    }
}

import SwiftUI

// MARK: - Relations
extension InspectorView {
    /// relation 1 件の行。kind を選択でき、align のときだけ axis を選べる。削除ボタンと人間可読文を併記。
    @ViewBuilder
    func relationRows(for relation: Relation) -> some View {
        HStack {
            Label(relation.id, systemImage: "link")
                .font(.system(.subheadline, design: .monospaced))
            Spacer()
            Button(role: .destructive) {
                viewModel.deleteRelation(id: relation.id)
            } label: {
                Image(systemName: "trash")
            }
            .buttonStyle(.borderless)
            .help("Delete \(relation.id)")
            .accessibilityLabel("Delete \(relation.id)")
        }
        Picker("Kind", selection: relationKindBinding(for: relation)) {
            ForEach(RelationKind.allCases, id: \.self) { kind in
                Text(kind.displayName).tag(kind)
            }
        }
        let current = currentRelation(for: relation.id) ?? relation
        if current.kind == .align {
            Picker("Axis", selection: relationAxisBinding(for: relation)) {
                ForEach(RelationAxis.allCases, id: \.self) { axis in
                    Text(axis.displayName).tag(axis)
                }
            }
        }
        // R-2: 任意の目標値（px 値 / デザイントークン名）。
        IMEStableTextField("Target value", text: relationValueBinding(for: relation))
            .help("A measurement or design token, such as 24px or space.400.")
        Text(current.humanInstruction(labels: viewModel.project.annotationDisplayLabels))
            .font(.caption)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func relationKindBinding(for relation: Relation) -> Binding<RelationKind> {
        Binding {
            currentRelation(for: relation.id)?.kind ?? relation.kind
        } set: { kind in
            viewModel.updateRelationKind(kind, for: relation.id)
        }
    }

    private func relationAxisBinding(for relation: Relation) -> Binding<RelationAxis> {
        Binding {
            currentRelation(for: relation.id)?.axis ?? relation.axis ?? .top
        } set: { axis in
            viewModel.updateRelationAxis(axis, for: relation.id)
        }
    }

    private func relationValueBinding(for relation: Relation) -> Binding<String> {
        Binding {
            currentRelation(for: relation.id)?.value ?? relation.value ?? ""
        } set: { value in
            viewModel.updateRelationValue(value, for: relation.id)
        }
    }

    private func currentRelation(for id: String) -> Relation? {
        viewModel.project.relations.first { $0.id == id }
    }
}

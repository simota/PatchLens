import SwiftUI

// MARK: - Relations
extension InspectorView {
    /// relation 1 件の行。kind を選択でき、align のときだけ axis を選べる。削除ボタンと人間可読文を併記。
    @ViewBuilder
    func relationRows(for relation: Relation) -> some View {
        HStack {
            Text(relation.id)
                .font(.system(.subheadline, design: .monospaced))
                .foregroundStyle(Color(cgColor: BadgeStyle.color(0x0EA5E9)))
            Picker("Kind", selection: relationKindBinding(for: relation)) {
                ForEach(RelationKind.allCases, id: \.self) { kind in
                    Text(kind.rawValue).tag(kind)
                }
            }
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
        let current = currentRelation(for: relation.id) ?? relation
        if current.kind == .align {
            Picker("Axis", selection: relationAxisBinding(for: relation)) {
                ForEach(RelationAxis.allCases, id: \.self) { axis in
                    Text(axis.rawValue).tag(axis)
                }
            }
        }
        // R-2: 任意の目標値（px 値 / デザイントークン名）。
        IMEStableTextField("Value (e.g. 24px / space.400)", text: relationValueBinding(for: relation))
        Text(current.humanInstruction(labels: viewModel.project.annotationDisplayLabels))
            .font(.caption)
            .foregroundStyle(.secondary)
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

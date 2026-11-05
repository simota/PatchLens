import SwiftUI

/// 2 件以上の注釈を選択したときの一括編集（Context Dock）。
/// 単体エディタと同じ更新 API を通し、各操作を 1 つの Undo ステップにする（ProjectViewModel+BatchEdit）。
struct BulkEditSectionView: View {
    @EnvironmentObject private var viewModel: ProjectViewModel
    /// Exclude で全件へ書く理由。空のときは既存の理由を残し、理由の無い注釈数を表示する。
    @State private var exclusionReason = ""
    @State private var isExcluding = false

    var body: some View {
        let annotations = viewModel.selectedAnnotationsInOrder
        let ids = annotations.map(\.id)
        let labels = ids.map { viewModel.project.annotationDisplayLabel(for: $0) }

        Section {
            Text(labels.joined(separator: ", "))
                .font(.system(.caption, design: .monospaced))
                .foregroundStyle(.secondary)
                .lineLimit(3)
                .help(labels.joined(separator: ", "))
                .accessibilityLabel("Selected: \(labels.joined(separator: ", "))")

            Text(statusSummary(annotations))
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)

            LabeledContent("Status") {
                Menu(commonValue(annotations.map(\.status))?.displayName ?? "Mixed") {
                    Button {
                        viewModel.applyBulkEdit(.status(.confirmed, exclusionReason: nil))
                        isExcluding = false
                    } label: {
                        Label("Include all", systemImage: AnnotationStatus.confirmed.systemImage)
                    }
                    Button {
                        viewModel.applyBulkEdit(.status(.candidate, exclusionReason: nil))
                        isExcluding = false
                    } label: {
                        Label("Mark all as needing work", systemImage: AnnotationStatus.candidate.systemImage)
                    }
                    Button {
                        isExcluding = true
                    } label: {
                        Label("Exclude all…", systemImage: AnnotationStatus.ignored.systemImage)
                    }
                }
                .fixedSize()
                .accessibilityIdentifier("bulk-status-menu")
            }

            if isExcluding {
                excludeRows(ids: ids)
            }

            if annotations.contains(where: { $0.status == .confirmed && $0.instruction.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) {
                Label("Some included changes have no instruction.", systemImage: "exclamationmark.circle")
                    .font(.caption)
                    .fixedSize(horizontal: false, vertical: true)
            }

            LabeledContent("Intent") {
                Menu(intentTitle(annotations)) {
                    Button("Change") { _ = viewModel.applyBulkEdit(.doNotChange(false)) }
                    Button {
                        _ = viewModel.applyBulkEdit(.doNotChange(true))
                    } label: {
                        Label("Do Not Change", systemImage: "lock.fill")
                    }
                }
                .fixedSize()
                .accessibilityIdentifier("bulk-intent-menu")
            }

            LabeledContent("Priority") {
                Menu(commonValue(annotations.map(\.priority))?.rawValue.capitalized ?? "Mixed") {
                    ForEach(AnnotationPriority.allCases, id: \.self) { priority in
                        Button(priority.rawValue.capitalized) { _ = viewModel.applyBulkEdit(.priority(priority)) }
                    }
                }
                .fixedSize()
                .accessibilityIdentifier("bulk-priority-menu")
            }

            LabeledContent("Type") {
                Menu(commonValue(annotations.map(\.type))?.rawValue.capitalized ?? "Mixed") {
                    ForEach(AnnotationType.allCases, id: \.self) { type in
                        Button(type.rawValue.capitalized) { _ = viewModel.applyBulkEdit(.type(type)) }
                    }
                }
                .fixedSize()
                .accessibilityIdentifier("bulk-type-menu")
            }

            orderRows

            HStack {
                Button {
                    _ = viewModel.duplicateSelectedAnnotations()
                } label: {
                    Label("Duplicate", systemImage: "plus.square.on.square")
                }
                .disabled(!viewModel.canDuplicateSelectedAnnotations)
                .help("Duplicate the selected changes (⌘D). Copies need review before export.")
                .accessibilityIdentifier("bulk-duplicate")

                Spacer()

                Button(role: .destructive) {
                    viewModel.deleteSelectedAnnotations()
                } label: {
                    Label("Delete \(ids.count)", systemImage: "trash")
                }
                .accessibilityIdentifier("bulk-delete")
            }
        } header: {
            HStack(spacing: 6) {
                Image(systemName: "square.stack.3d.up")
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
                Text("\(ids.count) changes selected")
                    .font(.headline)
                Spacer()
                Button("Deselect") {
                    viewModel.selectAnnotation(nil)
                }
                .buttonStyle(.borderless)
                .font(.caption)
                .accessibilityIdentifier("bulk-deselect")
            }
        }
        .onChange(of: ids) { _, _ in
            isExcluding = false
            exclusionReason = ""
        }
    }

    @ViewBuilder
    private func excludeRows(ids: [Annotation.ID]) -> some View {
        let missing = viewModel.missingExclusionReasonCount(in: ids)
        let hasReason = !exclusionReason.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        IMEStableTextField("Exclusion reason for all", text: $exclusionReason, axis: .vertical, lineLimit: 1...3)
            .accessibilityIdentifier("bulk-exclusion-reason")
        if !hasReason, missing > 0 {
            Text("\(missing) of \(ids.count) will still need a reason before export.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        HStack {
            Button("Cancel") {
                isExcluding = false
                exclusionReason = ""
            }
            Spacer()
            Button("Exclude \(ids.count)") {
                viewModel.applyBulkEdit(.status(.ignored, exclusionReason: exclusionReason))
                isExcluding = false
                exclusionReason = ""
            }
            .accessibilityIdentifier("bulk-exclude-confirm")
        }
    }

    /// 並び順（= A1..An と出力の読み順）を動かす。
    private var orderRows: some View {
        LabeledContent("Order") {
            HStack(spacing: 4) {
                ForEach(AnnotationOrderMove.allCases, id: \.self) { move in
                    Button {
                        _ = viewModel.moveSelectedAnnotations(move)
                    } label: {
                        Image(systemName: move.systemImage)
                    }
                    .buttonStyle(.borderless)
                    .disabled(!viewModel.canMoveSelectedAnnotations(move))
                    .help("\(move.title) — numbering and output order follow the Changes list.")
                    .accessibilityLabel(move.title)
                }
            }
        }
    }

    private func statusSummary(_ annotations: [Annotation]) -> String {
        AnnotationStatus.allCases.compactMap { status in
            let count = annotations.filter { $0.status == status }.count
            return count > 0 ? "\(count) \(status.displayName.lowercased())" : nil
        }.joined(separator: " · ")
    }

    private func intentTitle(_ annotations: [Annotation]) -> String {
        switch commonValue(annotations.map(\.doNotChange)) {
        case .some(true): return "Do Not Change"
        case .some(false): return "Change"
        case .none: return "Mixed"
        }
    }

    /// 全件で同じ値ならその値、異なれば nil（"Mixed" 表示）。
    private func commonValue<T: Equatable>(_ values: [T]) -> T? {
        guard let first = values.first, values.allSatisfy({ $0 == first }) else { return nil }
        return first
    }
}

import SwiftUI

/// Changes list。全注釈の出力状態を、キャンバスと同じIDで一覧表示する。
struct ChangeListView: View {
    @EnvironmentObject private var viewModel: ProjectViewModel

    var body: some View {
        List(selection: $viewModel.selectedAnnotationID) {
            Section {
                ForEach(viewModel.project.annotations) { annotation in
                    traceRow(annotation)
                        .tag(annotation.id)
                        .accessibilityElement(children: .combine)
                        .accessibilityLabel(accessibilityLabel(for: annotation))
                }
            } header: {
                HStack {
                    Text("Changes")
                    Spacer()
                    let readiness = viewModel.exportReadiness
                    Text(readinessSummary(readiness))
                        .font(.caption.monospacedDigit())
                        .textCase(nil)
                }
            }

            // MARK: - Correspondences（画像跨ぎ基準→対象, docs/spec/17）
            if !viewModel.project.correspondences.isEmpty {
                Section("Correspondences") {
                    ForEach(viewModel.project.correspondences) { correspondence in
                        correspondenceRow(correspondence)
                            // List の selection は annotation 専用。Correspondence の String id が
                            // 暗黙 tag で selectedAnnotationID に流れ込まないよう明示的に遮断する。
                            .tag(Optional<Annotation.ID>.none)
                            .selectionDisabled(true)
                    }
                }
            }
        }
    }

    private func traceRow(_ annotation: Annotation) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Label {
                    Text(viewModel.project.annotationDisplayLabel(for: annotation.id))
                        .font(.system(.headline, design: .monospaced))
                } icon: {
                    Image(systemName: annotation.status.systemImage)
                }
                if viewModel.selectedAnnotationID == annotation.id {
                    Text(annotation.type.rawValue.capitalized)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Text(annotation.priority.rawValue.capitalized)
                        .font(.caption2.weight(.semibold))
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background(Capsule().fill(Color.secondary.opacity(0.12)))
                }
                Spacer()
                Text(annotation.status.displayName)
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(statusColor(annotation.status))
            }
            Text(summary(for: annotation))
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
            // variants モード: 対象プラットフォームを "Applies to:" で示す（docs/spec/16）。
            if viewModel.editorMode == .variants,
               let rects = annotation.variantRects, !rects.isEmpty {
                Text("Applies to: \(appliesTo(rects: rects))")
                    .font(.caption2)
                    .foregroundStyle(Color.accentColor)
            }
            if viewModel.editorMode == .variants,
               let instructions = annotation.variantInstructions, !instructions.isEmpty {
                ForEach(instructions, id: \.variantKey) { vi in
                    let variantLabel = viewModel.project.images
                        .first(where: { $0.variant?.key == vi.variantKey })?.variant?.label
                        ?? vi.variantKey
                    Text("· \(variantLabel): \(vi.instruction)")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .frame(minHeight: 44, alignment: .leading)
        .contentShape(Rectangle())
    }

    private func summary(for annotation: Annotation) -> String {
        if annotation.status == .ignored {
            let reason = annotation.exclusionReason?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return reason.isEmpty ? "Reason required before export" : "Excluded: \(reason)"
        }
        let instruction = annotation.instruction.trimmingCharacters(in: .whitespacesAndNewlines)
        return instruction.isEmpty ? "Add instruction" : instruction
    }

    private func readinessSummary(_ readiness: ExportReadiness) -> String {
        if !readiness.hasImage {
            return "Open image"
        }
        if readiness.totalCount == 0 {
            return "No changes"
        }
        if readiness.canExport {
            let noun = readiness.includedCount == 1 ? "change" : "changes"
            return "Ready · \(readiness.includedCount) \(noun)"
        }
        let reviewCount = readiness.needsWorkCount
            + readiness.invalidExclusionCount
            + readiness.blockingDiagnosticCount
        let noun = reviewCount == 1 ? "item" : "items"
        return "Review · \(reviewCount) \(noun)"
    }

    private func accessibilityLabel(for annotation: Annotation) -> String {
        let label = viewModel.project.annotationDisplayLabel(for: annotation.id)
        return "\(label), \(annotation.type.rawValue), \(annotation.status.displayName), \(annotation.priority.rawValue) priority, \(summary(for: annotation))"
    }

    private func statusColor(_ status: AnnotationStatus) -> Color {
        switch status {
        case .confirmed: return .green
        case .candidate: return .orange
        case .ignored: return .secondary
        }
    }

    /// Correspondence 1 件の行。`[target ← reference] PARITY: instruction` 形式。
    @ViewBuilder
    private func correspondenceRow(_ correspondence: Correspondence) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Text(correspondence.id)
                    .font(.system(.headline, design: .monospaced))
                    .foregroundStyle(Color(cgColor: BadgeStyle.color(0xF97316)))
                // [target ← reference] 形式で対応方向を示す（color に依存せず文字で種別）。
                // variant は内部キーでなくユーザー設定ラベルで表示する。
                Text("[\(correspondence.target.imageRef.label(variantLabels: viewModel.project.variantLabelsByKey)) ← \(correspondence.reference.imageRef.label(variantLabels: viewModel.project.variantLabelsByKey))]")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Text(correspondence.parity.label)
                    .font(.caption.weight(.bold))
                    .foregroundStyle(parityColor(correspondence.parity))
            }
            if !correspondence.instruction.isEmpty {
                Text(correspondence.instruction)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        // Correspondence 選択は selectedCorrespondenceID で管理する（List のタグは annotation 専用）。
        .contentShape(Rectangle())
        .onTapGesture { viewModel.selectedCorrespondenceID = correspondence.id }
        .listRowBackground(
            viewModel.selectedCorrespondenceID == correspondence.id
                ? Color(cgColor: BadgeStyle.color(0xF97316)).opacity(0.08)
                : Color.clear
        )
    }

    /// parity 種別の強調色（色だけで意味を伝えず、ラベル文字を主体とする補助色）。
    private func parityColor(_ parity: ParityKind) -> Color {
        switch parity {
        case .missing:     return Color(cgColor: BadgeStyle.color(0xEF4444)) // 赤系
        case .mismatch:    return Color(cgColor: BadgeStyle.color(0xF97316)) // オレンジ
        case .extra:       return Color(cgColor: BadgeStyle.color(0x8B5CF6)) // 紫
        case .shouldMatch: return Color(cgColor: BadgeStyle.color(0x0EA5E9)) // シアン
        }
    }

    /// variants 注釈の Applies to: ラベルをカンマ区切りで返す。
    private func appliesTo(rects: [VariantRect]) -> String {
        rects.compactMap { vr in
            viewModel.project.images
                .first(where: { $0.variant?.key == vr.variantKey })?.variant?.label ?? vr.variantKey
        }.joined(separator: ", ")
    }
}

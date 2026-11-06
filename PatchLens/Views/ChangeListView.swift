import SwiftUI

/// Changes list。全注釈の出力状態を、キャンバスと同じIDで一覧表示する。
struct ChangeListView: View {
    @EnvironmentObject private var viewModel: ProjectViewModel
    /// 一覧の検索・状態絞り込み（表示専用、保存しない）。
    @State private var filter = AnnotationListFilter()
    /// 検索欄の作り直し用。IMEStableTextField はフォーカス中に上流の変更を取り込まないため、
    /// 解除時は欄を作り直して表示中の語も確実に消す。
    @State private var searchFieldIdentity = 0

    var body: some View {
        let visibleAnnotations = filter.apply(to: viewModel.project)
        // ⌘ / ⇧ クリックで複数選択できる。複数選択は Inspector の一括編集・複製・並び替えの対象になる。
        List(selection: selectionBinding) {
            Section {
                if viewModel.project.annotations.isEmpty {
                    VStack(alignment: .leading, spacing: 6) {
                        Label("No changes yet", systemImage: "square.and.pencil")
                            .font(.subheadline.weight(.medium))
                        Text(viewModel.exportReadiness.hasImage
                             ? "Choose a drawing tool, then mark an area on the canvas to add an instruction."
                             : "Add an image to start marking changes.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(.vertical, 8)
                    .selectionDisabled(true)
                }
                if !viewModel.project.annotations.isEmpty, filter.isActive, visibleAnnotations.isEmpty {
                    VStack(alignment: .leading, spacing: 6) {
                        Label("No matching changes", systemImage: "line.3.horizontal.decrease.circle")
                            .font(.subheadline.weight(.medium))
                        Button("Show all changes") {
                            clearFilter()
                        }
                        .buttonStyle(.link)
                        .accessibilityIdentifier("change-list-clear-filter-empty")
                    }
                    .padding(.vertical, 8)
                    .selectionDisabled(true)
                }
                ForEach(visibleAnnotations) { annotation in
                    traceRow(annotation)
                        .tag(annotation.id)
                        .accessibilityElement(children: .combine)
                        .accessibilityLabel(accessibilityLabel(for: annotation))
                        .accessibilityIdentifier("change-row-\(annotation.id)")
                }
            } header: {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Changes")
                    let readiness = viewModel.exportReadiness
                    Text(readinessSummary(readiness))
                        .font(.caption.monospacedDigit())
                        .textCase(nil)
                        .fixedSize(horizontal: false, vertical: true)
                    // 診断は一覧の行に現れないため、件数を行の件数と混ぜず、確認先（Preflight）と一緒に示す。
                    if readiness.hasImage, readiness.blockingDiagnosticCount > 0 {
                        let count = readiness.blockingDiagnosticCount
                        Button {
                            viewModel.isPreflightPresented = true
                        } label: {
                            Label("\(count) readability \(count == 1 ? "issue" : "issues")",
                                  systemImage: "exclamationmark.triangle.fill")
                                .font(.caption.monospacedDigit())
                                .textCase(nil)
                        }
                        .buttonStyle(.link)
                        .help("Open Visual Preflight to review readability issues")
                        .accessibilityHint("Opens Visual Preflight")
                        .accessibilityIdentifier("change-list-readability-issues")
                    }
                    if !viewModel.project.annotations.isEmpty {
                        filterControls(visibleCount: visibleAnnotations.count)
                    }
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
        .listStyle(.sidebar)
        .contextMenu(forSelectionType: Annotation.ID.self) { ids in
            rowContextMenu(for: ids)
        }
        .accessibilityIdentifier("change-list")
    }

    /// List の複数選択とモデルの選択（主選択 + 選択集合）を橋渡しする。
    private var selectionBinding: Binding<Set<Annotation.ID>> {
        Binding {
            viewModel.selectedAnnotationIDs.isEmpty
                ? Set([viewModel.selectedAnnotationID].compactMap { $0 })
                : viewModel.selectedAnnotationIDs
        } set: { ids in
            viewModel.setAnnotationSelection(ids)
        }
    }

    /// 行の右クリックメニュー。右クリックした行が選択外なら、その行だけを対象にする（List の既定動作）。
    @ViewBuilder
    private func rowContextMenu(for ids: Set<Annotation.ID>) -> some View {
        if !ids.isEmpty {
            Button("Duplicate") {
                viewModel.setAnnotationSelection(ids)
                viewModel.duplicateSelectedAnnotations()
            }
            .disabled(!viewModel.canCreateAnnotation)
            Divider()
            ForEach(AnnotationOrderMove.allCases, id: \.self) { move in
                Button(move.title) {
                    viewModel.setAnnotationSelection(ids)
                    viewModel.moveSelectedAnnotations(move)
                }
            }
            Divider()
            Button("Include") {
                _ = viewModel.applyBulkEdit(.status(.confirmed, exclusionReason: nil), to: orderedIDs(ids))
            }
            Button("Mark as Needing Work") {
                _ = viewModel.applyBulkEdit(.status(.candidate, exclusionReason: nil), to: orderedIDs(ids))
            }
            Divider()
            Button(ids.count == 1 ? "Delete" : "Delete \(ids.count) Changes", role: .destructive) {
                viewModel.setAnnotationSelection(ids)
                viewModel.deleteSelectedAnnotations()
            }
        }
    }

    private func orderedIDs(_ ids: Set<Annotation.ID>) -> [Annotation.ID] {
        viewModel.project.annotations.map(\.id).filter { ids.contains($0) }
    }

    /// 検索欄と状態の絞り込み。絞り込み中は表示件数と解除操作を示し、行が隠れていることを見落とさない。
    @ViewBuilder
    private func filterControls(visibleCount: Int) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
                IMEStableTextField("Search changes", text: $filter.query,
                                   focusRequest: viewModel.changeSearchFocusRequest)
                    .textFieldStyle(.roundedBorder)
                    .accessibilityLabel("Search changes")
                    .accessibilityIdentifier("change-list-search")
                    .id(searchFieldIdentity)
                Picker("Show", selection: $filter.scope) {
                    ForEach(AnnotationListScope.allCases) { scope in
                        Text(scope.title).tag(scope)
                    }
                }
                .labelsHidden()
                .pickerStyle(.menu)
                .fixedSize()
                .help("Show changes by status")
                .accessibilityLabel("Show changes by status")
                .accessibilityIdentifier("change-list-scope")
            }
            if filter.isActive {
                HStack(spacing: 6) {
                    Text("Showing \(visibleCount) of \(viewModel.project.annotations.count)")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                    Button("Clear") {
                        clearFilter()
                    }
                    .buttonStyle(.link)
                    .font(.caption)
                    .accessibilityLabel("Clear search and status filter")
                    .accessibilityIdentifier("change-list-clear-filter")
                }
            }
        }
        .textCase(nil)
        .padding(.top, 2)
    }

    private func clearFilter() {
        filter = AnnotationListFilter()
        searchFieldIdentity += 1
    }

    private func traceRow(_ annotation: Annotation) -> some View {
        // 詳細表示は主選択の行だけに出す（複数選択時に全行が展開して一覧が読みにくくならないように）。
        let isSelected = viewModel.selectedAnnotationID == annotation.id && !viewModel.hasMultipleAnnotationSelection
        return VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Label {
                    Text(viewModel.project.annotationDisplayLabel(for: annotation.id))
                        .font(.system(.headline, design: .monospaced))
                } icon: {
                    Image(systemName: annotation.status.systemImage)
                        .foregroundStyle(isSelected ? Color.primary : statusColor(annotation.status))
                }
                if annotation.doNotChange {
                    Image(systemName: "lock.fill")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .help("Do Not Change")
                        .accessibilityHidden(true)
                }
                Spacer(minLength: 4)
                Text(annotation.status.displayName)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.primary)
                    .fixedSize(horizontal: true, vertical: false)
            }
            if isSelected {
                HStack(spacing: 6) {
                    Text(annotation.type.rawValue.capitalized)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Text(annotation.priority.rawValue.capitalized)
                        .font(.caption2.weight(.semibold))
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background(Capsule().fill(Color.secondary.opacity(0.12)))
                }
            }
            Text(summary(for: annotation))
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(isSelected ? 4 : 2)
                .help(summary(for: annotation))
            // variants モード: 対象プラットフォームを "Applies to:" で示す（docs/spec/16）。
            if viewModel.editorMode == .variants,
               let rects = annotation.variantRects, !rects.isEmpty {
                Text("Applies to: \(appliesTo(rects: rects))")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(isSelected ? nil : 2)
            }
            if isSelected, viewModel.editorMode == .variants,
               let instructions = annotation.variantInstructions, !instructions.isEmpty {
                ForEach(instructions, id: \.variantKey) { vi in
                    let variantLabel = viewModel.project.images
                        .first(where: { $0.variant?.key == vi.variantKey })?.variant?.label
                        ?? vi.variantKey
                    Text("· \(variantLabel): \(vi.instruction)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(3)
                        .help("\(variantLabel): \(vi.instruction)")
                }
            }
        }
        .frame(minHeight: 44, alignment: .leading)
        .padding(.vertical, 4)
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
        // 一覧の行で確認できる件数だけを数える。診断の件数は見出し下のリンクに分ける。
        let reviewCount = readiness.needsWorkCount + readiness.invalidExclusionCount
        if reviewCount > 0 {
            let noun = reviewCount == 1 ? "change" : "changes"
            return "Review · \(reviewCount) \(noun)"
        }
        let noun = readiness.includedCount == 1 ? "change" : "changes"
        return readiness.canExport
            ? "Ready · \(readiness.includedCount) \(noun)"
            : "\(readiness.includedCount) \(noun) included"
    }

    private func accessibilityLabel(for annotation: Annotation) -> String {
        let label = viewModel.project.annotationDisplayLabel(for: annotation.id)
        let intent = annotation.doNotChange ? "Do Not Change, " : ""
        return "\(label), \(intent)\(annotation.type.rawValue), \(annotation.status.displayName), \(annotation.priority.rawValue) priority, \(summary(for: annotation))"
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
        let isSelected = viewModel.selectedCorrespondenceID == correspondence.id
        Button {
            viewModel.selectedCorrespondenceID = correspondence.id
        } label: {
            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Label(correspondence.id, systemImage: "arrow.left.arrow.right")
                        .font(.system(.headline, design: .monospaced))
                    Spacer(minLength: 4)
                    if isSelected {
                        Image(systemName: "checkmark.circle.fill")
                            .foregroundStyle(Color.accentColor)
                    }
                }
                Text(correspondence.parity.label)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.primary)
                // ユーザー設定ラベルを別行に置き、長いパネル名でも ID と状態を押し出さない。
                Text("\(correspondence.target.imageRef.label(variantLabels: viewModel.project.variantLabelsByKey)) ← \(correspondence.reference.imageRef.label(variantLabels: viewModel.project.variantLabelsByKey))")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                Text(correspondence.instruction.isEmpty ? "Add an instruction before export." : correspondence.instruction)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(isSelected ? 4 : 2)
            }
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .padding(.vertical, 4)
            .contentShape(Rectangle())
        }
        // Correspondence 選択は selectedCorrespondenceID で管理する（List のタグは annotation 専用）。
        .buttonStyle(.plain)
        .accessibilityLabel("Select link \(correspondence.id), \(correspondence.parity.label), \(correspondence.instruction)")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .accessibilityIdentifier("correspondence-row-\(correspondence.id)")
        .help(correspondence.humanInstruction(variantLabels: viewModel.project.variantLabelsByKey))
        .listRowBackground(isSelected ? Color.accentColor.opacity(0.12) : Color.clear)
    }

    /// variants 注釈の Applies to: ラベルをカンマ区切りで返す。
    private func appliesTo(rects: [VariantRect]) -> String {
        rects.compactMap { vr in
            viewModel.project.images
                .first(where: { $0.variant?.key == vr.variantKey })?.variant?.label ?? vr.variantKey
        }.joined(separator: ", ")
    }
}

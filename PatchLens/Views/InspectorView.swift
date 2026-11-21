import SwiftUI

/// キャンバス／Changes で選択した注釈、リンク、マスクを先頭で編集する Context Dock。
/// プロジェクト設定と未選択の補助要素は折りたたんで表示する。
///
/// 実装は責務分離のため Swift extension で機能別ファイルに分割している:
/// - `+VariantPanels`     variants モードのパネル一覧
/// - `+DesignDirection`   Design Direction（docs/spec/14）
/// - `+DiffDetection`     Diff 検出スライダー + 候補リスト
/// - `+Redactions`        ぼかしマスク
/// - `+ZoomInsets`        Zoom Inset
/// - `+Relations`         2 注釈間 Relation（docs/spec/07）
/// - `+Correspondences`   画像跨ぎ Correspondence（docs/spec/17）
/// - `+Annotations`       注釈行 + Move + Numeric Delta
/// - `+VariantRects`      variants 注釈の版別矩形と指示文（docs/spec/16）
struct InspectorView: View {
    @EnvironmentObject var viewModel: ProjectViewModel

    @State private var isProjectExpanded = false
    @State private var isOutputExpanded = false
    @State private var isStyleExpanded = false
    @State private var isFindChangesExpanded = false
    @State private var isResultsExpanded = false
    @State private var isPanelsExpanded = false
    @State private var isMasksExpanded = false
    @State private var isInsetsExpanded = false
    @State private var isRelationsExpanded = false
    @State private var isCorrespondencesExpanded = false

    var body: some View {
        Form {
            // Context Dock: 全注釈を縦に展開せず、単一source of truthの選択対象だけを編集する。
            // 2 件以上を選んだときは、共通の状態・意図・優先度・種類・順序を一括で編集する。
            if viewModel.hasMultipleAnnotationSelection {
                BulkEditSectionView()
            } else if let annotation = viewModel.selectedAnnotation {
                Section {
                    rows(for: annotation)
                        // 選択先が変わったら IME のローカル入力状態も切り替える。
                        // フォーカス中の編集ビューを再利用すると旧注釈の文言が残り、
                        // 次の入力で別注釈の instruction を上書きしてしまう。
                        .id(annotation.id)
                } header: {
                    HStack(spacing: 6) {
                        Image(systemName: annotationIconName(for: annotation))
                            .foregroundStyle(headerColor(for: annotation))
                        Text(headerTitle(for: annotation))
                            .font(.system(.headline, design: .monospaced))
                            .foregroundStyle(.primary)
                            .lineLimit(2)
                        Spacer()
                        Button {
                            _ = viewModel.duplicateSelectedAnnotations()
                        } label: {
                            Image(systemName: "plus.square.on.square")
                        }
                        .buttonStyle(.borderless)
                        .disabled(!viewModel.canCreateAnnotation)
                        .help("Duplicate \(viewModel.project.annotationDisplayLabel(for: annotation.id)) (⌘D)")
                        .accessibilityLabel("Duplicate \(viewModel.project.annotationDisplayLabel(for: annotation.id))")
                        .accessibilityIdentifier("annotation-duplicate")
                        Button(role: .destructive) {
                            viewModel.deleteAnnotationAsUndoStep(id: annotation.id)
                        } label: {
                            Image(systemName: "trash")
                        }
                        .buttonStyle(.borderless)
                        .help("Delete \(viewModel.project.annotationDisplayLabel(for: annotation.id))")
                        .accessibilityLabel("Delete \(viewModel.project.annotationDisplayLabel(for: annotation.id))")
                    }
                }
            } else if let correspondence = viewModel.selectedCorrespondence {
                Section {
                    correspondenceRows(for: correspondence)
                        .id(correspondence.id)
                } header: {
                    Label("Selected link", systemImage: "arrow.left.arrow.right")
                }
            } else if let redaction = selectedRedaction {
                Section {
                    redactionRows(for: redaction)
                        .id(redaction.id)
                } header: {
                    Label("Selected mask", systemImage: "eye.slash")
                }
            } else {
                Section {
                    VStack(alignment: .leading, spacing: 6) {
                        Label("Select a change on the canvas or Changes list.", systemImage: "cursorarrow.click")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                        Text("Select a badge (A1, A2…) to edit its instruction, status, and priority. ⌘-click or ⇧-click rows in Changes to edit several at once.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(.vertical, 2)
                } header: {
                    Label("Selection", systemImage: "text.magnifyingglass")
                }
            }

            Section {
                // Project / Output / Style stay one click away while their current values remain scannable.
                DisclosureGroup(isExpanded: $isProjectExpanded) {
                    IMEStableTextField("Title", text: Binding(
                        get: { viewModel.project.title },
                        set: { viewModel.updateTitle($0) }
                    ))
                    IMEStableTextField("Goal", text: Binding(
                        get: { viewModel.project.goal },
                        set: { viewModel.updateGoal($0) }
                    ), axis: .vertical, lineLimit: 1...4)
                    IMEStableTextField("Screen", text: Binding(
                        get: { viewModel.project.screenName },
                        set: { viewModel.updateScreenName($0) }
                    ))
                    IMEStableTextField("Author", text: Binding(
                        get: { viewModel.project.preparedBy },
                        set: { viewModel.updatePreparedBy($0) }
                    ))
                    // 画面全体のコード上の手がかり（経路・画面のファイル）。変更ごとの手がかりは各変更の Details に置く。
                    IMEStableTextField("Screen code hints (one per line)", text: Binding(
                        get: { CodeHints.editorText(viewModel.project.codeHints) },
                        set: { viewModel.updateProjectCodeHints(editorText: $0) }
                    ), axis: .vertical, lineLimit: 1...3)
                    .accessibilityIdentifier("project-code-hints")
                    .help("Where this screen lives in code, for example route: /login or file: app/login/page.tsx")
                } label: {
                    disclosureLabel("Project", systemImage: "folder", summary: projectSummary)
                }

                DisclosureGroup(isExpanded: $isOutputExpanded) {
                    Picker("Quality", selection: Binding(
                        get: { viewModel.project.exportConfig.quality },
                        set: { viewModel.updateExportQuality($0) }
                    )) {
                        ForEach(ExportConfig.OutputQuality.allCases, id: \.self) { q in
                            Text(qualityLabel(q)).tag(q)
                        }
                    }
                    let preset = ExportConfig.OutputQuality.preset(for: viewModel.project.exportConfig.quality)
                    Text("≈ \(preset.outputWidth * Int(preset.outputScale)) px wide")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Toggle("Include source images", isOn: Binding(
                        get: { viewModel.project.exportConfig.includeSourceImages },
                        set: { viewModel.updateIncludeSourceImages($0) }
                    ))
                    .accessibilityIdentifier("include-source-images-toggle")
                    Text("Adds separate PNG copies in source-images/ with configured masks applied. Annotated outputs still contain screenshots.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Toggle("Add Japanese review files", isOn: Binding(
                        get: { viewModel.project.exportConfig.includeHumanReadable },
                        set: { viewModel.updateIncludeHumanReadable($0) }
                    ))
                    Text("Adds human_summary.md and human_annotated.png.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } label: {
                    disclosureLabel("Output", systemImage: "square.and.arrow.up", summary: outputSummary)
                }
                .accessibilityIdentifier("output-options")

                DisclosureGroup(isExpanded: $isStyleExpanded) {
                    directiveSectionBody
                } label: {
                    disclosureLabel("Style", systemImage: "paintpalette", summary: styleSummary, needsReview: styleNeedsReview)
                }
            }

            // MARK: Diff Detection controls (beforeAfter only)
            if viewModel.editorMode == .beforeAfter {
                Section {
                    DisclosureGroup(isExpanded: $isFindChangesExpanded) {
                        diffDetectionControls
                    } label: {
                        disclosureLabel("Find changes", systemImage: "magnifyingglass", summary: "5 controls")
                    }

                    if !candidateDiffGroups.isEmpty {
                        DisclosureGroup(isExpanded: $isResultsExpanded) {
                            diffResultsToolbar
                            ForEach(candidateDiffGroups) { group in
                                detectedDiffRow(for: group)
                            }
                        } label: {
                            disclosureLabel("Results", systemImage: "checklist", summary: "\(candidateDiffGroups.count) to review", needsReview: true)
                        }
                    }
                }
            }

            // MARK: Variant Panels セクション（variants モードのみ）
            if viewModel.editorMode == .variants {
                Section {
                    DisclosureGroup(isExpanded: $isPanelsExpanded) {
                        variantPanelsSectionBody
                    } label: {
                        disclosureLabel("Panels", systemImage: "square.on.square", summary: "\(viewModel.variantAssets.count)")
                    }
                }
            }

            // MARK: Redactions（ぼかしマスク）セクション
            if !otherRedactions.isEmpty {
                Section {
                    DisclosureGroup(isExpanded: $isMasksExpanded) {
                        ForEach(otherRedactions) { redaction in
                            redactionRows(for: redaction)
                        }
                    } label: {
                        disclosureLabel("Masks", systemImage: "eye.slash", summary: "\(otherRedactions.count)")
                    }
                }
            }

            // MARK: Zoom Insets section
            if !viewModel.project.zoomInsets.isEmpty {
                Section {
                    DisclosureGroup(isExpanded: $isInsetsExpanded) {
                        ForEach(viewModel.project.zoomInsets) { inset in
                            zoomInsetRows(for: inset)
                        }
                    } label: {
                        disclosureLabel("Zooms", systemImage: "plus.magnifyingglass", summary: "\(viewModel.project.zoomInsets.count)")
                    }
                }
            }

            // MARK: Relations section（2注釈間の関係, docs/spec/07）
            if !viewModel.project.relations.isEmpty || viewModel.pendingRelationFromID != nil {
                Section {
                    DisclosureGroup(isExpanded: $isRelationsExpanded) {
                        if let fromID = viewModel.pendingRelationFromID {
                            Label("Select a second change to link from \(fromID).", systemImage: "link")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        ForEach(viewModel.project.relations) { relation in
                            relationRows(for: relation)
                        }
                    } label: {
                        disclosureLabel(
                            "Relations",
                            systemImage: "link",
                            summary: viewModel.pendingRelationFromID == nil ? "\(viewModel.project.relations.count)" : "Continue",
                            needsReview: viewModel.pendingRelationFromID != nil
                        )
                    }
                }
            }

            // MARK: Correspondences section（画像跨ぎ基準→対象, docs/spec/17）
            if !otherCorrespondences.isEmpty || viewModel.pendingCorrespondenceReference != nil {
                Section {
                    DisclosureGroup(isExpanded: $isCorrespondencesExpanded) {
                        if viewModel.pendingCorrespondenceReference != nil {
                            Label("Draw on the target panel to complete.", systemImage: "arrow.left.arrow.right")
                                .font(.caption)
                                .foregroundStyle(.orange)
                        }
                        ForEach(otherCorrespondences) { correspondence in
                            correspondenceRows(for: correspondence)
                        }
                    } label: {
                        disclosureLabel(
                            "Links",
                            systemImage: "arrow.left.arrow.right",
                            summary: viewModel.pendingCorrespondenceReference == nil ? "\(otherCorrespondences.count)" : "Continue",
                            needsReview: viewModel.pendingCorrespondenceReference != nil
                        )
                    }
                }
            }
        }
        .formStyle(.grouped)
        .accessibilityIdentifier("change-inspector")
        .onChange(of: viewModel.pendingRelationFromID, initial: true) { _, fromID in
            if fromID != nil { isRelationsExpanded = true }
        }
        .onChange(of: viewModel.pendingCorrespondenceReference != nil, initial: true) { _, isPending in
            if isPending { isCorrespondencesExpanded = true }
        }
        .onChange(of: candidateDiffGroups.map(\.id)) { oldIDs, newIDs in
            if newIDs.contains(where: { !oldIDs.contains($0) }) { isResultsExpanded = true }
        }
    }

    // MARK: - Shared helpers used by body + Annotations extension

    private var selectedRedaction: Redaction? {
        viewModel.project.redactions.first { $0.id == viewModel.selectedRedactionID }
    }

    // 選択対象は先頭で編集する。下の一覧では重複した入力ビューを作らない。
    private var otherRedactions: [Redaction] {
        viewModel.project.redactions.filter { $0.id != viewModel.selectedRedactionID }
    }

    private var otherCorrespondences: [Correspondence] {
        viewModel.project.correspondences.filter { $0.id != viewModel.selectedCorrespondenceID }
    }

    private func headerTitle(for annotation: Annotation) -> String {
        let label = viewModel.project.annotationDisplayLabel(for: annotation.id)
        switch annotation.shape {
        case .rect: return "\(label) · Rectangle"
        case .arrow: return "\(label) · Arrow"
        case .text: return "\(label) · Text"
        case .freehand: return "\(label) · Freehand"
        }
    }

    private func headerColor(for annotation: Annotation) -> Color {
        Color(cgColor: BadgeStyle.fillColor(for: annotation))
    }

    private func qualityLabel(_ quality: ExportConfig.OutputQuality) -> String {
        switch quality {
        case .standard: return "Standard"
        case .high:     return "High"
        case .ultra:    return "Ultra (max)"
        }
    }

    private var projectSummary: String {
        let title = viewModel.project.title.trimmingCharacters(in: .whitespacesAndNewlines)
        let screen = viewModel.project.screenName.trimmingCharacters(in: .whitespacesAndNewlines)
        if !screen.isEmpty { return screen }
        if !title.isEmpty { return title }
        let extraCount = [viewModel.project.goal, viewModel.project.preparedBy]
            .filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            .count + (viewModel.project.codeHints == nil ? 0 : 1)
        if extraCount > 0 { return "\(extraCount) fields set" }
        return "Not set"
    }

    private var outputSummary: String {
        let quality = qualityLabel(viewModel.project.exportConfig.quality)
        let sources = viewModel.project.exportConfig.includeSourceImages ? "Sources" : "No sources"
        var parts = [quality, sources]
        if viewModel.project.exportConfig.includeHumanReadable { parts.append("Japanese") }
        return parts.joined(separator: " · ")
    }

    private var styleSummary: String {
        guard let directive = viewModel.project.directives.first else { return "Not set" }
        return directive.referenceStyle?.named?.displayName ?? directive.type.rawValue.capitalized
    }

    private var styleNeedsReview: Bool {
        guard let directive = viewModel.project.directives.first else { return false }
        return directive.referenceStyle?.named == nil
            && directive.referenceStyle?.referenceImageId == nil
            && directive.tokenIntents.isEmpty
    }

    private func annotationIconName(for annotation: Annotation) -> String {
        switch annotation.shape {
        case .rect: return "square"
        case .arrow: return "arrow.up.right"
        case .text: return "text.quote"
        case .freehand: return "scribble"
        }
    }

    private func disclosureLabel(_ title: String, systemImage: String? = nil, summary: String, needsReview: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 6) {
                if let systemImage = systemImage {
                    Image(systemName: systemImage)
                        .foregroundStyle(.secondary)
                        .accessibilityHidden(true)
                }
                Text(title)
                    .fontWeight(.medium)
                if needsReview {
                    Image(systemName: "exclamationmark.circle.fill")
                        .foregroundStyle(.orange)
                        .accessibilityLabel("Review required")
                }
            }
            Text(summary)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(2)
                .help(summary)
        }
        .padding(.vertical, 2)
    }

    /// 各 extension（Annotations / VariantRects）から参照されるため internal。
    func currentAnnotation(for id: Annotation.ID) -> Annotation? {
        viewModel.project.annotations.first { $0.id == id }
    }
}

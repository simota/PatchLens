import SwiftUI

// MARK: - Diff Detection
extension InspectorView {
    var candidateDiffGroups: [DiffGroup] {
        viewModel.project.diffGroups.filter { $0.status == .candidate }
    }

    /// 検出パラメータのスライダー群。lower = より細かく多数の候補。現在値を数値表示する。
    @ViewBuilder
    var diffDetectionControls: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("Sensitivity · \(Int(viewModel.diffOptions.colorThreshold))")
                .font(.caption)
            Slider(value: $viewModel.diffOptions.colorThreshold, in: 4...80, step: 1)
                .accessibilityLabel("Sensitivity")
                .accessibilityValue("\(Int(viewModel.diffOptions.colorThreshold))")
                .help("Lower values find subtler changes.")
        }
        VStack(alignment: .leading, spacing: 2) {
            Text("Cell size · \(Int(viewModel.diffOptions.cellSize)) px")
                .font(.caption)
            Slider(value: $viewModel.diffOptions.cellSize, in: 2...32, step: 1)
                .accessibilityLabel("Cell size")
                .accessibilityValue("\(Int(viewModel.diffOptions.cellSize)) pixels")
                .help("Smaller cells produce finer result groups.")
        }
        VStack(alignment: .leading, spacing: 2) {
            Text("Merge gap · \(Int(viewModel.diffOptions.mergeDistance)) px")
                .font(.caption)
            Slider(value: $viewModel.diffOptions.mergeDistance, in: 0...40, step: 1)
                .accessibilityLabel("Merge gap")
                .accessibilityValue("\(Int(viewModel.diffOptions.mergeDistance)) pixels")
                .help("Lower values keep nearby changes separate.")
        }
        VStack(alignment: .leading, spacing: 2) {
            Text("Min area · \(Int(viewModel.diffOptions.minimumArea)) px²")
                .font(.caption)
            Slider(value: $viewModel.diffOptions.minimumArea, in: 1...200, step: 1)
                .accessibilityLabel("Minimum area")
                .accessibilityValue("\(Int(viewModel.diffOptions.minimumArea)) square pixels")
                .help("Smaller values include more visual noise.")
        }
        VStack(alignment: .leading, spacing: 2) {
            Text("Min density · \(Int(viewModel.diffOptions.minimumDensity * 100))%")
                .font(.caption)
            Slider(value: $viewModel.diffOptions.minimumDensity, in: 0...0.9, step: 0.05)
                .accessibilityLabel("Minimum density")
                .accessibilityValue("\(Int(viewModel.diffOptions.minimumDensity * 100)) percent")
                .help("Higher values exclude diffuse glow.")
        }
        Button(viewModel.isDetectingDiffs ? "Finding..." : "Find changes") {
            runDetectDiffs()
        }
        .disabled(viewModel.isDetectingDiffs || !canDetectDiffs)
        // 失敗のアラートは ToolbarView が同じ `diffErrorMessage` で出す（常に表示されている）。ここにも付けると、
        // 1 つの状態へ題名の違う 2 つのアラートが結び付く。
        if !canDetectDiffs {
            Label("Add both Before and After images to find changes.", systemImage: "photo.on.rectangle")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    /// before/after 両方の画像が揃っているときだけ検出を許可する（ToolbarView と同条件）。
    var canDetectDiffs: Bool {
        viewModel.project.images.contains { $0.role == .before }
            && viewModel.project.images.contains { $0.role == .after }
    }

    private func runDetectDiffs() {
        // 実行中フラグは VM の @Published。Toolbar 側のボタンと相互に無効化し、並行実行を防ぐ。
        guard !viewModel.isDetectingDiffs else { return }
        viewModel.isDetectingDiffs = true
        Task {
            do {
                try await viewModel.detectDiffs(options: viewModel.diffOptions)
            } catch {
                viewModel.diffErrorMessage = error.localizedDescription
            }
            viewModel.isDetectingDiffs = false
        }
    }

    /// Results 冒頭の統合操作と直近の統合・分割の結果。
    /// 統合は「選択 → Merge」の 2 段階にし、行の Add / Dismiss と誤操作しないよう分ける。
    @ViewBuilder
    var diffResultsToolbar: some View {
        let mergeable = viewModel.mergeableSelectedDiffGroupIDs
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                Button(mergeable.count >= 2 ? "Merge \(mergeable.count) selected" : "Merge selected") {
                    if let merged = viewModel.mergeSelectedDiffGroups() {
                        viewModel.diffOperationMessage = "Merged \(mergeable.joined(separator: ", ")) into \(merged.id)."
                    }
                }
                .disabled(mergeable.count < 2 || viewModel.isDetectingDiffs)
                .help("Combine the selected changes into one change, then add it as a single annotation.")
                .accessibilityIdentifier("diff-merge-selected")
                if !mergeable.isEmpty {
                    Button("Clear selection") {
                        viewModel.selectedDiffGroupIDs = []
                    }
                    .buttonStyle(.borderless)
                    .foregroundStyle(.secondary)
                }
            }
            Text(mergeable.count < 2
                 ? "Select two or more changes to merge them. Split re-checks one change at a finer size."
                 : "\(mergeable.joined(separator: ", ")) will become one change.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if let message = viewModel.diffOperationMessage {
                Label(message, systemImage: "info.circle")
                    .font(.caption)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("diff-operation-message")
            }
        }
        .padding(.vertical, 2)
    }

    /// 候補 1 件を領域内の再検出で分割する。検出と同じ実行中フラグで並行実行を防ぐ。
    func runSplitDiffGroup(_ group: DiffGroup) {
        guard !viewModel.isDetectingDiffs else { return }
        viewModel.isDetectingDiffs = true
        viewModel.diffOperationMessage = nil
        Task {
            do {
                let parts = try await viewModel.splitDiffGroup(group.id)
                viewModel.diffOperationMessage = parts.isEmpty
                    ? "\(group.id) could not be split further. Its changed pixels form one connected area."
                    : "Split \(group.id) into \(parts.map(\.id).joined(separator: ", "))."
            } catch {
                viewModel.diffErrorMessage = error.localizedDescription
            }
            viewModel.isDetectingDiffs = false
        }
    }

    /// 差分候補 1 件の行。Accept で編集可能な注釈に昇格、Ignore で候補から除外する。
    @ViewBuilder
    func detectedDiffRow(for group: DiffGroup) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Toggle(isOn: Binding(
                    get: { viewModel.selectedDiffGroupIDs.contains(group.id) },
                    set: { _ in viewModel.toggleDiffGroupSelection(group.id) }
                )) {
                    EmptyView()
                }
                .toggleStyle(.checkbox)
                .labelsHidden()
                .disabled(viewModel.isDetectingDiffs)
                .help("Select to merge with other changes")
                .accessibilityLabel("Select change \(group.id) to merge")
                // group.id は "D1" 形式の完全な ID（接頭辞を重ねない）。
                // 黄文字はライトモードの白背景で低コントラストになるため、塗り背景＋黒文字のチップにする。
                Text(group.id)
                    .font(.system(.subheadline, design: .monospaced))
                    .foregroundStyle(.black)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 1)
                    .background(RoundedRectangle(cornerRadius: 4).fill(Color.yellow))
                Text("\(group.diffPixels) px · \(Int(group.confidence * 100))%")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            HStack(spacing: 12) {
                Button("Add") {
                    if let annotation = viewModel.acceptDiffGroup(group) {
                        viewModel.requestedInstructionFocusID = annotation.id
                    }
                }
                .buttonStyle(.borderless)
                .disabled(!viewModel.canCreateAnnotation)
                .help(viewModel.annotationCapacityMessage ?? "Add an annotation from this difference")
                .accessibilityLabel("Add change \(group.id)")
                Button("Dismiss") {
                    viewModel.ignoreDiffGroup(group)
                }
                .buttonStyle(.borderless)
                .foregroundStyle(.secondary)
                .accessibilityLabel("Dismiss change \(group.id)")
                Button("Split") {
                    runSplitDiffGroup(group)
                }
                .buttonStyle(.borderless)
                .disabled(viewModel.isDetectingDiffs)
                .help("Re-check this area at a finer size and separate changes that are not connected")
                .accessibilityLabel("Split change \(group.id)")
            }
        }
        .padding(.vertical, 4)
    }
}

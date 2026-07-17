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
                .help("Lower values find subtler changes.")
        }
        VStack(alignment: .leading, spacing: 2) {
            Text("Cell size · \(Int(viewModel.diffOptions.cellSize)) px")
                .font(.caption)
            Slider(value: $viewModel.diffOptions.cellSize, in: 2...32, step: 1)
                .help("Smaller cells produce finer result groups.")
        }
        VStack(alignment: .leading, spacing: 2) {
            Text("Merge gap · \(Int(viewModel.diffOptions.mergeDistance)) px")
                .font(.caption)
            Slider(value: $viewModel.diffOptions.mergeDistance, in: 0...40, step: 1)
                .help("Lower values keep nearby changes separate.")
        }
        VStack(alignment: .leading, spacing: 2) {
            Text("Min area · \(Int(viewModel.diffOptions.minimumArea)) px")
                .font(.caption)
            Slider(value: $viewModel.diffOptions.minimumArea, in: 1...200, step: 1)
                .help("Smaller values include more visual noise.")
        }
        VStack(alignment: .leading, spacing: 2) {
            Text("Min density · \(Int(viewModel.diffOptions.minimumDensity * 100))%")
                .font(.caption)
            Slider(value: $viewModel.diffOptions.minimumDensity, in: 0...0.9, step: 0.05)
                .help("Higher values exclude diffuse glow.")
        }
        Button(viewModel.isDetectingDiffs ? "Finding..." : "Find changes") {
            runDetectDiffs()
        }
        .disabled(viewModel.isDetectingDiffs || !canDetectDiffs)
        .errorAlert("Find Changes Failed", message: $viewModel.diffErrorMessage)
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

    /// 差分候補 1 件の行。Accept で編集可能な注釈に昇格、Ignore で候補から除外する。
    @ViewBuilder
    func detectedDiffRow(for group: DiffGroup) -> some View {
        HStack {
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
            Spacer()
            Button("Add") {
                viewModel.acceptDiffGroup(group)
            }
            .buttonStyle(.borderless)
            Button("Dismiss") {
                viewModel.ignoreDiffGroup(group)
            }
            .buttonStyle(.borderless)
            .foregroundStyle(.secondary)
        }
    }
}

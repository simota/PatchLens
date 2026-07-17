import SwiftUI
import AppKit

/// Conformance Pass の Verify パネル（フェーズ5・flag-gated）。
/// ReadabilityDiagnostics 風のリストで、注釈 ID ごとに verdict チップ + 上書きコントロール、
/// および手動オフセット（drag fallback）を提供する。
/// モデル（viewModel.project.verdicts）からレンダリングする single source of truth。
struct VerifyPanelView: View {
    @EnvironmentObject private var viewModel: ProjectViewModel
    @Binding var isPresented: Bool

    @State private var importErrorMessage: String?
    @State private var runErrorMessage: String?
    @State private var isRunning = false
    /// 手動オフセット fallback の累積ドラッグ量（画像 px 相当の簡易表示）。
    @State private var manualOffset: CGSize = .zero
    /// ドラッグ確定済みの基点。onChanged では base + translation を表示し、
    /// onEnded で base に畳み込むことで複数回のドラッグを累積させる。
    @State private var manualOffsetBase: CGSize = .zero

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            controls
            Divider()
            verdictList
            Divider()
            followUpFooter
        }
        .frame(minWidth: 520, minHeight: 460)
        .alert("Import Verify Image Failed", isPresented: alertBinding($importErrorMessage)) {
            Button("OK", role: .cancel) { importErrorMessage = nil }
        } message: { Text(importErrorMessage ?? "") }
        .alert("Conformance Pass Failed", isPresented: alertBinding($runErrorMessage)) {
            Button("OK", role: .cancel) { runErrorMessage = nil }
        } message: { Text(runErrorMessage ?? "") }
    }

    // MARK: - Header

    private var header: some View {
        HStack {
            Text("Verify (Conformance Pass)")
                .font(.headline)
            Spacer()
            Button("Done") { isPresented = false }
                .keyboardShortcut(.defaultAction)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
    }

    // MARK: - Controls

    private var controls: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 12) {
                Button("Import Verify Image") { importVerifyImage() }
                Button(isRunning ? "Running..." : "Run Conformance Pass") { runPass() }
                    .disabled(isRunning || viewModel.project.verifyImageRef == nil)
                Spacer()
                manualOffsetControl
            }
            // 取り込み済み verify 画像のステータス表示。
            // ユーザーが「再インポートが必要か」を判断できるよう、ファイル名と取り込み済みバッジを出す。
            verifyImageStatus
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
    }

    /// verify 画像の現在の取り込み状態を表示する。
    /// - 未取り込み: グレーのプレースホルダ
    /// - 取り込み済み: ファイル名 + 緑のチェックバッジ
    @ViewBuilder
    private var verifyImageStatus: some View {
        if let asset = viewModel.project.verifyImageRef {
            let filename = URL(fileURLWithPath: asset.path).lastPathComponent
            HStack(spacing: 4) {
                Image(systemName: "checkmark.circle.fill")
                    .foregroundStyle(.green)
                    .imageScale(.small)
                Text("Verify image: \(filename)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        } else {
            HStack(spacing: 4) {
                Image(systemName: "photo.badge.plus")
                    .foregroundStyle(.secondary)
                    .imageScale(.small)
                Text("No verify image imported")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
            }
        }
    }

    /// 手動オフセット drag fallback。アライメントが効かないとき、ユーザーが
    /// verify を baseline へ手で合わせるためのドラッグハンドル（簡易）。
    /// ドラッグ後は "Apply offset & re-run" ボタンで明示的に再採点する。
    private var manualOffsetControl: some View {
        VStack(alignment: .trailing, spacing: 4) {
            HStack(spacing: 6) {
                Text("Manual offset:")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                // ドラッグハンドルだけだとポインタ以外で操作できないため、
                // dx/dy を直接調整できる Stepper を併設する（アクセシビリティ代替）。
                Stepper("dx=\(Int(manualOffset.width))", value: manualOffsetAxisBinding(\.width), step: 1)
                    .font(.caption)
                    .accessibilityLabel("Manual offset x")
                Stepper("dy=\(Int(manualOffset.height))", value: manualOffsetAxisBinding(\.height), step: 1)
                    .font(.caption)
                    .accessibilityLabel("Manual offset y")
            }
            HStack(spacing: 8) {
                RoundedRectangle(cornerRadius: 6)
                    .fill(Color.accentColor.opacity(0.15))
                    .frame(width: 100, height: 28)
                    .overlay(Text("drag to align").font(.caption2).foregroundStyle(.secondary))
                    .gesture(
                        DragGesture()
                            .onChanged { value in
                                manualOffset = CGSize(width: manualOffsetBase.width + value.translation.width,
                                                      height: manualOffsetBase.height + value.translation.height)
                            }
                            .onEnded { _ in
                                manualOffsetBase = manualOffset
                            }
                    )
                    .help("Drag to nudge the verify image onto the baseline when auto-alignment is unreliable")
                    .accessibilityLabel("Drag handle to align verify image")
                // 非ゼロのオフセットが積まれているときだけ表示し、再採点を明示的に促す。
                if manualOffset != .zero {
                    Button("Apply & re-run") {
                        runPassWithManualOffset()
                    }
                    .disabled(isRunning || viewModel.project.verifyImageRef == nil)
                    .font(.caption)
                    .help("Apply the manual offset and re-run the Conformance Pass with this alignment override")
                    Button("Reset") {
                        manualOffset = .zero
                        manualOffsetBase = .zero
                    }
                    .font(.caption)
                    .help("Reset the manual offset to zero")
                }
            }
        }
    }

    /// 手動オフセットの 1 軸ぶんの Binding。Stepper 変更時は drag の基点（manualOffsetBase）も
    /// 同期し、直後のドラッグが Stepper 分を巻き戻さないようにする。
    private func manualOffsetAxisBinding(_ axis: WritableKeyPath<CGSize, CGFloat>) -> Binding<Double> {
        Binding {
            Double(manualOffset[keyPath: axis])
        } set: { value in
            manualOffset[keyPath: axis] = CGFloat(value)
            manualOffsetBase = manualOffset
        }
    }

    // MARK: - Follow-up round (Conformance-Driven Re-Request)

    /// 収束ループのフッター。現ラウンドの解決/残差サマリと「次ラウンド生成」ボタン。
    /// ボタンは `canStartFollowUpRound`（未解決が残るときのみ）で活性化する。
    private var followUpFooter: some View {
        HStack(spacing: 12) {
            if project.round > 1 || !viewModel.project.verdicts.isEmpty {
                Text(viewModel.roundSummary)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            // 実行中は無効化し、採点途中の古い verdict が新ラウンドに書き込まれるのを防ぐ。
            Button("Generate Follow-up Round") { viewModel.startFollowUpRound() }
                .disabled(!viewModel.canStartFollowUpRound || isRunning)
                .help("Carry violated/unclear annotations into a new round; resolved areas become "
                    + "Do-Not-Change constraints. The verify image becomes the new baseline.")
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
    }

    private var project: ProjectDocument { viewModel.project }

    // MARK: - Verdict list

    private var verdictList: some View {
        let gradable = viewModel.project.annotations.filter { $0.status == .confirmed }
        return Group {
            if gradable.isEmpty {
                Label("No confirmed annotations to verify", systemImage: "tray")
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 10) {
                        ForEach(gradable) { annotation in
                            verdictRow(annotation)
                        }
                    }
                    .padding(16)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
    }

    @ViewBuilder
    private func verdictRow(_ annotation: Annotation) -> some View {
        let verdict = viewModel.verdict(for: annotation.id)
        HStack(alignment: .center, spacing: 10) {
            Text(viewModel.project.annotationDisplayLabel(for: annotation.id))
                .font(.system(.body, design: .monospaced).weight(.semibold))
                .frame(width: 44, alignment: .leading)
            verdictChip(verdict)
            if let v = verdict {
                // changedPixelRatio: 採点根拠値をインラインで表示。
                // source=auto 時のみ表示（human override は根拠値が意味を持たない）。
                if v.source == .auto {
                    ratioIndicator(v.changedPixelRatio)
                }
                if v.source == .human {
                    Text("(override)").font(.caption).foregroundStyle(.secondary)
                }
                // unclear の場合はアライメント不確実である旨を明示する（Retina/scale 不一致の
                // 既知制限を沈黙させず可視化する。scale-aware resampling は v2 FE-1 で対応）。
                if v.verdict == .unclear, v.source == .auto {
                    Text("scale/alignment uncertain")
                        .font(.caption2)
                        .foregroundStyle(.orange.opacity(0.85))
                        .help("Verdict is unclear because auto-alignment confidence is low or scale "
                            + "does not match 1.0 (e.g. Retina vs non-Retina). "
                            + "Use manual offset or scale-aware re-sampling (v2) to resolve.")
                }
            }
            Spacer()
            overrideMenu(for: annotation.id)
        }
    }

    /// changedPixelRatio を小型の % ラベル + 幅比バーで表示する。
    /// 採点根拠を見える化して、ユーザーが真の Violated と alignment-failure Unclear を区別できるようにする。
    @ViewBuilder
    private func ratioIndicator(_ ratio: Double) -> some View {
        let pct = Int((ratio * 100).rounded())
        HStack(spacing: 4) {
            // mini-bar: 幅 40pt を 100% と対応させる。
            GeometryReader { _ in
                ZStack(alignment: .leading) {
                    RoundedRectangle(cornerRadius: 2)
                        .fill(Color.secondary.opacity(0.15))
                    RoundedRectangle(cornerRadius: 2)
                        .fill(ratio >= 0.10 ? Color.red.opacity(0.55) : Color.secondary.opacity(0.45))
                        .frame(width: CGFloat(min(ratio, 1.0)) * 40)
                }
            }
            .frame(width: 40, height: 6)
            Text("\(pct)%")
                .font(.caption2)
                .foregroundStyle(.secondary)
                .frame(width: 28, alignment: .trailing)
        }
        .help("Changed pixel ratio in this annotation's region (\(pct)%). "
            + "Below 2% = no change, above 10% = changed, in-between = unclear.")
    }

    @ViewBuilder
    private func verdictChip(_ verdict: ConformanceVerdict?) -> some View {
        let style = chipStyle(verdict?.verdict)
        HStack(spacing: 4) {
            Image(systemName: style.symbol)
            Text(style.label)
        }
        .font(.caption.weight(.semibold))
        .padding(.horizontal, 8)
        .padding(.vertical, 3)
        .background(style.color.opacity(0.18))
        .foregroundStyle(style.color)
        .clipShape(Capsule())
    }

    private func overrideMenu(for annotationID: String) -> some View {
        Menu("Override") {
            Button("Mark Satisfied") { viewModel.overrideVerdict(annotationID: annotationID, to: .satisfied) }
            Button("Mark Violated") { viewModel.overrideVerdict(annotationID: annotationID, to: .violated) }
            Button("Mark Unclear") { viewModel.overrideVerdict(annotationID: annotationID, to: .unclear) }
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
    }

    private func chipStyle(_ verdict: Verdict?) -> (label: String, symbol: String, color: Color) {
        switch verdict {
        case .satisfied: return ("Satisfied", "checkmark.seal.fill", .green)
        case .violated:  return ("Violated", "xmark.octagon.fill", .red)
        case .unclear:   return ("Unclear", "questionmark.diamond.fill", .orange)
        case nil:        return ("Not graded", "minus.circle", .secondary)
        }
    }

    // MARK: - Actions

    private func importVerifyImage() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [.image]
        panel.prompt = "Import Verify Image"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        Task {
            do { try await viewModel.importVerifyImage(at: url) }
            catch { importErrorMessage = error.localizedDescription }
        }
    }

    private func runPass() {
        // Run も現在の手動オフセットを尊重する（積んだオフセットを黙って捨てない）。
        runPassWithManualOffset()
    }

    /// manualOffset を Image Coordinate の CGPoint として ConformancePass に渡す。
    /// ドラッグ量（View pt 相当の簡易値）をそのまま px として供給するのは
    /// 現行の "簡易ハンドル" 仕様どおり（CoordinateMapper を挟む精密変換は v2）。
    private func runPassWithManualOffset(offset: CGPoint? = nil) {
        isRunning = true
        let point = offset ?? CGPoint(x: manualOffset.width, y: manualOffset.height)
        Task {
            do { try await viewModel.runConformancePass(manualOffset: point) }
            catch { runErrorMessage = error.localizedDescription }
            isRunning = false
        }
    }

    private func alertBinding(_ message: Binding<String?>) -> Binding<Bool> {
        Binding(get: { message.wrappedValue != nil }, set: { if !$0 { message.wrappedValue = nil } })
    }
}

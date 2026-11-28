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
    @State private var isImporting = false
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
        .frame(minWidth: 620, idealWidth: 720, minHeight: 580, idealHeight: 700)
        // 手動オフセットは検証画像に固有。Undo / 次ラウンド / 別プロジェクトで検証画像が
        // 変わったら持ち越さない（正しく揃った画像でも古いずれで採点してしまう）。
        .onChange(of: viewModel.project.verifyImageRef) { _, _ in resetManualOffset() }
        .alert("Import Verify Image Failed", isPresented: alertBinding($importErrorMessage)) {
            Button("OK", role: .cancel) { importErrorMessage = nil }
        } message: { Text(importErrorMessage ?? "") }
        .alert("Conformance Pass Failed", isPresented: alertBinding($runErrorMessage)) {
            Button("OK", role: .cancel) { runErrorMessage = nil }
        } message: { Text(runErrorMessage ?? "") }
    }

    // MARK: - Header

    private var header: some View {
        HStack(alignment: .top, spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Verify (Conformance Pass)")
                    .font(.title3.weight(.semibold))
                Text("Compare the implementation with your confirmed annotations.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            Button("Done") { isPresented = false }
                .keyboardShortcut(.cancelAction)
                .accessibilityIdentifier("verify-done-button")
        }
        .padding(16)
    }

    // MARK: - Controls

    private var controls: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                Button("Import Verify Image") { importVerifyImage() }
                    .disabled(isRunning || isImporting)
                    .accessibilityIdentifier("verify-import-button")
                Spacer(minLength: 8)
                if isRunning || isImporting {
                    ProgressView()
                        .controlSize(.small)
                        .accessibilityLabel(isImporting ? "Importing verify image" : "Running conformance pass")
                }
                Button(isRunning ? "Running…" : "Run Conformance Pass") { runPass() }
                    .buttonStyle(.borderedProminent)
                    .disabled(!canRunPass)
                    .help("Compare confirmed annotations against the imported verify image")
                    .accessibilityIdentifier("verify-run-button")
            }
            verifyImageStatus
            runBlockedReason
            Divider()
            DisclosureGroup {
                manualOffsetControl
                    .padding(.top, 10)
            } label: {
                HStack {
                    Text("Manual alignment")
                    Spacer(minLength: 8)
                    if manualOffset != .zero {
                        Text("X: \(Int(manualOffset.width)) · Y: \(Int(manualOffset.height)) px")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .accessibilityIdentifier("verify-manual-offset")
        }
        .padding(16)
        .background(Color(nsColor: .controlBackgroundColor).opacity(0.45))
    }

    private var canRunPass: Bool {
        !isRunning && !isImporting && viewModel.project.verifyImageRef != nil
            && !viewModel.gradableConformanceAnnotations.isEmpty
    }

    /// verify 画像はあるのに採点対象が無いと Run は無効になる。理由を表示しないと操作が止まって見えるため、
    /// 次に何をすればよいかを示す（verify 画像が無い場合は `verifyImageStatus` が案内する）。
    @ViewBuilder
    private var runBlockedReason: some View {
        if viewModel.project.verifyImageRef != nil,
           viewModel.gradableConformanceAnnotations.isEmpty {
            Label("Confirm at least one change or Do Not Change annotation to run the pass. Notes are not graded.",
                  systemImage: "info.circle")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("verify-run-blocked-reason")
        }
    }

    /// ファイル名を折り詰めても、ヘルプと読み上げでは全体を確認できる。
    @ViewBuilder
    private var verifyImageStatus: some View {
        if let asset = viewModel.project.verifyImageRef {
            let filename = URL(fileURLWithPath: asset.path).lastPathComponent
            HStack(spacing: 8) {
                Label("Imported", systemImage: "checkmark.circle.fill")
                    .foregroundStyle(.green)
                    .fixedSize()
                Text(filename)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .help(filename)
            }
            .font(.caption)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Verify image imported: \(filename)")
        } else {
            Label("Import an implementation screenshot to start verification.", systemImage: "photo.badge.plus")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    /// 手動オフセットは独立した領域に配置し、ドラッグの代替として Stepper を提供する。
    private var manualOffsetControl: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("If automatic alignment is uncertain, adjust the verify image position in pixels and run again.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 24) {
                Stepper("X: \(Int(manualOffset.width)) px", value: manualOffsetAxisBinding(\.width), step: 1)
                    .accessibilityLabel("Manual offset x")
                    .accessibilityValue("\(Int(manualOffset.width)) pixels")
                Stepper("Y: \(Int(manualOffset.height)) px", value: manualOffsetAxisBinding(\.height), step: 1)
                    .accessibilityLabel("Manual offset y")
                    .accessibilityValue("\(Int(manualOffset.height)) pixels")
            }
            .font(.callout.monospacedDigit())
            HStack(spacing: 12) {
                RoundedRectangle(cornerRadius: 6)
                    .fill(Color.accentColor.opacity(0.12))
                    .frame(width: 130, height: 30)
                    .overlay(Label("Drag to align", systemImage: "move.3d").font(.caption))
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
                    .allowsHitTesting(!isRunning && !isImporting)
                    .help("Drag to nudge the verify image onto the baseline, or use the X and Y controls")
                    .accessibilityHidden(true)
                Spacer(minLength: 8)
                Button("Reset") { resetManualOffset() }
                .disabled(manualOffset == .zero)
                .help("Reset the manual offset to zero")
                Button("Apply & re-run") { runPassWithManualOffset() }
                    .disabled(!canRunPass || manualOffset == .zero)
                    .help("Apply the manual offset and re-run the Conformance Pass")
            }
        }
        .disabled(isRunning || isImporting)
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
        VStack(alignment: .leading, spacing: 10) {
            if let followUpSummary = viewModel.followUpRoundSummary {
                Text(followUpSummary)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else if project.round > 1 || !viewModel.project.verdicts.isEmpty {
                Text(viewModel.roundSummary)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                Text("Review the results, then carry unresolved annotations into a follow-up round.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Spacer(minLength: 0)
                Button("Generate Follow-up Round") { viewModel.startFollowUpRound() }
                    .disabled(!viewModel.canStartFollowUpRound || isRunning || isImporting)
                    .help(viewModel.canStartFollowUpRound
                          ? "Carry violated/unclear annotations into a new round; resolved areas become "
                            + "Do Not Change. The verify image becomes the new baseline."
                          : "Available when a Conformance Pass leaves at least one violated or unclear change.")
            }
        }
        .padding(16)
    }

    private var project: ProjectDocument { viewModel.project }

    // MARK: - Verdict list

    private var verdictList: some View {
        // 非アクションの note は採点しないため、結果一覧と手動上書きの対象にも含めない。
        let gradable = viewModel.gradableConformanceAnnotations
        return VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("Annotation Results")
                    .font(.headline)
                Spacer()
                Text("\(gradable.count) confirmed")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 16)
            .padding(.top, 14)
            if gradable.isEmpty {
                ContentUnavailableView(
                    "No confirmed annotations",
                    systemImage: "checkmark.bubble",
                    description: Text("Confirm the annotations you want to check, then return to Verify.")
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                // 変更禁止を先に検収する（conformance.md の Violated Constraints 節と同じ順序）。
                let constraints = gradable.filter(\.doNotChange)
                let changes = gradable.filter { !$0.doNotChange }
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 10) {
                        if !constraints.isEmpty {
                            Label(constraintSummary(constraints), systemImage: "lock.fill")
                                .font(.subheadline.weight(.semibold))
                            ForEach(constraints) { annotation in
                                verdictRow(annotation)
                            }
                            if !changes.isEmpty {
                                Text("Changes")
                                    .font(.subheadline.weight(.semibold))
                                    .padding(.top, 6)
                            }
                        }
                        ForEach(changes) { annotation in
                            verdictRow(annotation)
                        }
                    }
                    .padding(16)
                }
            }
        }
    }

    /// 例: "Do Not Change — 1 held · 1 violated"。未採点・unclear は件数があるときだけ添える。
    private func constraintSummary(_ constraints: [Annotation]) -> String {
        let verdicts = constraints.map { viewModel.verdict(for: $0.id)?.verdict }
        var parts = ["\(verdicts.filter { $0 == .satisfied }.count) held",
                     "\(verdicts.filter { $0 == .violated }.count) violated"]
        let unclear = verdicts.filter { $0 == .unclear }.count
        if unclear > 0 { parts.append("\(unclear) unclear") }
        let pending = verdicts.filter { $0 == nil }.count
        if pending > 0 { parts.append("\(pending) not checked") }
        return "Do Not Change — " + parts.joined(separator: " · ")
    }

    @ViewBuilder
    private func verdictRow(_ annotation: Annotation) -> some View {
        let verdict = viewModel.verdict(for: annotation.id)
        let label = viewModel.project.annotationDisplayLabel(for: annotation.id)
        let instruction = annotation.instruction.trimmingCharacters(in: .whitespacesAndNewlines)
        let isSelected = viewModel.selectedAnnotationID == annotation.id
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Button {
                    viewModel.selectedAnnotationID = annotation.id
                } label: {
                    Text(label)
                        .font(.system(.body, design: .monospaced).weight(.semibold))
                        .fixedSize(horizontal: false, vertical: true)
                }
                .buttonStyle(.plain)
                .help("Select this annotation on the canvas")
                .accessibilityLabel("Select annotation \(label)")
                .accessibilityValue(isSelected ? "Selected" : "Not selected")
                verdictChip(verdict)
                Spacer(minLength: 0)
                overrideMenu(for: annotation.id)
                    .disabled(isRunning || isImporting)
            }
            Text(instruction.isEmpty ? "No instruction provided" : instruction)
                .font(.callout)
                .foregroundStyle(instruction.isEmpty ? .secondary : .primary)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
            if let verdict {
                if verdict.source == .auto {
                    ratioIndicator(verdict.changedPixelRatio)
                    if verdict.verdict == .unclear {
                        Label("Scale or alignment is uncertain", systemImage: "exclamationmark.triangle")
                            .font(.caption)
                            .foregroundStyle(.orange)
                            .fixedSize(horizontal: false, vertical: true)
                            .help("Use screenshots captured at the same scale, or adjust Manual alignment and run again.")
                    }
                } else if verdict.source == .human {
                    Label("Manually overridden", systemImage: "person.fill")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            isSelected ? Color.accentColor.opacity(0.07) : Color(nsColor: .controlBackgroundColor),
            in: RoundedRectangle(cornerRadius: 10)
        )
        .overlay {
            RoundedRectangle(cornerRadius: 10)
                .strokeBorder(isSelected ? Color.accentColor.opacity(0.55) : Color.secondary.opacity(0.15))
        }
        .accessibilityElement(children: .contain)
    }

    /// changedPixelRatio を小型の % ラベル + 幅比バーで表示する。
    /// 採点根拠を見える化して、ユーザーが真の Violated と alignment-failure Unclear を区別できるようにする。
    private func ratioIndicator(_ ratio: Double) -> some View {
        let boundedRatio = ratio.isFinite ? min(max(ratio, 0), 1) : 0
        let pct = Int((boundedRatio * 100).rounded())
        return HStack(spacing: 8) {
            ProgressView(value: boundedRatio)
                .progressViewStyle(.linear)
                .frame(width: 68)
                .accessibilityHidden(true)
            Text("Changed pixels: \(pct)%")
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
        }
        .help("Changed pixel ratio in this annotation's region. "
            + "Below 2% = no change, above 10% = changed, in-between = unclear.")
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Changed pixel ratio: \(pct) percent")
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
        .fixedSize()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(style.label)
    }

    private func overrideMenu(for annotationID: String) -> some View {
        Menu("Override") {
            Button("Mark Satisfied") { viewModel.overrideVerdict(annotationID: annotationID, to: .satisfied) }
            Button("Mark Violated") { viewModel.overrideVerdict(annotationID: annotationID, to: .violated) }
            Button("Mark Unclear") { viewModel.overrideVerdict(annotationID: annotationID, to: .unclear) }
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .accessibilityLabel("Override verdict for \(viewModel.project.annotationDisplayLabel(for: annotationID))")
    }

    private func chipStyle(_ verdict: Verdict?) -> (label: String, symbol: String, color: Color) {
        switch verdict {
        case .satisfied: return (Verdict.satisfied.displayName, "checkmark.seal.fill", .green)
        case .violated:  return (Verdict.violated.displayName, "xmark.octagon.fill", .red)
        case .unclear:   return (Verdict.unclear.displayName, "questionmark.diamond.fill", .orange)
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
        isImporting = true
        Task {
            do {
                try await viewModel.importVerifyImage(at: url)
                // 同じファイルの再取り込みでは verifyImageRef が変わらないため、ここでも戻す。
                resetManualOffset()
            } catch { importErrorMessage = error.localizedDescription }
            isImporting = false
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
        guard canRunPass else { return }
        isRunning = true
        let point = offset ?? CGPoint(x: manualOffset.width, y: manualOffset.height)
        Task {
            do { try await viewModel.runConformancePass(manualOffset: point) }
            catch { runErrorMessage = error.localizedDescription }
            isRunning = false
        }
    }

    private func resetManualOffset() {
        manualOffset = .zero
        manualOffsetBase = .zero
    }

    private func alertBinding(_ message: Binding<String?>) -> Binding<Bool> {
        Binding(get: { message.wrappedValue != nil }, set: { if !$0 { message.wrappedValue = nil } })
    }
}

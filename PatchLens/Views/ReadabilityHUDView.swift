import SwiftUI

/// 著作中にキャンバス右上へ重ねる LLM Readability 診断の HUD（docs/spec/09・F1）。
/// 書き出し時にしか分からなかった診断を、注釈を編集するたびリアルタイムに見せて手戻りを防ぐ。
/// 既存の `ReadabilityDiagnostics`（ExportPreview と同一）を再利用し、ロジックは増やさない。
struct ReadabilityHUDView: View {
    @EnvironmentObject private var viewModel: ProjectViewModel
    @State private var expanded = false

    var body: some View {
        // 注釈対象（画像）が無いうちは出さない。空キャンバスに「Readable」を出すノイズを避ける。
        if !viewModel.project.images.isEmpty {
            let diagnostics = viewModel.liveDiagnostics
            VStack(alignment: .trailing, spacing: 6) {
                pill(diagnostics)
                if expanded, !diagnostics.isEmpty {
                    list(diagnostics)
                }
            }
            .padding(10)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
            // パネル・ピル自身だけがタップを受け、残りはキャンバスへ透過する。
            .allowsHitTesting(true)
        }
    }

    // MARK: - Pill（折りたたみ時の常設サマリー）

    @ViewBuilder
    private func pill(_ diagnostics: [ReadabilityDiagnostics.Diagnostic]) -> some View {
        let errors = diagnostics.filter { $0.severity == .error }.count
        let warnings = diagnostics.filter { $0.severity == .warning }.count
        let infos = diagnostics.filter { $0.severity == .info }.count

        Button {
            expanded.toggle()
        } label: {
            HStack(spacing: 8) {
                if diagnostics.isEmpty {
                    Image(systemName: "checkmark.seal.fill").foregroundStyle(.green)
                    Text("Readable").font(.callout.weight(.medium))
                } else {
                    if errors > 0 { countBadge(errors, system: "exclamationmark.octagon.fill", color: .red) }
                    if warnings > 0 { countBadge(warnings, system: "exclamationmark.triangle.fill", color: .orange) }
                    if infos > 0 { countBadge(infos, system: "info.circle", color: .secondary) }
                    Image(systemName: expanded ? "chevron.up" : "chevron.down")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(.regularMaterial, in: Capsule())
            .overlay(Capsule().stroke(.quaternary, lineWidth: 1))
        }
        .buttonStyle(.plain)
        .help(diagnostics.isEmpty
              ? "No readability issues — ready to export"
              : "Readability issues found while authoring. Click to expand.")
        // 問題ゼロのときは展開状態を畳んでおく（ピルだけ残す）。
        .onChange(of: diagnostics.isEmpty) { _, isEmpty in
            if isEmpty { expanded = false }
        }
    }

    private func countBadge(_ count: Int, system: String, color: Color) -> some View {
        HStack(spacing: 3) {
            Image(systemName: system).foregroundStyle(color)
            Text("\(count)").font(.callout.weight(.semibold).monospacedDigit())
        }
    }

    // MARK: - List（展開時の詳細）

    private func list(_ diagnostics: [ReadabilityDiagnostics.Diagnostic]) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                ForEach(Array(diagnostics.enumerated()), id: \.offset) { _, diagnostic in
                    row(diagnostic)
                }
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(width: 320)
        .frame(maxHeight: 280)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(.quaternary, lineWidth: 1))
        .shadow(color: .black.opacity(0.18), radius: 8, y: 2)
    }

    @ViewBuilder
    private func row(_ diagnostic: ReadabilityDiagnostics.Diagnostic) -> some View {
        HStack(alignment: .top, spacing: 8) {
            switch diagnostic.severity {
            case .error:
                Image(systemName: "exclamationmark.octagon.fill").foregroundStyle(.red)
            case .warning:
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
            case .info:
                Image(systemName: "info.circle").foregroundStyle(.secondary)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(diagnostic.message)
                    .font(.caption)
                    .fixedSize(horizontal: false, vertical: true)
                Text(diagnostic.annotationID.map { "\($0) · \(diagnostic.code)" } ?? diagnostic.code)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
    }
}

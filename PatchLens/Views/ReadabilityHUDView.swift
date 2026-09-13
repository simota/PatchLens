import SwiftUI

/// キャンバスのステータスバーから開く LLM Readability 診断。
/// 詳細を popover に分離し、注釈中の画像やキャンバス座標を押し広げない。
struct ReadabilityHUDView: View {
    @EnvironmentObject private var viewModel: ProjectViewModel
    @State private var expanded = false

    var body: some View {
        if !viewModel.project.images.isEmpty {
            let diagnostics = viewModel.liveDiagnostics
            Group {
                if diagnostics.isEmpty {
                    Label("Readable", systemImage: "checkmark.seal.fill")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.green)
                        .help("No readability issues in the current project")
                } else {
                    Button {
                        expanded.toggle()
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: summaryImage(diagnostics))
                                .foregroundStyle(summaryColor(diagnostics))
                            Text("Readability · \(diagnostics.count)")
                                .font(.caption.weight(.medium).monospacedDigit())
                            Image(systemName: expanded ? "chevron.down" : "chevron.up")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 5)
                        .background(.regularMaterial, in: Capsule())
                        .overlay(Capsule().stroke(.quaternary, lineWidth: 1))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Readability diagnostics")
                    .accessibilityValue(diagnosticSummary(diagnostics))
                    .accessibilityHint("Show diagnostic details")
                    .accessibilityIdentifier("readability-diagnostics-button")
                    .help(diagnosticSummary(diagnostics))
                    .popover(isPresented: $expanded, arrowEdge: .bottom) {
                        details(diagnostics)
                    }
                }
            }
            .fixedSize()
            .onChange(of: diagnostics.isEmpty) { _, isEmpty in
                if isEmpty { expanded = false }
            }
        }
    }

    private func details(_ diagnostics: [ReadabilityDiagnostics.Diagnostic]) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .top, spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Readability Diagnostics")
                        .font(.headline)
                    Text(diagnosticSummary(diagnostics))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
                Button { expanded = false } label: {
                    Image(systemName: "xmark")
                }
                .buttonStyle(.plain)
                .keyboardShortcut(.cancelAction)
                .accessibilityLabel("Close readability diagnostics")
                .help("Close readability diagnostics")
            }
            .padding(14)
            Divider()
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 8) {
                    ForEach(Array(diagnostics.enumerated()), id: \.offset) { _, diagnostic in
                        if let id = diagnostic.annotationID,
                           viewModel.project.annotations.contains(where: { $0.id == id }) {
                            Button {
                                viewModel.selectedAnnotationID = id
                                expanded = false
                            } label: {
                                row(diagnostic, selectable: true)
                            }
                            .buttonStyle(.plain)
                            .accessibilityHint("Select this annotation on the canvas")
                        } else {
                            row(diagnostic, selectable: false)
                        }
                    }
                }
                .padding(10)
            }
            .frame(maxHeight: 320)
        }
        .frame(width: 360)
    }

    private func row(_ diagnostic: ReadabilityDiagnostics.Diagnostic, selectable: Bool) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: diagnosticImage(diagnostic.severity))
                .foregroundStyle(diagnosticColor(diagnostic.severity))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text(diagnostic.message)
                    .font(.callout)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                Text("\(diagnostic.severity.rawValue.capitalized) · " +
                     (diagnostic.annotationID.map { "\($0) · \(diagnostic.code)" } ?? diagnostic.code))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
            if selectable {
                Image(systemName: "arrow.up.left")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.secondary.opacity(0.06), in: RoundedRectangle(cornerRadius: 8))
        .contentShape(RoundedRectangle(cornerRadius: 8))
        .accessibilityElement(children: .combine)
    }

    private func diagnosticSummary(_ diagnostics: [ReadabilityDiagnostics.Diagnostic]) -> String {
        let errors = diagnostics.filter { $0.severity == .error }.count
        let warnings = diagnostics.filter { $0.severity == .warning }.count
        let infos = diagnostics.filter { $0.severity == .info }.count
        var parts: [String] = []
        if errors > 0 { parts.append("\(errors) \(errors == 1 ? "error" : "errors")") }
        if warnings > 0 { parts.append("\(warnings) \(warnings == 1 ? "warning" : "warnings")") }
        if infos > 0 { parts.append("\(infos) \(infos == 1 ? "note" : "notes")") }
        return parts.joined(separator: ", ")
    }

    private func summaryImage(_ diagnostics: [ReadabilityDiagnostics.Diagnostic]) -> String {
        diagnosticImage(highestSeverity(diagnostics))
    }

    private func summaryColor(_ diagnostics: [ReadabilityDiagnostics.Diagnostic]) -> Color {
        diagnosticColor(highestSeverity(diagnostics))
    }

    private func highestSeverity(_ diagnostics: [ReadabilityDiagnostics.Diagnostic]) -> ReadabilityDiagnostics.Severity {
        if diagnostics.contains(where: { $0.severity == .error }) { return .error }
        if diagnostics.contains(where: { $0.severity == .warning }) { return .warning }
        return .info
    }

    private func diagnosticImage(_ severity: ReadabilityDiagnostics.Severity) -> String {
        switch severity {
        case .error: return "exclamationmark.octagon.fill"
        case .warning: return "exclamationmark.triangle.fill"
        case .info: return "info.circle"
        }
    }

    private func diagnosticColor(_ severity: ReadabilityDiagnostics.Severity) -> Color {
        switch severity {
        case .error: return .red
        case .warning: return .orange
        case .info: return .secondary
        }
    }
}

import SwiftUI
import AppKit

/// 実際の ExportRenderer と同じ final PNG、出力集合、診断を同時に確認する Visual Preflight。
struct ExportPreviewView: View {
    @EnvironmentObject private var viewModel: ProjectViewModel
    @Binding var isPresented: Bool

    @State private var previewImage: NSImage?
    @State private var previewError: String?
    @State private var isRendering = false
    @State private var partition: OutputPartition = .included

    private enum OutputPartition: String, CaseIterable, Identifiable {
        case included
        case needs
        case excluded

        var id: String { rawValue }
        var label: String {
            switch self {
            case .included: return "Included"
            case .needs: return "Needs"
            case .excluded: return "Excluded"
            }
        }
        var systemImage: String {
            switch self {
            case .included: return "checkmark.circle.fill"
            case .needs: return "circle.dashed"
            case .excluded: return "minus.circle.fill"
            }
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            HSplitView {
                visualPane
                    .frame(minWidth: 520)
                outputInspector
                    .frame(minWidth: 320, idealWidth: 360, maxWidth: 440)
            }
        }
        .frame(minWidth: 900, minHeight: 620)
        .task(id: viewModel.project) { await renderPreview() }
    }

    private var header: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Visual Preflight")
                    .font(.headline)
                Text("Final PNG · Included annotations only")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            readinessLabel
            Button("Done") { isPresented = false }
                .keyboardShortcut(.cancelAction)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
    }

    private var readinessLabel: some View {
        let readiness = viewModel.exportReadiness
        return Label(
            readiness.canExport ? "Ready to export" : (readiness.blockingReason ?? "Not ready"),
            systemImage: readiness.canExport ? "checkmark.seal.fill" : "exclamationmark.triangle.fill"
        )
        .font(.callout.weight(.semibold))
        .foregroundStyle(readiness.canExport ? Color.green : Color.orange)
        .accessibilityIdentifier("preflight-readiness")
    }

    private var visualPane: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("annotated.png")
                    .font(.subheadline.weight(.semibold))
                Spacer()
                if let selected = viewModel.selectedAnnotation {
                    Label(
                        "Selected: \(viewModel.project.annotationDisplayLabel(for: selected.id)) · \(selected.status.displayName)",
                        systemImage: selected.status.systemImage
                    )
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }
            }
            ZStack {
                RoundedRectangle(cornerRadius: 8)
                    .fill(Color(nsColor: .underPageBackgroundColor))
                if isRendering {
                    ProgressView("Rendering final PNG…")
                } else if let previewImage {
                    ScrollView([.horizontal, .vertical]) {
                        Image(nsImage: previewImage)
                            .resizable()
                            .scaledToFit()
                            .accessibilityLabel("Final annotated PNG preview with included annotations only")
                            .padding(12)
                    }
                } else {
                    ContentUnavailableView(
                        "Preview unavailable",
                        systemImage: "photo.badge.exclamationmark",
                        description: Text(previewError ?? "Open an image to render the final output.")
                    )
                }
            }
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(.secondary.opacity(0.25)))

            DisclosureGroup("instructions.md") {
                ScrollView {
                    Text(viewModel.exportPreviewMarkdown)
                        .font(.system(.caption, design: .monospaced))
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(8)
                }
                .frame(maxHeight: 150)
                .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 6))
            }
        }
        .padding(16)
    }

    private var outputInspector: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Output Ledger")
                .font(.subheadline.weight(.semibold))
            partitionPicker
            List(partitionAnnotations, selection: $viewModel.selectedAnnotationID) { annotation in
                VStack(alignment: .leading, spacing: 3) {
                    HStack {
                        Label(viewModel.project.annotationDisplayLabel(for: annotation.id), systemImage: annotation.status.systemImage)
                            .font(.system(.body, design: .monospaced).weight(.semibold))
                        Spacer()
                        Text(annotation.type.rawValue.capitalized)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Text(ledgerSummary(annotation))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
                .frame(minHeight: 40)
                .tag(annotation.id)
                .accessibilityLabel("\(viewModel.project.annotationDisplayLabel(for: annotation.id)), \(annotation.status.displayName), \(ledgerSummary(annotation))")
            }
            .frame(minHeight: 150, maxHeight: 240)

            Divider()
            Text("Readability Diagnostics")
                .font(.subheadline.weight(.semibold))
            diagnosticsList
        }
        .padding(16)
    }

    private var partitionPicker: some View {
        Picker("Output partition", selection: $partition) {
            ForEach(OutputPartition.allCases) { item in
                Label("\(item.label) \(count(for: item))", systemImage: item.systemImage)
                    .tag(item)
            }
        }
        .pickerStyle(.segmented)
        .labelsHidden()
    }

    private var partitionAnnotations: [Annotation] {
        switch partition {
        case .included: return viewModel.project.annotations.filter { $0.status == .confirmed }
        case .needs: return viewModel.project.annotations.filter {
            $0.status == .candidate || ($0.status == .ignored && trimmedReason($0).isEmpty)
        }
        case .excluded: return viewModel.project.annotations.filter {
            $0.status == .ignored && !trimmedReason($0).isEmpty
        }
        }
    }

    private func count(for partition: OutputPartition) -> Int {
        switch partition {
        case .included: return viewModel.exportReadiness.includedCount
        case .needs: return viewModel.exportReadiness.needsWorkCount + viewModel.exportReadiness.invalidExclusionCount
        case .excluded: return viewModel.exportReadiness.excludedCount
        }
    }

    private func ledgerSummary(_ annotation: Annotation) -> String {
        if annotation.status == .ignored {
            let reason = trimmedReason(annotation)
            return reason.isEmpty ? "Exclusion reason required" : "Excluded: \(reason)"
        }
        let instruction = annotation.instruction.trimmingCharacters(in: .whitespacesAndNewlines)
        return instruction.isEmpty ? "Instruction required" : instruction
    }

    private func trimmedReason(_ annotation: Annotation) -> String {
        annotation.exclusionReason?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    }

    @ViewBuilder
    private var diagnosticsList: some View {
        let diagnostics = ReadabilityDiagnostics().run(on: viewModel.project, config: viewModel.project.exportConfig)
        if diagnostics.isEmpty {
            Label("No readability issues", systemImage: "checkmark.seal.fill")
                .foregroundStyle(.green)
            Spacer()
        } else {
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(Array(diagnostics.enumerated()), id: \.offset) { _, diagnostic in
                        Button {
                            if let id = diagnostic.annotationID,
                               viewModel.project.annotations.contains(where: { $0.id == id }) {
                                viewModel.selectedAnnotationID = id
                            }
                        } label: {
                            HStack(alignment: .top, spacing: 8) {
                                Image(systemName: diagnosticImage(diagnostic.severity))
                                    .foregroundStyle(diagnosticColor(diagnostic.severity))
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(diagnostic.message)
                                        .multilineTextAlignment(.leading)
                                    Text(diagnostic.annotationID.map { "\($0) · \(diagnostic.code)" } ?? diagnostic.code)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }
                        .buttonStyle(.plain)
                        .disabled(diagnostic.annotationID == nil)
                    }
                }
            }
        }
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

    @MainActor
    private func renderPreview() async {
        guard !viewModel.project.images.isEmpty else {
            isRendering = false
            previewImage = nil
            previewError = "Open an image to render the final output."
            return
        }
        isRendering = true
        previewError = nil
        let project = viewModel.project
        let config = project.exportConfig
        do {
            let cgImage = try await Task.detached(priority: .userInitiated) {
                try await ExportRenderer().renderImage(project: project, config: config)
            }.value
            guard !Task.isCancelled else { return }
            previewImage = NSImage(cgImage: cgImage, size: NSSize(width: cgImage.width, height: cgImage.height))
        } catch {
            // 旧 project の描画失敗で、後続リクエストの画像や実行中状態を上書きしない。
            guard !Task.isCancelled else { return }
            previewImage = nil
            previewError = error.localizedDescription
        }
        isRendering = false
    }
}

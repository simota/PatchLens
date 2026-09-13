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
    @State private var showsActualSize = false
    @State private var markdownExpanded = false
    @State private var renderRequestID = UUID()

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
        var emptyTitle: String {
            switch self {
            case .included: return "No included annotations"
            case .needs: return "Nothing needs attention"
            case .excluded: return "No excluded annotations"
            }
        }
        var emptyDescription: String {
            switch self {
            case .included: return "Confirm an annotation to include it in the exported files."
            case .needs: return "All annotations have been reviewed and exclusions have a reason."
            case .excluded: return "Annotations excluded with a reason appear here."
            }
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            GeometryReader { geometry in
                if geometry.size.width >= 920 {
                    HSplitView {
                        visualPane
                            .frame(minWidth: 420)
                        outputInspector
                            .frame(minWidth: 340, idealWidth: 380, maxWidth: 460)
                    }
                } else {
                    ScrollView {
                        VStack(spacing: 0) {
                            visualPane
                                .frame(height: max(markdownExpanded ? 500 : 360, geometry.size.height * 0.6))
                            Divider()
                            outputInspectorContent
                        }
                    }
                }
            }
        }
        .frame(minWidth: 680, idealWidth: 1060, minHeight: 580, idealHeight: 720)
        .task(id: viewModel.project) { await renderPreview() }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top, spacing: 16) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Visual Preflight")
                        .font(.title3.weight(.semibold))
                    Text("Review the final PNG and included instructions before exporting.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 12)
                Button("Done") { isPresented = false }
                    .keyboardShortcut(.cancelAction)
                    .accessibilityIdentifier("preflight-done-button")
            }
            readinessLabel
        }
        .padding(16)
    }

    private var readinessLabel: some View {
        let readiness = viewModel.exportReadiness
        return Label(
            readiness.canExport ? "Ready to export" : (readiness.blockingReason ?? "Not ready"),
            systemImage: readiness.canExport ? "checkmark.seal.fill" : "exclamationmark.triangle.fill"
        )
        .font(.callout.weight(.medium))
        .foregroundStyle(readiness.canExport ? Color.green : Color.orange)
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(10)
        .background(
            (readiness.canExport ? Color.green : Color.orange).opacity(0.08),
            in: RoundedRectangle(cornerRadius: 8)
        )
        .accessibilityIdentifier("preflight-readiness")
    }

    private var visualPane: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label("annotated.png", systemImage: "photo")
                    .font(.subheadline.weight(.semibold))
                Spacer(minLength: 8)
                Picker("Preview scale", selection: $showsActualSize) {
                    Text("Fit").tag(false)
                    Text("100%").tag(true)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: 120)
                .accessibilityLabel("Preview scale")
                .accessibilityIdentifier("preflight-preview-scale")
            }
            if let previewImage, !isRendering {
                Text("\(Int(previewImage.size.width)) × \(Int(previewImage.size.height)) px")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            ZStack {
                RoundedRectangle(cornerRadius: 10)
                    .fill(Color(nsColor: .underPageBackgroundColor))
                if isRendering {
                    ProgressView("Rendering final PNG…")
                        .accessibilityLabel("Rendering final annotated image")
                } else if let previewImage {
                    // Fit uses bounded dimensions; 100% exposes fine details with two-axis scrolling.
                    GeometryReader { viewport in
                        if showsActualSize {
                            ScrollView([.horizontal, .vertical]) {
                                Image(nsImage: previewImage)
                                    .resizable()
                                    .frame(width: previewImage.size.width, height: previewImage.size.height)
                                    .padding(12)
                                    .accessibilityLabel("Final annotated PNG preview at 100 percent")
                                    .accessibilityIdentifier("preflight-preview-image")
                            }
                        } else {
                            Image(nsImage: previewImage)
                                .resizable()
                                .scaledToFit()
                                .frame(width: max(1, viewport.size.width - 24),
                                       height: max(1, viewport.size.height - 24))
                                .padding(12)
                                .accessibilityLabel("Final annotated PNG preview with included annotations only")
                                .accessibilityIdentifier("preflight-preview-image")
                        }
                    }
                } else {
                    ContentUnavailableView {
                        Label("Preview unavailable", systemImage: "photo.badge.exclamationmark")
                    } description: {
                        Text(previewError ?? "Open an image to render the final output.")
                    } actions: {
                        if !viewModel.project.images.isEmpty {
                            Button("Retry Preview") {
                                Task { await renderPreview() }
                            }
                        }
                    }
                }
            }
            .frame(minHeight: 120)
            .clipShape(RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(.quaternary))

            if let selected = viewModel.selectedAnnotation {
                Label(
                    "Selected: \(viewModel.project.annotationDisplayLabel(for: selected.id)) · \(selected.status.displayName)",
                    systemImage: selected.status.systemImage
                )
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            }

            DisclosureGroup("instructions.md", isExpanded: $markdownExpanded) {
                ScrollView {
                    Text(viewModel.exportPreviewMarkdown)
                        .font(.system(.caption, design: .monospaced))
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(10)
                }
                .frame(height: 140)
                .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 6))
            }
        }
        .padding(16)
    }

    private var outputInspector: some View {
        ScrollView {
            outputInspectorContent
        }
    }

    private var outputInspectorContent: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Output Ledger")
                .font(.headline)
            partitionPicker
            List(partitionAnnotations, selection: $viewModel.selectedAnnotationID) { annotation in
                VStack(alignment: .leading, spacing: 5) {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Label(viewModel.project.annotationDisplayLabel(for: annotation.id), systemImage: annotation.status.systemImage)
                            .font(.system(.body, design: .monospaced).weight(.semibold))
                        Spacer(minLength: 4)
                        Text(annotation.type.rawValue.capitalized)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Text(ledgerSummary(annotation))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(3)
                        .help(ledgerSummary(annotation))
                }
                .padding(.vertical, 5)
                .frame(maxWidth: .infinity, alignment: .leading)
                .tag(annotation.id)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("\(viewModel.project.annotationDisplayLabel(for: annotation.id)), \(annotation.status.displayName), \(ledgerSummary(annotation))")
            }
            .accessibilityIdentifier("preflight-ledger")
            .listStyle(.inset)
            .frame(height: 220)
            .overlay {
                if partitionAnnotations.isEmpty {
                    VStack(spacing: 8) {
                        Image(systemName: partition == .needs ? "checkmark.circle" : "tray")
                            .font(.title2)
                        Text(partition.emptyTitle)
                            .font(.callout.weight(.medium))
                        Text(partition.emptyDescription)
                            .font(.caption)
                            .multilineTextAlignment(.center)
                    }
                    .foregroundStyle(.secondary)
                    .padding(20)
                    .allowsHitTesting(false)
                }
            }

            Divider()
            Text("Readability Diagnostics")
                .font(.headline)
            diagnosticsList
        }
        .padding(16)
        .background(Color(nsColor: .controlBackgroundColor).opacity(0.45))
    }

    private var partitionPicker: some View {
        Picker("Output partition", selection: $partition) {
            ForEach(OutputPartition.allCases) { item in
                Text("\(item.label) \(count(for: item))")
                    .tag(item)
            }
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .accessibilityLabel("Output partition")
        .accessibilityIdentifier("preflight-output-partition")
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
        let diagnostics = viewModel.liveDiagnostics
        if diagnostics.isEmpty {
            Label("No readability issues", systemImage: "checkmark.seal.fill")
                .font(.callout)
                .foregroundStyle(.green)
        } else {
            LazyVStack(alignment: .leading, spacing: 8) {
                ForEach(Array(diagnostics.enumerated()), id: \.offset) { _, diagnostic in
                    if let id = diagnostic.annotationID,
                       viewModel.project.annotations.contains(where: { $0.id == id }) {
                        Button {
                            selectDiagnosticAnnotation(id)
                        } label: {
                            diagnosticContent(diagnostic)
                        }
                        .buttonStyle(.plain)
                        .accessibilityHint("Select this annotation in the output ledger")
                    } else {
                        diagnosticContent(diagnostic)
                    }
                }
            }
        }
    }

    private func diagnosticContent(_ diagnostic: ReadabilityDiagnostics.Diagnostic) -> some View {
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
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            diagnostic.annotationID != nil && diagnostic.annotationID == viewModel.selectedAnnotationID
                ? Color.accentColor.opacity(0.10) : Color.secondary.opacity(0.05),
            in: RoundedRectangle(cornerRadius: 8)
        )
        .contentShape(RoundedRectangle(cornerRadius: 8))
        .accessibilityElement(children: .combine)
    }

    private func selectDiagnosticAnnotation(_ id: String) {
        guard let annotation = viewModel.project.annotations.first(where: { $0.id == id }) else { return }
        switch annotation.status {
        case .confirmed: partition = .included
        case .candidate: partition = .needs
        case .ignored: partition = trimmedReason(annotation).isEmpty ? .needs : .excluded
        }
        viewModel.selectedAnnotationID = id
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
        let requestID = UUID()
        renderRequestID = requestID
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
            guard !Task.isCancelled, renderRequestID == requestID, project == viewModel.project else { return }
            previewImage = NSImage(cgImage: cgImage, size: NSSize(width: cgImage.width, height: cgImage.height))
        } catch {
            // 旧 project の描画失敗で、後続リクエストの画像や実行中状態を上書きしない。
            guard !Task.isCancelled, renderRequestID == requestID, project == viewModel.project else { return }
            previewImage = nil
            previewError = error.localizedDescription
        }
        isRendering = false
    }
}

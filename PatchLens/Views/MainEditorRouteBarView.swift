import SwiftUI

/// Open → Mark → Describe → Inspect → Export の主線だけを示す軽量なルート表示。
struct MainEditorRouteBarView: View {
    @EnvironmentObject private var viewModel: ProjectViewModel

    private struct RouteStep: Identifiable {
        let id: String
        let label: String
        let isComplete: Bool
    }

    private var steps: [RouteStep] {
        let readiness = viewModel.exportReadiness
        return [
            RouteStep(id: "open", label: "Open", isComplete: readiness.hasImage),
            RouteStep(id: "mark", label: "Mark", isComplete: readiness.totalCount > 0),
            RouteStep(id: "describe", label: "Describe", isComplete: readiness.totalCount > 0 && readiness.needsWorkCount == 0),
            RouteStep(id: "inspect", label: "Inspect", isComplete: readiness.totalCount > 0 && readiness.invalidExclusionCount == 0 && readiness.blockingDiagnosticCount == 0),
            RouteStep(id: "export", label: "Export", isComplete: readiness.canExport)
        ]
    }

    private var currentStepID: String {
        steps.first(where: { !$0.isComplete })?.id ?? "export"
    }

    var body: some View {
        HStack(spacing: 6) {
            ForEach(Array(steps.enumerated()), id: \.element.id) { index, step in
                routeStep(step, number: index + 1)
                if index < steps.count - 1 {
                    Image(systemName: "chevron.right")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.tertiary)
                        .accessibilityHidden(true)
                }
            }
            Spacer(minLength: 12)
            readinessSummary
        }
        .padding(.horizontal, 12)
        .frame(height: 34)
        .background(Color(nsColor: .windowBackgroundColor))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Editor route")
    }

    private func routeStep(_ step: RouteStep, number: Int) -> some View {
        let isCurrent = step.id == currentStepID
        return HStack(spacing: 4) {
            Image(systemName: step.isComplete ? "checkmark.circle.fill" : "\(number).circle")
                .foregroundStyle(step.isComplete ? Color.green : isCurrent ? Color.accentColor : Color.secondary)
            Text(step.label)
                .font(.caption.weight(isCurrent ? .semibold : .regular))
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 4)
        .background(isCurrent ? Color.accentColor.opacity(0.10) : Color.clear, in: Capsule())
        .accessibilityLabel("Step \(number), \(step.label), \(step.isComplete ? "complete" : isCurrent ? "current" : "not complete")")
    }

    private var readinessSummary: some View {
        let readiness = viewModel.exportReadiness
        return HStack(spacing: 8) {
            Label("\(readiness.includedCount)", systemImage: "checkmark.circle.fill")
            Label("\(readiness.needsWorkCount)", systemImage: "circle.dashed")
            Label("\(readiness.excludedCount + readiness.invalidExclusionCount)", systemImage: "minus.circle.fill")
        }
        .font(.caption.monospacedDigit())
        .foregroundStyle(.secondary)
        .help("Included · Needs work · Excluded")
        .accessibilityLabel("\(readiness.includedCount) included, \(readiness.needsWorkCount) need work, \(readiness.excludedCount + readiness.invalidExclusionCount) excluded")
    }
}

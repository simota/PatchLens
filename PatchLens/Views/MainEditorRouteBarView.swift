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
        ViewThatFits(in: .horizontal) {
            fullRoute
            compactRoute
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(nsColor: .windowBackgroundColor))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Editor route")
        .accessibilityIdentifier("editor-route")
    }

    private var fullRoute: some View {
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
        .fixedSize(horizontal: true, vertical: false)
    }

    private var compactRoute: some View {
        HStack(spacing: 8) {
            if let index = steps.firstIndex(where: { $0.id == currentStepID }) {
                routeStep(steps[index], number: index + 1)
                Text("\(index + 1) of \(steps.count)")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 8)
            readinessSummary
        }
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
        .fixedSize()
        .background(isCurrent ? Color.accentColor.opacity(0.10) : Color.clear, in: Capsule())
        .accessibilityLabel("Step \(number), \(step.label), \(step.isComplete ? "complete" : isCurrent ? "current" : "not complete")")
    }

    private var readinessSummary: some View {
        let readiness = viewModel.exportReadiness
        return HStack(spacing: 8) {
            Label("\(readiness.includedCount)", systemImage: "checkmark.circle.fill")
            Label("\(readiness.needsWorkCount + readiness.invalidExclusionCount)", systemImage: "circle.dashed")
            Label("\(readiness.excludedCount)", systemImage: "minus.circle.fill")
        }
        .font(.caption.monospacedDigit())
        .foregroundStyle(.secondary)
        .help("Included · Needs work · Excluded")
        .fixedSize()
        .accessibilityLabel("\(readiness.includedCount) included, \(readiness.needsWorkCount + readiness.invalidExclusionCount) need work, \(readiness.excludedCount) excluded")
    }
}

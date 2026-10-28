import SwiftUI

/// Open → Mark → Describe → Inspect → Export → Verify の主線だけを示す軽量なルート表示。
/// Verify は書き出した後の検収（docs/spec/15）。Conformance Pass が使えないモードでは出さない。
struct MainEditorRouteBarView: View {
    @EnvironmentObject private var viewModel: ProjectViewModel

    private struct RouteStep: Identifiable {
        let id: String
        let label: String
        let isComplete: Bool
        /// false の段は current にならず、淡色で表示する（Verify は書き出すまで待つ）。
        var isAvailable = true
    }

    private var steps: [RouteStep] {
        let readiness = viewModel.exportReadiness
        return [
            RouteStep(id: "open", label: "Open", isComplete: readiness.hasImage),
            RouteStep(id: "mark", label: "Mark", isComplete: readiness.totalCount > 0),
            RouteStep(id: "describe", label: "Describe", isComplete: readiness.totalCount > 0 && readiness.needsWorkCount == 0),
            RouteStep(id: "inspect", label: "Inspect", isComplete: readiness.totalCount > 0 && readiness.invalidExclusionCount == 0 && readiness.blockingDiagnosticCount == 0),
            RouteStep(id: "export", label: "Export", isComplete: readiness.canExport)
        ] + verifyStep
    }

    private var verifyStep: [RouteStep] {
        guard viewModel.conformancePassAvailable else { return [] }
        return [RouteStep(id: "verify", label: "Verify",
                          isComplete: !viewModel.project.verdicts.isEmpty,
                          isAvailable: viewModel.isReadyToVerify)]
    }

    private var currentStepID: String {
        steps.first(where: { $0.isAvailable && !$0.isComplete })?.id
            ?? steps.last(where: \.isAvailable)?.id
            ?? "export"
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
            if step.id == "verify" {
                verifyDetail(step)
            }
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 4)
        .fixedSize()
        .background(isCurrent ? Color.accentColor.opacity(0.10) : Color.clear, in: Capsule())
        .opacity(step.isAvailable ? 1 : 0.55)
        .accessibilityLabel("Step \(number), \(step.label), \(step.isComplete ? "complete" : isCurrent ? "current" : step.isAvailable ? "not complete" : "available after export")")
        .modifier(VerifyStepAction(isEnabled: step.id == "verify" && step.isAvailable) {
            viewModel.isVerifyPanelPresented = true
        })
    }

    /// verdict があれば件数を、書き出し前なら次に来ることだけを添える。合否や点数にはしない（spec/15）。
    @ViewBuilder
    private func verifyDetail(_ step: RouteStep) -> some View {
        if step.isComplete {
            let counts = viewModel.verdictCounts
            Text("✓ \(counts.satisfied) · ✗ \(counts.violated) · ? \(counts.unclear)")
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
                .accessibilityLabel("\(counts.satisfied) satisfied, \(counts.violated) violated, \(counts.unclear) unclear")
        } else if !step.isAvailable {
            Text("after export")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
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

/// Verify 段だけをクリックで Verify パネルへの入口にする。他の段は表示のみのまま。
private struct VerifyStepAction: ViewModifier {
    let isEnabled: Bool
    let action: () -> Void

    func body(content: Content) -> some View {
        if isEnabled {
            Button(action: action) { content }
                .buttonStyle(.plain)
                .help("Open Verify to check the implementation against this contract")
                .accessibilityAddTraits(.isButton)
        } else {
            content
        }
    }
}

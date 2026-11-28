import SwiftUI
import AppKit

/// Check Agent Report（docs/spec/23）。エージェントの「ID ごとの報告」を貼り、契約のどの項目に報告があり、
/// どれが抜け、どこが契約・Conformance Pass の判定と食い違うかを一覧する。報告の真偽や実装の合否は判定しない。
/// 注意点があれば、エージェントへ返す確認文をコピーできる。
struct AgentReportView: View {
    @EnvironmentObject private var viewModel: ProjectViewModel
    @Binding var isPresented: Bool

    @State private var result: Result<AgentReportCheck, AgentReportCheck.CheckError>?
    /// `result` を作った時点の本文。編集後も古い一覧・確認文が最新に見えないよう、現在の本文と比べる。
    @State private var checkedText: String?
    @State private var didCopy = false

    /// 照合後に本文が編集され、一覧が現在の本文を表していない。
    private var isResultStale: Bool {
        result != nil && checkedText != viewModel.agentReportText
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            Divider()
            input
            Divider()
            results
            Divider()
            footer
        }
        .frame(minWidth: 620, idealWidth: 720, minHeight: 600, idealHeight: 720)
        .onAppear {
            if !viewModel.agentReportText.isEmpty { runCheck() }
        }
    }

    // MARK: - Header

    private var header: some View {
        HStack(alignment: .top, spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Check Agent Report")
                    .font(.title3.weight(.semibold))
                Text("Paste the agent's reply to “Report back by ID”. PatchLens lists which IDs were reported, which were missed, and where the reply disagrees with the contract or the screenshot check. It does not judge whether the work is correct.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            Button("Done") { isPresented = false }
                .keyboardShortcut(.cancelAction)
                .accessibilityIdentifier("agent-report-done-button")
        }
        .padding(16)
    }

    // MARK: - Input

    private var input: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let note = viewModel.agentReportNumberingNote {
                Label(note, systemImage: "exclamationmark.triangle")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("agent-report-numbering-note")
            }
            TextEditor(text: Binding(
                get: { viewModel.agentReportText },
                set: { viewModel.agentReportText = $0 }
            ))
            .font(.body.monospaced())
            .frame(minHeight: 120, idealHeight: 160)
            .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color.secondary.opacity(0.3)))
            .accessibilityLabel("Agent report")
            .accessibilityIdentifier("agent-report-text")
            HStack(spacing: 8) {
                Button("Paste from Clipboard", action: pasteFromClipboard)
                    .help("Replace the text above with the text on the clipboard")
                    .accessibilityIdentifier("agent-report-paste-button")
                Button("Clear") {
                    viewModel.agentReportText = ""
                    result = nil
                    checkedText = nil
                }
                .disabled(viewModel.agentReportText.isEmpty)
                Spacer()
                Button("Check Report", action: runCheck)
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.return, modifiers: .command)
                    .disabled(viewModel.agentReportText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    .help("Compare the reply with the IDs in the exported contract (⌘↩)")
                    .accessibilityIdentifier("agent-report-check-button")
            }
        }
        .padding(16)
    }

    // MARK: - Results

    @ViewBuilder
    private var results: some View {
        if isResultStale {
            Label("The reply was edited after the last check. Choose Check Report to update this list.",
                  systemImage: "arrow.clockwise")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 16)
                .padding(.top, 8)
                .accessibilityIdentifier("agent-report-stale-note")
        }
        switch result {
        case .none:
            placeholder("Paste the reply, then choose Check Report.")
        case .some(.failure(let error)):
            placeholder(error.message)
                .accessibilityIdentifier("agent-report-error")
        case .some(.success(let check)):
            List {
                Section {
                    ForEach(check.items) { item in itemRow(item) }
                } header: {
                    Text(check.summary)
                        .accessibilityIdentifier("agent-report-summary")
                }
                if !check.strayReferences.isEmpty {
                    Section("Outside the contract") {
                        ForEach(check.strayReferences) { stray in strayRow(stray) }
                    }
                }
            }
            .listStyle(.inset)
            .accessibilityIdentifier("agent-report-results")
        }
    }

    private func placeholder(_ text: String) -> some View {
        Text(text)
            .font(.callout)
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .padding(16)
    }

    private func itemRow(_ item: AgentReportCheck.Item) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                // 色だけで伝えない: 記号と文言を併記する。
                Image(systemName: item.needsAttention ? "exclamationmark.circle.fill" : "checkmark.circle")
                    .foregroundStyle(item.needsAttention ? Color.orange : Color.secondary)
                    .accessibilityHidden(true)
                Text(item.label).font(.body.monospaced().weight(.semibold))
                Text(item.role.displayName).font(.caption).foregroundStyle(.secondary)
                Spacer(minLength: 8)
                Text(item.claim.displayName).font(.callout)
                if let verdict = item.verdict {
                    Text("Verify: \(verdict.displayName)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            ForEach(item.issues, id: \.self) { issue in
                Text(issue.displayName)
                    .font(.caption.weight(.semibold))
                    .padding(.leading, 26)
            }
            evidenceLines(item.evidence)
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(accessibilityLabel(for: item))
    }

    private func strayRow(_ stray: AgentReportCheck.StrayReference) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                Image(systemName: "questionmark.circle.fill")
                    .foregroundStyle(Color.orange)
                    .accessibilityHidden(true)
                Text(stray.label).font(.body.monospaced().weight(.semibold))
                Spacer(minLength: 8)
                Text(stray.kind == .unknown ? "No such ID in this project" : "Not in the exported contract")
                    .font(.callout)
            }
            evidenceLines(stray.evidence)
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .combine)
    }

    private func evidenceLines(_ evidence: [AgentReportCheck.Evidence]) -> some View {
        ForEach(evidence, id: \.line) { line in
            Text("Line \(line.line): \(line.text)")
                .font(.caption.monospaced())
                .foregroundStyle(.secondary)
                .lineLimit(2)
                .textSelection(.enabled)
                .padding(.leading, 26)
        }
    }

    private func accessibilityLabel(for item: AgentReportCheck.Item) -> String {
        var parts = [item.label, item.role.displayName, item.claim.displayName]
        if let verdict = item.verdict { parts.append("Verify \(verdict.displayName)") }
        parts.append(contentsOf: item.issues.map(\.displayName))
        return parts.joined(separator: ", ")
    }

    // MARK: - Footer

    private var footer: some View {
        HStack(spacing: 8) {
            Text(footerHint)
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            Button(didCopy ? "Copied" : "Copy Follow-up Message", action: copyFollowUp)
                .disabled(followUpMessage == nil || isResultStale)
                .help(copyHelp)
                .accessibilityIdentifier("agent-report-copy-follow-up-button")
        }
        .padding(16)
    }

    private var followUpMessage: String? {
        if case .some(.success(let check)) = result { return check.followUpMessage() }
        return nil
    }

    private var copyHelp: String {
        if isResultStale { return "Check the edited reply first, so the message matches it." }
        return followUpMessage == nil
            ? "Nothing to follow up: every item was reported without a disagreement."
            : "Copy a message for the agent that names each item to follow up"
    }

    private var footerHint: String {
        guard case .some(.success(let check)) = result else {
            return "The report is kept only while this project is open."
        }
        if isResultStale { return "Check Report again to compare the edited reply." }
        return check.needsAttention
            ? "Send the follow-up message to the agent, then check its next reply."
            : "Every item was reported. Use Verify to compare a screenshot of the result."
    }

    // MARK: - Actions

    private func runCheck() {
        checkedText = viewModel.agentReportText
        result = viewModel.checkAgentReport(viewModel.agentReportText)
        didCopy = false
    }

    private func pasteFromClipboard() {
        guard let text = NSPasteboard.general.string(forType: .string) else { return }
        viewModel.agentReportText = text
        runCheck()
    }

    private func copyFollowUp() {
        guard !isResultStale, let message = followUpMessage else { return }
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(message, forType: .string)
        didCopy = true
    }
}

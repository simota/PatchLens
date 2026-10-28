import SwiftUI
import AppKit

/// Export 完了後のシート。契約の一文・フォルダ・依頼文を示し、依頼文のコピーと Finder 表示を選べる。
/// エージェントを起動したり送信したりはしない（共有はユーザーが PatchLens の外で行う）。
struct ExportHandoffView: View {
    let handoff: ExportHandoff
    /// 次の一歩として Verify を案内するか（Conformance Pass が使えるモードのみ）。
    let showsVerifyHint: Bool
    @Environment(\.dismiss) private var dismiss
    @State private var didCopy = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Contract exported")
                    .font(.title3.weight(.semibold))
                Text(handoff.summary)
                    .font(.callout)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("handoff-summary")
            }

            Text(handoff.folderURL.path)
                .font(.system(.caption, design: .monospaced))
                .foregroundStyle(.secondary)
                .textSelection(.enabled)
                .lineLimit(2)
                .truncationMode(.middle)

            VStack(alignment: .leading, spacing: 6) {
                Text("Handoff request")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
                Text(handoff.request)
                    .font(.system(.callout, design: .monospaced))
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 6))
                    .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(.secondary.opacity(0.3)))
                    .accessibilityIdentifier("handoff-request")
            }

            if showsVerifyHint {
                Label("Next: Verify after the agent's change.", systemImage: "checkmark.seal")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            HStack(spacing: 8) {
                Spacer()
                Button("Show in Finder") {
                    NSWorkspace.shared.activateFileViewerSelecting([handoff.folderURL])
                }
                Button("Done") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button(didCopy ? "Copied" : "Copy Handoff Request", action: copyRequest)
                    .keyboardShortcut(.defaultAction)
                    .accessibilityIdentifier("handoff-copy-button")
            }
        }
        .padding(20)
        .frame(width: 560)
    }

    private func copyRequest() {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(handoff.request, forType: .string)
        didCopy = true
    }
}

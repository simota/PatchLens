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
    @State private var didCopyImage = false
    @State private var didCopyChatPrompt = false
    @State private var copyImageErrorMessage: String?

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

            // 報告の照合は全モードで使える。Verify は対応モードだけ案内する（docs/spec/23, 15）。
            Label(showsVerifyHint
                  ? "Next: when the agent replies, use Actions › Check Agent Report, then Verify a screenshot."
                  : "Next: when the agent replies, use Actions › Check Agent Report.",
                  systemImage: "checkmark.seal")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            if let copyImageErrorMessage {
                Label(copyImageErrorMessage, systemImage: "exclamationmark.triangle")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("handoff-copy-image-error")
            }

            HStack(spacing: 8) {
                Spacer()
                Button("Show in Finder") {
                    NSWorkspace.shared.activateFileViewerSelecting([handoff.folderURL])
                }
                // チャット欄や画像を受け付けるエージェントへ、annotated.png をそのまま貼れるようにする。
                // ファイルを読めないチャット欄向け: instructions.md の本文を埋め込んだ依頼文（docs/spec/09）。
                Button(didCopyChatPrompt ? "Prompt Copied" : "Copy Chat Prompt", action: copyChatPrompt)
                    .help("Copy a prompt that contains instructions.md, for chats that cannot open the export folder. Attach the image with Copy Image.")
                    .accessibilityIdentifier("handoff-copy-chat-prompt-button")
                Button(didCopyImage ? "Image Copied" : "Copy Image", action: copyImage)
                    .help("Copy annotated.png to the clipboard. The handoff request is copied separately.")
                    .accessibilityIdentifier("handoff-copy-image-button")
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
        // クリップボードは 1 つなので、直前にコピーした画像は置き換わっている。
        didCopyImage = false
        didCopyChatPrompt = false
    }

    private func copyChatPrompt() {
        do {
            let prompt = try handoff.chatPrompt()
            let pasteboard = NSPasteboard.general
            pasteboard.clearContents()
            pasteboard.setString(prompt, forType: .string)
            didCopyChatPrompt = true
            didCopy = false
            didCopyImage = false
            copyImageErrorMessage = nil
        } catch {
            didCopyChatPrompt = false
            copyImageErrorMessage = "Could not read instructions.md: \(error.localizedDescription)"
        }
    }

    private func copyImage() {
        do {
            try PasteboardImageWriter.writePNG(at: handoff.annotatedImagePath, to: .general)
            didCopyImage = true
            didCopy = false
            didCopyChatPrompt = false
            copyImageErrorMessage = nil
        } catch {
            didCopyImage = false
            copyImageErrorMessage = "Could not copy annotated.png: \(error.localizedDescription)"
        }
    }
}

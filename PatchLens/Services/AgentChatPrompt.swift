import Foundation

/// チャット型のエージェント（ファイルを読めない会話欄）へ貼る、自己完結した依頼文（docs/spec/09「Clipboard prompt」）。
///
/// 手渡しシートの依頼文（`ExportHandoff.request`）は書き出したフォルダの README.md を指すため、
/// リポジトリとファイルを読めるエージェントにしか渡せない。この依頼文は `instructions.md` の本文をそのまま
/// 埋め込み、`annotated.png` は利用者が別に添付する前提で名前だけを示す。本文は書き換えず、前置きだけを足す。
/// 結果を約束する文言は入れない。送信はしない（利用者がコピーして貼る）。
enum AgentChatPrompt {
    /// 書き出しの画像名（ExportRenderer の annotated.png と同じ）。
    static let imageName = "annotated.png"

    /// - Parameters:
    ///   - instructionsMarkdown: 書き出した、または同じ renderer で作った `instructions.md` の本文。
    ///   - mode: 画像の読み方の一文をモードで変える。
    ///   - protectedLabels: 確定済み Do Not Change の表示ラベル（instructions.md の `## Do not change` と同じ順）。
    static func render(instructionsMarkdown: String, mode: ProjectMode, protectedLabels: [String]) -> String {
        let markdown = instructionsMarkdown.replacingOccurrences(of: "\r\n", with: "\n")
        var lines: [String] = []
        lines.append("I attached `\(imageName)`. It and the UI change contract below describe the same request: "
                     + "every change has an ID (A1, A2, …) that appears both on the image and in the contract.")
        lines.append("")
        lines.append("- " + imageSentence(for: mode))
        lines.append("- Apply each item under \"Changes\" as described. The contract wins if it and the image disagree.")
        if protectedLabels.isEmpty {
            lines.append("- Do not change behavior, routing or data flow unless an item asks for it.")
        } else {
            lines.append("- Keep \(list(protectedLabels)) unchanged, and do not change behavior, routing or data flow "
                         + "unless an item asks for it.")
        }
        lines.append("- If the image did not come through, say so instead of guessing positions or sizes.")
        if markdown.contains("\n## When you are done\n") || markdown.hasPrefix("## When you are done\n") {
            lines.append("- When you are done, report back by ID as the contract's last section asks.")
        }
        lines.append("")
        let fence = fence(for: markdown)
        lines.append(fence + "markdown")
        lines.append(markdown.hasSuffix("\n") ? String(markdown.dropLast()) : markdown)
        lines.append(fence)
        return lines.joined(separator: "\n") + "\n"
    }

    /// 確定済み Do Not Change の表示ラベル（Export の手渡しシート・CLI で同じ規則）。
    static func protectedLabels(in project: ProjectDocument) -> [String] {
        project.annotations
            .filter { $0.status == .confirmed && $0.doNotChange }
            .map { project.annotationDisplayLabel(for: $0.id) }
    }

    private static func imageSentence(for mode: ProjectMode) -> String {
        switch mode {
        case .single:
            return "The image is the current screen with each change marked by its ID."
        case .beforeAfter:
            return "The image shows the BEFORE (current) and AFTER (target) screens side by side. "
                + "Make the current UI match AFTER for each ID."
        case .variants:
            return "The image shows one panel per variant. Apply each change to the variants its \"Applies to\" line names."
        }
    }

    /// 本文中の最長のバッククォートの連続より長い区切り（最低 3 個）。本文のコードフェンスで閉じない。
    static func fence(for text: String) -> String {
        var longest = 0
        var run = 0
        for character in text {
            run = character == "`" ? run + 1 : 0
            longest = max(longest, run)
        }
        return String(repeating: "`", count: max(3, longest + 1))
    }

    /// "A3" / "A3 and A4" / "A3, A4, and A5"
    static func list(_ items: [String]) -> String {
        switch items.count {
        case 0, 1: return items.joined()
        case 2: return "\(items[0]) and \(items[1])"
        default: return items.dropLast().joined(separator: ", ") + ", and \(items[items.count - 1])"
        }
    }
}

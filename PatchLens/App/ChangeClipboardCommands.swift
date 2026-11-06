import AppKit

extension NSPasteboard.PasteboardType {
    /// PatchLens の変更（注釈）のコピー（`AnnotationClipboard`、内容は JSON）。
    static let patchLensChanges = NSPasteboard.PasteboardType(AnnotationClipboard.pasteboardType)
}

/// Edit > Copy Changes（⌥⌘C）/ Paste Changes（⌥⌘V）。docs/spec/07「変更のコピーと貼り付け」。
///
/// テキスト欄の標準 Copy / Paste（⌘C / ⌘V）を奪わないよう、別のショートカットにする。
/// 他のアプリへは読める説明文も一緒に書くため、Issue やチャットへそのまま貼れる。
@MainActor
enum ChangeClipboardCommands {
    static func copySelection(_ viewModel: ProjectViewModel, pasteboard: NSPasteboard = .general) {
        NSApp.keyWindow?.makeFirstResponder(nil)
        viewModel.copySelectedAnnotations(to: pasteboard)
    }

    static func paste(_ viewModel: ProjectViewModel, pasteboard: NSPasteboard = .general) {
        NSApp.keyWindow?.makeFirstResponder(nil)
        do {
            let summary = try viewModel.pasteAnnotations(from: pasteboard)
            // 位置の近似・貼れなかった変更・落とした参照があるときだけ知らせる。
            // 何も起きなかった貼り付けは、選択が貼り付けた変更へ移ることで分かる。
            if summary.approximatedCount > 0 || summary.skippedCount > 0 || summary.droppedReferenceCount > 0 {
                show(title: "Changes Pasted", message: summary.message, style: .informational)
            }
        } catch {
            show(title: "Paste Changes Failed", message: error.localizedDescription, style: .warning)
        }
    }

    private static func show(title: String, message: String, style: NSAlert.Style) {
        let alert = NSAlert()
        alert.alertStyle = style
        alert.messageText = title
        alert.informativeText = message
        alert.addButton(withTitle: "OK")
        alert.runModal()
    }
}

extension ProjectViewModel {
    var canCopySelectedAnnotations: Bool { !selectedAnnotationIDsInOrder.isEmpty }

    /// 選択中の変更をコピーする。独自型（JSON）と、他のアプリ向けの説明文を書く。
    @discardableResult
    func copySelectedAnnotations(to pasteboard: NSPasteboard = .general) -> Bool {
        guard let clip = AnnotationClipboard.clip(of: selectedAnnotationIDsInOrder, in: project),
              let data = try? AnnotationClipboard.encode(clip) else { return false }
        pasteboard.clearContents()
        pasteboard.declareTypes([.patchLensChanges, .string], owner: nil)
        pasteboard.setData(data, forType: .patchLensChanges)
        pasteboard.setString(AnnotationClipboard.plainText(of: clip, labels: project.annotationDisplayLabels), forType: .string)
        return true
    }

    /// クリップボードの変更を、このプロジェクトの画像寸法に合わせて末尾へ貼り付ける。
    /// 1 つの Undo ステップ。選択は貼り付けた変更へ移る。1 件も貼れなければ throw し、何も変えない。
    @discardableResult
    func pasteAnnotations(from pasteboard: NSPasteboard = .general) throws -> AnnotationClipboard.PasteSummary {
        guard let data = pasteboard.data(forType: .patchLensChanges) else {
            throw AnnotationClipboard.PasteError.unreadable
        }
        let clip = try AnnotationClipboard.decode(data)
        var document = project
        let summary = try AnnotationClipboard.paste(clip, into: &document)
        commitUndoCheckpoint()
        project = document
        setAnnotationSelection(Set(summary.pastedIDs))
        commitUndoCheckpoint()
        return summary
    }
}

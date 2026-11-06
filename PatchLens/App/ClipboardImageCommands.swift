import AppKit

/// Edit > Paste Image（⇧⌘V）と File > New Project from Clipboard の実行（docs/spec/22）。
///
/// クリップボードのスクリーンショットや、Finder でコピーした画像ファイルを、保存せずにそのまま取り込む。
/// 取り込み先の決め方はキャンバスへのドロップと同じ（`importImagesFollowingModeRules`）。
@MainActor
enum ClipboardImageCommands {
    /// 現在のプロジェクトへ貼り付ける。既存の画像を差し替える場合は、Undo で戻せないため先に確認する。
    static func pasteIntoCurrentProject(_ viewModel: ProjectViewModel, pasteboard: NSPasteboard = .general) {
        NSApp.keyWindow?.makeFirstResponder(nil)
        let urls: [URL]
        do {
            urls = try viewModel.pastedImageURLs(from: PasteboardImageReader.content(of: pasteboard))
        } catch {
            showError(title: "Paste Image Failed", error: error)
            return
        }
        // 変換できない場合は、差し替えを確認してから断らないよう、先に理由を示す。
        if viewModel.project.mode == .single, urls.count >= 2,
           let message = viewModel.beforeAfterConversionBlockMessage {
            showError(title: "Paste Image Failed", error: PatchLensError.beforeAfterConversionBlocked(message))
            return
        }
        if viewModel.importReplacesExistingImages(count: urls.count), !confirmReplacement(viewModel, count: urls.count) {
            return
        }
        let generation = viewModel.documentGeneration
        Task {
            do {
                try await viewModel.importImagesFollowingModeRules(urls)
            } catch {
                // 読み込み中に別のプロジェクトへ切り替わっていたら、その上に古い失敗を出さない。
                guard generation == viewModel.documentGeneration else { return }
                showError(title: "Paste Image Failed", error: error)
            }
        }
    }

    /// クリップボードの画像で新規プロジェクトを始める。枚数でモードを決める規則は Finder から開く場合と同じ。
    /// クリップボードを先に確かめ、画像が無ければ現在のプロジェクトの破棄を尋ねない。
    static func newProjectFromClipboard(_ viewModel: ProjectViewModel, pasteboard: NSPasteboard = .general) {
        NSApp.keyWindow?.makeFirstResponder(nil)
        let urls: [URL]
        do {
            urls = try viewModel.pastedImageURLs(from: PasteboardImageReader.content(of: pasteboard))
        } catch {
            showError(title: "New Project from Clipboard Failed", error: error)
            return
        }
        guard PatchLensFileCommands.confirmDiscardUnsavedChanges(viewModel) else { return }
        let generation = viewModel.documentGeneration
        Task {
            do {
                try await viewModel.newProject(fromImagesAt: urls)
            } catch {
                guard generation == viewModel.documentGeneration else { return }
                showError(title: "New Project from Clipboard Failed", error: error)
            }
        }
    }

    private static func confirmReplacement(_ viewModel: ProjectViewModel, count: Int) -> Bool {
        let alert = NSAlert()
        alert.alertStyle = .warning
        switch viewModel.project.mode {
        case .single where count == 1:
            alert.messageText = "Replace the screenshot with the clipboard image?"
            alert.informativeText = "Changes stay at their current pixel positions. Replacing an image cannot be undone."
        case .single:
            alert.messageText = "Replace the screenshot with the clipboard images?"
            alert.informativeText = "The first image becomes Before and the second becomes After. Replacing images cannot be undone."
        case .beforeAfter where count >= 2:
            alert.messageText = "Replace Before and After with the clipboard images?"
            alert.informativeText = "Diff candidates and verify results for the current pair are cleared. Replacing images cannot be undone."
        default:
            alert.messageText = "Replace the Before image with the clipboard image?"
            alert.informativeText = "Both slots are filled, so the clipboard image replaces Before. Diff candidates for the current pair are cleared. Replacing an image cannot be undone."
        }
        alert.addButton(withTitle: "Replace")
        alert.addButton(withTitle: "Cancel")
        return alert.runModal() == .alertFirstButtonReturn
    }

    private static func showError(title: String, error: Error) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = title
        alert.informativeText = error.localizedDescription
        alert.addButton(withTitle: "OK")
        alert.runModal()
    }
}

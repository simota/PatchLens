import AppKit
import SwiftUI
import UniformTypeIdentifiers

@main
struct PatchLensApp: App {
    @NSApplicationDelegateAdaptor(AppLaunchDelegate.self) private var appDelegate
    // 共有インスタンス。フォールバックウィンドウ・File メニューと同一 VM を参照する。
    @StateObject private var viewModel = ProjectViewModel.shared

    init() {
        if UITestSupport.isEnabled {
            // Scene の描画前に fixture を確定し、初期 Untitled 画面との競合を避ける。
            try? UITestSupport.prepare(viewModel: ProjectViewModel.shared)
        }
    }

    var body: some Scene {
        Window("PatchLens", id: "main") {
            EditorView()
                .environmentObject(viewModel)
                .frame(minWidth: 1024, minHeight: 700)
        }
        .defaultSize(width: 1200, height: 800)
        .windowToolbarStyle(.unified)
        .commands {
            PatchLensFileCommands(viewModel: viewModel)
            PatchLensEditCommands(viewModel: viewModel)
            PatchLensViewCommands(viewModel: viewModel)
        }
    }
}

/// Edit メニュー: ドキュメント編集の Undo / Redo（⌘Z / ⌘⇧Z）。標準の Undo/Redo 項目を置き換える。
/// 対象はドキュメント内容（注釈・矩形・Redaction・Relation など）の編集のみ。zoom/pan やファイル操作・
/// 画像取り込みは対象外（ProjectViewModel 側で除外）。
struct PatchLensEditCommands: Commands {
    @ObservedObject var viewModel: ProjectViewModel

    var body: some Commands {
        CommandGroup(replacing: .undoRedo) {
            Button("Undo") {
                endTextEditing()
                viewModel.undo()
            }
            .keyboardShortcut("z", modifiers: .command)
            .disabled(!viewModel.canUndo)

            Button("Redo") {
                endTextEditing()
                viewModel.redo()
            }
            .keyboardShortcut("z", modifiers: [.command, .shift])
            .disabled(!viewModel.canRedo)
        }

        // 選択中の変更（複数可）の複製と並び替え。並び順は A1..An と出力の読み順を決める。
        CommandGroup(after: .pasteboard) {
            // テキスト欄の標準 Paste（⌘V）と Paste and Match Style（⌥⇧⌘V）を奪わない ⇧⌘V で、
            // クリップボードの画像を現在のプロジェクトへ取り込む（docs/spec/22）。
            Button("Paste Image") {
                ClipboardImageCommands.pasteIntoCurrentProject(viewModel)
            }
            .keyboardShortcut("v", modifiers: [.command, .shift])

            Divider()
            // 選択中の変更を、別のプロジェクト（同じ画面の別の撮影・解像度違い）へ持ち込む。
            // テキスト欄の ⌘C / ⌘V を奪わない ⌥⌘C / ⌥⌘V にする（docs/spec/07）。
            Button("Copy Changes") {
                ChangeClipboardCommands.copySelection(viewModel)
            }
            .keyboardShortcut("c", modifiers: [.command, .option])
            .disabled(!viewModel.canCopySelectedAnnotations)

            Button("Paste Changes") {
                ChangeClipboardCommands.paste(viewModel)
            }
            .keyboardShortcut("v", modifiers: [.command, .option])
            .disabled(!viewModel.canCreateAnnotation || viewModel.project.images.isEmpty)

            Divider()
            Button("Duplicate Change") {
                endTextEditing()
                viewModel.duplicateSelectedAnnotations()
            }
            .keyboardShortcut("d", modifiers: .command)
            .disabled(!viewModel.canDuplicateSelectedAnnotations)

            Button("Move Change Earlier") {
                endTextEditing()
                viewModel.moveSelectedAnnotations(.up)
            }
            .keyboardShortcut(.upArrow, modifiers: [.command, .option])
            .disabled(!viewModel.canMoveSelectedAnnotations(.up))

            Button("Move Change Later") {
                endTextEditing()
                viewModel.moveSelectedAnnotations(.down)
            }
            .keyboardShortcut(.downArrow, modifiers: [.command, .option])
            .disabled(!viewModel.canMoveSelectedAnnotations(.down))

            // 選択中の変更の領域から、表示されている文字を端末内で読み取る（docs/spec/07 visibleText）。
            Button("Read Visible Text") {
                endTextEditing()
                viewModel.readVisibleTextForSelection()
            }
            .keyboardShortcut("t", modifiers: [.command, .control])
            .disabled(!viewModel.canReadVisibleTextForSelection)

            // 空の指示文を、Do Not Change・文言・数値デルタ・移動先・振る舞いから下書きする
            // （選択中、無ければ全件。状態は変えない。docs/spec/07「指示文の下書き」）。
            Button("Draft Missing Instructions") {
                endTextEditing()
                viewModel.draftMissingInstructions()
            }
            .keyboardShortcut("i", modifiers: [.command, .control])
            .disabled(viewModel.missingInstructionDraftTargets.isEmpty)

            // 標準の Find（⌘F / ⌥⌘F / ⌘G / ⌘E）と衝突しない ⇧⌘F で、Changes 一覧の検索欄へ移る。
            Button("Find in Changes") {
                viewModel.changeSearchFocusRequest &+= 1
            }
            .keyboardShortcut("f", modifiers: [.command, .shift])
            .disabled(viewModel.project.annotations.isEmpty)
        }
    }

    /// フォーカス中のテキストフィールドを確定させてから Undo/Redo を適用する。
    /// IMEStableTextField はフォーカス中、上流からの変更を取り込まない（IME バッファ保護）ため、
    /// フォーカスしたまま Undo すると表示が変わらず、次のキー入力で stale な全文が
    /// 上流へ書き戻されて Undo 結果を無言で打ち消してしまう。
    private func endTextEditing() {
        NSApp.keyWindow?.makeFirstResponder(nil)
    }
}

/// View メニュー: キャンバスのズーム操作（拡大 / 縮小 / 等倍）をキーボードショートカット付きで提供する。
/// ボタンと同じく中心アンカーでズームし、注釈座標には影響しない（表示のみ）。
struct PatchLensViewCommands: Commands {
    @ObservedObject var viewModel: ProjectViewModel

    var body: some Commands {
        // CommandMenu はシステムの View メニューとマージされず "View" が二重に並ぶため、
        // 既存 View メニュー（.sidebar グループ直後）へ挿入する。
        CommandGroup(after: .sidebar) {
            Divider()
            Button("Zoom In") {
                viewModel.zoomCanvas(by: CanvasState.zoomStep)
            }
            // "+" だと実際には ⌘⇧= が必要になるため、標準どおり ⌘= で発火する "=" を割り当てる。
            .keyboardShortcut("=", modifiers: .command)

            Button("Zoom Out") {
                viewModel.zoomCanvas(by: 1.0 / CanvasState.zoomStep)
            }
            .keyboardShortcut("-", modifiers: .command)

            Button("Actual Size (Fit)") {
                viewModel.resetZoom()
            }
            .keyboardShortcut("0", modifiers: .command)
        }
    }
}

@MainActor
final class AppLaunchDelegate: NSObject, NSApplicationDelegate {
    private var fallbackWindow: NSWindow?
    private var fallbackViewModel: ProjectViewModel?

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        // 変換中の文字や数値入力を先に確定し、dirty 判定から漏らさない。
        guard sender.keyWindow?.makeFirstResponder(nil) != false else { return .terminateCancel }
        // ⌘N/Open と同様、⌘Q 1 回で未保存の注釈作業が復元不能に失われるのを防ぐ。
        let viewModel = ProjectViewModel.shared
        guard viewModel.hasUnsavedChanges else {
            // 正常終了で未保存変更がない。次回起動で古い自動退避の復元を提案しない（docs/spec/21）。
            viewModel.finalizeRecoveryForTermination()
            return .terminateNow
        }
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "Discard unsaved changes?"
        alert.informativeText = "The current project has unsaved changes that will be lost. This cannot be undone."
        alert.addButton(withTitle: "Discard")
        alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn else { return .terminateCancel }
        // 利用者が明示的に破棄した。自動退避も残さない。
        viewModel.finalizeRecoveryForTermination()
        return .terminateNow
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        DispatchQueue.main.async { [weak self] in
            self?.ensureVisibleMainWindow()
            // ウィンドウを出した後に、前回のセッションの未保存作業を復元するか尋ねる。
            RecoveryPrompt.offerIfNeeded(ProjectViewModel.shared)
        }
        // 前回までに貼り付けた画像の実体は、保存済みならパッケージ、未保存なら自動退避にコピーがある。
        // 古いものだけを削除する（docs/spec/22）。
        let pastedImageStore = ProjectViewModel.shared.pastedImageStore
        DispatchQueue.global(qos: .utility).async {
            pastedImageStore.prune()
        }
    }

    /// Finder の「このアプリケーションで開く」/ ダブルクリック / Dock へのドロップで渡されたファイルを開く。
    /// `.patchlens` があればそれを開き（単一ウィンドウなので先頭 1 件）、無ければ画像から新規プロジェクトを作る。
    func application(_ application: NSApplication, open urls: [URL]) {
        let viewModel = ProjectViewModel.shared
        let projectURL = urls.first { UTType(filenameExtension: $0.pathExtension) == .patchLensProject }
        let imageURLs = urls.filter { UTType(filenameExtension: $0.pathExtension)?.conforms(to: .image) == true }
        guard projectURL != nil || !imageURLs.isEmpty else { return }

        NSApp.keyWindow?.makeFirstResponder(nil)
        guard PatchLensFileCommands.confirmDiscardUnsavedChanges(viewModel) else { return }

        if let projectURL {
            do {
                try viewModel.openProject(at: projectURL)
            } catch {
                showOpenError(error)
            }
            return
        }
        let generation = viewModel.documentGeneration
        Task {
            do {
                try await viewModel.newProject(fromImagesAt: imageURLs)
            } catch {
                // 読み込み中に別のプロジェクトへ切り替わっていたら、その上に古い失敗を出さない。
                guard generation == viewModel.documentGeneration else { return }
                showOpenError(error)
            }
        }
    }

    private func showOpenError(_ error: Error) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "Open Failed"
        alert.informativeText = error.localizedDescription
        alert.addButton(withTitle: "OK")
        alert.runModal()
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag {
            ensureVisibleMainWindow()
        }
        return true
    }

    private func ensureVisibleMainWindow() {
        if NSApp.windows.contains(where: { $0.isVisible }) {
            return
        }

        // SwiftUI シーンと File メニューと同じ共有 VM を使う。別インスタンスを作ると
        // 保存/開くがこのフォールバックウィンドウに反映されなくなる。
        let viewModel = ProjectViewModel.shared
        let rootView = EditorView()
            .environmentObject(viewModel)
            .frame(minWidth: 1024, minHeight: 700)

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1200, height: 800),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.title = "PatchLens"
        // 既定の isReleasedWhenClosed=true のままだと、strong 参照保持下で close → 再表示時に
        // 解放済みインスタンスへの release で EXC_BAD_ACCESS になり得る。
        window.isReleasedWhenClosed = false
        window.center()
        window.contentViewController = NSHostingController(rootView: rootView)
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)

        fallbackViewModel = viewModel
        fallbackWindow = window
    }
}

/// 前回のセッションが異常終了して残した未保存作業の復元確認（docs/spec/21）。
/// 起動直後と File > Restore Unsaved Work… の両方から使う。
@MainActor
enum RecoveryPrompt {
    static func offerIfNeeded(_ viewModel: ProjectViewModel) {
        guard let info = viewModel.pendingRecovery else { return }
        let alert = NSAlert()
        alert.alertStyle = .informational
        alert.messageText = "Restore unsaved work?"
        alert.informativeText = description(of: info)
        alert.addButton(withTitle: "Restore")
        alert.addButton(withTitle: "Discard")
        if alert.runModal() == .alertFirstButtonReturn {
            restore(viewModel)
        } else {
            viewModel.discardRecoveredProject()
        }
    }

    /// 復元は現在のドキュメントを置き換えるため、未保存変更があれば先に確認する。
    /// 確認を取り消した場合は退避を残し、File メニューから後で復元できるようにする。
    static func restore(_ viewModel: ProjectViewModel) {
        NSApp.keyWindow?.makeFirstResponder(nil)
        guard PatchLensFileCommands.confirmDiscardUnsavedChanges(viewModel) else { return }
        do {
            try viewModel.restoreRecoveredProject()
        } catch {
            let alert = NSAlert()
            alert.alertStyle = .warning
            alert.messageText = "Restore Failed"
            alert.informativeText = error.localizedDescription
            alert.addButton(withTitle: "OK")
            alert.runModal()
        }
    }

    static func description(of info: RecoveryStore.Info) -> String {
        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        formatter.timeStyle = .short
        let title = info.title.trimmingCharacters(in: .whitespacesAndNewlines)
        var lines = [
            "PatchLens did not quit normally while \(title.isEmpty ? "a project" : "\u{201C}\(title)\u{201D}") had unsaved changes.",
            "Autosaved \(formatter.string(from: info.savedAt)) \u{00B7} \(info.annotationCount) change(s), \(info.imageCount) image(s).",
        ]
        if let path = info.originalPath {
            lines.append("Originally from: \(path)")
        }
        lines.append("Restore opens it as an unsaved copy; your original file is not changed until you save. Discard deletes the autosaved copy.")
        return lines.joined(separator: "\n")
    }
}

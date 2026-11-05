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
        guard ProjectViewModel.shared.hasUnsavedChanges else { return .terminateNow }
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "Discard unsaved changes?"
        alert.informativeText = "The current project has unsaved changes that will be lost. This cannot be undone."
        alert.addButton(withTitle: "Discard")
        alert.addButton(withTitle: "Cancel")
        return alert.runModal() == .alertFirstButtonReturn ? .terminateNow : .terminateCancel
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        DispatchQueue.main.async { [weak self] in
            self?.ensureVisibleMainWindow()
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

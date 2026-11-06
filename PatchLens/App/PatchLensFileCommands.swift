import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct PatchLensFileCommands: Commands {
    @ObservedObject var viewModel: ProjectViewModel
    /// Clear Menu と stale エントリの削除は UserDefaults だけを書き換え、viewModel は publish しない。
    /// 同じキーを購読し、変化したら Open Recent を作り直す（購読しないと消えた項目が残る）。
    @AppStorage(RecentProjectsStore.defaultsKey) private var recentProjectBookmarks: Data?
    /// Export 成功時に ToolbarView が書き換える。購読して Export Again の表示と活性を作り直す。
    @AppStorage(ExportLocationStore.defaultsKey) private var lastExportLocationData: Data?

    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            Button("New Single Image Project") {
                newProject(mode: .single)
            }
            .keyboardShortcut("n")

            Button("New Before/After Project") {
                newProject(mode: .beforeAfter)
            }
            .keyboardShortcut("n", modifiers: [.command, .shift])

            Button("New Variants Project") {
                newProject(mode: .variants)
            }
            .keyboardShortcut("n", modifiers: [.command, .option])

            // クリップボードのスクリーンショット・コピーした画像ファイルから始める（docs/spec/22）。
            Button("New Project from Clipboard") {
                ClipboardImageCommands.newProjectFromClipboard(viewModel)
            }

            Divider()

            Button("Open...") {
                openProject()
            }
            .keyboardShortcut("o")

            openRecentMenu

            Button("Open Sample Contract") {
                Self.openSampleContract(viewModel)
            }

            // 起動時の復元確認で、現在の作業の破棄を取り消した場合に後から復元するための入口（docs/spec/21）。
            if viewModel.pendingRecovery != nil {
                Button("Restore Unsaved Work\u{2026}") {
                    RecoveryPrompt.offerIfNeeded(viewModel)
                }
            }

            Button("Save") {
                saveProject()
            }
            .keyboardShortcut("s")

            Button("Save As...") {
                saveProjectAs()
            }
            .keyboardShortcut("s", modifiers: [.command, .shift])

            Divider()

            // ツールバーの Export と同じ処理（ToolbarView）を呼ぶ。⌘E は標準 Find の Use Selection for Find と
            // 重なるため避ける（docs/spec/09 §出力先の記憶）。
            Button("Export\u{2026}") {
                viewModel.exportPanelRequest &+= 1
            }
            .keyboardShortcut("e", modifiers: [.command, .shift])
            .disabled(!canRequestExport)

            // 前回 Export した場所へパネルなしで書き出す。毎回新しいタイムスタンプ付きフォルダを作るため上書きしない。
            Button(exportAgainTitle) {
                viewModel.exportAgainRequest &+= 1
            }
            .keyboardShortcut("e", modifiers: [.command, .option])
            .disabled(!canRequestExport || ExportLocationStore.decode(lastExportLocationData) == nil)
        }
    }

    /// 直前の手渡しシートを閉じた後だけ受け付ける（シートの内容を差し替えない）。メニューの再描画ごとに
    /// 可読性診断を走らせないよう、書き出し可否（exportReadiness）は実行時に ToolbarView が確認し、
    /// 書き出せない理由をアラートで示す。
    private var canRequestExport: Bool {
        viewModel.exportHandoff == nil && !viewModel.project.images.isEmpty
    }

    private var exportAgainTitle: String {
        guard let location = ExportLocationStore.decode(lastExportLocationData) else { return "Export Again" }
        return "Export Again to \u{201C}\(location.displayName)\u{201D}"
    }

    /// Open Recent サブメニュー。エントリは security-scoped bookmark として保存されており、
    /// サンドボックス下でも再起動後にそのまま開ける（RecentProjectsStore 参照）。
    @ViewBuilder
    private var openRecentMenu: some View {
        let _ = recentProjectBookmarks
        let store = RecentProjectsStore()
        let entries = store.entries()
        Menu("Open Recent") {
            ForEach(entries) { entry in
                Button(entry.name) {
                    openRecentProject(entry, store: store)
                }
                .help(entry.path)
            }
            if !entries.isEmpty {
                Divider()
                Button("Clear Menu") {
                    store.clear()
                }
            }
        }
        .disabled(entries.isEmpty)
    }

    private func openRecentProject(_ entry: RecentProjectsStore.Entry, store: RecentProjectsStore) {
        endTextEditing()
        guard confirmDiscardUnsavedChanges() else { return }
        // 存在チェックはしない（サンドボックスではアクセス開始前の stat が偽陰性になり得る）。
        // bookmark 解決の失敗だけを stale 扱いで取り除き、open の失敗はアラートに任せる。
        guard let url = store.resolveURL(for: entry) else {
            store.remove(entry)
            showError(
                title: "Open Failed",
                message: "\(entry.name) could not be found. It may have been moved or deleted."
            )
            return
        }
        do {
            try viewModel.openProject(at: url)
        } catch {
            showError(title: "Open Failed", message: error.localizedDescription)
        }
    }

    /// 新規作成。現在のドキュメントは履歴ごと破棄されるため、未保存変更があれば先に確認する
    /// （⌘N の誤打 1 回で作業が復元不能に失われるのを防ぐ）。
    private func newProject(mode: ProjectMode) {
        endTextEditing()
        guard confirmDiscardUnsavedChanges() else { return }
        viewModel.newProject(mode: mode)
    }

    /// フォーカス中のテキストフィールドを確定させてからドキュメントを差し替える。
    /// IMEStableTextField はフォーカス中、上流からの変更を取り込まないため、フォーカスした
    /// まま New / Open すると旧プロジェクトの文言が残り、次のキー入力で新プロジェクトへ
    /// stale な全文が書き戻される（PatchLensEditCommands.endTextEditing と同じ機構）。
    private func endTextEditing() {
        NSApp.keyWindow?.makeFirstResponder(nil)
    }

    /// 同梱の合成見本を開き、同じ ID が PNG と instructions.md に並ぶ Visual Preflight をそのまま見せる。
    /// File メニューとキャンバスの空状態の両方から呼ぶ。
    static func openSampleContract(_ viewModel: ProjectViewModel, _ sample: ProjectViewModel.SampleContract = .single) {
        NSApp.keyWindow?.makeFirstResponder(nil)
        guard confirmDiscardUnsavedChanges(viewModel) else { return }
        do {
            try viewModel.openSampleProject(sample)
            viewModel.isPreflightPresented = true
        } catch {
            let alert = NSAlert()
            alert.alertStyle = .warning
            alert.messageText = "Open Failed"
            alert.informativeText = error.localizedDescription
            alert.addButton(withTitle: "OK")
            alert.runModal()
        }
    }

    /// 未保存変更があれば破棄してよいか確認する。変更が無ければ常に true。
    private func confirmDiscardUnsavedChanges() -> Bool {
        Self.confirmDiscardUnsavedChanges(viewModel)
    }

    static func confirmDiscardUnsavedChanges(_ viewModel: ProjectViewModel) -> Bool {
        guard viewModel.hasUnsavedChanges else { return true }
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "Discard unsaved changes?"
        alert.informativeText = "The current project has unsaved changes that will be lost. This cannot be undone."
        alert.addButton(withTitle: "Discard")
        alert.addButton(withTitle: "Cancel")
        return alert.runModal() == .alertFirstButtonReturn
    }

    private func openProject() {
        endTextEditing()
        // Open も現在ドキュメントを置き換えるため、未保存変更があれば先に確認する。
        guard confirmDiscardUnsavedChanges() else { return }
        let panel = NSOpenPanel()
        // `.patchlens` は com.apple.package 準拠の不透明パッケージなので、Finder/パネル上は
        // ディレクトリではなくファイルとして扱われる。よって canChooseFiles を有効にし、
        // allowedContentTypes で独自タイプに限定する（パッケージ内部へは降りられない）。
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.canCreateDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [.patchLensProject]
        panel.treatsFilePackagesAsDirectories = false
        panel.prompt = "Open"
        panel.message = "Choose a .patchlens project package."

        guard panel.runModal() == .OK, let url = panel.url else { return }

        do {
            try viewModel.openProject(at: url)
        } catch {
            showError(title: "Open Failed", message: error.localizedDescription)
        }
    }

    /// 保存。既に開いた／保存済みのファイルがあればそこへ上書き保存（パネルを出さない）。
    /// 未保存なら保存先を尋ねる（Save As 相当）。
    private func saveProject() {
        endTextEditing()
        guard let url = viewModel.currentFileURL else {
            saveProjectAs()
            return
        }
        do {
            try viewModel.saveProject(to: url)
        } catch {
            showError(title: "Save Failed", message: error.localizedDescription)
        }
    }

    /// 保存先を毎回尋ねる（新規保存・別名保存）。
    private func saveProjectAs() {
        endTextEditing()
        let panel = NSSavePanel()
        panel.canCreateDirectories = true
        // パッケージタイプを指定するとパネルが拡張子を管理し、保存物を不透明パッケージとして扱う。
        panel.allowedContentTypes = [.patchLensProject]
        panel.treatsFilePackagesAsDirectories = false
        panel.nameFieldStringValue = defaultProjectFilename
        // 自動退避から復元したドキュメントは、元のファイルの隣を初期位置にする（上書きは利用者が選ぶ）。
        if viewModel.currentFileURL == nil, let original = viewModel.recoveredOriginalURL {
            panel.directoryURL = original.deletingLastPathComponent()
        }
        panel.prompt = "Save"
        panel.message = "Save the current PatchLens project."

        guard panel.runModal() == .OK, let url = panel.url else { return }

        do {
            try viewModel.saveProject(to: normalizedProjectURL(url))
        } catch {
            showError(title: "Save Failed", message: error.localizedDescription)
        }
    }

    private var defaultProjectFilename: String {
        // 既存ファイルがあればその名前を初期値にする（別名保存の起点）。
        if let name = viewModel.currentFileURL?.lastPathComponent, !name.isEmpty {
            return name
        }
        if let name = viewModel.recoveredOriginalURL?.lastPathComponent, !name.isEmpty {
            return name
        }
        let title = viewModel.project.title.trimmingCharacters(in: .whitespacesAndNewlines)
        let baseName = title.isEmpty ? "Untitled" : title
        return baseName.hasSuffix(".patchlens") ? baseName : "\(baseName).patchlens"
    }

    private func normalizedProjectURL(_ url: URL) -> URL {
        url.pathExtension == "patchlens" ? url : url.appendingPathExtension("patchlens")
    }

    private func showError(title: String, message: String) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = title
        alert.informativeText = message
        alert.addButton(withTitle: "OK")
        alert.runModal()
    }
}

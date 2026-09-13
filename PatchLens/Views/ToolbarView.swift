import SwiftUI
import AppKit
import UniformTypeIdentifiers

struct ToolbarView: View {
    @EnvironmentObject private var viewModel: ProjectViewModel
    /// マウスオーバー中のツール（ツールチップ表示用）。
    @State private var hoveredTool: CanvasTool?
    @State private var exportErrorMessage: String?
    @State private var imageImportErrorMessage: String?
    /// R-3: 書き出し前プレビュー（instructions.md + 可読性診断）シートの表示状態。
    @State private var showPreview = false
    /// Export 実行中フラグ。出力フォルダ名が分単位のため、並行実行すると同一フォルダへ
    /// 書き込みが競合し得る。実行中はボタンを無効化して再入を防ぐ。
    @State private var isExporting = false
    /// XCUITest のパネル迂回 export が完了したことを condition-based wait で観測する。
    @State private var uiTestExportCompleted = false
    /// Conformance Pass の Verify パネル表示状態（flag-gated）。
    @State private var showVerify = false

    var body: some View {
        HStack(spacing: 12) {
            toolButton(.select, system: "cursorarrow")
            toolButton(.rectangle, system: "rectangle")
            toolButton(.pan, system: "hand.draw")
            moreToolsMenu
            // R-4: 次に作成する Relation の kind を作成前に選ぶ。直近選択は updateRelationKind で sticky。
            relationKindPicker
            // 1段階目が pending 中はキャンセルボタンを表示する。
            if viewModel.pendingCorrespondenceReference != nil {
                Button {
                    viewModel.cancelCorrespondence()
                } label: {
                    Image(systemName: "xmark.circle")
                }
                .buttonStyle(.borderless)
                .foregroundStyle(.orange)
                .help("Cancel pending correspondence reference point")
                .accessibilityLabel("Cancel pending correspondence reference point")
                .accessibilityIdentifier("cancel-correspondence-reference-button")
            }
            Spacer()
            zoomControls
            if viewModel.project.mode == .beforeAfter {
                Button(viewModel.isDetectingDiffs ? "Detecting..." : "Detect Diffs") {
                    detectDiffs()
                }
                .disabled(viewModel.isDetectingDiffs || !canDetectDiffs)

                Button("Accept All") {
                    viewModel.acceptAllDiffGroups()
                }
                .disabled(!hasCandidateDiffs)
            }
            // variants モード: パネル追加ボタン。
            if viewModel.project.mode == .variants {
                Button("Add Panel") {
                    addVariantPanel()
                }
            }
            Button("Open Image") {
                openImages()
            }
            Button("Preview") {
                showPreview = true
            }
            .accessibilityLabel("Open Visual Preflight")
            Button(isExporting ? "Exporting..." : "Export") {
                exportPackage()
            }
            .disabled(isExporting || !viewModel.exportReadiness.canExport)
            .help(viewModel.exportReadiness.blockingReason ?? "Export PNG, Markdown, and JSON")
            .accessibilityHint(viewModel.exportReadiness.blockingReason ?? "Exports all included annotations")
            .accessibilityIdentifier("export-button")
            // Conformance Pass: フラグ ON かつ対応モードのときのみ Verify ボタンを出す
            //（variants は未対応。docs/spec/16）。
            if viewModel.conformancePassAvailable {
                Button("Verify") {
                    showVerify = true
                }
            }
        }
        .padding(.horizontal, 12)
        .frame(height: 44)
        .sheet(isPresented: $showPreview) {
            // R-3: 現在の viewModel.project を、貼る前に確認できる形でプレビューする。
            ExportPreviewView(isPresented: $showPreview)
                .environmentObject(viewModel)
        }
        .sheet(isPresented: $showVerify) {
            VerifyPanelView(isPresented: $showVerify)
                .environmentObject(viewModel)
        }
        .errorAlert("Export Failed", message: $exportErrorMessage)
        .errorAlert("Open Image Failed", message: $imageImportErrorMessage)
        .errorAlert("Detect Diffs Failed", message: $viewModel.diffErrorMessage)
        .overlay(alignment: .topTrailing) {
            if UITestSupport.isEnabled && uiTestExportCompleted {
                Text("Export complete")
                    .accessibilityIdentifier("ui-test-export-complete")
                    .allowsHitTesting(false)
            }
        }
    }

    private var canDetectDiffs: Bool {
        hasImage(role: .before) && hasImage(role: .after)
    }

    private var hasCandidateDiffs: Bool {
        viewModel.project.diffGroups.contains { $0.status == .candidate }
    }

    private func hasImage(role: ImageAsset.Role) -> Bool {
        viewModel.project.images.contains { $0.role == role }
    }

    /// 次に作成する Relation の kind を選ぶコンパクトなメニュー。relation ツール選択時のみ表示し、
    /// 非表示時もレイアウトを乱さないよう条件分岐は body 側で行わず存在自体を絞る（unobtrusive）。
    @ViewBuilder
    private var relationKindPicker: some View {
        if viewModel.canvasState.tool == .relation {
            Picker("Relation kind", selection: $viewModel.nextRelationKind) {
                ForEach(RelationKind.allCases, id: \.self) { kind in
                    Text(kind.rawValue).tag(kind)
                }
            }
            .pickerStyle(.menu)
            .labelsHidden()
            .frame(maxWidth: 140)
            .help("Kind for the next relation you draw")
            .accessibilityIdentifier("relation-kind-picker")
        }
    }

    /// 主線では Select / Rectangle / Pan だけを常設し、既存機能はこのメニューから失わず利用できる。
    private var moreToolsMenu: some View {
        Menu {
            ForEach(secondaryTools, id: \.self) { tool in
                menuToolButton(tool)
            }
        } label: {
            Label("More Tools", systemImage: "ellipsis.circle")
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .accessibilityIdentifier("more-tools-menu")
    }

    private var secondaryTools: [CanvasTool] {
        [.pin, .arrow, .text, .freehand, .zoomInset, .move, .constraint, .redaction, .relation, .correspondence]
    }

    @ViewBuilder
    private func menuToolButton(_ tool: CanvasTool) -> some View {
        let button = Button {
            viewModel.selectTool(tool)
        } label: {
            Label(tool.displayName, systemImage: systemImage(for: tool))
        }
        .disabled(!tool.isAvailable(in: viewModel.editorMode))

        if let key = tool.keyboardShortcutKey {
            button.keyboardShortcut(KeyEquivalent(key), modifiers: [])
        } else {
            button
        }
    }

    private func systemImage(for tool: CanvasTool) -> String {
        switch tool {
        case .select: return "cursorarrow"
        case .pin: return "mappin.circle"
        case .rectangle: return "rectangle"
        case .arrow: return "arrow.up.left"
        case .text: return "textformat"
        case .freehand: return "scribble"
        case .zoomInset: return "plus.magnifyingglass"
        case .move: return "arrow.up.right.circle"
        case .constraint: return "lock.square"
        case .relation: return "link"
        case .pan: return "hand.draw"
        case .redaction: return "eye.slash"
        case .correspondence: return "arrow.left.arrow.right"
        }
    }

    /// キャンバスの表示倍率（zoom）を操作する右端のコンパクトなコントロール群。
    /// −/＋ ボタン・スライダー・現在倍率(%)・Fit を 1 行にまとめる。注釈座標には影響しない（表示のみ）。
    @ViewBuilder
    private var zoomControls: some View {
        HStack(spacing: 4) {
            Button {
                viewModel.zoomCanvas(by: 1.0 / CanvasState.zoomStep)
            } label: {
                Image(systemName: "minus.magnifyingglass")
            }
            .buttonStyle(.borderless)
            .help("Zoom Out (⌘−)")
            .accessibilityLabel("Zoom Out (⌘−)")
            .accessibilityIdentifier("zoom-out-button")

            Slider(value: zoomBinding, in: Double(CanvasState.minZoom)...Double(CanvasState.maxZoom))
                .controlSize(.small)
                .frame(width: 90)
                .help("Zoom level")
                .accessibilityIdentifier("zoom-slider")

            // 現在倍率の表示。クリックで等倍/中央へリセット（Fit）。
            Button {
                viewModel.resetZoom()
            } label: {
                Text("\(zoomPercent)%")
                    .font(.system(size: 11, weight: .medium).monospacedDigit())
                    .frame(width: 40, alignment: .trailing)
            }
            .buttonStyle(.borderless)
            .help("Reset to Fit (⌘0)")
            .accessibilityIdentifier("zoom-reset-button")

            Button {
                viewModel.zoomCanvas(by: CanvasState.zoomStep)
            } label: {
                Image(systemName: "plus.magnifyingglass")
            }
            .buttonStyle(.borderless)
            .help("Zoom In (⌘=)")
            .accessibilityLabel("Zoom In (⌘=)")
            .accessibilityIdentifier("zoom-in-button")
        }
    }

    /// Slider 用の Double バインディング。get は現在 zoom、set は clamp 付き setZoom。
    private var zoomBinding: Binding<Double> {
        Binding(
            get: { Double(viewModel.canvasState.zoom) },
            set: { viewModel.setZoom(CGFloat($0)) }
        )
    }

    /// 現在のズーム倍率をパーセント表示用の整数に丸める。
    private var zoomPercent: Int {
        Int((viewModel.canvasState.zoom * 100).rounded())
    }

    /// UX-1: ツール名にショートカットキーのヒントを付けた表示文字列（例: "Rectangle (R)"）。
    /// 現在の editorMode で使えないツールには理由を付記する。ツールチップ・アクセシビリティ
    /// ラベルの2箇所で共有する（表記ゆれ防止）。
    private func toolTooltip(_ tool: CanvasTool, isAvailable: Bool) -> String {
        let base: String
        if let key = tool.keyboardShortcutKey {
            base = "\(tool.displayName) (\(String(key).uppercased()))"
        } else {
            base = tool.displayName
        }
        return isAvailable ? base : "\(base) — Single image mode only"
    }

    @ViewBuilder
    private func toolButton(_ tool: CanvasTool, system: String) -> some View {
        let isSelected = viewModel.canvasState.tool == tool
        let isAvailable = tool.isAvailable(in: viewModel.editorMode)
        let tooltip = toolTooltip(tool, isAvailable: isAvailable)
        let button = Button {
            viewModel.selectTool(tool)
        } label: {
            Image(systemName: system)
                .foregroundStyle(isSelected ? Color.accentColor : Color.primary)
                // glyph の透明部分でもホバー判定が効くよう、矩形のヒット領域を確保する。
                .frame(width: 22, height: 22)
                .contentShape(Rectangle())
                .padding(3)
                .background(
                    // 選択状態を色だけで伝えない（背景ピル + 枠線）。色弱ユーザーや
                    // モノクロ表示でも選択中のツールが判別できるようにする。
                    RoundedRectangle(cornerRadius: 6)
                        .fill(isSelected ? Color.accentColor.opacity(0.15) : Color.clear)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 6)
                        .strokeBorder(isSelected ? Color.accentColor : Color.clear, lineWidth: 1)
                )
        }
        .buttonStyle(.borderless)
        // モード非対応ツールは選べないよう無効化する（隠しはしない: レイアウト安定 + 発見可能性）。
        .disabled(!isAvailable)
        .accessibilityLabel(tooltip)
        .accessibilityIdentifier("tool-\(tool.accessibilityIdentifierSuffix)")
        // ツールチップの実装は1つに絞る（ネイティブ .help() は削除し、下のホバー
        // オーバーレイのみを使う。表示の即時性があり、表記もここ1箇所からしか出ない）。
        .onHover { hovering in
            if hovering { hoveredTool = tool }
            else if hoveredTool == tool { hoveredTool = nil }
        }
        .overlay(alignment: .bottom) {
            if hoveredTool == tool {
                Text(tooltip)
                    .font(.system(size: 11, weight: .medium))
                    .fixedSize()
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background(
                        RoundedRectangle(cornerRadius: 5)
                            .fill(Color(nsColor: .controlBackgroundColor))
                            .shadow(color: .black.opacity(0.25), radius: 3, y: 1)
                    )
                    .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(.secondary.opacity(0.3)))
                    .offset(y: 30)
                    .fixedSize()
                    .allowsHitTesting(false)
                    .zIndex(100)
                    .transition(.opacity)
            }
        }

        // UX-1: 単一キー・無修飾ショートカット。macOS の標準挙動では、フォーカスが
        // NSTextField/NSTextView にあるとき、その入力は key equivalent の探索より先に
        // 第一応答者（フィールド自身）が消費するため、テキスト編集中に誤発火しない想定。
        // ただし SwiftUI の Button(.keyboardShortcut) は環境によって挙動差があり得るため、
        // 実機/実行時の挙動確認は別途 QA 側で行う（本実装は標準 AppKit 挙動に依拠）。
        // disabled 中のボタンはショートカットも発火しないため、モード非対応ツールは
        // ショートカットキーからも選べない（isAvailable の判定を二重に書かずに済む）。
        if let key = tool.keyboardShortcutKey {
            button.keyboardShortcut(KeyEquivalent(key), modifiers: [])
        } else {
            button
        }
    }

    private func detectDiffs() {
        // 実行中フラグは VM の @Published。Inspector 側のボタンと相互に無効化し、並行実行を防ぐ。
        guard !viewModel.isDetectingDiffs else { return }
        viewModel.isDetectingDiffs = true
        Task {
            do {
                try await viewModel.detectDiffs(options: viewModel.diffOptions)
            } catch {
                viewModel.diffErrorMessage = error.localizedDescription
            }
            viewModel.isDetectingDiffs = false
        }
    }

    private func addVariantPanel() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.canCreateDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [.image]
        panel.prompt = "Add Panel"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let generation = viewModel.documentGeneration
        Task {
            guard generation == viewModel.documentGeneration else { return }
            do {
                try await viewModel.importImageAsNewVariant(at: url)
            } catch {
                guard generation == viewModel.documentGeneration else { return }
                imageImportErrorMessage = error.localizedDescription
            }
        }
    }

    private func openImages() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.canCreateDirectories = false
        // 単一/before-after どちらの開始モードでも二枚選択できるよう、常に複数選択を許可する。
        panel.allowsMultipleSelection = true
        panel.allowedContentTypes = [.image]
        panel.prompt = "Open Image"

        guard panel.runModal() == .OK else { return }

        let urls = panel.urls
        let generation = viewModel.documentGeneration
        Task {
            guard generation == viewModel.documentGeneration else { return }
            do {
                switch viewModel.project.mode {
                case .variants:
                    // variants モードでは選択枚数によらず各画像を新しいパネルとして取り込む。
                    // 枚数で beforeAfter へ自動変換すると Undo 不能なモード破壊になる。
                    for url in urls {
                        guard generation == viewModel.documentGeneration else { return }
                        try await viewModel.importImageAsNewVariant(at: url)
                    }
                case .single where urls.count == 1:
                    try await viewModel.importImages(at: urls, as: .source)
                case .single, .beforeAfter:
                    // single で 2 枚以上選択された場合は before/after として取り込む
                    // （importImages(as: .before/.after) が project.mode を beforeAfter へ自動切替）。
                    try await importBeforeAfterImages(urls)
                }
            } catch {
                guard generation == viewModel.documentGeneration else { return }
                imageImportErrorMessage = error.localizedDescription
            }
        }
    }

    private func importBeforeAfterImages(_ urls: [URL]) async throws {
        let generation = viewModel.documentGeneration
        if urls.count >= 2 {
            try await viewModel.importImages(at: [urls[0]], as: .before)
            guard generation == viewModel.documentGeneration else { return }
            try await viewModel.importImages(at: [urls[1]], as: .after)
        } else if let url = urls.first {
            // 1 枚のみ: 空いている before/after スロットへ割り当てる。
            try await viewModel.importImageIntoNextBeforeAfterSlot(at: url)
        }
    }

    private func exportPackage() {
        NSApp.keyWindow?.makeFirstResponder(nil)
        guard !isExporting, viewModel.exportReadiness.canExport else { return }
        if UITestSupport.isEnabled, let directory = UITestSupport.exportDirectory {
            isExporting = true
            uiTestExportCompleted = false
            Task {
                defer { isExporting = false }
                do {
                    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                    _ = try await viewModel.export(to: directory)
                    uiTestExportCompleted = true
                } catch {
                    exportErrorMessage = error.localizedDescription
                }
            }
            return
        }
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = "Export"
        // 選んだ場所の直下に「<Title>_<timestamp>」フォルダを作って一式をまとめる。
        panel.message = "Choose where to create the export folder."

        guard panel.runModal() == .OK, let directory = panel.url else { return }

        isExporting = true
        Task {
            defer { isExporting = false }
            do {
                let result = try await viewModel.export(to: directory)
                // 生成したフォルダを Finder で開いて選択状態にする。
                NSWorkspace.shared.activateFileViewerSelecting([result.folderURL])
                // 人間向け副産物だけの失敗は LLM 向け Export を巻き添えにしない（spec/18）ので、
                // ブロッキングの exportErrorMessage アラートではなく、EditorView の一時トースト
                // （lastExportWarningMessage）で非ブロッキング通知する。
                if let humanReadableError = result.humanReadableError {
                    viewModel.lastExportWarningMessage = humanReadableError.localizedDescription
                }
            } catch {
                exportErrorMessage = error.localizedDescription
            }
        }
    }
}

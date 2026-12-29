import SwiftUI
import AppKit
import UniformTypeIdentifiers

struct ToolbarView: View {
    @EnvironmentObject private var viewModel: ProjectViewModel
    @State private var exportErrorMessage: String?
    @State private var imageImportErrorMessage: String?
    /// 書き出し前プレビュー（instructions.md + 可読性診断）シートの表示状態。
    /// Export 実行中フラグ。出力フォルダ名が分単位のため、並行実行すると同一フォルダへ
    /// 書き込みが競合し得る。実行中はボタンを無効化して再入を防ぐ。
    @State private var isExporting = false
    /// XCUITest のパネル迂回 export が完了したことを condition-based wait で観測する。
    @State private var uiTestExportCompleted = false
    /// Conformance Pass の Verify パネル表示状態（flag-gated）。

    var body: some View {
        VStack(spacing: 10) {
            HStack(spacing: 8) {
                Button(action: openImages) {
                    Label("Open Image", systemImage: "photo.badge.plus")
                }
                .accessibilityIdentifier("open-image-button")

                if viewModel.project.mode != .single || viewModel.conformancePassAvailable {
                    projectActions
                }
                Spacer(minLength: 8)
                Button { viewModel.isPreflightPresented = true } label: {
                    Label("Preview", systemImage: "eye")
                }
                .accessibilityLabel("Open Visual Preflight")
                .accessibilityIdentifier("preview-button")
                Button(action: exportPackage) {
                    Label(isExporting ? "Exporting..." : "Export", systemImage: "square.and.arrow.up")
                }
                .buttonStyle(.borderedProminent)
                .disabled(isExporting || !viewModel.exportReadiness.canExport)
                .help(viewModel.exportReadiness.blockingReason ?? "Export PNG, Markdown, and JSON")
                .accessibilityHint(viewModel.exportReadiness.blockingReason ?? "Exports all included annotations")
                .accessibilityIdentifier("export-button")
            }
            .buttonStyle(.bordered)
            .fixedSize(horizontal: false, vertical: true)

            HStack(spacing: 8) {
                HStack(spacing: 4) {
                    toolButton(.select, system: "cursorarrow")
                    toolButton(.rectangle, system: "rectangle")
                    toolButton(.pan, system: "hand.draw")
                    moreToolsMenu
                }
                Spacer(minLength: 8)
                ViewThatFits(in: .horizontal) {
                    zoomControls(showSlider: true)
                    zoomControls(showSlider: false)
                }
                .fixedSize(horizontal: false, vertical: true)
            }

            if let message = viewModel.annotationCapacityMessage {
                Label(message, systemImage: "info.circle")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if viewModel.canvasState.tool == .relation || viewModel.pendingCorrespondenceReference != nil {
                HStack(spacing: 8) {
                    relationKindPicker
                    if viewModel.pendingCorrespondenceReference != nil {
                        Label("Draw on the target image to finish the link.", systemImage: "arrow.left.arrow.right")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 0)
                        Button { viewModel.cancelCorrespondence() } label: {
                            Label("Cancel", systemImage: "xmark.circle")
                        }
                        .help("Cancel pending correspondence reference point")
                        .accessibilityLabel("Cancel pending correspondence reference point")
                        .accessibilityIdentifier("cancel-correspondence-reference-button")
                    }
                    Spacer(minLength: 0)
                }
            }
        }
        .padding(12)
        .background(Color(nsColor: .controlBackgroundColor))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("editor-toolbar")
        .sheet(isPresented: $viewModel.isPreflightPresented) {
            // 現在の viewModel.project を、貼る前に確認できる形でプレビューする。
            ExportPreviewView(isPresented: $viewModel.isPreflightPresented)
                .environmentObject(viewModel)
        }
        .sheet(isPresented: $viewModel.isVerifyPanelPresented) {
            VerifyPanelView(isPresented: $viewModel.isVerifyPanelPresented)
                .environmentObject(viewModel)
        }
        .sheet(isPresented: $viewModel.isAgentReportPresented) {
            AgentReportView(isPresented: $viewModel.isAgentReportPresented)
                .environmentObject(viewModel)
        }
        .sheet(item: $viewModel.exportHandoff) { handoff in
            ExportHandoffView(handoff: handoff, showsVerifyHint: viewModel.conformancePassAvailable)
        }
        // File メニューの Export… / Export Again もこのビューの Export と同じ経路で実行する。
        .onChange(of: viewModel.exportPanelRequest) { _, _ in exportFromMenu(again: false) }
        .onChange(of: viewModel.exportAgainRequest) { _, _ in exportFromMenu(again: true) }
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

    /// モード固有の操作は同じ場所から開けるようにし、狭い列でも主要操作を押し出さない。
    private var projectActions: some View {
        Menu {
            if viewModel.project.mode == .beforeAfter {
                Button(viewModel.isDetectingDiffs ? "Detecting..." : "Detect Diffs", action: detectDiffs)
                    .disabled(viewModel.isDetectingDiffs || !canDetectDiffs)
                    .help(canDetectDiffs
                          ? "Find candidate differences between the before and after images"
                          : "Add both Before and After images to find changes.")
                Button("Accept All") { viewModel.acceptAllDiffGroups() }
                    .disabled(!hasCandidateDiffs || !viewModel.canCreateAnnotation)
                    .help(viewModel.annotationCapacityMessage
                          ?? (hasCandidateDiffs
                              ? "Add annotations from all candidate differences"
                              : "Run Detect Diffs first. There are no candidate differences to accept."))
            }
            if viewModel.project.mode == .variants {
                Button("Add Panel", action: addVariantPanel)
            }
            if viewModel.conformancePassAvailable {
                Button("Verify") { viewModel.isVerifyPanelPresented = true }
            }
            // エージェントの「ID ごとの報告」を契約と照合する。variants でも使える。
            Button("Check Agent Report\u{2026}") { viewModel.isAgentReportPresented = true }
                .disabled(!viewModel.canCheckAgentReport)
                .help(viewModel.canCheckAgentReport
                      ? "Paste the agent's reply and see which IDs it reported, missed or contradicted"
                      : "Include at least one change or Do Not Change area. The contract asks for no report yet.")
        } label: {
            Label("Actions", systemImage: "ellipsis.circle")
        }
        .fixedSize()
        .labelStyle(.iconOnly)
        .accessibilityLabel("Comparison and verification actions")
        .help("Image comparison and verification actions")
        .accessibilityIdentifier("project-actions-menu")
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
                    Text(kind.displayName).tag(kind)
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
            Label(secondaryTools.contains(viewModel.canvasState.tool) ? viewModel.canvasState.tool.displayName : "More Tools",
                  systemImage: secondaryTools.contains(viewModel.canvasState.tool) ? systemImage(for: viewModel.canvasState.tool) : "ellipsis.circle")
                .lineLimit(1)
                .frame(maxWidth: 130)
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .accessibilityLabel("More Tools")
        .accessibilityValue("Selected tool: \(viewModel.canvasState.tool.displayName)")
        .help("More annotation tools · Selected: \(viewModel.canvasState.tool.displayName)")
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
            Label(tool.displayName, systemImage: viewModel.canvasState.tool == tool ? "checkmark" : systemImage(for: tool))
        }
        .disabled(!viewModel.canSelectTool(tool))
        .help(toolTooltip(tool))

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
    private func zoomControls(showSlider: Bool) -> some View {
        HStack(spacing: 4) {
            Button {
                viewModel.zoomCanvas(by: 1.0 / CanvasState.zoomStep)
            } label: {
                Image(systemName: "minus.magnifyingglass")
                    .frame(width: 28, height: 28)
            }
            .buttonStyle(.borderless)
            .help("Zoom Out (⌘−)")
            .accessibilityLabel("Zoom Out (⌘−)")
            .accessibilityIdentifier("zoom-out-button")

            if showSlider {
                Slider(value: zoomBinding, in: Double(CanvasState.minZoom)...Double(CanvasState.maxZoom))
                    .controlSize(.small)
                    .frame(width: 80)
                    .help("Zoom level")
                    .accessibilityLabel("Canvas zoom")
                    .accessibilityValue("\(zoomPercent) percent")
                    .accessibilityIdentifier("zoom-slider")
            }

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
            .accessibilityLabel("Reset canvas to fit")
            .accessibilityValue("\(zoomPercent) percent")
            .accessibilityIdentifier("zoom-reset-button")

            Button {
                viewModel.zoomCanvas(by: CanvasState.zoomStep)
            } label: {
                Image(systemName: "plus.magnifyingglass")
                    .frame(width: 28, height: 28)
            }
            .buttonStyle(.borderless)
            .help("Zoom In (⌘=)")
            .accessibilityLabel("Zoom In (⌘=)")
            .accessibilityIdentifier("zoom-in-button")
        }
        .fixedSize()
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

    /// ツール名にショートカットキーのヒントを付けた表示文字列（例: "Rectangle (R)"）。
    /// 現在の editorMode で使えないツールには理由を付記する。ツールチップ・アクセシビリティ
    /// ラベルの2箇所で共有する（表記ゆれ防止）。
    private func toolTooltip(_ tool: CanvasTool) -> String {
        let base: String
        if let key = tool.keyboardShortcutKey {
            base = "\(tool.displayName) (\(String(key).uppercased()))"
        } else {
            base = tool.displayName
        }
        guard tool.isAvailable(in: viewModel.editorMode) else {
            return "\(base) — Single image mode only"
        }
        if !viewModel.canSelectTool(tool), let message = viewModel.annotationCapacityMessage {
            return "\(base) — \(message)"
        }
        return base
    }

    @ViewBuilder
    private func toolButton(_ tool: CanvasTool, system: String) -> some View {
        let isSelected = viewModel.canvasState.tool == tool
        let isAvailable = viewModel.canSelectTool(tool)
        let tooltip = toolTooltip(tool)
        let button = Button {
            viewModel.selectTool(tool)
        } label: {
            Image(systemName: system)
                .foregroundStyle(isSelected ? Color.accentColor : Color.primary)
                // glyph の透明部分でもホバー判定が効くよう、矩形のヒット領域を確保する。
                .frame(width: 26, height: 26)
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
        // モード非対応・採番容量不足のツールは無効化し、理由をツールチップに表示する。
        .disabled(!isAvailable)
        .accessibilityLabel(tooltip)
        .accessibilityIdentifier("tool-\(tool.accessibilityIdentifierSuffix)")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .help(tooltip)

        // 単一キー・無修飾ショートカット。macOS の標準挙動では、フォーカスが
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
                // ドロップ・Open Image・貼り付けで同じ規則を使う（ProjectViewModel+Paste.swift）。
                try await viewModel.importImagesFollowingModeRules(urls)
            } catch {
                guard generation == viewModel.documentGeneration else { return }
                imageImportErrorMessage = error.localizedDescription
            }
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
        // 前回 Export した場所から始める（繰り返しの書き出しで毎回たどり直させない）。
        if let lastDirectory = ExportLocationStore().lastDirectoryURL {
            panel.directoryURL = lastDirectory
        }

        guard panel.runModal() == .OK, let directory = panel.url else { return }
        runExport(to: directory, securityScoped: false)
    }

    /// File メニューからの Export。ボタンと違い無効化で理由を見せられないため、書き出せない理由を示す。
    private func exportFromMenu(again: Bool) {
        guard !isExporting else { return }
        let readiness = viewModel.exportReadiness
        guard readiness.canExport else {
            exportErrorMessage = readiness.blockingReason ?? "This project cannot be exported yet."
            return
        }
        if again { exportAgain() } else { exportPackage() }
    }

    /// 前回 Export した場所へ、パネルを出さずに書き出す。記憶が無い・場所を開けない
    /// （移動・削除・権限切れ）ときは、通常の Export と同じくパネルで選び直す。
    private func exportAgain() {
        NSApp.keyWindow?.makeFirstResponder(nil)
        guard !isExporting, viewModel.exportReadiness.canExport else { return }
        guard !UITestSupport.isEnabled,
              let directory = ExportLocationStore().resolveBookmarkedDirectory(),
              directory.startAccessingSecurityScopedResource() else {
            exportPackage()
            return
        }
        runExport(to: directory, securityScoped: true)
    }

    /// `securityScoped`: `directory` は解決済み bookmark で、呼び出し側が開始したアクセスを完了後に終える。
    private func runExport(to directory: URL, securityScoped: Bool) {
        isExporting = true
        // 手渡しシートは書き出した時点の注釈で作る（await 中の編集を混ぜない）。
        let exportedProject = viewModel.project
        Task {
            defer {
                isExporting = false
                if securityScoped { directory.stopAccessingSecurityScopedResource() }
            }
            do {
                let result = try await viewModel.export(to: directory)
                // 次回のパネル初期位置と Export Again の書き出し先として覚える（アクセス保持中に記録する）。
                ExportLocationStore().record(directory)
                // Finder は自動では開かず、手渡しシートの Show in Finder から開く（シートが背面に隠れないように）。
                viewModel.exportHandoff = ExportHandoff(project: exportedProject, result: result)
                // 人間向け副産物だけの失敗は LLM 向け Export を巻き添えにしないので、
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

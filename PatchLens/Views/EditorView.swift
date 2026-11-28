import SwiftUI

/// アプリのトップレベル画面。サイドバー / キャンバス / インスペクターの 3 ペイン構成。
struct EditorView: View {
    @EnvironmentObject private var viewModel: ProjectViewModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// UX-4: 削除トーストの表示中ラベル。nil で非表示。
    @State private var deletionToastLabel: String?
    /// 直前の自動消滅タイマー。連続削除時に古いタイマーを打ち切り、都度 3 秒を取り直す。
    @State private var deletionToastDismissTask: Task<Void, Never>?
    /// Export の人間向け副産物だけが失敗したときの警告トースト。nil で非表示。
    @State private var exportWarningToastMessage: String?
    /// 上と同じ理由の自動消滅タイマー（連続 Export 対応）。
    @State private var exportWarningToastDismissTask: Task<Void, Never>?
    /// Draft Missing Instructions の結果のトースト。nil で非表示。
    @State private var draftToastMessage: String?
    @State private var draftToastDismissTask: Task<Void, Never>?

    var body: some View {
        NavigationSplitView {
            AssetSidebarView()
        } content: {
            VStack(spacing: 0) {
                MainEditorRouteBarView()
                Divider()
                ToolbarView()
                Divider()
                CanvasEditorView()
            }
            // 可変幅をキャンバスへ優先的に割り当てる。
            .navigationSplitViewColumnWidth(min: 520, ideal: 1000, max: .infinity)
        } detail: {
            VSplitView {
                InspectorView()
                    .frame(minHeight: 260, idealHeight: 430)
                    .accessibilityIdentifier("editor-inspector")
                ChangeListView()
                    .frame(minHeight: 150, idealHeight: 200)
                    .accessibilityIdentifier("editor-change-list")
            }
            // フォームと一覧を同時に表示し、それぞれの読みやすさをユーザーが調整できる。
            .navigationSplitViewColumnWidth(min: 300, ideal: 340, max: 440)
        }
        .navigationTitle(viewModel.project.title)
        // UX-4: キャンバスの delete キーと Inspector のゴミ箱、どちらの削除経路でも
        // viewModel.lastDeletedAnnotationLabel を経由してここに集約表示する
        // （両経路の共通祖先が EditorView しかないため）。
        .overlay(alignment: .bottom) {
            VStack(spacing: 8) {
                if let exportWarningToastMessage {
                    ExportWarningToastView(message: exportWarningToastMessage)
                        .transition(reduceMotion ? .opacity : .move(edge: .bottom).combined(with: .opacity))
                }
                if let draftToastMessage {
                    InstructionDraftToastView(message: draftToastMessage)
                        .transition(reduceMotion ? .opacity : .move(edge: .bottom).combined(with: .opacity))
                }
                if let deletionToastLabel {
                    DeletionToastView(label: deletionToastLabel)
                        .transition(reduceMotion ? .opacity : .move(edge: .bottom).combined(with: .opacity))
                }
            }
            .frame(maxWidth: 560)
            .padding(.horizontal, 16)
            .padding(.bottom, 16)
        }
        .overlay(alignment: .topLeading) {
            if UITestSupport.isEnabled, let rootDirectory = UITestSupport.rootDirectory {
                // Sandbox が実際に割り当てたパスを XCUITest runner へ通知する。
                // runner 側でユーザ名や container root を推測しないための test-only 契約。
                Text(rootDirectory.path)
                    .font(.caption2)
                    .accessibilityIdentifier("ui-test-artifact-root|\(rootDirectory.path)")
                    .accessibilityLabel("UI test artifact root")
                    .allowsHitTesting(false)
            }
        }
        .onChange(of: viewModel.lastDeletedAnnotationLabel) { _, newValue in
            guard let newValue else { return }
            deletionToastDismissTask?.cancel()
            withAnimation(.easeOut(duration: 0.2)) {
                deletionToastLabel = newValue
            }
            // overlay の出現は読み上げられないため、トーストと同じ文言を通知する（WCAG 4.1.3）。
            AccessibilityNotification.Announcement(DeletionToastView.message(for: newValue)).post()
            deletionToastDismissTask = Task {
                try? await Task.sleep(for: .seconds(3))
                guard !Task.isCancelled else { return }
                withAnimation(.easeOut(duration: 0.2)) {
                    deletionToastLabel = nil
                }
                viewModel.lastDeletedAnnotationLabel = nil
            }
        }
        // Export で人間向け副産物だけが失敗したときの非ブロッキング通知（spec/18 §エラー処理）。
        // 削除トーストと同じ「ViewModel が Published プロパティを立てる → View が onChange で
        // 拾って自動消滅トーストを出す」パターン（ToolbarView.exportPackage が発生源）。
        .onChange(of: viewModel.lastExportWarningMessage) { _, newValue in
            guard let newValue else { return }
            exportWarningToastDismissTask?.cancel()
            withAnimation(.easeOut(duration: 0.2)) {
                exportWarningToastMessage = newValue
            }
            AccessibilityNotification.Announcement(newValue).post()
            exportWarningToastDismissTask = Task {
                // 失敗の理由は任意の長さの文で、操作できないトーストに出る。削除の通知（3 秒）より長く表示する。
                try? await Task.sleep(for: .seconds(8))
                guard !Task.isCancelled else { return }
                withAnimation(.easeOut(duration: 0.2)) {
                    exportWarningToastMessage = nil
                }
                viewModel.lastExportWarningMessage = nil
            }
        }
        // Edit > Draft Missing Instructions の結果（書いた件数と、確認が残る件数）。
        .onChange(of: viewModel.lastInstructionDraftMessage) { _, newValue in
            guard let newValue else { return }
            draftToastDismissTask?.cancel()
            withAnimation(.easeOut(duration: 0.2)) {
                draftToastMessage = newValue
            }
            AccessibilityNotification.Announcement(newValue).post()
            draftToastDismissTask = Task {
                try? await Task.sleep(for: .seconds(6))
                guard !Task.isCancelled else { return }
                withAnimation(.easeOut(duration: 0.2)) {
                    draftToastMessage = nil
                }
                viewModel.lastInstructionDraftMessage = nil
            }
        }
        .onDisappear {
            deletionToastDismissTask?.cancel()
            exportWarningToastDismissTask?.cancel()
            draftToastDismissTask?.cancel()
        }
    }
}

/// UX-4: 「Deleted A3 — ⌘Z to undo」の一時トースト。3 秒後に呼び出し側（EditorView）が
/// 自動で消す。表示のみで副作用は持たない。
private struct DeletionToastView: View {
    let label: String

    /// 表示と VoiceOver 通知で同じ文言を使う。
    static func message(for label: String) -> String {
        "Deleted \(label) — \u{2318}Z to undo"
    }

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "trash")
            Text(Self.message(for: label))
                .fixedSize(horizontal: false, vertical: true)
        }
        .font(.system(size: 12, weight: .medium))
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(
            RoundedRectangle(cornerRadius: 8)
                .fill(Color(nsColor: .controlBackgroundColor))
                .shadow(color: .black.opacity(0.25), radius: 4, y: 2)
        )
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(.secondary.opacity(0.3)))
        .allowsHitTesting(false)
    }
}

/// Export の人間向け副産物だけが失敗したときの一時トースト。3 秒後に呼び出し側（EditorView）が
/// 自動で消す。LLM 向け Export 自体は成功しているためブロッキング alert にはしない（spec/18）。
private struct ExportWarningToastView: View {
    let message: String

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "exclamationmark.triangle")
                .foregroundStyle(.orange)
            Text(message)
                .fixedSize(horizontal: false, vertical: true)
        }
        .font(.system(size: 12, weight: .medium))
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .foregroundStyle(.primary)
        .background(
            RoundedRectangle(cornerRadius: 8)
                .fill(Color(nsColor: .controlBackgroundColor))
                .shadow(color: .black.opacity(0.25), radius: 4, y: 2)
        )
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(.orange.opacity(0.5)))
        .allowsHitTesting(false)
    }
}

/// Draft Missing Instructions の結果の一時トースト。表示のみ。
private struct InstructionDraftToastView: View {
    let message: String

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "text.badge.plus")
            Text(message)
                .fixedSize(horizontal: false, vertical: true)
        }
        .font(.system(size: 12, weight: .medium))
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(
            RoundedRectangle(cornerRadius: 8)
                .fill(Color(nsColor: .controlBackgroundColor))
                .shadow(color: .black.opacity(0.25), radius: 4, y: 2)
        )
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(.secondary.opacity(0.3)))
        .allowsHitTesting(false)
    }
}

struct EditorView_Previews: PreviewProvider {
    static var previews: some View {
        EditorView()
            .environmentObject(ProjectViewModel())
    }
}

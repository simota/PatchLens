import SwiftUI

/// Window chrome を含まない、スナップショット検証可能なキャンバス合成ビュー。
///
/// 実装は責務分離のため Swift extension で機能別ファイルに分割している:
/// - `+SingleMode`        single モードの合成キャンバス
/// - `+BeforeAfterMode`   BEFORE / AFTER 並列パネル（docs/spec/06）
/// - `+VariantsMode`      N パネル横並び + variant 専用ジェスチャ（docs/spec/16）
/// - `+Geometry`          画像サイズ解決 / CoordinateMapper 生成
/// - `+Gestures`          single + beforeAfter 共有ジェスチャ + delete command
///
/// 付随する補助型は別ファイル:
/// - `CanvasZoomModifier` スクロールホイール / ピンチによるカーソル基準ズーム
/// - `DragPreviewLayer`   ドラッグ中の確定前プレビュー
struct AnnotatedCanvasView: View {
    @ObservedObject var viewModel: ProjectViewModel
    @FocusState var isCanvasFocused: Bool
    @State var dragStart: CGPoint?
    @State var dragTargetID: Annotation.ID?
    /// 吸着後の位置にイベント差分を足し続けず、ドラッグ開始位置から移動先を求める。
    @State var dragStartAnnotationRect: RectValue?
    /// Shift 範囲選択は、開始時の選択と現在の範囲だけを合成する。
    @State var dragInitialSelectionIDs: Set<Annotation.ID> = []
    /// 掴んだマスク（Redaction）の ID。注釈グラブと排他で使う。
    @State var dragRedactionID: String?
    /// 掴んだマスクのドラッグ開始時の rect。総変位で移動先を求め、タップの揺れで動かさないために使う。
    @State var dragStartRedactionRect: RectValue?
    @State var lastDragLocation: CGPoint?
    /// ドラッグ中の現在位置（ライブプレビュー軌跡用）。確定時に nil へ戻す。
    @State var dragCurrent: CGPoint?
    /// ドラッグが発生したパネルの役割。beforeAfter では両パネルが同じ @State を見るため、
    /// これが無いと反対側パネルにもプレビューが鏡像表示される。確定時に nil へ戻す。
    @State var dragRectRole: AnnotationRectRole?
    /// freehand ツールのドラッグ軌跡（ビュー座標）。確定時に画像座標へ変換して注釈化し、空へ戻す。
    @State var freehandPoints: [CGPoint] = []
    @State var annotationCreationErrorMessage: String?

    init(viewModel: ProjectViewModel) {
        self.viewModel = viewModel
    }

    var body: some View {
        GeometryReader { proxy in
            switch viewModel.editorMode {
            case .single:
                singleCanvas(proxy: proxy)
            case .beforeAfter:
                beforeAfterCanvas(proxy: proxy)
            case .variants:
                variantsCanvas(proxy: proxy)
            }
        }
        .errorAlert("Cannot Add Annotation", message: $annotationCreationErrorMessage)
        .onChange(of: viewModel.canSelectTool(viewModel.canvasState.tool)) { _, canSelect in
            if !canSelect { viewModel.selectTool(.select) }
        }
    }

    /// 既存注釈の移動・リンク編集は継続し、新しい ID が必要な操作だけ失敗を説明する。
    func handleAnnotationCreation(_ annotation: Annotation?) {
        if annotation == nil {
            annotationCreationErrorMessage = viewModel.annotationCapacityMessage
        }
    }

    /// キャンバスの Esc（全モード共通）。relation / correspondence の 1 点目と選択を解除する。
    /// correspondence は before/after・variants で使うため、single だけに付けると複数パネルでは
    /// 1 点目を取り消せない。進行中のドラッグ状態（dragStart 等）はここで消さない。ジェスチャは
    /// 続いており、次の onChanged が移動済みの位置から再初期化して移動量を二重に適用するため。
    /// したがって Esc は進行中のドラッグ自体（移動・マスク・freehand・矩形作成）は取り消さず、
    /// マウスアップで従来どおり確定する。ドラッグ状態は onEnded が必ず片付ける。
    func handleCanvasEscape() -> KeyPress.Result {
        viewModel.cancelCanvasInteraction()
        return .handled
    }
}

/// 画像の役割を文字で示す専用ヘッダー。画像や注釈に重ねず、座標空間の外側に配置する。
struct CanvasPanelHeader: View {
    static let height: CGFloat = 36
    let title: String
    let systemImage: String
    var isActive = false

    var body: some View {
        HStack(spacing: 6) {
            Label(title, systemImage: systemImage)
                .font(.caption.weight(.semibold))
                .lineLimit(1)
                .truncationMode(.middle)
            if isActive {
                Label("Active", systemImage: "checkmark.circle.fill")
                    .font(.caption2.weight(.semibold))
                    .fixedSize()
            }
        }
        .foregroundStyle(.primary)
        .padding(.horizontal, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .frame(height: Self.height)
        .background(Color(nsColor: .windowBackgroundColor))
        .overlay(alignment: .bottom) { Divider() }
        .accessibilityElement(children: .combine)
        .allowsHitTesting(false)
    }
}

/// 空の画像スロットで、次に行える操作とドロップ先を説明する。
struct CanvasEmptyState: View {
    let title: String
    let message: String
    var systemImage = "photo.badge.plus"
    /// 空状態から直接たどれる操作（single モードの同梱見本など）。nil なら表示のみ。
    var action: (title: String, perform: () -> Void)?

    var body: some View {
        VStack(spacing: 12) {
            VStack(spacing: 12) {
                Image(systemName: systemImage)
                    .font(.system(size: 34, weight: .light))
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
                Text(title)
                    .font(.headline)
                Text(message)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .accessibilityElement(children: .combine)
            .allowsHitTesting(false)
            if let action {
                Button(action.title, action: action.perform)
                    .buttonStyle(.link)
                    .accessibilityIdentifier("canvas-empty-state-action")
            }
        }
        .multilineTextAlignment(.center)
        .frame(maxWidth: 280)
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

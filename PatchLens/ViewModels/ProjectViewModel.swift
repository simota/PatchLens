import SwiftUI
import Combine
import CoreGraphics

enum EditorMode {
    case single
    case beforeAfter
    /// variants モード: variantAssets を N パネル横並びで表示する（docs/spec/16）。
    case variants
}

enum CanvasTool: CaseIterable {
    case select
    case pin
    case rectangle
    case arrow
    case text
    case freehand
    case zoomInset
    case move
    case constraint
    case relation
    case pan
    case redaction
    /// 画像をまたぐ「基準→対象」の対応を2段階で作成するツール（docs/spec/17）。
    case correspondence

    /// 表示名とショートカットキーを1つの switch にまとめる。2つの switch に分かれていると、
    /// 新規ケース追加時に片方だけ更新して表記/ショートカットの対応がずれ得るため。
    private var metadata: (displayName: String, shortcutKey: Character?) {
        switch self {
        case .select:         return ("Select", "v")
        case .pin:            return ("Pin", "p")
        case .rectangle:      return ("Rectangle", "r")
        case .arrow:          return ("Arrow", "a")
        case .text:           return ("Text", "t")
        case .freehand:       return ("Freehand", "f")
        case .zoomInset:      return ("Zoom Inset", "z")
        case .move:           return ("Move", "m")
        case .constraint:     return ("Constraint (Do Not Change)", "c")
        case .relation:       return ("Relation", "l")
        case .pan:            return ("Pan", "h")
        case .redaction:      return ("Redaction", "d")
        case .correspondence: return ("Correspondence", "x")
        }
    }

    /// ツールバーのツールチップ / アクセシビリティに表示する人間可読名。
    var displayName: String { metadata.displayName }

    /// ツールバーの単一キー・ショートカット（no modifier）。UX-1: フォーカスがテキスト入力に
    /// ないときだけ、macOS の標準挙動（フォーカス中のフィールドがキー入力を優先取得する）に従って
    /// ツール切替のショートカットとして働く。nil のツールにはショートカットを割り当てない。
    var keyboardShortcutKey: Character? { metadata.shortcutKey }

    /// ToolbarView のアクセシビリティ識別子サフィックス（例: `.zoomInset` -> "zoom-inset"）。
    /// ケース名から機械的に導出せず明示 switch にすることで、識別子が UI テストと合意した
    /// kebab-case のまま保たれる（Utilities/UITestSupport.swift の起動契約と対をなす規約）。
    var accessibilityIdentifierSuffix: String {
        switch self {
        case .select:         return "select"
        case .pin:            return "pin"
        case .rectangle:      return "rectangle"
        case .arrow:          return "arrow"
        case .text:           return "text"
        case .freehand:       return "freehand"
        case .zoomInset:      return "zoom-inset"
        case .move:           return "move"
        case .constraint:     return "constraint"
        case .relation:       return "relation"
        case .pan:            return "pan"
        case .redaction:      return "redaction"
        case .correspondence: return "correspondence"
        }
    }

    /// このツールが `mode` で使用可能か。arrow/text/freehand は target rect
    /// （single モードのパネル）にしか描画・ヒットテストされない（AnnotatedCanvasView+Gestures.swift
    /// の `rectRole != .target` ガード、+VariantsMode.swift の variantPanelGesture に該当ケースが
    /// 無いこと）ため、beforeAfter/variants では選べても何も作成できず操作が死んでしまう。
    /// redaction（マスク）は全モードで使える。before/after・variants では描いたパネルの画像だけに
    /// 適用する（`Redaction.imageRef`, docs/spec/07）。
    /// ここを唯一の判定源にし、ツールバーの活性制御とモード切替時のフォールバック
    /// （ProjectViewModel+Canvas.swift の `setEditorMode`）の両方から参照する。
    func isAvailable(in mode: EditorMode) -> Bool {
        switch self {
        case .arrow, .text, .freehand:
            return mode == .single
        default:
            return true
        }
    }
}

/// キャンバスの表示状態（zoom / pan）。注釈座標は常に画像座標で保持し、ここでは表示のみ扱う。
struct CanvasState: Equatable {
    var zoom: CGFloat = 1.0
    var panOffset: CGSize = .zero
    var tool: CanvasTool = .select

    /// ユーザー操作で指定できるズーム倍率の下限・上限。`fit`（1.0）を基準とした相対倍率。
    /// 下限を割ると画像が小さすぎ、上限を超えるとピクセル拡大しすぎ／メモリ負荷になるため両端を固定する。
    static let minZoom: CGFloat = 0.25
    static let maxZoom: CGFloat = 8.0
    /// Zoom In / Out 1 ステップの倍率（ボタン・キーボード・1 ノッチのスクロール相当）。
    static let zoomStep: CGFloat = 1.25
}

/// アプリ全体の編集対象を保持する単一ドキュメント ViewModel。
///
/// 機能ごとの操作は責務分離のため Swift extension で分割している。
/// 本体には共通インフラ（@Published state, init, Undo/Redo, security-scoped file access,
/// ID 採番）のみを置く。
///
/// 機能別 extension（同一クラスのファイル分割）:
/// - `+ProjectIO`     新規/開く/保存/Export
/// - `+Images`        画像読込み/キャッシュ取得
/// - `+Variants`      variants モード（docs/spec/16）
/// - `+Annotations`   注釈の追加/削除/移動/ヒットテスト
/// - `+Diff`          差分検出と候補の昇格
/// - `+ZoomInsets`    Zoom Inset
/// - `+Relations`     2 注釈間の Relation（docs/spec/07）
/// - `+Move`          Move 注釈（docs/spec/07）
/// - `+Canvas`        zoom/pan/ツール切替
/// - `+Conformance`   Conformance Pass / 収束ループ
/// - `+Metadata`      Project 全体のメタ情報
/// - `+Directives`    Design Direction（docs/spec/14）
/// - `+Correspondences` 画像跨ぎ Correspondence（docs/spec/17）
/// - `+Redactions`    ぼかしマスク（docs/spec/07）
/// - `+BatchEdit`     複数選択の一括編集・複製・並び替え（docs/spec/04）
@MainActor
final class ProjectViewModel: ObservableObject {
    /// アプリ全体で共有する単一インスタンス。SwiftUI シーンのウィンドウ・フォールバック
    /// ウィンドウ・File メニュー（保存/開く）がすべてこの 1 つを参照することで、
    /// 「保存/開くが見えているウィンドウに反映されない」二重 VM 問題を防ぐ。
    /// MVP は単一ドキュメント前提（複数ドキュメントは NSDocument 化で将来対応）。
    static let shared = ProjectViewModel(recoveryStore: RecoveryStore.applicationDefault())

    @Published var project: ProjectDocument
    @Published var selectedAnnotationIDs: Set<Annotation.ID> = []
    @Published var selectedAnnotationID: Annotation.ID? {
        didSet {
            // 読み取り結果の説明は、その時に選んでいた変更についてのもの。別の変更へ持ち越さない。
            if selectedAnnotationID != oldValue {
                visibleTextMessage = nil
            }
            if selectedAnnotationID != nil {
                selectedCorrespondenceID = nil
                selectedRedactionID = nil
            }
            // selectedAnnotationID と selectedAnnotationIDs を同調させる
            if let id = selectedAnnotationID {
                if !selectedAnnotationIDs.contains(id) {
                    selectedAnnotationIDs = [id]
                }
            } else if !selectedAnnotationIDs.isEmpty {
                selectedAnnotationIDs = []
            }
        }
    }
    /// アクティブなスナップガイドライン一覧
    @Published var activeSnapGuides: [SnapGuide] = []
    /// 範囲選択（ラバーバンド / Marquee selection）のビュー矩形
    @Published var marqueeRect: CGRect?
    /// 新規矩形確定後、Context Dock の instruction editor へ一度だけフォーカスを渡す要求。
    @Published var requestedInstructionFocusID: Annotation.ID?
    /// 選択中の Redaction ID（M プレフィックス）。Inspector の radius 編集に使う。
    @Published var selectedRedactionID: String? {
        didSet {
            if selectedRedactionID != nil {
                selectedAnnotationID = nil
                selectedCorrespondenceID = nil
            }
        }
    }
    /// UX-4: 直近で削除した注釈の表示ラベル（"A3" 等）。キャンバスの delete キーと Inspector の
    /// ゴミ箱ボタン、どちらの削除経路でも deleteAnnotation が更新する。View 側（EditorView）が
    /// onChange で拾って一時トーストを表示し、表示側の責務でタイマー経過後に nil へ戻す。
    @Published var lastDeletedAnnotationLabel: String?
    /// 直近の Export で人間向け副産物（human_summary.md / human_annotated.png）だけが失敗した
    /// ときの警告メッセージ。spec/18 の方針どおり LLM 向け Export 自体は成功しているため、
    /// ブロッキング alert ではなく EditorView の一時トーストで通知する（ToolbarView.exportPackage）。
    @Published var lastExportWarningMessage: String?
    /// Edit > Find in Changes（⇧⌘F）で Changes 一覧の検索欄へフォーカスを移す要求。値の変化だけに意味がある。
    @Published var changeSearchFocusRequest = 0
    /// 画面上の文字を読み取り中の注釈（Inspector の進行表示・二重実行の防止）。
    @Published var readingVisibleTextIDs: Set<Annotation.ID> = []
    /// 直近の読み取りで文字が見つからなかった等の説明。成功のみなら nil。
    @Published var visibleTextMessage: String?
    /// File > Export…（⇧⌘E）と Export Again（⌥⌘E）の要求。値の変化だけに意味があり、
    /// 実行・進行状態・エラー表示は Export ボタンと同じ ToolbarView が受け持つ（二重実装しない）。
    @Published var exportPanelRequest = 0
    @Published var exportAgainRequest = 0
    /// Verify パネルの表示状態。Toolbar の Actions メニューと Route Bar の Verify 段の両方から開くため VM に置く。
    @Published var isVerifyPanelPresented = false
    /// Visual Preflight の表示状態。Toolbar の Preview と、見本を開いた直後の自動表示の両方から開くため VM に置く。
    @Published var isPreflightPresented = false
    /// 直近の Export の手渡しシート（契約の一文と依頼文）。nil で非表示。ToolbarView.exportPackage が立てる。
    @Published var exportHandoff: ExportHandoff?
    /// 直近に Export した時点のドキュメント世代とラウンド。永続化しない。
    /// Route Bar はこれが現在の世代・ラウンドと一致するときだけ Verify 段を current にする
    /// （書き出す前に検収を促さない。Follow-up Round で round が進むと自然に外れる）。
    @Published var lastExportMarker: (generation: Int, round: Int)?
    /// 直近の Export 時点の表示ラベル（内部 ID → A1..An）。Check Agent Report が、書き出し後の並べ替え・削除で
    /// エージェントの受け取った番号と現在の番号が食い違っていないかを確かめるために使う。永続化しない。
    var lastExportLabelSnapshot: (generation: Int, labels: [Annotation.ID: String])?
    /// Check Agent Report シートの表示状態。Toolbar の Actions メニューから開く。
    @Published var isAgentReportPresented = false
    /// Check Agent Report に貼った報告文。シートを閉じても同じプロジェクトの間は保持する（永続化しない）。
    @Published var agentReportDraft: (projectID: UUID, text: String)?
    /// relation ツールで 1 つ目に選んだ注釈（from 側）。2 つ目をタップすると Relation を確定し nil に戻す。
    @Published var pendingRelationFromID: Annotation.ID?
    /// 次に作成する Relation の kind。ツールバーで作成前に選べ、updateRelationKind で last-used を保持する（R-4）。
    /// プロジェクト跨ぎでリセットしない UI 既定値（newProject/openProject では触らない）。
    @Published var nextRelationKind: RelationKind = .align
    /// correspondence ツールの1段階目で確定したエンドポイント（基準側）。
    /// 2段階目（対象側ドラッグ）が完了すると nil に戻る。
    @Published var pendingCorrespondenceReference: CorrespondenceEndpoint?
    /// 選択中の Correspondence ID（C プレフィックス）。Inspector の編集に使う。
    @Published var selectedCorrespondenceID: String? {
        // Context Dock は 1 対象を編集する。nil の代入は連鎖させず、3 種の選択を相互排他にする。
        didSet {
            if selectedCorrespondenceID != nil {
                selectedAnnotationID = nil
                selectedRedactionID = nil
            }
        }
    }
    @Published var editorMode: EditorMode
    @Published var canvasState: CanvasState
    /// 現在のプロジェクトの保存先（開いた／保存した `.patchlens` パッケージ URL）。
    /// nil は未保存（Save は保存先を尋ねる）。非 nil なら ⌘S で上書き保存できる。
    @Published private(set) var currentFileURL: URL?
    /// security-scoped アクセス中の URL。App Sandbox 下で、開いたパッケージ内の
    /// `images/` を読むためにアクセス権を保持し続ける（解放は次のファイル設定時）。
    private var accessedSecurityScopedURL: URL?
    /// 差分検出パラメータ。Inspector のスライダーで調整され、検出再実行に使う。永続化はしない。
    @Published var diffOptions: DiffOptions = .default
    /// 差分検出の実行中フラグ。Toolbar と Inspector の両方に Detect ボタンがあるため、
    /// View ローカルの @State にすると相互に無効化できず並行実行できてしまう（結果の二重登録）。
    @Published var isDetectingDiffs = false
    /// 直近の Detect Diffs 失敗メッセージ。Toolbar と Inspector の両方に Detect ボタンがあり、
    /// View ローカルの @State だと同じ失敗が呼び出し元によって別々の alert 状態に分かれてしまう
    /// ため、isDetectingDiffs と同様に VM 側で一本化する。
    @Published var diffErrorMessage: String?
    /// 差分候補の統合対象として選択中の ID（docs/spec/08 Merge）。永続化・Undo 対象外の一時状態。
    /// 再検出・分割・ドキュメント切替で候補 ID が振り直されるため、使用時に現存する候補だけへ絞り込む。
    @Published var selectedDiffGroupIDs: Set<DiffGroup.ID> = []
    /// 直近の統合・分割の結果説明（例: 分割できなかった理由）。Results 欄に表示する一時状態。
    @Published var diffOperationMessage: String?

    /// ドキュメント世代。newProject / openProject のたびに進む。
    /// 長い await を挟む非同期処理（差分検出・採点・画像取り込み）は開始時の世代を捕捉し、
    /// 完了時に一致しなければ結果を捨てる（別ドキュメントへの書き戻し汚染を防ぐ）。
    private(set) var documentGeneration = 0
    /// 同じパス・寸法の画像を再取り込みしても、画素内容は変わり得る。
    /// 非同期処理が古い CGImage の結果を適用しないための、非永続の入力世代。
    private(set) var imageImportGeneration = 0

    /// 直近に保存／読み込みした時点のドキュメント。未保存変更の検出（⌘N・Open 前の確認）に使う。
    var persistedSnapshot: ProjectDocument

    /// 保存もエクスポートもされていない編集があるか。
    var hasUnsavedChanges: Bool { project != persistedSnapshot }

    /// Undo/Redo が可能か（Edit メニューの活性制御に使う）。
    @Published private(set) var canUndo = false
    @Published private(set) var canRedo = false
    /// ドキュメント編集（project）のスナップショット履歴。zoom/pan（canvasState）や
    /// ファイル操作（open/save）・画像取り込みは対象外（後者2つは reset / suppress で除外）。
    let history: UndoHistory<ProjectDocument>
    /// project の変更を coalesce して履歴へ取り込むための購読。1 ジェスチャ = 1 ステップになるよう
    /// 変更が落ち着いてから commit する（中間フレームはまとめられる）。
    private var historyCancellable: AnyCancellable?

    /// 画像キャッシュ。キーは role.rawValue（single/beforeAfter モード）または
    /// asset.id（variants モード）。各 extension（Images/Diff/Variants/Conformance）から参照する。
    var imageCache: [String: CGImage]
    let imageImportService: ImageImportService
    /// クリップボードから貼り付けた画像の書き出し先（docs/spec/22、+Paste.swift）。
    let pastedImageStore: PastedImageStore
    let projectStore: ProjectStore
    /// 機能フラグ。Conformance Pass は `conformancePass` が ON のときのみ動作する。
    let featureFlags: FeatureFlags
    /// Conformance Pass の検証画像 CGImage（imageCache とは別管理。role を持たないため）。
    var verifyImageCache: CGImage?
    /// Export Preview の instructions.md（+ human_summary.md）テキストキャッシュ。
    /// `project` が前回と同一（Equatable）なら再レンダリングしない（+ExportPreview.swift）。
    var exportPreviewMarkdownCache: (project: ProjectDocument, text: String)?
    /// LLM Readability 診断の直近結果。`project`（Equatable）が前回と同一なら再評価しない
    /// （+Diagnostics.swift）。1 回の再描画で HUD・Toolbar・Changes 一覧などが何度も参照するため。
    var liveDiagnosticsCache: (project: ProjectDocument, diagnostics: [ReadabilityDiagnostics.Diagnostic])?

    /// variants モードでユーザーが操作中のパネルの variantKey。注釈作成時の対象パネルを示す。
    @Published var activeVariantKey: String?

    /// 未保存作業の自動退避先（docs/spec/21）。nil なら退避しない（テスト・UI テストの既定）。
    let recoveryStore: RecoveryStore?
    /// 前回のセッションが残し、まだ復元か破棄かを決めていない退避データ。
    /// 決定までは自動退避を止め、前回の作業を今回の編集で上書きしない（+Recovery.swift）。
    @Published var pendingRecovery: RecoveryStore.Info?
    /// 退避から復元したドキュメントの元の保存先。復元したドキュメントは未保存（Untitled）として開き、
    /// 元ファイルへ黙って上書きしない。Save As の初期ファイル名・フォルダにだけ使う。
    @Published var recoveredOriginalPath: String?
    private var recoveryCancellable: AnyCancellable?

    init(project: ProjectDocument = .empty(), featureFlags: FeatureFlags = FeatureFlags(),
         recoveryStore: RecoveryStore? = nil,
         pastedImageStore: PastedImageStore = .applicationDefault()) {
        self.project = project
        self.selectedAnnotationID = nil
        self.pendingRelationFromID = nil
        self.editorMode = {
            switch project.mode {
            case .beforeAfter: return .beforeAfter
            case .variants: return .variants
            default: return .single
            }
        }()
        self.canvasState = CanvasState()
        self.imageCache = [:]
        self.imageImportService = ImageImportService()
        self.pastedImageStore = pastedImageStore
        self.projectStore = ProjectStore()
        self.featureFlags = featureFlags
        self.verifyImageCache = nil
        self.persistedSnapshot = project
        self.history = UndoHistory(initial: project)
        self.recoveryStore = recoveryStore
        self.pendingRecovery = recoveryStore?.pendingInfo()
        // project が変わるたび、変化が落ち着いてから（350ms）履歴へ取り込む。ドラッグ中の連続変更は
        // まとめられ「1 ジェスチャ = 1 Undo ステップ」になる。zoom/pan は canvasState なので対象外。
        historyCancellable = $project
            .dropFirst()
            .debounce(for: .milliseconds(350), scheduler: RunLoop.main)
            .sink { [weak self] _ in self?.commitUndoCheckpoint() }
        // 未保存変更の自動退避。編集が 2 秒落ち着くたびに、未保存なら退避し、保存済みなら退避を消す。
        if recoveryStore != nil {
            recoveryCancellable = $project
                .dropFirst()
                .debounce(for: .seconds(2), scheduler: RunLoop.main)
                .sink { [weak self] _ in self?.updateRecoverySnapshot() }
        }
    }

    // MARK: - Undo / Redo（ドキュメント編集のスナップショット式）

    /// 落ち着いた project を履歴へ取り込む（debounce 購読・テストから呼ばれる）。
    func commitUndoCheckpoint() {
        history.commit(project)
        refreshUndoFlags()
    }

    /// 直前のドキュメント状態へ戻す。現在状態は redo へ積まれる。
    func undo() {
        // debounce（350ms）待ちの未確定編集があれば先に履歴へ確定する。確定しないと
        // undo が「未確定編集 + 直前ステップ」をまとめて巻き戻し、中間状態へ二度と戻れなくなる。
        commitUndoCheckpoint()
        guard let restored = history.undo(current: project) else { return }
        applyHistoryRestore(restored)
    }

    /// やり直し。
    func redo() {
        commitUndoCheckpoint()
        guard let restored = history.redo(current: project) else { return }
        applyHistoryRestore(restored)
    }

    /// undo/redo で復元したドキュメントを適用する。
    private func applyHistoryRestore(_ restored: ProjectDocument) {
        var next = restored
        // 注釈 ID の「削除済み番号を再利用しない」保証は undo を跨いでも維持する。
        // カウンタまで巻き戻すと、undo 後の新規注釈が export 済みの A3 等を別内容で名乗ってしまう。
        next.annotationSeq = max(next.annotationSeq, project.annotationSeq)
        project = next
        // annotationSeq 補正で project が履歴の baseline と乖離すると、次の undo/redo 冒頭の
        // commit が「補正」を編集ステップとして積み、redo スタックを消してしまう。
        // baseline を補正後の状態へ折り込んで同期する（エントリは積まない）。
        history.beginSuppress()
        history.endSuppress(folding: next)
        // 履歴復元で project.images / verifyImageRef が差し替わり得るため、復元前の CGImage を
        // 表示・採点に使い続けないようキャッシュを破棄する（次アクセスで path から再読込される）。
        imageCache.removeAll()
        verifyImageCache = nil
        // 一時状態（選択・pending）は履歴対象外のため、復元後のドキュメントに存在しない対象を
        // 指し続け得る。放置すると relationTap が存在しない from を持つ Relation を生成するなど、
        // ダングリング参照がデータへ昇格してしまう。実在チェックして補正する。
        let annotationIDs = Set(next.annotations.map(\.id))
        selectedAnnotationIDs.formIntersection(annotationIDs)
        if let id = selectedAnnotationID, !annotationIDs.contains(id) {
            selectedAnnotationID = next.annotations.first { selectedAnnotationIDs.contains($0.id) }?.id
        }
        if let id = requestedInstructionFocusID, !annotationIDs.contains(id) { requestedInstructionFocusID = nil }
        switch next.mode {
        case .single: setEditorMode(.single)
        case .beforeAfter: setEditorMode(.beforeAfter)
        case .variants: setEditorMode(.variants)
        }
        if let id = pendingRelationFromID, !annotationIDs.contains(id) { pendingRelationFromID = nil }
        if let id = selectedRedactionID, !next.redactions.contains(where: { $0.id == id }) {
            selectedRedactionID = nil
        }
        if let id = selectedCorrespondenceID, !next.correspondences.contains(where: { $0.id == id }) {
            selectedCorrespondenceID = nil
        }
        if let key = activeVariantKey, !next.images.contains(where: { $0.variant?.key == key }) {
            activeVariantKey = next.images.compactMap { $0.variant?.key }.first
        }
        if let pending = pendingCorrespondenceReference,
           pending.imageRef.kind == .variant,
           !next.images.contains(where: { $0.variant?.key == pending.imageRef.value }) {
            pendingCorrespondenceReference = nil
        }
        refreshUndoFlags()
    }

    /// Undo フラグを履歴状態から再計算する。各 extension の newProject/openProject/
    /// applyImageImport からも呼ぶため internal。
    func refreshUndoFlags() {
        canUndo = history.canUndo
        canRedo = history.canRedo
    }

    /// 読み込み済み画像の変更を現在状態と全履歴に反映する。読み込みの await はこの外で行い、
    /// 待機中の通常編集を履歴から取りこぼさない。注釈の Undo/Redo が画像取り込みまで
    /// 巻き戻さないよう、画像の更新だけを各スナップショットへ同じ規則で適用する。
    func applyImageImport(_ update: (inout ProjectDocument) -> Void) {
        imageImportGeneration &+= 1
        commitUndoCheckpoint()
        var next = project
        update(&next)
        history.remapAll { state in
            var mapped = state
            update(&mapped)
            return mapped
        }
        project = next
        refreshUndoFlags()
    }

    /// ドキュメント世代を進める。`+ProjectIO` の newProject/openProject から呼ぶ。
    func bumpDocumentGeneration() {
        documentGeneration += 1
        selectedDiffGroupIDs = []
        diffOperationMessage = nil
    }

    // MARK: - File access (security-scoped)

    /// 現在ファイルを設定し、サンドボックスの security-scoped アクセスを引き継ぐ。
    /// 別パッケージへ切り替えるときだけ旧アクセスを解放する。`startAccessing` 時、まだ
    /// アクセスを保持していなければ新 URL のアクセスを開始して保持する。
    ///
    /// 重要: 同一パッケージ（同じパス）へ再設定するとき（⌘S 上書き保存・同一ファイルの再オープン）は
    /// 旧アクセスを **stop しない**。stop すると、NSOpenPanel 由来でない URL では直後の
    /// `startAccessingSecurityScopedResource()` が false を返してアクセスを失い、以後の
    /// 画像読み込み（CGImageSourceCreateWithURL）がサンドボックス下で失敗して空表示になる。
    ///
    /// `+ProjectIO` extension の newProject/openProject/saveProject から呼ぶため internal。
    func setCurrentFile(_ url: URL?, startAccessing: Bool = false) {
        let newStd = url?.standardizedFileURL
        let prevStd = accessedSecurityScopedURL?.standardizedFileURL
        // 別パッケージへ切り替えるときのみ旧アクセスを解放する。
        if newStd != prevStd, let prev = accessedSecurityScopedURL {
            prev.stopAccessingSecurityScopedResource()
            accessedSecurityScopedURL = nil
        }
        currentFileURL = url
        // 既に同一 URL のアクセスを保持しているなら start し直さない（stop していないので有効なまま）。
        if startAccessing, let url, accessedSecurityScopedURL == nil,
           url.startAccessingSecurityScopedResource() {
            accessedSecurityScopedURL = url
        }
    }

    // MARK: - ID Generators
    //
    // 注釈 ID は単調増加カウンタ（`project.annotationSeq`）で採番し、削除済み番号を再利用しない。
    // これにより外部ドキュメント（Issue / PR）が `A3` を参照しても別注釈に振り直されず、ID が
    // プロジェクト寿命を通じて安定する（docs/spec/07・ID 安定性）。カウンタは decode 時に
    // `max(永続値, 既存最大番号)` へ自己修復される。Int.max は最後の有効番号として保持し、
    // その後の作成 API は nil を返す。その他の ID（Z / R / D / C / M）は再利用可能。

    /// 最後の番号も保存・Undo できる。使い切った番号は再利用せず、新規作成だけを停止する。
    var canCreateAnnotation: Bool { project.annotationSeq >= 0 && project.annotationSeq < Int.max }

    var annotationCapacityMessage: String? {
        canCreateAnnotation ? nil : "This project has reached the annotation ID limit. You can still edit existing annotations."
    }

    func nextAnnotationID() -> String? {
        guard canCreateAnnotation else { return nil }
        project.annotationSeq += 1
        return "A\(project.annotationSeq)"
    }

    func nextZoomInsetID() -> String {
        nextReusableID(prefix: "Z", ids: project.zoomInsets.map(\.id))
    }

    func nextRelationID() -> String {
        nextReusableID(prefix: "R", ids: project.relations.map(\.id))
    }

    func nextDirectiveID() -> String {
        nextReusableID(prefix: "D", ids: project.directives.map(\.id))
    }

    func nextCorrespondenceID() -> String {
        nextReusableID(prefix: "C", ids: project.correspondences.map(\.id))
    }

    func nextRedactionID() -> String {
        nextReusableID(prefix: "M", ids: project.redactions.map(\.id))
    }

    /// A 以外は削除済み番号の再利用を許す。外部データが Int.max を使っている場合は
    /// 増分を行わず、存在しない最小の正整数へ退避する。配列件数より多く探す必要はない。
    private func nextReusableID(prefix: Character, ids: [String]) -> String {
        let numbers = Set(ids.compactMap { id -> Int? in
            guard id.first == prefix, let number = Int(id.dropFirst()), number > 0 else { return nil }
            return number
        })
        let maximum = numbers.max() ?? 0
        if maximum < Int.max { return "\(prefix)\(maximum + 1)" }
        var candidate = 1
        while numbers.contains(candidate) { candidate += 1 }
        return "\(prefix)\(candidate)"
    }
}

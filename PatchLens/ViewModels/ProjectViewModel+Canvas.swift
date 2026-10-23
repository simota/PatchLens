import Foundation
import CoreGraphics

// MARK: - Canvas zoom / pan / tool（表示倍率のみ。注釈座標は常に画像座標で不変）
extension ProjectViewModel {
    /// pan ツールのドラッグ差分だけ表示位置（panOffset）を動かす。注釈座標は不変（表示のみ）。
    func panCanvas(by viewTranslation: CGSize) {
        canvasState.panOffset.width += viewTranslation.width
        canvasState.panOffset.height += viewTranslation.height
    }

    /// 倍率を min/max 範囲にクランプする。
    private func clampedZoom(_ value: CGFloat) -> CGFloat {
        min(CanvasState.maxZoom, max(CanvasState.minZoom, value))
    }

    /// ズーム倍率を直接設定する（スライダー・プリセット選択用）。
    func setZoom(_ value: CGFloat) {
        canvasState.zoom = clampedZoom(value)
    }

    /// 現在の倍率に `factor` を掛けてズームする（中心アンカー）。
    /// ボタン・キーボードショートカット・中心ピンチで使う。panOffset は変えないため、
    /// 画像中心を軸に拡大縮小する（makeMapper は effectiveZoom で中央寄せするため中心が固定される）。
    func zoomCanvas(by factor: CGFloat) {
        setZoom(canvasState.zoom * factor)
    }

    /// ズームと表示位置を初期状態（fit, 中央, 1.0 倍）へ戻す（Actual Size / ⌘0）。
    func resetZoom() {
        canvasState.zoom = 1.0
        canvasState.panOffset = .zero
    }

    /// カーソル位置（view 座標）を固定したままズームする（スクロールホイール・カーソル基準ピンチ用）。
    /// makeMapper は画像中心の view 座標を `containerSize/2 + panOffset` に置く（effectiveZoom 非依存）ため、
    /// 倍率を f 倍したときアンカーを不動にするには panOffset を `(1 - f) * (anchor - imageCenter)` だけ動かせばよい。
    func zoomCanvas(by factor: CGFloat, around anchor: CGPoint, containerSize: CGSize) {
        let oldZoom = canvasState.zoom
        let newZoom = clampedZoom(oldZoom * factor)
        guard newZoom != oldZoom else { return }
        let f = newZoom / oldZoom
        let imageCenter = CGPoint(
            x: containerSize.width / 2 + canvasState.panOffset.width,
            y: containerSize.height / 2 + canvasState.panOffset.height
        )
        canvasState.zoom = newZoom
        canvasState.panOffset.width += (1 - f) * (anchor.x - imageCenter.x)
        canvasState.panOffset.height += (1 - f) * (anchor.y - imageCenter.y)
    }

    /// ID を使い切ったプロジェクトでも、既存注釈のリンクや移動先指定は継続できる。
    /// 新規注釈しか作れないツールを無効化し、通常編集には select を使えるようにする。
    func canSelectTool(_ tool: CanvasTool) -> Bool {
        guard tool.isAvailable(in: editorMode) else { return false }
        guard !canCreateAnnotation else { return true }
        switch tool {
        case .pin, .arrow, .text, .freehand, .constraint:
            return false
        case .rectangle:
            return editorMode == .variants && selectedAnnotation?.mode == .variants
        case .move:
            return !project.annotations.isEmpty
        default:
            return true
        }
    }

    /// ツールを切り替える。途中状態（relation / correspondence の 1 点目）を持ち越すと
    /// 異種パネル・異種モードを跨いだ誤結合が生じるため、切替時に必ずクリアする。
    func selectTool(_ tool: CanvasTool) {
        guard canSelectTool(tool), canvasState.tool != tool else { return }
        canvasState.tool = tool
        pendingRelationFromID = nil
        pendingCorrespondenceReference = nil
    }

    /// キャンバスの Esc（取り消し）。選択に加えて relation / correspondence の 1 点目も解除する。
    /// 1 点目が残ると、Esc 後の次のクリックが取り消したはずの操作を完成させてしまう。
    func cancelCanvasInteraction() {
        selectedAnnotationID = nil
        selectedAnnotationIDs.removeAll()
        selectedRedactionID = nil
        pendingRelationFromID = nil
        pendingCorrespondenceReference = nil
        activeSnapGuides.removeAll()
        marqueeRect = nil
    }

    /// editorMode を切り替える唯一の経路。`+Images` / `+Variants` / `+ProjectIO` の editorMode
    /// 代入はすべてここを経由し、切替先で現在ツールが使用不可（`canSelectTool`）なら
    /// `.select` へ自動フォールバックする。例えば single で `arrow` を選んだまま before/after
    /// 画像を取り込むと、arrow は before/after パネルでは何も作成できないため放置すると
    /// 操作不能なツールが選択されたままになる。
    func setEditorMode(_ mode: EditorMode) {
        if editorMode != mode {
            pendingRelationFromID = nil
            pendingCorrespondenceReference = nil
        }
        editorMode = mode
        if !canSelectTool(canvasState.tool) {
            selectTool(.select)
        }
    }

    /// 指定ツールが「既存オブジェクトを掴んでドラッグ移動／クリック選択」する操作を許すか。
    /// これにより移動（select）ツール以外でもオブジェクトを直接掴めるようにする。
    /// 専用のドラッグ挙動を持つツールは対象外:
    /// - `.relation`: タップで 2 注釈間の関係を構築
    /// - `.pan`: ドラッグで表示位置を移動
    /// - `.move`: ドラッグで move 注釈の移動先を指定（既存注釈から引く）
    func toolAllowsObjectGrab(_ tool: CanvasTool) -> Bool {
        switch tool {
        case .relation, .pan, .move, .redaction, .correspondence, .freehand:
            return false
        default:
            return true
        }
    }

    /// `toolAllowsObjectGrab` が false のツール（freehand/move/correspondence/pan）は
    /// ドラッグ開始時に既存オブジェクトを掴まないため、タップだけでは無反応になる。
    /// このヘルパーは、そうしたツールでのタップ位置に既存の注釈またはマスクがあれば
    /// select ツールへ自動切替してそれを選択し、以降ドラッグで移動できるようにする。
    /// 注釈を優先してヒットテストし、当たらなければ（`rectRole == .target` の場合のみ）
    /// マスクを試す（マスクは single/target パネルでのみ描画されるため他ロールでは無視する）。
    /// ヒットなしなら状態を一切変更せず false を返す。
    @discardableResult
    func adoptSelectToolIfObjectTapped(
        atViewPoint point: CGPoint,
        mapper: CoordinateMapper,
        rectRole: AnnotationRectRole
    ) -> Bool {
        if let id = annotationID(atViewPoint: point, mapper: mapper, rectRole: rectRole) {
            selectTool(.select)
            selectedAnnotationID = id
            selectedRedactionID = nil
            return true
        }
        if rectRole == .target, let redactionID = redactionID(atViewPoint: point, mapper: mapper) {
            selectTool(.select)
            selectedRedactionID = redactionID
            selectedAnnotationID = nil
            return true
        }
        return false
    }
}

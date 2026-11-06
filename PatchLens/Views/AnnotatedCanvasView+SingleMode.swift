import SwiftUI

// MARK: - single モード（既存挙動を維持）
extension AnnotatedCanvasView {
    @ViewBuilder
    func singleCanvas(proxy: GeometryProxy) -> some View {
        let image = viewModel.image(for: .source)
        let imageSize = imageSize(image: image, role: .source)
        let mapper = makeMapper(containerSize: proxy.size, imageSize: imageSize)

        // redaction ドラッグ中のビュー座標プレビュー矩形を算出する。
        let redactionInProgress: CGRect? = {
            // 既存マスクを掴んで移動中（dragRedactionID 非 nil）は新規作成プレビューを出さない。
            guard viewModel.canvasState.tool == .redaction,
                  let start = dragStart, let current = dragCurrent,
                  dragTargetID == nil, dragRedactionID == nil
            else { return nil }
            return CGRect(
                x: min(start.x, current.x), y: min(start.y, current.y),
                width: abs(current.x - start.x), height: abs(current.y - start.y)
            )
        }()

        ZStack(alignment: .topLeading) {
            Color(nsColor: .underPageBackgroundColor)
            ImageLayerView(image: image, mapper: mapper, imageSize: imageSize)
            DiffLayerView(mapper: mapper)
            AnnotationLayerView(mapper: mapper)
            ZoomInsetLayerView(mapper: mapper)
            // ぼかしマスク: 注釈レイヤーの上、関係コネクタ・選択枠の下に重ねる。
            RedactionLayerView(mapper: mapper, inProgressRect: redactionInProgress)
            // 関係コネクタ: 注釈バッジの上・選択枠とドラッグプレビューの下に重ねる（demand R-1）。
            RelationLayerView(mapper: mapper)
            // Correspondence: single モードでは imageRefFilter=nil で全エンドポイントを描く。
            CorrespondenceLayerView(mapper: mapper, imageRefFilter: nil)
            SelectionLayerView(mapper: mapper, imageSize: imageSize)
            SnapGuideLayerView(guides: viewModel.activeSnapGuides)
            if let marquee = viewModel.marqueeRect {
                MarqueeSelectionOverlayView(rect: marquee)
            }
            // オブジェクト（注釈・マスク）を掴んでドラッグ中は作成プレビューを出さない（移動操作のため）。
            if let start = dragStart, let current = dragCurrent,
               dragTargetID == nil, dragRedactionID == nil {
                DragPreviewLayer(tool: viewModel.canvasState.tool, start: start, current: current)
            }
            // freehand のライブ軌跡（点列）プレビュー。半透明＋丸端で「未確定」を示す。
            if viewModel.canvasState.tool == .freehand, freehandPoints.count >= 2,
               dragTargetID == nil, dragRedactionID == nil {
                FreehandPath(points: freehandPoints)
                    .stroke(Color(cgColor: BadgeStyle.color(0x2563EB)).opacity(0.85),
                            style: StrokeStyle(lineWidth: 3, lineCap: .round, lineJoin: .round, dash: [7, 4]))
                    .allowsHitTesting(false)
            }
            // 見本リンクをクリックできるよう、空状態は最前面に置く（文言部分は hit test を通さない）。
            if image == nil {
                CanvasEmptyState(
                    title: "Mark what should change — and what must stay.",
                    message: "Drop or paste (⇧⌘V) a screenshot, or choose Open Image. Press R to mark an area, then choose Change or Do Not Change.",
                    action: ("Open the sample contract", { PatchLensFileCommands.openSampleContract(viewModel) })
                )
            }
        }
        .frame(width: proxy.size.width, height: proxy.size.height)
        // ズーム拡大時に画像・注釈がキャンバス枠外（ツールバー/サイドバー）へはみ出さないよう
        // フレームでクリップする（beforeAfter/variants パネルと同じ挙動に揃える）。
        .clipped()
        .contentShape(Rectangle())
        .canvasZoom { factor, anchor in
            viewModel.zoomCanvas(by: factor, around: anchor, containerSize: proxy.size)
        }
        .focusable()
        .focused($isCanvasFocused)
        .gesture(canvasGesture(mapper: mapper, hasImage: image != nil,
                               imageRef: viewModel.imageRef(forRole: .source)))
        .onKeyPress(keys: [.return, .space, .escape]) { keyPress in
            if keyPress.key == .escape {
                return handleCanvasEscape()
            }
            guard image != nil, viewModel.canvasState.tool == .rectangle else { return .ignored }
            let width = min(imageSize.width * 0.25, 240)
            let height = min(imageSize.height * 0.18, 160)
            let imageRect = RectValue(
                x: max(0, (imageSize.width - width) / 2),
                y: max(0, (imageSize.height - height) / 2),
                width: max(24, width),
                height: max(24, height)
            )
            handleAnnotationCreation(viewModel.addRectangleAnnotation(viewRect: mapper.imageToView(imageRect), mapper: mapper))
            return .handled
        }
        .onDeleteCommand(perform: deleteSelectedAnnotation)
        // 矢印キーで選択注釈を 1px（Shift で 10px）動かす。ドラッグできない利用者の代替手段（WCAG 2.1.1）。
        // サイズは Inspector の Target Rect 欄で指定する。
        .onMoveCommand { direction in
            let step: CGFloat = NSEvent.modifierFlags.contains(.shift) ? 10 : 1
            let delta: CGSize
            switch direction {
            case .left: delta = CGSize(width: -step, height: 0)
            case .right: delta = CGSize(width: step, height: 0)
            case .up: delta = CGSize(width: 0, height: -step)
            case .down: delta = CGSize(width: 0, height: step)
            @unknown default: return
            }
            viewModel.nudgeSelectedAnnotations(by: delta)
        }
        .environmentObject(viewModel)
    }
}

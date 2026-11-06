import SwiftUI

// MARK: - beforeAfter モード（BEFORE 左 / AFTER 右の並列パネル, docs/spec/06）
extension AnnotatedCanvasView {
    @ViewBuilder
    func beforeAfterCanvas(proxy: GeometryProxy) -> some View {
        let gutter: CGFloat = 1
        let panelWidth = max(1, (proxy.size.width - gutter) / 2)
        let panelSize = CGSize(width: panelWidth, height: max(1, proxy.size.height - CanvasPanelHeader.height))

        HStack(spacing: gutter) {
            VStack(spacing: 0) {
                CanvasPanelHeader(title: "BEFORE", systemImage: "square.lefthalf.filled")
                panel(role: .before, rectRole: .before, containerSize: panelSize)
            }
            .frame(width: panelWidth)
            VStack(spacing: 0) {
                CanvasPanelHeader(title: "AFTER", systemImage: "square.righthalf.filled")
                panel(role: .after, rectRole: .after, containerSize: panelSize)
            }
            .frame(width: panelWidth)
        }
        .contentShape(Rectangle())
        .focusable()
        .focused($isCanvasFocused)
        .onKeyPress(.escape) { handleCanvasEscape() }
        .onDeleteCommand(perform: deleteSelectedAnnotation)
        .environmentObject(viewModel)
    }

    /// before / after 片側パネル。自身の画像実ピクセルから独立した `CoordinateMapper` を作る。
    /// 注釈は画像に焼き込まず、構造化データ（before/afterRect）からオーバーレイ描画する。
    @ViewBuilder
    private func panel(
        role: ImageAsset.Role,
        rectRole: AnnotationRectRole,
        containerSize: CGSize
    ) -> some View {
        let image = viewModel.image(for: role)
        let imageSize = imageSize(image: image, role: role)
        let mapper = makeMapper(containerSize: containerSize, imageSize: imageSize)
        let ref = viewModel.imageRef(forRole: role)
        // マスクはこのパネルの画像だけに適用する（docs/spec/07）。作成中プレビューはドラッグ中のパネルにだけ出す。
        let maskPanel = viewModel.maskImageRef(for: rectRole)
        let redactionInProgress: CGRect? = {
            guard viewModel.canvasState.tool == .redaction, dragRectRole == rectRole,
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
            DiffLayerView(mapper: mapper, rectRole: rectRole)
            AnnotationLayerView(mapper: mapper, rectRole: rectRole)
            // ZoomInset マーカー: このパネルの役割の cropRect（before/afterCropRect）を描く。
            // これが無いと zoomInset 作成直後にプレビューだけ出て成果が見えなくなる。
            ZoomInsetLayerView(mapper: mapper, rectRole: rectRole)
            // ぼかしマスク: このパネルの画像に向けたマスク（と全画像向けのマスク）を描く。
            RedactionLayerView(mapper: mapper, inProgressRect: redactionInProgress, panel: maskPanel)
            // Relation コネクタ: このパネルに矩形を持つ注釈同士の関係を描く。
            RelationLayerView(mapper: mapper, rectRole: rectRole)
            // beforeAfter パネルでは role に対応する ImageRef のエンドポイントのみ描く。
            CorrespondenceLayerView(mapper: mapper, imageRefFilter: ref)
            // 選択枠: このパネルの役割 rect を強調する（single と同じ操作感）。
            SelectionLayerView(mapper: mapper, rectRole: rectRole, imageSize: imageSize)
            // 選択矩形とスナップ線は、このジェスチャが発生したパネルの座標で描く。
            if dragRectRole == rectRole {
                SnapGuideLayerView(guides: viewModel.activeSnapGuides)
                if let marquee = viewModel.marqueeRect {
                    MarqueeSelectionOverlayView(rect: marquee)
                }
            }
            // ドラッグ中の作成プレビュー。ドラッグが発生したパネル（dragRectRole 一致）かつ、
            // このパネルで実際に作成できるツールに限って出す
            // （arrow/text/freehand 等は target 専用のため、プレビューだけ出ると誤解を招く）。
            if let start = dragStart, let current = dragCurrent,
               dragTargetID == nil, dragRedactionID == nil,
               dragRectRole == rectRole,
               toolCreatesInBeforeAfterPanel(viewModel.canvasState.tool) {
                DragPreviewLayer(tool: viewModel.canvasState.tool, start: start, current: current)
            }
            // 見本リンクをクリックできるよう、空状態は最前面に置く（single と同じ。文言部分は hit test を通さない）。
            if image == nil {
                if role == .before {
                    CanvasEmptyState(
                        title: "Show what changed — and what must stay.",
                        message: "Add a before and after screenshot, run Detect Diffs, then turn each diff you keep into a Change or a Do Not Change.",
                        action: ("Open the before/after sample", { PatchLensFileCommands.openSampleContract(viewModel, .beforeAfter) })
                    )
                } else {
                    CanvasEmptyState(
                        title: "Add an After image",
                        message: "Choose the matching slot in Images, or use Open Image to load a pair."
                    )
                }
            }
        }
        .frame(width: containerSize.width, height: containerSize.height)
        .clipped()
        .canvasZoom { factor, anchor in
            viewModel.zoomCanvas(by: factor, around: anchor, containerSize: containerSize)
        }
        .gesture(canvasGesture(mapper: mapper, hasImage: image != nil, imageRef: ref, rectRole: rectRole))
        .accessibilityElement(children: .contain)
        .accessibilityLabel(role == .before ? "Before image canvas" : "After image canvas")
    }

    /// beforeAfter パネルで実際にオブジェクトを作成できるツール（+Gestures のガードと対応）。
    private func toolCreatesInBeforeAfterPanel(_ tool: CanvasTool) -> Bool {
        switch tool {
        case .pin, .rectangle, .constraint, .zoomInset, .move, .correspondence: return true
        default: return false
        }
    }
}

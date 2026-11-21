import SwiftUI

// MARK: - variants モード（N パネル横並び, docs/spec/16）
extension AnnotatedCanvasView {
    /// variants モード: variantAssets 順に N パネル横並び表示。
    /// 各パネルは自分の画像サイズ基準で独立した CoordinateMapper を持つ（座標系絶対分離）。
    @ViewBuilder
    func variantsCanvas(proxy: GeometryProxy) -> some View {
        let assets = viewModel.variantAssets
        if assets.isEmpty {
            // パネル未設定: ドロップ誘導プレースホルダを表示する。
            ZStack {
                Color(nsColor: .underPageBackgroundColor)
                CanvasEmptyState(
                    title: "One ID across every panel — and what must stay.",
                    message: "Drop or paste (⇧⌘V) each version's screenshot here, or choose Add Panel. An annotation keeps one ID across panels; mark the areas that must stay as Do Not Change.",
                    systemImage: "square.on.square.dashed",
                    action: ("Open the variants sample", { PatchLensFileCommands.openSampleContract(viewModel, .variants) })
                )
            }
            .contentShape(Rectangle())
            .focusable()
            .focused($isCanvasFocused)
            .onKeyPress(.escape) { handleCanvasEscape() }
            .onDeleteCommand(perform: deleteSelectedAnnotation)
            .environmentObject(viewModel)
        } else {
            let count = max(1, assets.count)
            let gutter: CGFloat = 1
            // パネル数に応じて幅を均等分割する。パネルが多い場合は横スクロール可能にする。
            let panelWidth = max(220, (proxy.size.width - gutter * CGFloat(count - 1)) / CGFloat(count))
            let panelSize = CGSize(width: panelWidth, height: max(1, proxy.size.height - CanvasPanelHeader.height))

            ScrollView(.horizontal, showsIndicators: true) {
                HStack(spacing: gutter) {
                    ForEach(assets) { asset in
                        if let key = asset.variant?.key {
                            VStack(spacing: 0) {
                                variantPanelHeader(
                                    label: asset.variant?.label ?? key,
                                    isActive: viewModel.activeVariantKey == key
                                )
                                variantPanel(asset: asset, variantKey: key, containerSize: panelSize)
                            }
                            .frame(width: panelWidth)
                        }
                    }
                }
                .frame(minWidth: proxy.size.width)
            }
            .focusable()
            .focused($isCanvasFocused)
            .onKeyPress(.escape) { handleCanvasEscape() }
            .onDeleteCommand(perform: deleteSelectedAnnotation)
            .environmentObject(viewModel)
        }
    }

    /// variants モードの 1 パネル。画像 + その variant の rect を持つ注釈レイヤを重ねる。
    /// パネルをタップすると activeVariantKey が切り替わり、矩形描画がそのパネルに紐づく。
    @ViewBuilder
    private func variantPanel(asset: ImageAsset, variantKey: String, containerSize: CGSize) -> some View {
        let cgImage = viewModel.image(forVariantKey: variantKey)
        // この variant 画像サイズ専用の CoordinateMapper（他パネルと独立）。
        let imageSize: CGSize = {
            if let img = cgImage { return CGSize(width: img.width, height: img.height) }
            return CGSize(width: max(1, asset.width), height: max(1, asset.height))
        }()
        let mapper = makeMapper(containerSize: containerSize, imageSize: imageSize)
        let isActive = viewModel.activeVariantKey == variantKey
        let rectRole = AnnotationRectRole.variant(key: variantKey)

        let variantRef = ImageRef(kind: .variant, value: variantKey)
        // マスクの作成中プレビュー（ドラッグ中のアクティブパネルだけ。既存マスクの移動中は出さない）。
        let redactionInProgress: CGRect? = {
            guard isActive, viewModel.canvasState.tool == .redaction,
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
            if cgImage == nil {
                CanvasEmptyState(
                    title: "Add a panel image",
                    message: "Choose Add image in the matching panel in Variant Panels."
                )
            }
            ImageLayerView(image: cgImage, mapper: mapper, imageSize: imageSize)
            AnnotationLayerView(mapper: mapper, rectRole: rectRole)
            // ZoomInset マーカー: この variant の cropRect のみ描く（座標系はパネルごとに独立）。
            ZoomInsetLayerView(mapper: mapper, rectRole: rectRole)
            // ぼかしマスク: この版の画像に向けたマスク（と全画像向けのマスク）を描く（docs/spec/07）。
            RedactionLayerView(mapper: mapper, inProgressRect: redactionInProgress, panel: variantRef)
            // Relation コネクタ: このパネルに variantRect を持つ注釈同士の関係を描く。
            RelationLayerView(mapper: mapper, rectRole: rectRole)
            // Correspondence: このパネルの variantKey に一致するエンドポイントのみ描く。
            CorrespondenceLayerView(mapper: mapper, imageRefFilter: variantRef)
            SelectionLayerView(mapper: mapper, rectRole: rectRole)
            // ドラッグプレビュー: このパネルがアクティブかつドラッグ中のとき表示する。
            if isActive, let start = dragStart, let current = dragCurrent, dragTargetID == nil, dragRedactionID == nil {
                DragPreviewLayer(tool: viewModel.canvasState.tool, start: start, current: current)
            }
            // アクティブパネルの強調枠。
            if isActive {
                Rectangle()
                    .stroke(Color.accentColor, lineWidth: 2)
                    .allowsHitTesting(false)
            }
        }
        .frame(width: containerSize.width, height: containerSize.height)
        .clipped()
        .canvasZoom { factor, anchor in
            viewModel.zoomCanvas(by: factor, around: anchor, containerSize: containerSize)
        }
        // 横 ScrollView 内のため、パネルのドラッグ（選択・移動・矩形作成）を ScrollView の
        // スクロールジェスチャより優先させる。.gesture だと ScrollView に奪われ select/move が効かない。
        .highPriorityGesture(variantPanelGesture(variantKey: variantKey, mapper: mapper, hasImage: cgImage != nil))
        // before/after のパネルと同じく、どの版のキャンバスかを読み上げで区別できるようにする。
        .accessibilityElement(children: .contain)
        .accessibilityLabel("\(asset.variant?.label ?? variantKey) panel canvas")
    }

    /// パネル名と Active の文字を併記し、色に依存せず操作対象を識別する。
    private func variantPanelHeader(label: String, isActive: Bool) -> some View {
        CanvasPanelHeader(title: label, systemImage: "square.on.square", isActive: isActive)
    }

    /// variants パネルのジェスチャ。
    /// - タップ/ドラッグ開始で activeVariantKey を切り替える。
    /// - `.rectangle`/`.constraint` ツール: ドラッグで variantRect を新規作成。
    ///   選択中注釈が variants 注釈なら同一 ID に追加（他パネルへのリンク）。
    ///   選択なし / single 注釈選択中は新規 variants 注釈を作成する。
    /// - `.select` ツール: ヒットした variantRect を選択。
    private func variantPanelGesture(variantKey: String, mapper: CoordinateMapper, hasImage: Bool) -> some Gesture {
        // マスクはこの版の画像だけに適用する（docs/spec/07）。
        let maskPanel = viewModel.maskImageRef(for: .variant(key: variantKey))
        return DragGesture(minimumDistance: 0)
            .onChanged { value in
                // パネルをアクティブにする。
                viewModel.activeVariantKey = variantKey

                if dragStart == nil {
                    dragStart = value.startLocation
                    // 既存 variantRect への掴み移動を検出する。
                    if viewModel.toolAllowsObjectGrab(viewModel.canvasState.tool) {
                        dragTargetID = viewModel.variantAnnotationID(
                            atViewPoint: value.startLocation,
                            variantKey: variantKey,
                            mapper: mapper
                        )
                        if let id = dragTargetID {
                            beginAnnotationGrab(id, multiSelect: NSEvent.modifierFlags.contains(.shift))
                            dragStartAnnotationRect = viewModel.project.annotations
                                .first(where: { $0.id == id })
                                .flatMap { viewModel.rect(of: $0, for: .variant(key: variantKey)) }
                        }
                    }
                    // 注釈に当たらなければ、このパネルのマスクを掴む（single / before-after と同じ規則。
                    // マスクツールでは既存マスク上からのドラッグを新規作成ではなく移動にする）。
                    if dragTargetID == nil,
                       viewModel.toolAllowsObjectGrab(viewModel.canvasState.tool) || viewModel.canvasState.tool == .redaction,
                       let rid = viewModel.redactionID(atViewPoint: value.startLocation, mapper: mapper, panel: maskPanel) {
                        dragRedactionID = rid
                        dragStartRedactionRect = viewModel.project.redactions.first(where: { $0.id == rid })?.rect
                        viewModel.selectedRedactionID = rid
                        viewModel.selectedAnnotationID = nil
                        viewModel.selectedAnnotationIDs.removeAll()
                    }
                    lastDragLocation = value.startLocation
                }
                dragCurrent = value.location

                // 掴んだ variantRect のドラッグ移動。single / beforeAfter と同じ経路で、掴んだ時点の
                // 矩形と累積移動量から位置を求める。クリック中の揺れ（タップ判定内）では動かさず、
                // 複数選択中は選択中の注釈のこのパネルの矩形をまとめて動かす。
                // variants パネルはスナップガイドを描画しないため、見えない吸着はさせない。
                if let id = dragTargetID, let original = dragStartAnnotationRect {
                    moveGrabbedAnnotation(
                        id,
                        from: original,
                        viewTranslation: value.translation,
                        mapper: mapper,
                        rectRole: .variant(key: variantKey),
                        enableSnap: false
                    )
                }

                // 掴んだマスクの移動。開始位置からの総変位で動かし、タップの揺れ（3pt 未満）では動かさない。
                if let id = dragRedactionID, let original = dragStartRedactionRect {
                    viewModel.moveGrabbedRedaction(
                        id: id,
                        from: original,
                        viewTranslation: Self.isTapTranslation(value.translation) ? .zero : value.translation,
                        mapper: mapper
                    )
                }

                // pan ツール。
                if viewModel.canvasState.tool == .pan, let last = lastDragLocation {
                    viewModel.panCanvas(by: CGSize(
                        width: value.location.x - last.x,
                        height: value.location.y - last.y
                    ))
                }
                lastDragLocation = value.location
            }
            .onEnded { value in
                defer {
                    dragStart = nil
                    dragTargetID = nil
                    dragStartAnnotationRect = nil
                    dragRedactionID = nil
                    dragStartRedactionRect = nil
                    lastDragLocation = nil
                    dragCurrent = nil
                }
                isCanvasFocused = true
                guard hasImage else { return }

                // 掴み操作（移動）は onChanged で完了済み。
                if dragTargetID != nil {
                    finishAnnotationGrab(isTap: Self.isTapTranslation(value.translation))
                    return
                }
                // マスクも同様。タップなら選択ツールへ切り替えて選択を保つ。
                if let grabbedID = dragRedactionID {
                    if Self.isTapTranslation(value.translation), viewModel.canvasState.tool != .select {
                        viewModel.canvasState.tool = .select
                    }
                    viewModel.selectedRedactionID = grabbedID
                    return
                }

                let start = dragStart ?? value.startLocation
                let isTap = value.translation.width * value.translation.width
                    + value.translation.height * value.translation.height < 9.0

                switch viewModel.canvasState.tool {
                case .select:
                    if isTap {
                        viewModel.selectedAnnotationID = viewModel.variantAnnotationID(
                            atViewPoint: value.location,
                            variantKey: variantKey,
                            mapper: mapper
                        )
                        // 空白のタップではマスクの選択も解除する（マスク上なら onChanged で掴んで選択済み）。
                        if viewModel.selectedAnnotationID == nil {
                            viewModel.selectedRedactionID = nil
                        }
                    }
                case .redaction:
                    // この版の画像だけに適用するマスクを作る。タップは誤作成を防ぎ、注釈上なら選択へ切り替える
                    // （既存マスク上のタップ・ドラッグは onChanged で掴んで処理済み）。
                    if isTap {
                        if let id = viewModel.variantAnnotationID(atViewPoint: value.location, variantKey: variantKey, mapper: mapper) {
                            viewModel.canvasState.tool = .select
                            viewModel.selectedAnnotationID = id
                            viewModel.selectedRedactionID = nil
                        }
                    } else {
                        viewModel.addRedaction(from: start, to: value.location, mapper: mapper, imageRef: maskPanel)
                    }
                case .rectangle:
                    if !isTap {
                        let viewRect = CGRect(
                            x: min(start.x, value.location.x),
                            y: min(start.y, value.location.y),
                            width: abs(value.location.x - start.x),
                            height: abs(value.location.y - start.y)
                        )
                        // 選択中の variants 注釈があれば同一 ID にリンク（他パネルへの紐付け）。
                        // そうでなければ新規注釈を作成する。
                        if let selectedID = viewModel.selectedAnnotationID,
                           let ann = viewModel.project.annotations.first(where: { $0.id == selectedID }),
                           ann.mode == .variants {
                            viewModel.addOrUpdateVariantRect(
                                annotationID: selectedID,
                                variantKey: variantKey,
                                viewRect: viewRect,
                                mapper: mapper
                            )
                        } else {
                            handleAnnotationCreation(viewModel.addVariantRectAnnotation(
                                viewRect: viewRect,
                                variantKey: variantKey,
                                mapper: mapper
                            ))
                        }
                    }
                case .constraint:
                    if !isTap {
                        let viewRect = CGRect(
                            x: min(start.x, value.location.x),
                            y: min(start.y, value.location.y),
                            width: abs(value.location.x - start.x),
                            height: abs(value.location.y - start.y)
                        )
                        // constraint ツールは「変更禁止」注釈を作る（single モードと同じ初期値）。
                        handleAnnotationCreation(viewModel.addVariantRectAnnotation(
                            viewRect: viewRect,
                            variantKey: variantKey,
                            mapper: mapper,
                            isConstraint: true
                        ))
                    }
                case .pin:
                    // pin は画像座標で 32×32px 固定（single の addPinAnnotation と同じ規則）。
                    // ビュー座標 32pt のまま変換するとズーム倍率で注釈サイズが変わってしまう。
                    let center = mapper.viewToImage(CGRect(origin: value.location, size: .zero))
                    handleAnnotationCreation(viewModel.addVariantRectAnnotation(
                        imageRect: RectValue(
                            x: center.x - 16,
                            y: center.y - 16,
                            width: 32,
                            height: 32
                        ),
                        variantKey: variantKey
                    ))
                case .correspondence:
                    // variants パネルの correspondence: ドラッグ矩形を variants の ImageRef で確定。
                    if !isTap {
                        let viewRect = CGRect(
                            x: min(start.x, value.location.x),
                            y: min(start.y, value.location.y),
                            width: abs(value.location.x - start.x),
                            height: abs(value.location.y - start.y)
                        )
                        let ref = ImageRef(kind: .variant, value: variantKey)
                        viewModel.correspondenceDrag(viewRect: viewRect, imageRef: ref, mapper: mapper)
                    }
                case .zoomInset:
                    // この variant の cropRect として格納する（タップは 0×0 になるため無視）。
                    if !isTap {
                        viewModel.addZoomInset(
                            from: start,
                            to: value.location,
                            mapper: mapper,
                            rectRole: .variant(key: variantKey)
                        )
                    }
                case .move:
                    // single / beforeAfter と同じ Move ツール挙動:
                    // 始点が既存注釈上ならその variantRect を移動元として move 化し、
                    // 空白からならこの variant パネル用の新規 move 注釈を作る。
                    if !isTap {
                        // single / beforeAfter と同じく、移動先を持てるのは rect 形状だけ。
                        if let id = viewModel.variantAnnotationID(
                            atViewPoint: start,
                            variantKey: variantKey,
                            mapper: mapper
                        ), viewModel.project.annotations.first(where: { $0.id == id })?.shape == .rect {
                            viewModel.setMoveDestination(
                                toViewPoint: value.location,
                                for: id,
                                mapper: mapper,
                                rectRole: .variant(key: variantKey)
                            )
                        } else {
                            handleAnnotationCreation(viewModel.addMoveAnnotation(
                                from: start,
                                to: value.location,
                                mapper: mapper,
                                rectRole: .variant(key: variantKey)
                            ))
                        }
                    }
                case .relation:
                    // この variant に rect を持つ注釈同士で関係を張る（single と同じ 2 タップ操作）。
                    if isTap {
                        viewModel.relationTap(
                            atViewPoint: value.location,
                            mapper: mapper,
                            rectRole: .variant(key: variantKey)
                        )
                    }
                default:
                    break
                }
            }
    }
}

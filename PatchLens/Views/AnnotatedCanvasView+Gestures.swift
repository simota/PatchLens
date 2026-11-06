import SwiftUI

// MARK: - Canvas gesture (single + beforeAfter shared) + delete command
extension AnnotatedCanvasView {
    /// 選択済みの注釈を掴んだときは複数選択を保ち、Shift だけをトグル操作として扱う。
    /// 通常の選択 API で毎回単一選択へ戻すと、ドラッグ前にグループが失われる。
    func beginAnnotationGrab(_ id: Annotation.ID, multiSelect: Bool) {
        if multiSelect || !viewModel.selectedAnnotationIDs.contains(id) {
            viewModel.selectAnnotation(id, multiSelect: multiSelect)
        } else {
            viewModel.selectedAnnotationID = id
        }
        viewModel.selectedRedactionID = nil
    }

    /// 選択は開始時に確定済み。ここで掴んだ ID を再代入すると Shift による解除を取り消してしまう。
    func finishAnnotationGrab(isTap: Bool) {
        if isTap {
            viewModel.selectTool(.select)
        }
    }

    /// スナップ前の移動先を累積ドラッグから復元し、現在の矩形との差分だけを適用する。
    /// 吸着済み矩形にイベント差分を加えると、閾値未満の小さな移動では吸着から抜けられない。
    /// `enableSnap`: スナップガイドを描画しないパネル（variants）では吸着させない。
    func moveGrabbedAnnotation(
        _ id: Annotation.ID,
        from original: RectValue,
        viewTranslation: CGSize,
        mapper: CoordinateMapper,
        rectRole: AnnotationRectRole,
        enableSnap: Bool = true
    ) {
        guard viewModel.selectedAnnotationIDs.contains(id),
              let annotation = viewModel.project.annotations.first(where: { $0.id == id }),
              let current = viewModel.rect(of: annotation, for: rectRole) else { return }
        // onEnded がタップとみなす 3pt 未満の揺れでは動かさず、吸着もさせない。
        // クリック中の 1pt の揺れで近傍の注釈へ最大 6pt 吸着し、選択しただけで位置が変わるのを防ぐ。
        // 一度離れてから 3pt 未満へ戻した場合は元の位置へ戻す。
        let isWithinTap = Self.isTapTranslation(viewTranslation)
        if isWithinTap { viewModel.activeSnapGuides.removeAll() }
        let total = isWithinTap ? .zero : mapper.scaleDragDelta(viewTranslation)
        let delta = CGSize(
            width: (original.x + total.width - current.x) / mapper.imageScale * mapper.zoom,
            height: (original.y + total.height - current.y) / mapper.imageScale * mapper.zoom
        )
        guard delta.width != 0 || delta.height != 0 else { return }
        viewModel.moveAnnotation(
            id: id, viewTranslation: delta, mapper: mapper, rectRole: rectRole, enableSnap: enableSnap && !isWithinTap
        )
    }

    /// ドラッグ終了時にタップ（選択）とみなす移動量か。移動中の判定と同じ境界を使う。
    static func isTapTranslation(_ translation: CGSize) -> Bool {
        translation.width * translation.width + translation.height * translation.height < 9.0
    }

    func updateMarqueeSelection(
        in viewRect: CGRect,
        mapper: CoordinateMapper,
        rectRole: AnnotationRectRole,
        initialSelectionIDs: Set<Annotation.ID>,
        multiSelect: Bool
    ) {
        if multiSelect {
            // 前のフレームで一度覆った対象を蓄積せず、縮めた範囲から外れた対象を解除する。
            viewModel.selectedAnnotationIDs = initialSelectionIDs
        }
        guard viewRect.width > 0, viewRect.height > 0 else {
            viewModel.selectedAnnotationID = multiSelect ? initialSelectionIDs.first : nil
            return
        }
        viewModel.selectAnnotations(inViewRect: viewRect, mapper: mapper, rectRole: rectRole, multiSelect: multiSelect)
    }

    /// `imageRef`: このパネル/モードに対応する ImageRef（correspondence の2段階作成で使う）。
    /// `rectRole`: このパネルが描画している矩形の役割（single=.target / beforeAfter=.before/.after）。
    /// ヒットテスト・移動・作成はすべてこの役割の rect に対して行う（パネルごとの座標系独立）。
    func canvasGesture(mapper: CoordinateMapper, hasImage: Bool, imageRef: ImageRef, rectRole: AnnotationRectRole = .target) -> some Gesture {
        // マスクはこのパネルの画像に向けたもの（と全画像向け）だけを掴み・当て・作成する（docs/spec/07）。
        let maskPanel = viewModel.maskImageRef(for: rectRole)
        return DragGesture(minimumDistance: 0)
            .onChanged { value in
                if dragStart == nil {
                    dragStart = value.startLocation
                    dragRectRole = rectRole
                    dragInitialSelectionIDs = viewModel.selectedAnnotationIDs
                    // 移動（select）ツール以外でも、開始点が既存オブジェクト上なら掴んで移動対象にする。
                    if viewModel.toolAllowsObjectGrab(viewModel.canvasState.tool) {
                        dragTargetID = viewModel.annotationID(
                            atViewPoint: value.startLocation,
                            mapper: mapper,
                            rectRole: rectRole
                        )
                        if let id = dragTargetID {
                            let isShiftPressed = NSEvent.modifierFlags.contains(.shift)
                            beginAnnotationGrab(id, multiSelect: isShiftPressed)
                            dragStartAnnotationRect = viewModel.project.annotations
                                .first(where: { $0.id == id })
                                .flatMap { viewModel.rect(of: $0, for: rectRole) }
                        } else if let rid = viewModel.redactionID(
                            atViewPoint: value.startLocation,
                            mapper: mapper,
                            panel: maskPanel
                        ) {
                            dragRedactionID = rid
                            dragStartRedactionRect = viewModel.project.redactions
                                .first(where: { $0.id == rid })?.rect
                            viewModel.selectedRedactionID = rid
                            viewModel.selectedAnnotationID = nil
                            viewModel.selectedAnnotationIDs.removeAll()
                        }
                    }
                    if viewModel.canvasState.tool == .redaction,
                       dragTargetID == nil, dragRedactionID == nil,
                       let rid = viewModel.redactionID(atViewPoint: value.startLocation, mapper: mapper, panel: maskPanel) {
                        dragRedactionID = rid
                        dragStartRedactionRect = viewModel.project.redactions
                            .first(where: { $0.id == rid })?.rect
                        viewModel.selectedRedactionID = rid
                        viewModel.selectedAnnotationID = nil
                        viewModel.selectedAnnotationIDs.removeAll()
                    }
                    lastDragLocation = value.startLocation
                }
                dragCurrent = value.location

                // select ツールで空白領域からドラッグが開始された場合はラバーバンド（Marquee）矩形を更新する
                if viewModel.canvasState.tool == .select, dragTargetID == nil, dragRedactionID == nil, let start = dragStart {
                    let minX = min(start.x, value.location.x)
                    let minY = min(start.y, value.location.y)
                    let width = abs(value.location.x - start.x)
                    let height = abs(value.location.y - start.y)
                    let rect = CGRect(x: minX, y: minY, width: width, height: height)
                    if width > 4 || height > 4 || viewModel.marqueeRect != nil {
                        viewModel.marqueeRect = rect
                        let isShiftPressed = NSEvent.modifierFlags.contains(.shift)
                        updateMarqueeSelection(
                            in: rect,
                            mapper: mapper,
                            rectRole: rectRole,
                            initialSelectionIDs: dragInitialSelectionIDs,
                            multiSelect: isShiftPressed
                        )
                    }
                }

                // freehand: ドラッグ軌跡をビュー座標で逐次蓄積する（確定は onEnded で画像座標へ）。
                // 直前点から一定距離（2pt）未満の点は間引いて配列肥大化・再帰深度・毎フレーム描画コストを抑える。
                // freehand は single（target）専用。
                if viewModel.canvasState.tool == .freehand, rectRole == .target,
                   dragTargetID == nil, dragRedactionID == nil {
                    if let last = freehandPoints.last {
                        if hypot(value.location.x - last.x, value.location.y - last.y) >= 2 {
                            freehandPoints.append(value.location)
                        }
                    } else {
                        freehandPoints.append(value.location)
                    }
                }

                // 掴んだオブジェクトのドラッグ移動（ツール非依存）。
                if let id = dragTargetID, let original = dragStartAnnotationRect {
                    moveGrabbedAnnotation(
                        id,
                        from: original,
                        viewTranslation: value.translation,
                        mapper: mapper,
                        rectRole: rectRole
                    )
                }

                // 掴んだマスクのドラッグ移動。注釈と同じく開始位置からの総変位で動かし、
                // onEnded がタップとみなす揺れ（3pt 未満）では動かさない。
                if let id = dragRedactionID, let original = dragStartRedactionRect {
                    viewModel.moveGrabbedRedaction(
                        id: id,
                        from: original,
                        viewTranslation: Self.isTapTranslation(value.translation) ? .zero : value.translation,
                        mapper: mapper
                    )
                }

                // pan ツール: ドラッグ差分だけ表示位置を動かす（注釈座標は不変）。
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
                    dragInitialSelectionIDs = []
                    dragRedactionID = nil
                    dragStartRedactionRect = nil
                    lastDragLocation = nil
                    dragCurrent = nil
                    dragRectRole = nil
                    freehandPoints = []
                    viewModel.activeSnapGuides.removeAll()
                    viewModel.marqueeRect = nil
                }
                isCanvasFocused = true
                guard hasImage else { return }

                // 既存オブジェクトを掴んでいた場合（ツール非依存）: 新規作成はせず、選択／移動で完了。
                // ドラッグ分は onChanged で移動済み。タップだけなら、作成系ツールから選択（移動）
                // ツールへ自動切替して以降の操作を容易にする（空白から始めれば従来どおり作成）。
                if dragTargetID != nil {
                    let isTap = value.translation.width * value.translation.width
                        + value.translation.height * value.translation.height < 9.0
                    finishAnnotationGrab(isTap: isTap)
                    return
                }

                // マスクを掴んでいた場合も同様: 移動はドラッグ済み、タップなら選択ツールへ切替えて選択。
                if let grabbedID = dragRedactionID {
                    let isTap = value.translation.width * value.translation.width
                        + value.translation.height * value.translation.height < 9.0
                    if isTap, viewModel.canvasState.tool != .select {
                        viewModel.canvasState.tool = .select
                    }
                    viewModel.selectedRedactionID = grabbedID
                    return
                }

                // 微小ドラッグ（タップ）判定。作成系ツールの誤作成防止に共通で使う。
                let isCreationTap = value.translation.width * value.translation.width
                    + value.translation.height * value.translation.height < 9.0

                switch viewModel.canvasState.tool {
                case .pin:
                    handleAnnotationCreation(viewModel.addPinAnnotation(atViewPoint: value.location, mapper: mapper, rectRole: rectRole))
                case .rectangle:
                    // タップでは 0×0 の縮退矩形ができるだけなので無視する（redaction/move と同じ規則）。
                    if isCreationTap { break }
                    handleAnnotationCreation(viewModel.addRectangleAnnotation(
                        from: dragStart ?? value.startLocation,
                        to: value.location,
                        mapper: mapper,
                        rectRole: rectRole
                    ))
                case .arrow:
                    // arrow は callout（単一座標系）のみを持ち target 役割でしか描画されないため、
                    // beforeAfter パネルでは作成しない（freehand と同方針）。
                    if rectRole != .target || isCreationTap { break }
                    handleAnnotationCreation(viewModel.addArrowAnnotation(
                        from: dragStart ?? value.startLocation,
                        to: value.location,
                        mapper: mapper
                    ))
                case .text:
                    // text ラベルも target 役割でのみ描画される。
                    if rectRole != .target { break }
                    handleAnnotationCreation(viewModel.addTextAnnotation(atViewPoint: value.location, mapper: mapper))
                case .freehand:
                    if rectRole != .target { break }
                    // タップで既存オブジェクトに当たったら select ツールへ自動切替して選択する
                    // （freehand は toolAllowsObjectGrab=false のため onChanged では掴んでいない）。
                    let isTap = value.translation.width * value.translation.width
                        + value.translation.height * value.translation.height < 9.0
                    if isTap,
                       viewModel.adoptSelectToolIfObjectTapped(atViewPoint: value.location, mapper: mapper, rectRole: rectRole) {
                        return
                    }
                    // 蓄積した軌跡から自由曲線注釈を作る。始点も含めるため value.location を末尾に補う。
                    var points = freehandPoints
                    points.append(value.location)
                    handleAnnotationCreation(viewModel.addFreehandAnnotation(viewPoints: points, mapper: mapper))
                case .zoomInset:
                    // タップは 0×0 の切り出し矩形になるため無視する。
                    if isCreationTap { break }
                    viewModel.addZoomInset(
                        from: dragStart ?? value.startLocation,
                        to: value.location,
                        mapper: mapper,
                        rectRole: rectRole
                    )
                case .constraint:
                    // タップ 1 回で面積 0 の「Do not change」確定注釈ができてしまうのを防ぐ。
                    if isCreationTap { break }
                    handleAnnotationCreation(viewModel.addConstraintAnnotation(
                        from: dragStart ?? value.startLocation,
                        to: value.location,
                        mapper: mapper,
                        rectRole: rectRole
                    ))
                case .redaction:
                    // マスクは描いたパネルの画像に適用する（single は全画像 = nil、before/after は各パネル）。
                    // 微小ドラッグ（タップ）は誤作成防止のため無視する。
                    let isTap = value.translation.width * value.translation.width
                        + value.translation.height * value.translation.height < 9.0
                    if isTap {
                        // 既存オブジェクト上のタップなら新規マスクを作らず、選択ツールへ切替えて選択する。
                        // 自身の生成物であるマスクを優先し、なければ注釈をヒットさせる。
                        if let id = viewModel.redactionID(atViewPoint: value.location, mapper: mapper, panel: maskPanel) {
                            viewModel.canvasState.tool = .select
                            viewModel.selectedRedactionID = id
                            viewModel.selectedAnnotationID = nil
                        } else if let id = viewModel.annotationID(atViewPoint: value.location, mapper: mapper, rectRole: rectRole) {
                            viewModel.canvasState.tool = .select
                            viewModel.selectedAnnotationID = id
                            viewModel.selectedRedactionID = nil
                        }
                    } else {
                        viewModel.addRedaction(
                            from: dragStart ?? value.startLocation,
                            to: value.location,
                            mapper: mapper,
                            imageRef: maskPanel
                        )
                    }
                case .move:
                    // 移動元→移動先のドラッグ。始点が既存注釈上なら destination を設定、
                    // 空白からなら新規 move 注釈を作る。純粋タップは既存オブジェクトへの
                    // select 切替えのみ行い、誤作成はしない。
                    let start = dragStart ?? value.startLocation
                    let isTap = value.translation.width * value.translation.width
                        + value.translation.height * value.translation.height < 9.0
                    if isTap {
                        viewModel.adoptSelectToolIfObjectTapped(atViewPoint: value.location, mapper: mapper, rectRole: rectRole)
                        break
                    }
                    // 移動先を持てるのは rect 形状だけ。矢印・テキスト・freehand 上からのドラッグは
                    // 空白からと同じく新規 move 注釈にする（setMoveDestination は rect 以外を無視する）。
                    if let id = viewModel.annotationID(atViewPoint: start, mapper: mapper, rectRole: rectRole),
                       viewModel.project.annotations.first(where: { $0.id == id })?.shape == .rect {
                        viewModel.setMoveDestination(
                            toViewPoint: value.location,
                            for: id,
                            mapper: mapper,
                            rectRole: rectRole
                        )
                    } else {
                        handleAnnotationCreation(viewModel.addMoveAnnotation(from: start, to: value.location, mapper: mapper, rectRole: rectRole))
                    }
                case .relation:
                    let isTap = value.translation.width * value.translation.width
                        + value.translation.height * value.translation.height < 9.0
                    if isTap {
                        viewModel.relationTap(atViewPoint: value.location, mapper: mapper, rectRole: rectRole)
                    }
                case .correspondence:
                    // correspondence ツール: ドラッグで矩形を指定し2段階で Correspondence を作成する。
                    // 微小ドラッグ（タップ）は誤作成防止のため無視するが、1点目待ち（pending なし）
                    // の状態なら既存オブジェクトへの select 切替えを許す。pending 中（1点目確定済み）の
                    // タップは 2段階フローを壊さないよう従来どおり無視する。
                    let isTap = value.translation.width * value.translation.width
                        + value.translation.height * value.translation.height < 9.0
                    if isTap {
                        if viewModel.pendingCorrespondenceReference == nil {
                            viewModel.adoptSelectToolIfObjectTapped(atViewPoint: value.location, mapper: mapper, rectRole: rectRole)
                        }
                    } else {
                        let start = dragStart ?? value.startLocation
                        let viewRect = CGRect(
                            x: min(start.x, value.location.x),
                            y: min(start.y, value.location.y),
                            width: abs(value.location.x - start.x),
                            height: abs(value.location.y - start.y)
                        )
                        viewModel.correspondenceDrag(viewRect: viewRect, imageRef: imageRef, mapper: mapper)
                    }
                case .select:
                    let isTap = value.translation.width * value.translation.width
                        + value.translation.height * value.translation.height < 9.0
                    if isTap {
                        // 純粋タップ: ヒット位置の注釈を選択（onChanged のグラブ判定と同じく
                        // rectRole を渡し、beforeAfter パネルで不可視注釈が当たるのを防ぐ）。
                        let hit = viewModel.annotationID(
                            atViewPoint: value.location,
                            mapper: mapper,
                            rectRole: rectRole
                        )
                        let isShiftPressed = NSEvent.modifierFlags.contains(.shift)
                        viewModel.selectAnnotation(hit, multiSelect: isShiftPressed)
                        // 空白タップではマスクの選択も解除する（注釈グラブ時のクリアと対称）。
                        if hit == nil,
                           viewModel.redactionID(atViewPoint: value.location, mapper: mapper, panel: maskPanel) == nil {
                            viewModel.selectedRedactionID = nil
                        }
                    }
                    // ドラッグの場合は onChanged で移動済み、ここでは何もしない
                case .pan:
                    // pan のドラッグ自体は onChanged で処理済み（表示位置のみ移動、注釈座標は不変）。
                    // タップだった場合のみ、既存オブジェクト上なら select ツールへ自動切替する。
                    let isTap = value.translation.width * value.translation.width
                        + value.translation.height * value.translation.height < 9.0
                    if isTap {
                        viewModel.adoptSelectToolIfObjectTapped(atViewPoint: value.location, mapper: mapper, rectRole: rectRole)
                    }
                default:
                    break
                }
            }
    }

    func deleteSelectedAnnotation() {
        // 複数選択・単一選択とも ViewModel 側で直前の編集を Undo ステップとして確定してから削除する。
        viewModel.deleteSelectedAnnotations()
    }
}

import SwiftUI

// MARK: - Canvas gesture (single + beforeAfter shared) + delete command
extension AnnotatedCanvasView {
    /// `imageRef`: このパネル/モードに対応する ImageRef（correspondence の2段階作成で使う）。
    /// `rectRole`: このパネルが描画している矩形の役割（single=.target / beforeAfter=.before/.after）。
    /// ヒットテスト・移動・作成はすべてこの役割の rect に対して行う（パネルごとの座標系独立）。
    func canvasGesture(mapper: CoordinateMapper, hasImage: Bool, imageRef: ImageRef, rectRole: AnnotationRectRole = .target) -> some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { value in
                if dragStart == nil {
                    dragStart = value.startLocation
                    dragRectRole = rectRole
                    // 移動（select）ツール以外でも、開始点が既存オブジェクト上なら掴んで移動対象にする。
                    if viewModel.toolAllowsObjectGrab(viewModel.canvasState.tool) {
                        dragTargetID = viewModel.annotationID(
                            atViewPoint: value.startLocation,
                            mapper: mapper,
                            rectRole: rectRole
                        )
                        if let id = dragTargetID {
                            let isShiftPressed = NSEvent.modifierFlags.contains(.shift)
                            viewModel.selectAnnotation(id, multiSelect: isShiftPressed)
                            viewModel.selectedRedactionID = nil
                        } else if rectRole == .target, let rid = viewModel.redactionID(
                            atViewPoint: value.startLocation,
                            mapper: mapper
                        ) {
                            dragRedactionID = rid
                            viewModel.selectedRedactionID = rid
                            viewModel.selectedAnnotationID = nil
                            viewModel.selectedAnnotationIDs.removeAll()
                        }
                    }
                    if viewModel.canvasState.tool == .redaction, rectRole == .target,
                       dragTargetID == nil, dragRedactionID == nil,
                       let rid = viewModel.redactionID(atViewPoint: value.startLocation, mapper: mapper) {
                        dragRedactionID = rid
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
                    if width > 4 || height > 4 {
                        viewModel.marqueeRect = rect
                        let isShiftPressed = NSEvent.modifierFlags.contains(.shift)
                        viewModel.selectAnnotations(inViewRect: rect, mapper: mapper, rectRole: rectRole, multiSelect: isShiftPressed)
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
                if dragTargetID != nil, let last = lastDragLocation {
                    let delta = CGSize(
                        width: value.location.x - last.x,
                        height: value.location.y - last.y
                    )
                    viewModel.moveAnnotation(
                        id: dragTargetID!,
                        viewTranslation: delta,
                        mapper: mapper,
                        rectRole: rectRole
                    )
                }

                // 掴んだマスクのドラッグ移動。
                if dragRedactionID != nil, let last = lastDragLocation {
                    let delta = CGSize(
                        width: value.location.x - last.x,
                        height: value.location.y - last.y
                    )
                    viewModel.moveRedaction(
                        id: dragRedactionID!,
                        viewTranslation: delta,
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
                    dragRedactionID = nil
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
                if let grabbedID = dragTargetID {
                    let isTap = value.translation.width * value.translation.width
                        + value.translation.height * value.translation.height < 9.0
                    if isTap, viewModel.canvasState.tool != .select {
                        viewModel.canvasState.tool = .select
                    }
                    viewModel.selectedAnnotationID = grabbedID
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
                    viewModel.addPinAnnotation(atViewPoint: value.location, mapper: mapper, rectRole: rectRole)
                case .rectangle:
                    // タップでは 0×0 の縮退矩形ができるだけなので無視する（redaction/move と同じ規則）。
                    if isCreationTap { break }
                    viewModel.addRectangleAnnotation(
                        from: dragStart ?? value.startLocation,
                        to: value.location,
                        mapper: mapper,
                        rectRole: rectRole
                    )
                case .arrow:
                    // arrow は callout（単一座標系）のみを持ち target 役割でしか描画されないため、
                    // beforeAfter パネルでは作成しない（freehand と同方針）。
                    if rectRole != .target || isCreationTap { break }
                    viewModel.addArrowAnnotation(
                        from: dragStart ?? value.startLocation,
                        to: value.location,
                        mapper: mapper
                    )
                case .text:
                    // text ラベルも target 役割でのみ描画される。
                    if rectRole != .target { break }
                    viewModel.addTextAnnotation(atViewPoint: value.location, mapper: mapper)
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
                    viewModel.addFreehandAnnotation(viewPoints: points, mapper: mapper)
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
                    viewModel.addConstraintAnnotation(
                        from: dragStart ?? value.startLocation,
                        to: value.location,
                        mapper: mapper,
                        rectRole: rectRole
                    )
                case .redaction:
                    // マスクは single（target）でのみ描画・管理される。
                    if rectRole != .target { break }
                    // 微小ドラッグ（タップ）は誤作成防止のため無視する。
                    let isTap = value.translation.width * value.translation.width
                        + value.translation.height * value.translation.height < 9.0
                    if isTap {
                        // 既存オブジェクト上のタップなら新規マスクを作らず、選択ツールへ切替えて選択する。
                        // 自身の生成物であるマスクを優先し、なければ注釈をヒットさせる。
                        if let id = viewModel.redactionID(atViewPoint: value.location, mapper: mapper) {
                            viewModel.canvasState.tool = .select
                            viewModel.selectedRedactionID = id
                            viewModel.selectedAnnotationID = nil
                        } else if let id = viewModel.annotationID(atViewPoint: value.location, mapper: mapper) {
                            viewModel.canvasState.tool = .select
                            viewModel.selectedAnnotationID = id
                            viewModel.selectedRedactionID = nil
                        }
                    } else {
                        viewModel.addRedaction(
                            from: dragStart ?? value.startLocation,
                            to: value.location,
                            mapper: mapper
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
                    if let id = viewModel.annotationID(atViewPoint: start, mapper: mapper, rectRole: rectRole) {
                        viewModel.setMoveDestination(
                            toViewPoint: value.location,
                            for: id,
                            mapper: mapper,
                            rectRole: rectRole
                        )
                    } else {
                        viewModel.addMoveAnnotation(from: start, to: value.location, mapper: mapper, rectRole: rectRole)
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
                           rectRole != .target
                            || viewModel.redactionID(atViewPoint: value.location, mapper: mapper) == nil {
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
        if !viewModel.selectedAnnotationIDs.isEmpty {
            viewModel.deleteSelectedAnnotations()
        } else if let id = viewModel.selectedAnnotationID {
            viewModel.deleteAnnotation(id: id)
        }
    }
}

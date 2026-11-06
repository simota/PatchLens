import Foundation
import CoreGraphics

extension ProjectViewModel {
    var selectedAnnotation: Annotation? {
        guard let id = selectedAnnotationID else { return nil }
        return project.annotations.first { $0.id == id }
    }

    func deleteAnnotation(id: Annotation.ID) {
        let deleted = project.annotations.first { $0.id == id }
        // ラベルは削除前（配列インデックス由来の "A3" 表記）に取得しておく必要がある。
        // 削除後に annotationDisplayLabel を呼ぶと配列から消えた ID の解決に失敗する（UX-4）。
        let deletedLabel = deleted.map { _ in project.annotationDisplayLabel(for: id) }
        project.annotations.removeAll { $0.id == id }
        // 削除された注釈を参照する従属データはすべてダングリングになるため取り除く。
        // （注釈 ID は単調増加カウンタで採番され再利用されないが、削除注釈を指す relation /
        //  zoomInset / verdict はダングリング参照として残すべきでないため掃除する。）
        project.relations.removeAll { $0.from == id || $0.to == id }
        project.zoomInsets.removeAll { $0.annotationId == id }
        project.verdicts.removeAll { $0.annotationID == id }
        // Design Directive の excludes（注釈 ID の生文字列）も掃除する。残すと
        // instructions.md / annotations.json に存在しない ID が「Excludes: A3」として
        // 出力され、ID 同期保証（CLAUDE.md）が壊れる。
        for index in project.directives.indices {
            project.directives[index].excludes.removeAll { $0 == id }
        }
        // Accept で昇格した注釈を削除したら、昇格元の DiffGroup を候補へ戻す。
        // 戻さないと carryOverDiffStatuses が .confirmed を再検出後も引き継ぎ、
        // 候補ハイライトが二度と復活しない（再 Accept 不能）。手動注釈との誤一致を避けるため
        // 保守的に「beforeRect/afterRect が完全一致する .confirmed グループ」だけ戻す。
        if let deleted, deleted.beforeRect != nil || deleted.afterRect != nil {
            for index in project.diffGroups.indices
            where project.diffGroups[index].status == .confirmed
                && project.diffGroups[index].beforeRect == deleted.beforeRect
                && project.diffGroups[index].afterRect == deleted.afterRect {
                project.diffGroups[index].status = .candidate
            }
        }
        selectedAnnotationIDs.remove(id)
        if selectedAnnotationID == id {
            selectedAnnotationID = project.annotations.first { selectedAnnotationIDs.contains($0.id) }?.id
        }
        if requestedInstructionFocusID == id { requestedInstructionFocusID = nil }
        if pendingRelationFromID == id {
            pendingRelationFromID = nil
        }
        if let deletedLabel {
            lastDeletedAnnotationLabel = deletedLabel
        }
    }

    /// パネル役割に応じて画像座標 rect を注釈の対応フィールドへ書き込む。
    /// beforeAfter パネルで targetRect に書くと描画されない不可視注釈になるため、
    /// 作成系 API は必ずこれを通す（AnnotationLayerView.rect(for:) と同じ解決規則）。
    private static func assign(_ rect: RectValue?, for role: AnnotationRectRole, to annotation: inout Annotation) {
        switch role {
        case .target: annotation.targetRect = rect
        case .before: annotation.beforeRect = rect
        case .after: annotation.afterRect = rect
        case .variant:
            // variants パネルの作成は専用 API（addVariantRectAnnotation）を使う。ここには来ない。
            annotation.targetRect = rect
        }
    }

    /// このパネル役割で注釈が描画に使っている矩形（ヒットテスト・移動の対象）。
    func rect(of annotation: Annotation, for role: AnnotationRectRole) -> RectValue? {
        switch role {
        case .target: return annotation.targetRect
        case .before: return annotation.beforeRect
        case .after: return annotation.afterRect
        case .variant(let key):
            return annotation.variantRects?.first(where: { $0.variantKey == key })?.rect
        }
    }

    @discardableResult
    func addRectangleAnnotation(viewRect: CGRect, mapper: CoordinateMapper, rectRole: AnnotationRectRole = .target) -> Annotation? {
        guard let id = nextAnnotationID() else { return nil }
        var annotation = Annotation(
            id: id,
            type: .layout,
            mode: project.mode,
            targetRect: nil,
            beforeRect: nil,
            afterRect: nil,
            callout: nil,
            instruction: "",
            before: nil,
            after: nil,
            priority: .medium,
            classification: nil,
            doNotChange: false,
            tags: [],
            status: .candidate
        )
        Self.assign(mapper.viewToImage(viewRect), for: rectRole, to: &annotation)
        project.annotations.append(annotation)
        selectedAnnotationID = annotation.id
        requestedInstructionFocusID = annotation.id
        return annotation
    }

    /// 変更禁止領域（constraint）をドラッグで配置する。`type=.constraint`/`doNotChange=true` を
    /// 自動付与し、既定の指示文を入れて即座に有効な制約にする（docs/spec/07・製品本質「何を変えないか」）。
    @discardableResult
    func addConstraintAnnotation(from start: CGPoint, to end: CGPoint, mapper: CoordinateMapper, rectRole: AnnotationRectRole = .target) -> Annotation? {
        guard let id = nextAnnotationID() else { return nil }
        let viewRect = CGRect(
            x: min(start.x, end.x),
            y: min(start.y, end.y),
            width: abs(end.x - start.x),
            height: abs(end.y - start.y)
        )
        var annotation = Annotation(
            id: id,
            type: .constraint,
            mode: project.mode,
            targetRect: nil,
            beforeRect: nil,
            afterRect: nil,
            callout: nil,
            instruction: "Do not change this area.",
            before: nil,
            after: nil,
            priority: .high,
            classification: nil,
            doNotChange: true,
            tags: [],
            status: .confirmed
        )
        Self.assign(mapper.viewToImage(viewRect), for: rectRole, to: &annotation)
        project.annotations.append(annotation)
        selectedAnnotationID = annotation.id
        return annotation
    }

    /// クリック点に小さな既定矩形（画像座標で 32x32px、点を中心）の注釈を落とし、ID バッジを付与する。
    @discardableResult
    func addPinAnnotation(atViewPoint point: CGPoint, mapper: CoordinateMapper, rectRole: AnnotationRectRole = .target) -> Annotation? {
        guard let id = nextAnnotationID() else { return nil }
        let center = mapper.viewToImage(CGRect(origin: point, size: .zero))
        let size: CGFloat = 32
        let pinRect = RectValue(
            x: center.x - size / 2,
            y: center.y - size / 2,
            width: size,
            height: size
        )
        var annotation = Annotation(
            id: id,
            type: .layout,
            mode: project.mode,
            targetRect: nil,
            beforeRect: nil,
            afterRect: nil,
            callout: nil,
            instruction: "",
            before: nil,
            after: nil,
            priority: .medium,
            classification: nil,
            doNotChange: false,
            tags: [],
            status: .candidate
        )
        Self.assign(pinRect, for: rectRole, to: &annotation)
        project.annotations.append(annotation)
        selectedAnnotationID = annotation.id
        return annotation
    }

    @discardableResult
    func addRectangleAnnotation(from start: CGPoint, to end: CGPoint, mapper: CoordinateMapper, rectRole: AnnotationRectRole = .target) -> Annotation? {
        let viewRect = CGRect(
            x: min(start.x, end.x),
            y: min(start.y, end.y),
            width: abs(end.x - start.x),
            height: abs(end.y - start.y)
        )
        return addRectangleAnnotation(viewRect: viewRect, mapper: mapper, rectRole: rectRole)
    }

    /// ビュー座標の 2 点から矢印注釈を作る。始点/終点は画像座標で callout に保持し、
    /// targetRect は両点のバウンディングボックス（footer 座標・instruction 列で利用）。
    @discardableResult
    func addArrowAnnotation(from start: CGPoint, to end: CGPoint, mapper: CoordinateMapper) -> Annotation? {
        guard let id = nextAnnotationID() else { return nil }
        let imageStart = mapper.viewToImage(CGRect(origin: start, size: .zero))
        let imageEnd = mapper.viewToImage(CGRect(origin: end, size: .zero))
        let startPoint = PointValue(x: imageStart.x, y: imageStart.y)
        let endPoint = PointValue(x: imageEnd.x, y: imageEnd.y)
        let bbox = RectValue(
            x: min(startPoint.x, endPoint.x),
            y: min(startPoint.y, endPoint.y),
            width: abs(endPoint.x - startPoint.x),
            height: abs(endPoint.y - startPoint.y)
        )
        let annotation = Annotation(
            id: id,
            type: .note,
            mode: project.mode,
            targetRect: bbox,
            beforeRect: nil,
            afterRect: nil,
            callout: Callout(labelPosition: startPoint, arrowStart: startPoint, arrowEnd: endPoint),
            instruction: "",
            before: nil,
            after: nil,
            priority: .medium,
            classification: nil,
            doNotChange: false,
            tags: [],
            status: .candidate,
            shape: .arrow
        )
        project.annotations.append(annotation)
        selectedAnnotationID = annotation.id
        return annotation
    }

    /// ビュー座標のドラッグ軌跡（点列）から自由曲線注釈を作る。点列は画像座標へ変換し
    /// Douglas–Peucker で間引いて保持、`targetRect` には bbox を入れて機械可読シグナルにする
    /// （docs/spec/07: shape=見せ方 / LLM 消費は bbox 経由）。freehand は single モード専用。
    /// タップ・微小ドラッグ（実質 0×0）と非 single モードでは作成しない。
    @discardableResult
    func addFreehandAnnotation(viewPoints: [CGPoint], mapper: CoordinateMapper) -> Annotation? {
        // freehand は single モード専用（docs/spec/07）。他モードでは beforeRect/afterRect/variantRects
        // 役割で描画されるため targetRect だけの注釈は不可視になる。生成自体を抑止する。
        guard project.mode == .single else { return nil }

        let imagePoints: [PointValue] = viewPoints.map {
            let p = mapper.viewToImage(CGRect(origin: $0, size: .zero))
            return PointValue(x: p.x, y: p.y)
        }
        let simplified = Self.simplifyPath(imagePoints, epsilon: 2.0)
        guard simplified.count >= 2 else { return nil }

        // bbox は間引き前の生点列から算出する。Douglas–Peucker は描画／保存用の presentation 最適化で、
        // 領域を表す bbox（LLM への唯一のシグナル）を縮めてはならない（ε 以内で折り返す水平
        // スクライブルでは間引き後点列だと領域が縮むため）。
        let xs = imagePoints.map { $0.x }
        let ys = imagePoints.map { $0.y }
        let minX = xs.min()!, maxX = xs.max()!
        let minY = ys.min()!, maxY = ys.max()!
        let bbox = RectValue(x: minX, y: minY, width: maxX - minX, height: maxY - minY)

        // タップ／微小ドラッグは実質 0×0 になり不可視の孤立注釈を生むため拒否する
        // （simplifyPath は count<=2 を素通しするため count ガードだけでは防げない）。
        guard bbox.width + bbox.height > 1.0 else { return nil }
        guard let id = nextAnnotationID() else { return nil }

        let annotation = Annotation(
            id: id,
            type: .note,
            mode: project.mode,
            targetRect: bbox,
            beforeRect: nil,
            afterRect: nil,
            callout: nil,
            instruction: "",
            before: nil,
            after: nil,
            priority: .medium,
            classification: nil,
            doNotChange: false,
            tags: [],
            status: .candidate,
            shape: .freehand,
            pathPoints: simplified
        )
        project.annotations.append(annotation)
        selectedAnnotationID = annotation.id
        return annotation
    }

    /// Douglas–Peucker による折れ線間引き。`epsilon` は画像ピクセル単位の許容偏差。
    /// JSON 肥大化と描画コストを抑えつつ曲線の形を保つ。
    nonisolated static func simplifyPath(_ points: [PointValue], epsilon: CGFloat) -> [PointValue] {
        guard points.count > 2 else { return points }
        let first = points.first!, last = points.last!
        var maxDist: CGFloat = 0
        var index = 0
        for i in 1..<(points.count - 1) {
            let d = perpendicularDistance(points[i], lineStart: first, lineEnd: last)
            if d > maxDist { maxDist = d; index = i }
        }
        if maxDist > epsilon {
            let left = simplifyPath(Array(points[0...index]), epsilon: epsilon)
            let right = simplifyPath(Array(points[index..<points.count]), epsilon: epsilon)
            return left.dropLast() + right
        } else {
            return [first, last]
        }
    }

    nonisolated private static func perpendicularDistance(_ p: PointValue, lineStart a: PointValue, lineEnd b: PointValue) -> CGFloat {
        let dx = b.x - a.x
        let dy = b.y - a.y
        let lengthSquared = dx * dx + dy * dy
        guard lengthSquared > 0 else { return hypot(p.x - a.x, p.y - a.y) }
        // 端点の外側まで折り返す軌跡も保持するため、無限直線ではなく線分への距離を使う。
        // 例えば (0,0) → (100,0) → (1,0) の中間点は直線上でも線分から 99px 離れる。
        let projection = ((p.x - a.x) * dx + (p.y - a.y) * dy) / lengthSquared
        let t = min(1, max(0, projection))
        return hypot(p.x - (a.x + t * dx), p.y - (a.y + t * dy))
    }

    /// クリック点に小さなテキストラベル注釈（`instruction` がラベル文字列）を落とす。
    @discardableResult
    func addTextAnnotation(atViewPoint point: CGPoint, mapper: CoordinateMapper) -> Annotation? {
        guard let id = nextAnnotationID() else { return nil }
        let origin = mapper.viewToImage(CGRect(origin: point, size: .zero))
        let size: CGFloat = 4
        let targetRect = RectValue(x: origin.x, y: origin.y, width: size, height: size)
        let annotation = Annotation(
            id: id,
            type: .note,
            mode: project.mode,
            targetRect: targetRect,
            beforeRect: nil,
            afterRect: nil,
            callout: nil,
            instruction: "",
            before: nil,
            after: nil,
            priority: .medium,
            classification: nil,
            doNotChange: false,
            tags: [],
            status: .candidate,
            shape: .text
        )
        project.annotations.append(annotation)
        selectedAnnotationID = annotation.id
        return annotation
    }

    /// ビュー座標のドラッグ差分を画像座標に変換して注釈を移動する。
    /// 複数選択時は `selectedAnnotationIDs` 内のすべての注釈を一緒に移動する。
    /// また、移動中に `SnapEngine` を呼び出してスマートスナップガイド (`activeSnapGuides`) を更新する。
    func moveAnnotation(id: Annotation.ID, viewTranslation: CGSize, mapper: CoordinateMapper, rectRole: AnnotationRectRole = .target, enableSnap: Bool = true) {
        let targets = selectedAnnotationIDs.contains(id) ? selectedAnnotationIDs : [id]
        guard !targets.isEmpty else { return }

        // スナップ判定用: 主対象の現在のビュー座標矩形を計算
        var adjustedTranslation = viewTranslation
        if enableSnap, let primaryAnnotation = project.annotations.first(where: { $0.id == id }),
           let primaryRect = rect(of: primaryAnnotation, for: rectRole) {
            let currentViewRect = mapper.imageToView(primaryRect)
            let draggedViewRect = currentViewRect.offsetBy(dx: viewTranslation.width, dy: viewTranslation.height)

            // 他の注釈（選択対象外）のビュー座標矩形をリストアップ
            let otherViewRects = project.annotations
                .filter { !targets.contains($0.id) }
                .compactMap { rect(of: $0, for: rectRole) }
                .map { mapper.imageToView($0) }

            let snapResult = SnapEngine.snap(targetRect: draggedViewRect, otherRects: otherViewRects)
            activeSnapGuides = snapResult.guides

            let snapDx = snapResult.snappedRect.minX - draggedViewRect.minX
            let snapDy = snapResult.snappedRect.minY - draggedViewRect.minY
            adjustedTranslation.width += snapDx
            adjustedTranslation.height += snapDy
        }

        let delta = mapper.scaleDragDelta(adjustedTranslation)

        for targetID in targets {
            guard let index = project.annotations.firstIndex(where: { $0.id == targetID }) else { continue }
            // 複数パネルでは destination / delta が所属する座標系を変更前の幾何で判定する。
            // 別パネルの矩形を動かしただけで移動先をそのパネルへ付け替えてはならない。
            let updatesMoveSource = moveDestinationApplies(to: project.annotations[index], for: rectRole)
            switch rectRole {
            case .target:
                offsetTargetGeometry(at: index, by: delta, updatesMoveSource: updatesMoveSource)
            case .before:
                if project.annotations[index].beforeRect != nil {
                    project.annotations[index].beforeRect!.x += delta.width
                    project.annotations[index].beforeRect!.y += delta.height
                    if updatesMoveSource {
                        recomputeMoveDelta(at: index, source: project.annotations[index].beforeRect)
                    }
                }
            case .after:
                if project.annotations[index].afterRect != nil {
                    project.annotations[index].afterRect!.x += delta.width
                    project.annotations[index].afterRect!.y += delta.height
                    if updatesMoveSource {
                        recomputeMoveDelta(at: index, source: project.annotations[index].afterRect)
                    }
                }
            case .variant(let key):
                moveVariantRect(annotationID: targetID, variantKey: key, viewTranslation: adjustedTranslation, mapper: mapper)
            }
        }
    }

    /// 選択矩形の反対角を固定し、ドラッグ位置までリサイズする。
    /// 結果は画像座標で正規化し、画像外へのはみ出しと 8pt 未満の縮退を防ぐ。
    func resizeAnnotation(
        id: Annotation.ID,
        from original: RectValue,
        handle: AnnotationResizeHandle,
        toViewPoint viewPoint: CGPoint,
        mapper: CoordinateMapper,
        rectRole: AnnotationRectRole = .target,
        imageBounds: CGRect
    ) {
        guard let index = project.annotations.firstIndex(where: { $0.id == id }),
              project.annotations[index].shape == .rect else { return }
        let imagePoint = mapper.viewToImage(CGRect(origin: viewPoint, size: .zero))
        let minimumImageSize = max(1, 8 / mapper.zoom * mapper.imageScale)
        let resized = Self.resizedRect(
            original,
            dragging: handle,
            to: CGPoint(x: imagePoint.x, y: imagePoint.y),
            minimumSize: minimumImageSize,
            bounds: imageBounds
        )
        setResizedRect(resized, at: index, rectRole: rectRole)
    }

    /// ハンドルを掴んだ位置からの累積ドラッグ量でリサイズする（キャンバスのハンドル操作用）。
    /// ハンドルのヒット領域は角より広いため、ポインタの絶対位置を角にすると、ドラッグせずに
    /// クリックしただけで角がポインタ位置へ跳ぶ。掴んだ時点の角にドラッグ量だけを足す。
    /// ドラッグ量 0 は元の矩形に戻す（境界外の矩形もクリックだけでは画像内へ詰めない）。
    func resizeAnnotation(
        id: Annotation.ID,
        from original: RectValue,
        handle: AnnotationResizeHandle,
        viewTranslation: CGSize,
        mapper: CoordinateMapper,
        rectRole: AnnotationRectRole = .target,
        imageBounds: CGRect
    ) {
        guard viewTranslation != .zero else {
            guard let index = project.annotations.firstIndex(where: { $0.id == id }),
                  project.annotations[index].shape == .rect,
                  rect(of: project.annotations[index], for: rectRole) != original else { return }
            setResizedRect(original, at: index, rectRole: rectRole)
            return
        }
        let viewRect = mapper.imageToView(original)
        let corner: CGPoint
        switch handle {
        case .topLeft: corner = CGPoint(x: viewRect.minX, y: viewRect.minY)
        case .topRight: corner = CGPoint(x: viewRect.maxX, y: viewRect.minY)
        case .bottomLeft: corner = CGPoint(x: viewRect.minX, y: viewRect.maxY)
        case .bottomRight: corner = CGPoint(x: viewRect.maxX, y: viewRect.maxY)
        }
        resizeAnnotation(
            id: id,
            from: original,
            handle: handle,
            toViewPoint: CGPoint(x: corner.x + viewTranslation.width, y: corner.y + viewTranslation.height),
            mapper: mapper,
            rectRole: rectRole,
            imageBounds: imageBounds
        )
    }

    /// Inspector の数値欄から矩形を画像座標で直接指定する（ドラッグの代替, WCAG 2.1.1）。
    /// 位置が変わったときはドラッグ移動と同じく callout も追従させる。
    /// 1px 未満の寸法と、保存形式で表現できない座標（非有限値・Int に収まらない巨大値）は無視する。
    /// 後者を受け付けると、出力のピクセル整数化でトラップし、保存した project.json も読み込めなくなる。
    func setAnnotationRect(_ newRect: RectValue, for rectRole: AnnotationRectRole, id: Annotation.ID) {
        guard let index = project.annotations.firstIndex(where: { $0.id == id }),
              project.annotations[index].shape == .rect,
              let old = rect(of: project.annotations[index], for: rectRole),
              newRect.isPersistable,
              newRect.width >= 1, newRect.height >= 1 else { return }
        if rectRole == .target, var callout = project.annotations[index].callout {
            let delta = CGSize(width: newRect.x - old.x, height: newRect.y - old.y)
            callout.labelPosition = Self.offset(callout.labelPosition, by: delta)
            callout.arrowStart = Self.offset(callout.arrowStart, by: delta)
            callout.arrowEnd = Self.offset(callout.arrowEnd, by: delta)
            guard [callout.labelPosition, callout.arrowStart, callout.arrowEnd].allSatisfy(\.isPersistable) else { return }
            project.annotations[index].callout = callout
        }
        setResizedRect(newRect, at: index, rectRole: rectRole)
    }

    /// 矢印キーで選択中の注釈を画像座標で移動する（single キャンバスの onMoveCommand 用）。
    /// ドラッグ移動と同じ規則で、矩形だけでなく arrow / text / freehand（callout・軌跡）も動かす。
    /// - Returns: 移動対象があったか。
    @discardableResult
    func nudgeSelectedAnnotations(by delta: CGSize) -> Bool {
        let targets = selectedAnnotationIDs.isEmpty ? Set([selectedAnnotationID].compactMap { $0 }) : selectedAnnotationIDs
        var moved = false
        for id in targets {
            guard let index = project.annotations.firstIndex(where: { $0.id == id }),
                  project.annotations[index].targetRect != nil else { continue }
            let updatesMoveSource = moveDestinationApplies(to: project.annotations[index], for: .target)
            offsetTargetGeometry(at: index, by: delta, updatesMoveSource: updatesMoveSource)
            moved = true
        }
        return moved
    }

    /// target 座標系の幾何（targetRect・callout・freehand 軌跡）を画像座標で平行移動する。
    /// ドラッグ移動とキーボード移動で共有し、形状ごとに追従対象がずれないようにする。
    /// `updatesMoveSource` は変更前の幾何で `moveDestinationApplies` を判定した結果を渡す。
    private func offsetTargetGeometry(at index: Int, by delta: CGSize, updatesMoveSource: Bool) {
        if project.annotations[index].targetRect != nil {
            project.annotations[index].targetRect!.x += delta.width
            project.annotations[index].targetRect!.y += delta.height
        }
        if var callout = project.annotations[index].callout {
            callout.labelPosition = Self.offset(callout.labelPosition, by: delta)
            callout.arrowStart = Self.offset(callout.arrowStart, by: delta)
            callout.arrowEnd = Self.offset(callout.arrowEnd, by: delta)
            project.annotations[index].callout = callout
        }
        if let pts = project.annotations[index].pathPoints {
            project.annotations[index].pathPoints = pts.map { Self.offset($0, by: delta) }
        }
        if updatesMoveSource { recomputeMoveDelta(at: index) }
    }

    private func setResizedRect(_ resized: RectValue, at index: Int, rectRole: AnnotationRectRole) {
        let updatesMoveSource = moveDestinationApplies(to: project.annotations[index], for: rectRole)

        switch rectRole {
        case .target:
            project.annotations[index].targetRect = resized
            if updatesMoveSource { recomputeMoveDelta(at: index) }
        case .before:
            project.annotations[index].beforeRect = resized
            if updatesMoveSource { recomputeMoveDelta(at: index, source: resized) }
        case .after:
            project.annotations[index].afterRect = resized
            if updatesMoveSource { recomputeMoveDelta(at: index, source: resized) }
        case .variant(let key):
            // Inspector の数値欄から版別矩形を精密に指定する（ドラッグ移動のみだった版別領域の補完）。
            guard let rectIndex = project.annotations[index].variantRects?.firstIndex(where: { $0.variantKey == key })
            else { return }
            project.annotations[index].variantRects?[rectIndex].rect = resized
            if updatesMoveSource { recomputeMoveDelta(at: index, source: resized) }
        }
    }

    /// 反対角をアンカーにする純粋な矩形計算。角を越えてドラッグしても x/y と width/height は正規化される。
    nonisolated static func resizedRect(
        _ original: RectValue,
        dragging handle: AnnotationResizeHandle,
        to rawPoint: CGPoint,
        minimumSize: CGFloat,
        bounds: CGRect
    ) -> RectValue {
        var anchor: CGPoint
        let prefersRight: Bool
        let prefersBottom: Bool
        switch handle {
        case .topLeft:
            anchor = CGPoint(x: original.x + original.width, y: original.y + original.height)
            prefersRight = false; prefersBottom = false
        case .topRight:
            anchor = CGPoint(x: original.x, y: original.y + original.height)
            prefersRight = true; prefersBottom = false
        case .bottomLeft:
            anchor = CGPoint(x: original.x + original.width, y: original.y)
            prefersRight = false; prefersBottom = true
        case .bottomRight:
            anchor = CGPoint(x: original.x, y: original.y)
            prefersRight = true; prefersBottom = true
        }

        // 注釈は画像外へ移動でき、画像差し替えで境界外にもなる。固定角も画像内へ収める。
        anchor.x = min(max(anchor.x, bounds.minX), bounds.maxX)
        anchor.y = min(max(anchor.y, bounds.minY), bounds.maxY)

        func endpoint(_ raw: CGFloat, anchor: CGFloat, minBound: CGFloat, maxBound: CGFloat, prefersPositive: Bool) -> CGFloat {
            let clamped = min(max(raw, minBound), maxBound)
            let positive = clamped == anchor ? prefersPositive : clamped > anchor
            var result = positive ? max(clamped, anchor + minimumSize) : min(clamped, anchor - minimumSize)
            result = min(max(result, minBound), maxBound)
            // 境界際で希望方向に最小幅を確保できない場合は、反対側を使う。
            if abs(result - anchor) < minimumSize {
                let alternative = positive ? anchor - minimumSize : anchor + minimumSize
                result = min(max(alternative, minBound), maxBound)
            }
            return result
        }

        let movingX = endpoint(
            rawPoint.x,
            anchor: anchor.x,
            minBound: bounds.minX,
            maxBound: bounds.maxX,
            prefersPositive: prefersRight
        )
        let movingY = endpoint(
            rawPoint.y,
            anchor: anchor.y,
            minBound: bounds.minY,
            maxBound: bounds.maxY,
            prefersPositive: prefersBottom
        )
        return RectValue(
            x: min(anchor.x, movingX),
            y: min(anchor.y, movingY),
            width: abs(movingX - anchor.x),
            height: abs(movingY - anchor.y)
        )
    }

    private static func offset(_ point: PointValue, by delta: CGSize) -> PointValue {
        PointValue(x: point.x + delta.width, y: point.y + delta.height)
    }

    func updateAnnotation(id: Annotation.ID, type: AnnotationType, priority: AnnotationPriority) {
        guard let index = project.annotations.firstIndex(where: { $0.id == id }) else { return }
        project.annotations[index].type = type
        project.annotations[index].priority = priority
    }

    /// 変更禁止フラグを更新する。`doNotChange=true` のとき type を constraint に揃える（docs/spec/07）。
    func updateDoNotChange(_ doNotChange: Bool, for id: Annotation.ID) {
        guard let index = project.annotations.firstIndex(where: { $0.id == id }) else { return }
        project.annotations[index].doNotChange = doNotChange
        if doNotChange {
            project.annotations[index].type = .constraint
            // Inspector の Picker は未設定時 .other を表示するため、モデルにも .other を永続化して
            // 表示と出力を一致させる（nil のままだと instructions.md / annotations.json から
            // Reason が黙って脱落する）。applyFollowUpRound の昇格処理と同じ規約。
            if project.annotations[index].constraintReason == nil {
                project.annotations[index].constraintReason = .other
            }
        } else {
            if project.annotations[index].type == .constraint {
                project.annotations[index].type = .layout
            }
            // 変更禁止を解除したら理由も破棄する（type に依らず、doNotChange のときのみ意味を持つ）。
            project.annotations[index].constraintReason = nil
        }
    }

    /// R-5: 変更禁止の構造化理由を更新する。`doNotChange=true` のときのみ意味を持つ。
    func updateConstraintReason(_ reason: ConstraintReason?, for id: Annotation.ID) {
        guard let index = project.annotations.firstIndex(where: { $0.id == id }) else { return }
        project.annotations[index].constraintReason = reason
    }

    /// 数値デルタを更新する。nil を渡すと削除する。
    func updateNumericDelta(_ delta: NumericDelta?, for id: Annotation.ID) {
        guard let index = project.annotations.firstIndex(where: { $0.id == id }) else { return }
        // 桁あふれした入力（例: 1e400）は ±inf になる。JSON に書けないため保存と Export の
        // annotations.json 生成が失敗し、Export は途中までのファイルを残してしまう。
        if let delta, !(delta.beforeValue.isFinite && delta.afterValue.isFinite) { return }
        project.annotations[index].numericDelta = delta
    }

    /// copy / replace の変更前後テキスト（type-required-field 診断の必須項目）。空文字は nil として保存する。
    func updateBeforeText(_ text: String, for id: Annotation.ID) {
        guard let index = project.annotations.firstIndex(where: { $0.id == id }) else { return }
        project.annotations[index].before = text.isEmpty ? nil : text
    }

    func updateAfterText(_ text: String, for id: Annotation.ID) {
        guard let index = project.annotations.firstIndex(where: { $0.id == id }) else { return }
        project.annotations[index].after = text.isEmpty ? nil : text
    }

    /// behavior の trigger / condition / action。nil を渡すと削除する。
    func updateBehaviorSpec(_ spec: BehaviorSpec?, for id: Annotation.ID) {
        guard let index = project.annotations.firstIndex(where: { $0.id == id }) else { return }
        project.annotations[index].behaviorSpec = spec
    }

    func updateInstruction(_ instruction: String, for id: Annotation.ID) {
        guard let index = project.annotations.firstIndex(where: { $0.id == id }) else { return }
        project.annotations[index].instruction = instruction
        if !instruction.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            project.annotations[index].status = .confirmed
            project.annotations[index].exclusionReason = nil
        }
    }

    /// ビュー点に対応する注釈 ID。`rectRole` はこのパネルが描画している矩形の役割で、
    /// **描画されているものだけ**をヒットさせる（beforeAfter パネルで targetRect しか持たない
    /// 不可視注釈が当たる／beforeRect の注釈が当たらない、の両方を防ぐ）。
    func annotationID(atViewPoint point: CGPoint, mapper: CoordinateMapper, rectRole: AnnotationRectRole = .target) -> Annotation.ID? {
        let imagePointRect = mapper.viewToImage(CGRect(origin: point, size: .zero))
        let imagePoint = CGPoint(x: imagePointRect.x, y: imagePointRect.y)

        return project.annotations.reversed().first { annotation in
            // 1) このパネルで描画される矩形（画像座標）内のクリック。
            if let roleRect = rect(of: annotation, for: rectRole),
               CGRect(
                x: roleRect.x,
                y: roleRect.y,
                width: roleRect.width,
                height: roleRect.height
               ).contains(imagePoint) {
                return true
            }
            // 2) ID バッジ／ラベル領域（ビュー座標, ズーム非依存の固定サイズ）内のクリック。
            //    バッジは矩形からはみ出して描かれ、text ラベルは targetRect が極小なため、
            //    描画位置に合わせた当たり判定を別途持たせる（AnnotationLayerView と対応）。
            if annotationBadgeHitRects(for: annotation, mapper: mapper, rectRole: rectRole)
                .contains(where: { $0.contains(point) }) {
                return true
            }
            // 3) 矢印／move コネクタの「線」への近接ヒット（ビュー座標）。
            //    arrow の targetRect は始点〜終点の bbox のため、ほぼ水平／垂直な矢印では
            //    極薄になり、見た目のストロークより細く当たらない。線分への距離で判定する。
            if annotation.shape == .rect, annotation.type == .move {
                return annotationLineHit(annotation, atViewPoint: point, mapper: mapper, rectRole: rectRole)
            }
            //    arrow / freehand コネクタは target 役割（single）でしか描画されない。
            guard rectRole == .target else { return false }
            return annotationLineHit(annotation, atViewPoint: point, mapper: mapper, rectRole: rectRole)
        }?.id
    }

    /// 矢印・move のコネクタ線分への近接ヒット（ビュー座標）。許容幅は描画ストローク
    /// （白ハロー 5pt + 本体 3pt）に合わせた固定 pt で、ズームに依存しない。
    /// move 注釈は移動先矩形と移動元→移動先のコネクタ矢印もヒット対象に含める。
    private func annotationLineHit(
        _ annotation: Annotation,
        atViewPoint point: CGPoint,
        mapper: CoordinateMapper,
        rectRole: AnnotationRectRole
    ) -> Bool {
        let tolerance: CGFloat = 8
        func toView(_ p: PointValue) -> CGPoint {
            mapper.imageToView(RectValue(x: p.x, y: p.y, width: 0, height: 0)).origin
        }

        switch annotation.shape {
        case .arrow:
            guard let callout = annotation.callout else { return false }
            return distanceFromPoint(point, toSegment: toView(callout.arrowStart), end: toView(callout.arrowEnd)) <= tolerance
        case .rect:
            // 移動先 ghost・コネクタは destination がこのパネルの座標空間に載っている
            // ときだけ描画される（AnnotationLayerView と対応）ため、ヒットも同条件に揃える。
            guard moveDestinationApplies(to: annotation, for: rectRole),
                  let source = rect(of: annotation, for: rectRole),
                  let dest = annotation.destinationRect else { return false }
            let s = mapper.imageToView(source)
            let d = mapper.imageToView(dest)
            // 移動先 ghost 矩形内のクリック。
            if d.contains(point) { return true }
            // 移動元中心→移動先中心のコネクタ矢印。
            let sCenter = CGPoint(x: s.midX, y: s.midY)
            let dCenter = CGPoint(x: d.midX, y: d.midY)
            return distanceFromPoint(point, toSegment: sCenter, end: dCenter) <= tolerance
        case .text:
            return false
        case .freehand:
            // 各パスセグメントへの近接ヒット（targetRect は曲線を内包する bbox のため別途線当たりが要る）。
            guard let pts = annotation.pathPoints, pts.count >= 2 else { return false }
            for i in 0..<(pts.count - 1) {
                if distanceFromPoint(point, toSegment: toView(pts[i]), end: toView(pts[i + 1])) <= tolerance {
                    return true
                }
            }
            return false
        }
    }

    /// 点 `p` から線分 `a`–`b` までの最短距離（ビュー座標）。
    private func distanceFromPoint(_ p: CGPoint, toSegment a: CGPoint, end b: CGPoint) -> CGFloat {
        let dx = b.x - a.x
        let dy = b.y - a.y
        let lengthSquared = dx * dx + dy * dy
        guard lengthSquared > 0 else { return hypot(p.x - a.x, p.y - a.y) }
        var t = ((p.x - a.x) * dx + (p.y - a.y) * dy) / lengthSquared
        t = max(0, min(1, t))
        let projX = a.x + t * dx
        let projY = a.y + t * dy
        return hypot(p.x - projX, p.y - projY)
    }

    /// 注釈の ID バッジ／ラベルの当たり判定矩形をビュー座標で返す。
    /// 描画（`AnnotationLayerView.positionedBadge` / `positionedDestinationBadge`）と同じ
    /// `BadgeLayout.outsideBadgeRect` 計算を使う。固定アンカーの近似だと、画像上端付近で
    /// 上側候補が bounds 外になりバッジが矩形の**下側**へフォールバックしたとき、
    /// 見えているバッジをクリックしても当たらない。
    private func annotationBadgeHitRects(for annotation: Annotation, mapper: CoordinateMapper, rectRole: AnnotationRectRole = .target) -> [CGRect] {
        let label = "\(annotation.status.canvasGlyph) \(project.annotationDisplayLabel(for: annotation.id))"
        // クリック許容のため描画矩形を少し広げる。
        func badgeHitRect(outside target: CGRect, label: String) -> CGRect {
            BadgeLayout.canvasBadgeRect(
                target: target,
                label: label,
                bounds: mapper.viewBounds
            ).insetBy(dx: -4, dy: -4)
        }

        switch annotation.shape {
        case .arrow:
            // arrow は target 役割（single）でのみ描画される（AnnotationLayerView と対応）。
            guard rectRole == .target, let callout = annotation.callout else { return [] }
            let start = mapper.imageToView(
                RectValue(x: callout.arrowStart.x, y: callout.arrowStart.y, width: 0, height: 0)
            ).origin
            return [badgeHitRect(outside: CGRect(origin: start, size: .zero), label: label)]
        case .text:
            // text はバッジに加えてラベル本体を origin+4 から右下へ描く。おおよそのラベル矩形も当てる。
            guard rectRole == .target, let rect = annotation.targetRect else { return [] }
            let origin = mapper.imageToView(rect).origin
            return [
                badgeHitRect(outside: CGRect(origin: origin, size: .zero), label: label),
                CGRect(x: origin.x, y: origin.y, width: 160, height: 32)
            ]
        case .rect:
            var rects: [CGRect] = []
            if let roleRect = rect(of: annotation, for: rectRole) {
                rects.append(badgeHitRect(outside: mapper.imageToView(roleRect), label: label))
            }
            // move 注釈は移動先 ghost の外側にも `A5→` バッジを持つ
            //（ghost がこのパネルに描画されるときのみ）。
            if moveDestinationApplies(to: annotation, for: rectRole), let dest = annotation.destinationRect {
                rects.append(badgeHitRect(outside: mapper.imageToView(dest), label: "\(label)→"))
            }
            return rects
        case .freehand:
            // バッジは bbox 左上角の外側に描く（AnnotationLayerView と対応・target 役割のみ）。
            guard rectRole == .target, let rect = annotation.targetRect else { return [] }
            let origin = mapper.imageToView(rect).origin
            return [badgeHitRect(outside: CGRect(origin: origin, size: .zero), label: label)]
        }
    }

    // MARK: - Multi-selection & Marquee helpers

    /// 単一または複数選択を行う（Shift キーなどのトグル操作に対応）
    func selectAnnotation(_ id: Annotation.ID?, multiSelect: Bool = false) {
        guard let id = id else {
            selectedAnnotationID = nil
            selectedAnnotationIDs.removeAll()
            return
        }
        if multiSelect {
            if selectedAnnotationIDs.contains(id) {
                selectedAnnotationIDs.remove(id)
                if selectedAnnotationID == id {
                    selectedAnnotationID = selectedAnnotationIDs.first
                }
            } else {
                selectedAnnotationIDs.insert(id)
                selectedAnnotationID = id
            }
        } else {
            selectedAnnotationIDs = [id]
            selectedAnnotationID = id
        }
    }

    /// ユーザー操作としての単体削除（Inspector のゴミ箱など）。直前の編集と削除を別の Undo ステップにする。
    func deleteAnnotationAsUndoStep(id: Annotation.ID) {
        commitUndoCheckpoint()
        deleteAnnotation(id: id)
        commitUndoCheckpoint()
    }

    /// 選択中のアノテーション（単一または複数）を一括削除する
    func deleteSelectedAnnotations() {
        // debounce（350ms）待ちの直前の編集（ドラッグ等）を先に確定する。確定しないと削除と同じ
        // Undo ステップにまとまり、Undo で編集前の状態まで戻って編集後の状態へ戻れなくなる（undo() と同じ理由）。
        commitUndoCheckpoint()
        let targets = selectedAnnotationIDs
        guard !targets.isEmpty else {
            if let singleID = selectedAnnotationID {
                deleteAnnotationAsUndoStep(id: singleID)
            }
            return
        }
        for id in targets {
            deleteAnnotation(id: id)
        }
        selectedAnnotationIDs.removeAll()
        selectedAnnotationID = nil
        commitUndoCheckpoint()
    }

    /// 指定されたビュー領域 (marqueeRect) と交差するすべての注釈を選択する
    func selectAnnotations(inViewRect viewRect: CGRect, mapper: CoordinateMapper, rectRole: AnnotationRectRole = .target, multiSelect: Bool = false) {
        guard viewRect.width > 0, viewRect.height > 0 else { return }
        var hitIDs = Set<Annotation.ID>()
        for annotation in project.annotations {
            if let roleRect = rect(of: annotation, for: rectRole) {
                let annotationViewRect = mapper.imageToView(roleRect)
                if viewRect.intersects(annotationViewRect) {
                    hitIDs.insert(annotation.id)
                }
            }
        }
        if multiSelect {
            selectedAnnotationIDs.formUnion(hitIDs)
        } else {
            selectedAnnotationIDs = hitIDs
        }
        selectedAnnotationID = selectedAnnotationIDs.first
    }
}


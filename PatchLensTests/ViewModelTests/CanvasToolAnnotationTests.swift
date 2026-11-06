import XCTest
import CoreGraphics
@testable import PatchLens

/// arrow / text ツールと ZoomInset 操作のリグレッションテスト（docs/spec/07 / 10）。
final class CanvasToolAnnotationTests: XCTestCase {

    // MARK: - Shape backward-compat: JSON without "shape" key decodes as .rect

    func testAnnotationShape_MissingKeyDefaultsToRect() throws {
        let json = """
        {
          "id": "A1",
          "type": "layout",
          "mode": "single",
          "targetRect": {"x": 10, "y": 20, "width": 80, "height": 40},
          "instruction": "",
          "priority": "medium",
          "doNotChange": false,
          "tags": [],
          "status": "confirmed"
        }
        """.data(using: .utf8)!

        let decoded = try JSONDecoder().decode(Annotation.self, from: json)
        XCTAssertEqual(decoded.shape, .rect, "missing 'shape' key must decode as .rect for backward compat")
    }

    // MARK: - Shape round-trip: .arrow and .text survive encode/decode

    func testAnnotationShape_ArrowRoundTrip() throws {
        let annotation = Annotation(
            id: "A1", type: .note, mode: .single,
            targetRect: RectValue(x: 0, y: 0, width: 10, height: 10),
            beforeRect: nil, afterRect: nil,
            callout: Callout(
                labelPosition: PointValue(x: 0, y: 0),
                arrowStart: PointValue(x: 0, y: 0),
                arrowEnd: PointValue(x: 10, y: 10)
            ),
            instruction: "",
            before: nil, after: nil,
            priority: .medium, classification: nil,
            doNotChange: false, tags: [], status: .confirmed,
            shape: .arrow
        )
        let data = try JSONEncoder().encode(annotation)
        let decoded = try JSONDecoder().decode(Annotation.self, from: data)
        XCTAssertEqual(decoded.shape, .arrow)
    }

    func testAnnotationShape_TextRoundTrip() throws {
        let annotation = Annotation(
            id: "A2", type: .note, mode: .single,
            targetRect: RectValue(x: 5, y: 5, width: 4, height: 4),
            beforeRect: nil, afterRect: nil, callout: nil,
            instruction: "label",
            before: nil, after: nil,
            priority: .low, classification: nil,
            doNotChange: false, tags: [], status: .candidate,
            shape: .text
        )
        let data = try JSONEncoder().encode(annotation)
        let decoded = try JSONDecoder().decode(Annotation.self, from: data)
        XCTAssertEqual(decoded.shape, .text)
    }

    // MARK: - addConstraintAnnotation: constraint type + doNotChange + image-coord rect

    @MainActor
    func testAddConstraintAnnotation_IdentityMapper() throws {
        let vm = ProjectViewModel()
        let mapper = CoordinateMapper(viewOrigin: .zero, zoom: 1.0, imageScale: 1.0)

        let annotation = try XCTUnwrap(vm.addConstraintAnnotation(
            from: CGPoint(x: 48, y: 32),
            to: CGPoint(x: 200, y: 80),
            mapper: mapper
        ))

        XCTAssertEqual(annotation.type, .constraint)
        XCTAssertTrue(annotation.doNotChange, "constraint must set doNotChange=true")
        XCTAssertFalse(annotation.instruction.isEmpty, "constraint must carry a non-empty instruction")
        XCTAssertEqual(annotation.status, .confirmed, "constraint is immediately exportable")
        XCTAssertEqual(vm.selectedAnnotationID, annotation.id)

        let rect = try! XCTUnwrap(annotation.targetRect)
        XCTAssertEqual(rect.x, 48, accuracy: 0.001)
        XCTAssertEqual(rect.y, 32, accuracy: 0.001)
        XCTAssertEqual(rect.width, 152, accuracy: 0.001)
        XCTAssertEqual(rect.height, 48, accuracy: 0.001)
    }

    // MARK: - addArrowAnnotation: image-coord callout + bbox + shape + selected

    /// identity mapper, start=(60,80) end=(160,180):
    /// imageStart=(60,80), imageEnd=(160,180), bbox x=60,y=80,w=100,h=100
    @MainActor
    func testAddArrowAnnotation_IdentityMapper() throws {
        let vm = ProjectViewModel()
        let mapper = CoordinateMapper(viewOrigin: .zero, zoom: 1.0, imageScale: 1.0)
        let start = CGPoint(x: 60, y: 80)
        let end   = CGPoint(x: 160, y: 180)

        let annotation = try XCTUnwrap(vm.addArrowAnnotation(from: start, to: end, mapper: mapper))

        XCTAssertEqual(annotation.shape, .arrow)
        XCTAssertEqual(vm.selectedAnnotationID, annotation.id)

        let callout = try! XCTUnwrap(annotation.callout)
        XCTAssertEqual(callout.arrowStart.x, 60, accuracy: 0.001)
        XCTAssertEqual(callout.arrowStart.y, 80, accuracy: 0.001)
        XCTAssertEqual(callout.arrowEnd.x,  160, accuracy: 0.001)
        XCTAssertEqual(callout.arrowEnd.y,  180, accuracy: 0.001)

        // bbox = min(60,160) .. delta=100
        let rect = try! XCTUnwrap(annotation.targetRect)
        XCTAssertEqual(rect.x,      60,  accuracy: 0.001, "bbox origin x")
        XCTAssertEqual(rect.y,      80,  accuracy: 0.001, "bbox origin y")
        XCTAssertEqual(rect.width,  100, accuracy: 0.001, "bbox width")
        XCTAssertEqual(rect.height, 100, accuracy: 0.001, "bbox height")
    }

    /// zoom=2 mapper, start=(100,200) end=(200,300):
    /// imageStart=(50,100), imageEnd=(100,150), bbox x=50,y=100,w=50,h=50
    @MainActor
    func testAddArrowAnnotation_ZoomMapper() throws {
        let vm = ProjectViewModel()
        let mapper = CoordinateMapper(viewOrigin: .zero, zoom: 2.0, imageScale: 1.0)
        let start = CGPoint(x: 100, y: 200)
        let end   = CGPoint(x: 200, y: 300)

        let annotation = try XCTUnwrap(vm.addArrowAnnotation(from: start, to: end, mapper: mapper))

        let callout = try! XCTUnwrap(annotation.callout)
        XCTAssertEqual(callout.arrowStart.x, 50,  accuracy: 0.001)
        XCTAssertEqual(callout.arrowStart.y, 100, accuracy: 0.001)
        XCTAssertEqual(callout.arrowEnd.x,  100,  accuracy: 0.001)
        XCTAssertEqual(callout.arrowEnd.y,  150,  accuracy: 0.001)

        let rect = try! XCTUnwrap(annotation.targetRect)
        XCTAssertEqual(rect.x,      50,  accuracy: 0.001)
        XCTAssertEqual(rect.y,      100, accuracy: 0.001)
        XCTAssertEqual(rect.width,  50,  accuracy: 0.001)
        XCTAssertEqual(rect.height, 50,  accuracy: 0.001)
    }

    // MARK: - addArrowAnnotation: sequential IDs

    @MainActor
    func testAddArrowAnnotation_SequentialIDs() throws {
        let vm = ProjectViewModel()
        let mapper = CoordinateMapper()
        let a1 = try XCTUnwrap(vm.addArrowAnnotation(from: .zero, to: CGPoint(x: 10, y: 10), mapper: mapper))
        let a2 = try XCTUnwrap(vm.addArrowAnnotation(from: .zero, to: CGPoint(x: 20, y: 20), mapper: mapper))
        XCTAssertEqual(a1.id, "A1")
        XCTAssertEqual(a2.id, "A2")
        XCTAssertEqual(vm.project.annotations.count, 2)
    }

    // MARK: - addTextAnnotation: shape + small rect + selected + empty instruction

    /// identity mapper, click=(100,200): targetRect = (100,200,4,4)
    @MainActor
    func testAddTextAnnotation_IdentityMapper() throws {
        let vm = ProjectViewModel()
        let mapper = CoordinateMapper(viewOrigin: .zero, zoom: 1.0, imageScale: 1.0)

        let annotation = try XCTUnwrap(vm.addTextAnnotation(atViewPoint: CGPoint(x: 100, y: 200), mapper: mapper))

        XCTAssertEqual(annotation.shape, .text)
        XCTAssertEqual(vm.selectedAnnotationID, annotation.id)
        XCTAssertEqual(annotation.instruction, "", "instruction must start empty")

        let rect = try! XCTUnwrap(annotation.targetRect)
        XCTAssertEqual(rect.x,      100, accuracy: 0.001, "origin x == click x")
        XCTAssertEqual(rect.y,      200, accuracy: 0.001, "origin y == click y")
        XCTAssertEqual(rect.width,    4, accuracy: 0.001, "small rect width == 4")
        XCTAssertEqual(rect.height,   4, accuracy: 0.001, "small rect height == 4")
    }

    /// zoom=2 mapper, click=(60,100): imageOrigin=(30,50), targetRect=(30,50,4,4)
    @MainActor
    func testAddTextAnnotation_ZoomMapper() throws {
        let vm = ProjectViewModel()
        let mapper = CoordinateMapper(viewOrigin: .zero, zoom: 2.0, imageScale: 1.0)

        let annotation = try XCTUnwrap(vm.addTextAnnotation(atViewPoint: CGPoint(x: 60, y: 100), mapper: mapper))

        let rect = try! XCTUnwrap(annotation.targetRect)
        XCTAssertEqual(rect.x,  30, accuracy: 0.001)
        XCTAssertEqual(rect.y,  50, accuracy: 0.001)
        XCTAssertEqual(rect.width,  4, accuracy: 0.001)
        XCTAssertEqual(rect.height, 4, accuracy: 0.001)
    }

    // MARK: - toolAllowsObjectGrab: which tools allow grabbing existing objects

    /// 移動（select）ツール以外の作成系ツールでもオブジェクトを掴める。
    @MainActor
    func testToolAllowsObjectGrab_CreationToolsAllowed() {
        let vm = ProjectViewModel()
        for tool in [CanvasTool.select, .pin, .rectangle, .arrow, .text, .zoomInset, .constraint] {
            XCTAssertTrue(vm.toolAllowsObjectGrab(tool), "\(tool) は既存オブジェクトの掴み移動を許す")
        }
    }

    /// 専用ドラッグ挙動を持つ relation / pan / move / freehand は掴み対象外。
    @MainActor
    func testToolAllowsObjectGrab_SpecialToolsExcluded() {
        let vm = ProjectViewModel()
        for tool in [CanvasTool.relation, .pan, .move, .freehand] {
            XCTAssertFalse(vm.toolAllowsObjectGrab(tool), "\(tool) は専用ドラッグ挙動のため掴み対象外")
        }
    }

    // MARK: - Shape round-trip: .freehand + pathPoints survive encode/decode

    func testAnnotationShape_FreehandRoundTrip() throws {
        let annotation = Annotation(
            id: "A3", type: .note, mode: .single,
            targetRect: RectValue(x: 0, y: 0, width: 30, height: 20),
            beforeRect: nil, afterRect: nil, callout: nil,
            instruction: "scribble",
            before: nil, after: nil,
            priority: .medium, classification: nil,
            doNotChange: false, tags: [], status: .candidate,
            shape: .freehand,
            pathPoints: [PointValue(x: 0, y: 0), PointValue(x: 30, y: 20)]
        )
        let data = try JSONEncoder().encode(annotation)
        let decoded = try JSONDecoder().decode(Annotation.self, from: data)
        XCTAssertEqual(decoded.shape, .freehand)
        XCTAssertEqual(decoded.pathPoints?.count, 2)
        XCTAssertEqual(try XCTUnwrap(decoded.pathPoints?.last).x, 30, accuracy: 0.001)
    }

    // MARK: - addFreehandAnnotation: bbox targetRect + simplified pathPoints + shape

    /// identity mapper の軌跡 → 画像座標の点列を保持し、targetRect は bbox。
    @MainActor
    func testAddFreehandAnnotation_BBoxAndShape() throws {
        let vm = ProjectViewModel()
        let mapper = CoordinateMapper(viewOrigin: .zero, zoom: 1.0, imageScale: 1.0)
        let points = [
            CGPoint(x: 100, y: 200),
            CGPoint(x: 140, y: 180),
            CGPoint(x: 220, y: 260),
            CGPoint(x: 180, y: 300)
        ]

        let annotation = try XCTUnwrap(vm.addFreehandAnnotation(viewPoints: points, mapper: mapper))

        XCTAssertEqual(annotation.shape, .freehand)
        XCTAssertEqual(annotation.type, .note)
        XCTAssertEqual(vm.selectedAnnotationID, annotation.id)
        XCTAssertGreaterThanOrEqual(annotation.pathPoints?.count ?? 0, 2)

        let rect = try XCTUnwrap(annotation.targetRect)
        XCTAssertEqual(rect.x,      100, accuracy: 0.001, "bbox minX")
        XCTAssertEqual(rect.y,      180, accuracy: 0.001, "bbox minY")
        XCTAssertEqual(rect.width,  120, accuracy: 0.001, "bbox width = 220-100")
        XCTAssertEqual(rect.height, 120, accuracy: 0.001, "bbox height = 300-180")
    }

    /// 点が 2 未満（タップ相当）の軌跡では注釈を作らない。
    @MainActor
    func testAddFreehandAnnotation_TooFewPointsReturnsNil() {
        let vm = ProjectViewModel()
        let mapper = CoordinateMapper()
        XCTAssertNil(vm.addFreehandAnnotation(viewPoints: [CGPoint(x: 10, y: 10)], mapper: mapper))
        XCTAssertEqual(vm.project.annotations.count, 0)
    }

    /// F1: タップ相当（2 点がほぼ同一 = 実質 0×0）では無効な孤立注釈を作らない。
    @MainActor
    func testAddFreehandAnnotation_DegenerateTapReturnsNil() {
        let vm = ProjectViewModel()
        let mapper = CoordinateMapper(viewOrigin: .zero, zoom: 1.0, imageScale: 1.0)
        // DragGesture(minimumDistance:0) のタップで起こる「同一点 2 つ」を再現。
        let points = [CGPoint(x: 50, y: 50), CGPoint(x: 50, y: 50)]
        XCTAssertNil(vm.addFreehandAnnotation(viewPoints: points, mapper: mapper))
        XCTAssertEqual(vm.project.annotations.count, 0, "0×0 注釈を生成しない")
    }

    /// F2: bbox は間引き前の生点列から算出され、折り返しストロークでも実際の描画領域を覆う。
    /// (0,0)→(100,0)→(10,0) の折り返しでも、bbox 幅は生点列の 100 のままであるべき。
    @MainActor
    func testAddFreehandAnnotation_BBoxFromRawPointsCoversBacktrack() throws {
        let vm = ProjectViewModel()
        let mapper = CoordinateMapper(viewOrigin: .zero, zoom: 1.0, imageScale: 1.0)
        let points = [CGPoint(x: 0, y: 0), CGPoint(x: 100, y: 0), CGPoint(x: 10, y: 0)]

        let annotation = try XCTUnwrap(vm.addFreehandAnnotation(viewPoints: points, mapper: mapper))
        let rect = try XCTUnwrap(annotation.targetRect)
        XCTAssertEqual(rect.width, 100, accuracy: 0.001, "bbox は生点列の水平拡がり 100 を覆う（間引き後の 10 ではない）")
        // pathPoints 自体は間引かれている（presentation 最適化）。
        XCTAssertLessThanOrEqual(annotation.pathPoints?.count ?? 99, points.count)
    }

    /// F3: freehand は single モード専用。beforeAfter モードでは生成しない。
    @MainActor
    func testAddFreehandAnnotation_NonSingleModeReturnsNil() {
        let vm = ProjectViewModel()
        vm.project.mode = .beforeAfter
        let mapper = CoordinateMapper(viewOrigin: .zero, zoom: 1.0, imageScale: 1.0)
        let points = [CGPoint(x: 100, y: 200), CGPoint(x: 220, y: 300)]
        XCTAssertNil(vm.addFreehandAnnotation(viewPoints: points, mapper: mapper))
        XCTAssertEqual(vm.project.annotations.count, 0, "single モード以外では作成しない")
    }

    /// Douglas–Peucker: ほぼ直線上の中間点は間引かれ、端点は残る。
    @MainActor
    func testSimplifyPath_RemovesCollinearMidpoints() throws {
        let pts = (0...10).map { PointValue(x: CGFloat($0) * 10, y: 0) }
        let simplified = ProjectViewModel.simplifyPath(pts, epsilon: 2.0)
        XCTAssertEqual(simplified.count, 2, "直線上の点は両端のみに間引かれる")
        XCTAssertEqual(try XCTUnwrap(simplified.first).x, 0, accuracy: 0.001)
        XCTAssertEqual(try XCTUnwrap(simplified.last).x, 100, accuracy: 0.001)
    }

    /// freehand はパスセグメントへの近接でヒットする（targetRect は曲線を内包する bbox のため）。
    @MainActor
    func testAnnotationID_HitsFreehandLine() throws {
        let vm = ProjectViewModel()
        let mapper = CoordinateMapper(viewOrigin: .zero, zoom: 1.0, imageScale: 1.0)
        // 対角線の軌跡。bbox 内だが線から離れた点は非ヒット、線近傍はヒット。
        let annotation = try XCTUnwrap(vm.addFreehandAnnotation(
            viewPoints: [CGPoint(x: 100, y: 100), CGPoint(x: 300, y: 300)], mapper: mapper))

        let onLine = vm.annotationID(atViewPoint: CGPoint(x: 200, y: 202), mapper: mapper)
        XCTAssertEqual(onLine, annotation.id, "曲線近傍でヒットする")
    }

    // MARK: - annotationID hit test: ID badge / label region is included

    /// rect 注釈の左上角からはみ出す ID バッジ領域のクリックでもヒットする。
    @MainActor
    func testAnnotationID_HitsBadgeOutsideTargetRect() throws {
        let vm = ProjectViewModel()
        let mapper = CoordinateMapper(viewOrigin: .zero, zoom: 1.0, imageScale: 1.0)
        // targetRect (100,100,80,40)。バッジは左上角 (100,100) を中心に置かれる。
        let rect = try XCTUnwrap(vm.addRectangleAnnotation(
            from: CGPoint(x: 100, y: 100), to: CGPoint(x: 180, y: 140), mapper: mapper))

        // 矩形の外（角の左上 10pt）= バッジ領域内。
        let hitOutsideRect = vm.annotationID(atViewPoint: CGPoint(x: 90, y: 92), mapper: mapper)
        XCTAssertEqual(hitOutsideRect, rect.id, "矩形外でもバッジ領域なら選択できる")

        // バッジからも矩形からも離れた点はヒットしない。
        let miss = vm.annotationID(atViewPoint: CGPoint(x: 60, y: 60), mapper: mapper)
        XCTAssertNil(miss, "バッジ・矩形いずれにも含まれない点は非ヒット")
    }

    /// arrow 注釈は始点に置かれた ID バッジ領域のクリックでヒットする。
    @MainActor
    func testAnnotationID_HitsArrowBadgeAtStart() throws {
        let vm = ProjectViewModel()
        let mapper = CoordinateMapper(viewOrigin: .zero, zoom: 1.0, imageScale: 1.0)
        let arrow = try XCTUnwrap(vm.addArrowAnnotation(
            from: CGPoint(x: 200, y: 200), to: CGPoint(x: 260, y: 205), mapper: mapper))

        // 描画（AnnotationLayerView.positionedBadge）と同じ BadgeLayout 計算でバッジ位置を求め、
        // その中心クリックでヒットすること（描画とヒットテストの一致）を検証する。
        // bbox は薄い (h=5) ため、バッジが無いと始点付近は当てにくい。
        let label = vm.project.annotationDisplayLabel(for: arrow.id)
        let badge = BadgeLayout.outsideBadgeRect(
            target: CGRect(origin: CGPoint(x: 200, y: 200), size: .zero),
            badgeSize: BadgeLayout.estimatedBadgeSize(for: label),
            gap: 4,
            bounds: BadgeLayout.nonNegativeBounds
        )
        let hit = vm.annotationID(atViewPoint: CGPoint(x: badge.midX, y: badge.midY), mapper: mapper)
        XCTAssertEqual(hit, arrow.id, "矢印の始点バッジ領域で選択できる")
    }

    /// text 注釈は targetRect が極小(4x4)でも、ラベル領域のクリックでヒットする。
    @MainActor
    func testAnnotationID_HitsTextLabelRegion() throws {
        let vm = ProjectViewModel()
        let mapper = CoordinateMapper(viewOrigin: .zero, zoom: 1.0, imageScale: 1.0)
        let text = try XCTUnwrap(vm.addTextAnnotation(atViewPoint: CGPoint(x: 300, y: 300), mapper: mapper))

        // ラベルは origin+(4,4) から右下へ広がる。targetRect(4x4) の外側でもヒットする。
        let hit = vm.annotationID(atViewPoint: CGPoint(x: 350, y: 312), mapper: mapper)
        XCTAssertEqual(hit, text.id, "text ラベル領域で選択できる")
    }

    // MARK: - annotationID hit test: thin arrow is selectable along its line

    /// ほぼ水平な矢印（bbox の高さが極薄）でも、線上のクリックでヒットする。
    /// 従来は bbox 依存で線中央を外すと当たらなかった（本修正の核心）。
    @MainActor
    func testAnnotationID_HitsNearlyHorizontalArrowLine() throws {
        let vm = ProjectViewModel()
        let mapper = CoordinateMapper(viewOrigin: .zero, zoom: 1.0, imageScale: 1.0)
        // start=(100,200) end=(300,202): bbox 高さ 2px（極薄）。
        let arrow = try XCTUnwrap(vm.addArrowAnnotation(
            from: CGPoint(x: 100, y: 200), to: CGPoint(x: 300, y: 202), mapper: mapper))

        // 線の中央付近 (200,201±) を、bbox を外す位置でクリック。
        let onLine = vm.annotationID(atViewPoint: CGPoint(x: 200, y: 205), mapper: mapper)
        XCTAssertEqual(onLine, arrow.id, "薄い矢印でも線への近接でヒットする")

        // 線から十分離れた点はヒットしない。
        let off = vm.annotationID(atViewPoint: CGPoint(x: 200, y: 240), mapper: mapper)
        XCTAssertNil(off, "線から離れた点は非ヒット")
    }

    /// ほぼ垂直な矢印（bbox の幅が極薄）でも、線上のクリックでヒットする。
    @MainActor
    func testAnnotationID_HitsNearlyVerticalArrowLine() throws {
        let vm = ProjectViewModel()
        let mapper = CoordinateMapper(viewOrigin: .zero, zoom: 1.0, imageScale: 1.0)
        let arrow = try XCTUnwrap(vm.addArrowAnnotation(
            from: CGPoint(x: 200, y: 100), to: CGPoint(x: 203, y: 300), mapper: mapper))

        let onLine = vm.annotationID(atViewPoint: CGPoint(x: 205, y: 200), mapper: mapper)
        XCTAssertEqual(onLine, arrow.id, "薄い縦矢印でも線への近接でヒットする")
    }

    // MARK: - ZoomInset ops: sequential IDs Z1, Z2

    @MainActor
    func testAddZoomInset_SequentialIDs() {
        let vm = ProjectViewModel()
        let mapper = CoordinateMapper()

        let z1 = vm.addZoomInset(from: .zero, to: CGPoint(x: 100, y: 100), mapper: mapper)
        let z2 = vm.addZoomInset(from: .zero, to: CGPoint(x: 200, y: 200), mapper: mapper)

        XCTAssertEqual(z1.id, "Z1")
        XCTAssertEqual(z2.id, "Z2")
        XCTAssertEqual(vm.project.zoomInsets.count, 2)
    }

    // MARK: - ZoomInset ops: afterCropRect in image coords

    /// identity mapper, start=(40,60) end=(140,160):
    /// viewRect = (40,60,100,100) → cropRect = (40,60,100,100)
    @MainActor
    func testAddZoomInset_AfterCropRect_IdentityMapper() {
        let vm = ProjectViewModel()
        let mapper = CoordinateMapper(viewOrigin: .zero, zoom: 1.0, imageScale: 1.0)

        let inset = vm.addZoomInset(from: CGPoint(x: 40, y: 60), to: CGPoint(x: 140, y: 160), mapper: mapper)

        let crop = try! XCTUnwrap(inset.afterCropRect)
        XCTAssertEqual(crop.x,      40,  accuracy: 0.001)
        XCTAssertEqual(crop.y,      60,  accuracy: 0.001)
        XCTAssertEqual(crop.width,  100, accuracy: 0.001)
        XCTAssertEqual(crop.height, 100, accuracy: 0.001)
        XCTAssertNil(inset.beforeCropRect, "single-mode addZoomInset must store in afterCropRect only")
    }

    /// variants パネル（rectRole=.variant(key)）では variantCropRects に格納し、
    /// before/afterCropRect は nil のまま（別パネルの座標を after の切り出しに流用しない）。
    @MainActor
    func testAddZoomInset_VariantRole_StoresVariantCropRects() {
        let vm = ProjectViewModel()
        let mapper = CoordinateMapper(viewOrigin: .zero, zoom: 1.0, imageScale: 1.0)

        let inset = vm.addZoomInset(
            from: CGPoint(x: 40, y: 60), to: CGPoint(x: 140, y: 160),
            mapper: mapper, rectRole: .variant(key: "v2")
        )

        XCTAssertNil(inset.beforeCropRect, "variant 役割では beforeCropRect に入れない")
        XCTAssertNil(inset.afterCropRect, "variant 役割では afterCropRect に入れない")
        let variantCrop = try! XCTUnwrap(inset.variantCropRects?.first)
        XCTAssertEqual(variantCrop.variantKey, "v2")
        XCTAssertEqual(variantCrop.cropRect.x,      40,  accuracy: 0.001)
        XCTAssertEqual(variantCrop.cropRect.y,      60,  accuracy: 0.001)
        XCTAssertEqual(variantCrop.cropRect.width,  100, accuracy: 0.001)
        XCTAssertEqual(variantCrop.cropRect.height, 100, accuracy: 0.001)
    }

    /// zoom=2 mapper, start=(80,120) end=(180,220):
    /// viewRect=(80,120,100,100) → cropRect=(40,60,50,50)
    @MainActor
    func testAddZoomInset_AfterCropRect_ZoomMapper() {
        let vm = ProjectViewModel()
        let mapper = CoordinateMapper(viewOrigin: .zero, zoom: 2.0, imageScale: 1.0)

        let inset = vm.addZoomInset(from: CGPoint(x: 80, y: 120), to: CGPoint(x: 180, y: 220), mapper: mapper)

        let crop = try! XCTUnwrap(inset.afterCropRect)
        XCTAssertEqual(crop.x,      40,  accuracy: 0.001)
        XCTAssertEqual(crop.y,      60,  accuracy: 0.001)
        XCTAssertEqual(crop.width,  50,  accuracy: 0.001)
        XCTAssertEqual(crop.height, 50,  accuracy: 0.001)
    }

    // MARK: - ZoomInset ops: default magnification

    @MainActor
    func testAddZoomInset_DefaultMagnification() {
        let vm = ProjectViewModel()
        let mapper = CoordinateMapper()
        let inset = vm.addZoomInset(from: .zero, to: CGPoint(x: 50, y: 50), mapper: mapper)
        XCTAssertEqual(inset.magnification, 2.5, accuracy: 0.001)
    }

    // MARK: - ZoomInset ops: deleteZoomInset removes the right inset

    @MainActor
    func testDeleteZoomInset_RemovesCorrectOne() {
        let vm = ProjectViewModel()
        let mapper = CoordinateMapper()
        let z1 = vm.addZoomInset(from: .zero, to: CGPoint(x: 10, y: 10), mapper: mapper)
        let z2 = vm.addZoomInset(from: .zero, to: CGPoint(x: 20, y: 20), mapper: mapper)

        vm.deleteZoomInset(id: z1.id)

        XCTAssertEqual(vm.project.zoomInsets.count, 1)
        XCTAssertEqual(vm.project.zoomInsets.first?.id, z2.id)
    }

    // MARK: - ZoomInset ops: updateZoomInsetCaption mutates the right one

    @MainActor
    func testUpdateZoomInsetCaption_MutatesCorrectInset() {
        let vm = ProjectViewModel()
        let mapper = CoordinateMapper()
        let z1 = vm.addZoomInset(from: .zero, to: CGPoint(x: 10, y: 10), mapper: mapper)
        let z2 = vm.addZoomInset(from: .zero, to: CGPoint(x: 20, y: 20), mapper: mapper)

        vm.updateZoomInsetCaption("Detail view", for: z1.id)

        let updated = vm.project.zoomInsets.first { $0.id == z1.id }
        let untouched = vm.project.zoomInsets.first { $0.id == z2.id }
        XCTAssertEqual(updated?.caption, "Detail view")
        XCTAssertNil(untouched?.caption, "sibling inset caption must remain nil")
    }

    @MainActor
    func testUpdateZoomInsetCaption_EmptyStringClearsCaption() {
        let vm = ProjectViewModel()
        let mapper = CoordinateMapper()
        let z1 = vm.addZoomInset(from: .zero, to: CGPoint(x: 10, y: 10), mapper: mapper)
        vm.updateZoomInsetCaption("Hello", for: z1.id)
        vm.updateZoomInsetCaption("", for: z1.id)

        let updated = vm.project.zoomInsets.first { $0.id == z1.id }
        XCTAssertNil(updated?.caption, "empty string must clear caption to nil")
    }

    // MARK: - ZoomInset ops: updateZoomInsetMagnification mutates the right one

    @MainActor
    func testUpdateZoomInsetMagnification_MutatesCorrectInset() {
        let vm = ProjectViewModel()
        let mapper = CoordinateMapper()
        let z1 = vm.addZoomInset(from: .zero, to: CGPoint(x: 10, y: 10), mapper: mapper)
        let z2 = vm.addZoomInset(from: .zero, to: CGPoint(x: 20, y: 20), mapper: mapper)

        vm.updateZoomInsetMagnification(4.0, for: z2.id)

        let updated = vm.project.zoomInsets.first { $0.id == z2.id }
        let untouched = vm.project.zoomInsets.first { $0.id == z1.id }
        XCTAssertEqual(updated?.magnification ?? 0, 4.0, accuracy: 0.001)
        XCTAssertEqual(untouched?.magnification ?? 0, 2.5, accuracy: 0.001, "sibling magnification must be unchanged")
    }

    // MARK: - adoptSelectToolIfObjectTapped: tap-to-select for grab-excluded tools
    // (freehand/move/correspondence/pan は toolAllowsObjectGrab=false のため、
    // ドラッグ開始時に既存オブジェクトを掴めない。タップのみで select ツールへ
    // 自動切替できることを検証する。)

    /// 注釈タップ: select へ切替わり、その注釈が選択される。
    @MainActor
    func testAdoptSelectToolIfObjectTapped_HitsAnnotation_SwitchesToSelectAndSelects() throws {
        let vm = ProjectViewModel()
        let mapper = CoordinateMapper(viewOrigin: .zero, zoom: 1.0, imageScale: 1.0)
        let rect = try XCTUnwrap(vm.addRectangleAnnotation(
            from: CGPoint(x: 100, y: 100), to: CGPoint(x: 180, y: 140), mapper: mapper))
        vm.selectTool(.move)

        let hit = vm.adoptSelectToolIfObjectTapped(
            atViewPoint: CGPoint(x: 120, y: 120), mapper: mapper, rectRole: .target)

        XCTAssertTrue(hit, "注釈上のタップはヒットする")
        XCTAssertEqual(vm.canvasState.tool, .select, "ヒットしたら select ツールへ切替わる")
        XCTAssertEqual(vm.selectedAnnotationID, rect.id)
        XCTAssertNil(vm.selectedRedactionID, "注釈選択時はマスク選択をクリアする")
    }

    /// マスクタップ（target ロール）: select へ切替わり、そのマスクが選択される。
    @MainActor
    func testAdoptSelectToolIfObjectTapped_HitsRedaction_SwitchesToSelectAndSelects() {
        let vm = ProjectViewModel()
        let mapper = CoordinateMapper(viewOrigin: .zero, zoom: 1.0, imageScale: 1.0)
        let redaction = vm.addRedaction(
            from: CGPoint(x: 100, y: 100), to: CGPoint(x: 180, y: 140), mapper: mapper)
        vm.selectTool(.freehand)

        let hit = vm.adoptSelectToolIfObjectTapped(
            atViewPoint: CGPoint(x: 120, y: 120), mapper: mapper, rectRole: .target)

        XCTAssertTrue(hit, "マスク上のタップはヒットする")
        XCTAssertEqual(vm.canvasState.tool, .select, "ヒットしたら select ツールへ切替わる")
        XCTAssertEqual(vm.selectedRedactionID, redaction.id)
        XCTAssertNil(vm.selectedAnnotationID, "マスク選択時は注釈選択をクリアする")
    }

    /// 他のパネルに向けたマスクは、そのパネル以外のロールでは無視する（docs/spec/07 画像ごとのマスク）。
    @MainActor
    func testAdoptSelectToolIfObjectTapped_OtherPanelMask_IgnoresRedaction() {
        let vm = ProjectViewModel()
        let mapper = CoordinateMapper(viewOrigin: .zero, zoom: 1.0, imageScale: 1.0)
        vm.addRedaction(from: CGPoint(x: 100, y: 100), to: CGPoint(x: 180, y: 140), mapper: mapper,
                        imageRef: ImageRef(kind: .role, value: "after"))
        // addRedaction は生成時に自身を選択状態にする（既存仕様）。ここでは
        // adoptSelectToolIfObjectTapped が「何もしない」ことを検証したいので、
        // 呼び出し直前に選択状態を明示的にリセットしておく。
        vm.selectedRedactionID = nil
        vm.selectTool(.move)

        let hit = vm.adoptSelectToolIfObjectTapped(
            atViewPoint: CGPoint(x: 120, y: 120), mapper: mapper, rectRole: .before)

        XCTAssertFalse(hit, "before パネルでは after に向けたマスクを無視する")
        XCTAssertEqual(vm.canvasState.tool, .move, "ヒットなしならツールは不変")
        XCTAssertNil(vm.selectedRedactionID, "ヒットなしなら選択状態も変化しない")
    }

    /// 画像指定の無い（全画像向けの）マスクは、どのパネルでもヒットする。
    @MainActor
    func testAdoptSelectToolIfObjectTapped_AllImagesMask_HitsOnAnyPanel() {
        let vm = ProjectViewModel()
        let mapper = CoordinateMapper(viewOrigin: .zero, zoom: 1.0, imageScale: 1.0)
        let redaction = vm.addRedaction(from: CGPoint(x: 100, y: 100), to: CGPoint(x: 180, y: 140), mapper: mapper)
        vm.selectedRedactionID = nil
        vm.selectTool(.move)

        XCTAssertTrue(vm.adoptSelectToolIfObjectTapped(
            atViewPoint: CGPoint(x: 120, y: 120), mapper: mapper, rectRole: .before))
        XCTAssertEqual(vm.canvasState.tool, .select)
        XCTAssertEqual(vm.selectedRedactionID, redaction.id)
    }

    /// 空白タップ: 何もヒットせず、状態は不変。
    @MainActor
    func testAdoptSelectToolIfObjectTapped_EmptyArea_NoOpReturnsFalse() {
        let vm = ProjectViewModel()
        let mapper = CoordinateMapper(viewOrigin: .zero, zoom: 1.0, imageScale: 1.0)
        vm.selectTool(.correspondence)

        let hit = vm.adoptSelectToolIfObjectTapped(
            atViewPoint: CGPoint(x: 999, y: 999), mapper: mapper, rectRole: .target)

        XCTAssertFalse(hit)
        XCTAssertEqual(vm.canvasState.tool, .correspondence, "ヒットなしならツールは不変")
        XCTAssertNil(vm.selectedAnnotationID)
        XCTAssertNil(vm.selectedRedactionID)
    }

    /// select への切替えは selectTool(_:) を経由するため、correspondence の
    /// 2段階作成フローの pending 参照もあわせてクリアされる。
    @MainActor
    func testAdoptSelectToolIfObjectTapped_ClearsPendingCorrespondenceReference() {
        let vm = ProjectViewModel()
        let mapper = CoordinateMapper(viewOrigin: .zero, zoom: 1.0, imageScale: 1.0)
        vm.addRectangleAnnotation(
            from: CGPoint(x: 100, y: 100), to: CGPoint(x: 180, y: 140), mapper: mapper)
        vm.selectTool(.correspondence)
        vm.pendingCorrespondenceReference = CorrespondenceEndpoint(
            imageRef: ImageRef(kind: .role, value: "source"),
            rect: RectValue(x: 0, y: 0, width: 10, height: 10)
        )

        let hit = vm.adoptSelectToolIfObjectTapped(
            atViewPoint: CGPoint(x: 120, y: 120), mapper: mapper, rectRole: .target)

        XCTAssertTrue(hit)
        XCTAssertNil(vm.pendingCorrespondenceReference, "selectTool 経由の切替えで pending 参照をクリアする")
    }
}

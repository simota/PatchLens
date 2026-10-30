import XCTest
import CoreGraphics
@testable import PatchLens

/// variants モード（docs/spec/16）の ViewModel ロジックのユニットテスト。
/// - variantRect 追加・更新・削除
/// - 複数パネルへの同一注釈リンク（ID 連携）
/// - パネル別 CoordinateMapper による座標系の独立性
final class VariantsViewModelTests: XCTestCase {

    // MARK: - fixtures

    /// 1:1 zoom / origin=zero のテスト用 CoordinateMapper（ViewCoord ≡ ImageCoord）。
    private func identityMapper() -> CoordinateMapper {
        CoordinateMapper(viewOrigin: .zero, zoom: 1.0, imageScale: 1.0)
    }

    @MainActor
    private func makeWebAppProject() async throws -> ProjectViewModel {
        let vm = ProjectViewModel()
        vm.newProject(mode: .variants)
        // Web パネルを手動で挿入（importImageAsNewVariant は IO を必要とするため、
        // 直接 project.images を操作してキャッシュも入れる）。
        let webAsset = ImageAsset(
            id: "v1", role: .source,
            path: "/dev/null/web.png", width: 1440, height: 900, scale: 2,
            variant: VariantRef(key: "v1", label: "Web")
        )
        let appAsset = ImageAsset(
            id: "v2", role: .source,
            path: "/dev/null/app.png", width: 1170, height: 2532, scale: 3,
            variant: VariantRef(key: "v2", label: "App")
        )
        vm.project.images = [webAsset, appAsset]
        vm.project.mode = .variants
        return vm
    }

    // MARK: - EditorMode

    @MainActor
    func testNewProject_variants_setsEditorModeVariants() {
        let vm = ProjectViewModel()
        vm.newProject(mode: .variants)
        XCTAssertEqual(vm.editorMode, .variants)
    }

    @MainActor
    func testNewProject_single_setsEditorModeSingle() {
        let vm = ProjectViewModel()
        vm.newProject(mode: .single)
        XCTAssertEqual(vm.editorMode, .single)
    }

    @MainActor
    func testNewProject_beforeAfter_setsEditorModeBeforeAfter() {
        let vm = ProjectViewModel()
        vm.newProject(mode: .beforeAfter)
        XCTAssertEqual(vm.editorMode, .beforeAfter)
    }

    // MARK: - variantAssets

    @MainActor
    func testVariantAssets_returnsOnlyImagesWithVariant() async throws {
        let vm = try await makeWebAppProject()
        // 3 件（variant なし） + 2 件（variant あり）の混在。
        let extra = ImageAsset(
            id: "extra", role: .source,
            path: "/dev/null/extra.png", width: 800, height: 600, scale: 1,
            variant: nil
        )
        vm.project.images.append(extra)
        XCTAssertEqual(vm.variantAssets.count, 2)
        XCTAssertTrue(vm.variantAssets.allSatisfy { $0.variant != nil })
    }

    // MARK: - addVariantRectAnnotation

    @MainActor
    func testAddVariantRect_createsAnnotationWithVariantsMode() async throws {
        let vm = try await makeWebAppProject()
        let mapper = identityMapper()
        let viewRect = CGRect(x: 100, y: 50, width: 200, height: 80)

        let ann = try XCTUnwrap(vm.addVariantRectAnnotation(viewRect: viewRect, variantKey: "v1", mapper: mapper))

        XCTAssertEqual(ann.mode, .variants)
        XCTAssertNil(ann.targetRect, "variants 注釈は targetRect を持たない")
        XCTAssertEqual(ann.variantRects?.count, 1)
        XCTAssertEqual(ann.variantRects?.first?.variantKey, "v1")
        // identity mapper なので imageRect ≡ viewRect。
        XCTAssertEqual(ann.variantRects?.first?.rect, RectValue(x: 100, y: 50, width: 200, height: 80))
        XCTAssertEqual(vm.selectedAnnotationID, ann.id)
        XCTAssertEqual(vm.activeVariantKey, "v1")
    }

    // MARK: - addOrUpdateVariantRect（ID ��携）

    @MainActor
    func testAddOrUpdateVariantRect_linksSecondPanelToSameAnnotation() async throws {
        let vm = try await makeWebAppProject()
        let mapper = identityMapper()

        // まず Web パネルに注釈を作成する。
        let ann = try XCTUnwrap(vm.addVariantRectAnnotation(
            viewRect: CGRect(x: 640, y: 120, width: 420, height: 56),
            variantKey: "v1",
            mapper: mapper
        ))

        // 同一注釈に App パネルの rect を追加する（ID 連携）。
        vm.addOrUpdateVariantRect(
            annotationID: ann.id,
            variantKey: "v2",
            viewRect: CGRect(x: 32, y: 880, width: 1106, height: 96),
            mapper: mapper
        )

        let updated = vm.project.annotations.first { $0.id == ann.id }
        XCTAssertEqual(updated?.variantRects?.count, 2, "2 パネルに紐づいた単一注釈")
        let keys = updated?.variantRects?.map(\.variantKey) ?? []
        XCTAssertTrue(keys.contains("v1"))
        XCTAssertTrue(keys.contains("v2"))
    }

    @MainActor
    func testAddOrUpdateVariantRect_updatesExistingEntryForSameKey() async throws {
        let vm = try await makeWebAppProject()
        let mapper = identityMapper()

        let ann = try XCTUnwrap(vm.addVariantRectAnnotation(
            viewRect: CGRect(x: 0, y: 0, width: 100, height: 50),
            variantKey: "v1",
            mapper: mapper
        ))
        // 同じ v1 を上書き（矩形を変更）。
        vm.addOrUpdateVariantRect(
            annotationID: ann.id,
            variantKey: "v1",
            viewRect: CGRect(x: 10, y: 10, width: 200, height: 80),
            mapper: mapper
        )

        let updated = vm.project.annotations.first { $0.id == ann.id }
        XCTAssertEqual(updated?.variantRects?.count, 1, "上書きのため件数は増えない")
        XCTAssertEqual(updated?.variantRects?.first?.rect.x, 10)
        XCTAssertEqual(updated?.variantRects?.first?.rect.width, 200)
    }

    // MARK: - moveVariantRect

    @MainActor
    func testMoveVariantRect_MovesOnlySpecifiedPanelRect() async throws {
        let vm = try await makeWebAppProject()
        let webMapper = CoordinateMapper(viewOrigin: .zero, zoom: 1.0, imageScale: 1.0)
        let appMapper = CoordinateMapper(viewOrigin: .zero, zoom: 2.0, imageScale: 1.0)

        let ann = try XCTUnwrap(vm.addVariantRectAnnotation(
            viewRect: CGRect(x: 10, y: 20, width: 100, height: 50),
            variantKey: "v1",
            mapper: webMapper
        ))
        vm.addOrUpdateVariantRect(
            annotationID: ann.id,
            variantKey: "v2",
            viewRect: CGRect(x: 200, y: 300, width: 80, height: 40),
            mapper: appMapper
        )

        vm.moveVariantRect(
            annotationID: ann.id,
            variantKey: "v2",
            viewTranslation: CGSize(width: 20, height: 30),
            mapper: appMapper
        )

        let moved = try XCTUnwrap(vm.project.annotations.first { $0.id == ann.id })
        let webRect = try XCTUnwrap(moved.variantRects?.first { $0.variantKey == "v1" }?.rect)
        let appRect = try XCTUnwrap(moved.variantRects?.first { $0.variantKey == "v2" }?.rect)

        XCTAssertEqual(webRect, RectValue(x: 10, y: 20, width: 100, height: 50), "別 variant の rect は動かさない")
        XCTAssertEqual(appRect.x, 110, accuracy: 0.001, "zoom=2 なので view dx=20 は image dx=10")
        XCTAssertEqual(appRect.y, 165, accuracy: 0.001, "zoom=2 なので view dy=30 は image dy=15")
        XCTAssertEqual(appRect.width, 40, accuracy: 0.001)
        XCTAssertEqual(appRect.height, 20, accuracy: 0.001)
    }

    @MainActor
    func testAddMoveAnnotation_VariantsMode_StoresSourceAsVariantRect() async throws {
        let vm = try await makeWebAppProject()
        let mapper = identityMapper()

        let move = try XCTUnwrap(vm.addMoveAnnotation(
            from: CGPoint(x: 100, y: 100),
            to: CGPoint(x: 300, y: 160),
            mapper: mapper,
            rectRole: .variant(key: "v1")
        ))

        XCTAssertEqual(move.type, .move)
        XCTAssertNil(move.targetRect)
        XCTAssertEqual(move.variantRects?.count, 1)
        XCTAssertEqual(move.variantRects?.first?.variantKey, "v1")
        XCTAssertEqual(move.variantRects?.first?.rect, RectValue(x: 76, y: 84, width: 48, height: 32))
        XCTAssertEqual(move.destinationRect, RectValue(x: 276, y: 144, width: 48, height: 32))
        XCTAssertEqual(move.moveDelta?.dx ?? 0, 200, accuracy: 0.001)
        XCTAssertEqual(move.moveDelta?.dy ?? 0, 60, accuracy: 0.001)
    }

    @MainActor
    func testSetMoveDestination_VariantsMode_ConvertsExistingVariantRectToMove() async throws {
        let vm = try await makeWebAppProject()
        let mapper = identityMapper()
        let ann = try XCTUnwrap(vm.addVariantRectAnnotation(
            viewRect: CGRect(x: 100, y: 50, width: 200, height: 80),
            variantKey: "v1",
            mapper: mapper
        ))

        vm.setMoveDestination(
            toViewPoint: CGPoint(x: 400, y: 120),
            for: ann.id,
            mapper: mapper,
            rectRole: .variant(key: "v1")
        )

        let moved = try XCTUnwrap(vm.project.annotations.first { $0.id == ann.id })
        XCTAssertEqual(moved.type, .move)
        XCTAssertEqual(moved.variantRects?.first?.rect, RectValue(x: 100, y: 50, width: 200, height: 80))
        XCTAssertEqual(moved.destinationRect, RectValue(x: 300, y: 80, width: 200, height: 80))
        XCTAssertEqual(moved.moveDelta?.dx ?? 0, 200, accuracy: 0.001)
        XCTAssertEqual(moved.moveDelta?.dy ?? 0, 30, accuracy: 0.001)
    }

    // MARK: - removeVariantRect

    @MainActor
    func testRemoveVariantRect_removesSpecificPanelEntry() async throws {
        let vm = try await makeWebAppProject()
        let mapper = identityMapper()

        let ann = try XCTUnwrap(vm.addVariantRectAnnotation(
            viewRect: CGRect(x: 0, y: 0, width: 100, height: 50),
            variantKey: "v1",
            mapper: mapper
        ))
        vm.addOrUpdateVariantRect(
            annotationID: ann.id, variantKey: "v2",
            viewRect: CGRect(x: 0, y: 0, width: 50, height: 30),
            mapper: mapper
        )
        vm.removeVariantRect(annotationID: ann.id, variantKey: "v1")

        let updated = vm.project.annotations.first { $0.id == ann.id }
        XCTAssertEqual(updated?.variantRects?.count, 1)
        XCTAssertEqual(updated?.variantRects?.first?.variantKey, "v2")
    }

    /// 最後の版の rect を外しても空配列を残さない（annotations.json の `variantRects` は非空が契約）。
    @MainActor
    func testRemoveVariantRect_lastEntryNormalizesEmptyArraysToNil() async throws {
        let vm = try await makeWebAppProject()
        let ann = try XCTUnwrap(vm.addVariantRectAnnotation(
            viewRect: CGRect(x: 0, y: 0, width: 100, height: 50),
            variantKey: "v1",
            mapper: identityMapper()
        ))
        vm.updateVariantInstruction("Only on Web.", variantKey: "v1", for: ann.id)
        XCTAssertNotNil(vm.project.annotations.first { $0.id == ann.id }?.variantInstructions)

        vm.removeVariantRect(annotationID: ann.id, variantKey: "v1")

        let updated = try XCTUnwrap(vm.project.annotations.first { $0.id == ann.id })
        XCTAssertNil(updated.variantRects)
        XCTAssertNil(updated.variantInstructions)
    }

    // MARK: - variantAnnotationID（ヒットテスト）

    @MainActor
    func testVariantAnnotationID_hitsCorrectPanel() async throws {
        let vm = try await makeWebAppProject()
        let mapper = identityMapper()

        let ann = try XCTUnwrap(vm.addVariantRectAnnotation(
            viewRect: CGRect(x: 100, y: 100, width: 200, height: 100),
            variantKey: "v1",
            mapper: mapper
        ))

        // v1 パネル内ヒット。
        let hit = vm.variantAnnotationID(
            atViewPoint: CGPoint(x: 150, y: 150),
            variantKey: "v1",
            mapper: mapper
        )
        XCTAssertEqual(hit, ann.id)

        // v2 パネルには rect がないためヒットしない。
        let miss = vm.variantAnnotationID(
            atViewPoint: CGPoint(x: 150, y: 150),
            variantKey: "v2",
            mapper: mapper
        )
        XCTAssertNil(miss)
    }

    // MARK: - updateVariantInstruction

    @MainActor
    func testUpdateVariantInstruction_addAndOverride() async throws {
        let vm = try await makeWebAppProject()
        let mapper = identityMapper()
        let ann = try XCTUnwrap(vm.addVariantRectAnnotation(
            viewRect: CGRect(x: 0, y: 0, width: 100, height: 50),
            variantKey: "v1",
            mapper: mapper
        ))

        vm.updateVariantInstruction("Web-specific text", variantKey: "v1", for: ann.id)

        let updated = vm.project.annotations.first { $0.id == ann.id }
        XCTAssertEqual(updated?.variantInstructions?.count, 1)
        XCTAssertEqual(updated?.variantInstructions?.first?.instruction, "Web-specific text")

        // 上書き。
        vm.updateVariantInstruction("Updated text", variantKey: "v1", for: ann.id)
        let updated2 = vm.project.annotations.first { $0.id == ann.id }
        XCTAssertEqual(updated2?.variantInstructions?.count, 1)
        XCTAssertEqual(updated2?.variantInstructions?.first?.instruction, "Updated text")

        // 空文字で削除。
        vm.updateVariantInstruction("", variantKey: "v1", for: ann.id)
        let updated3 = vm.project.annotations.first { $0.id == ann.id }
        XCTAssertNil(updated3?.variantInstructions, "空文字は variantInstructions を削除す���")
    }

    // MARK: - パネル別 CoordinateMapper の独立性（Image Coordinate vs View Coordinate）

    @MainActor
    func testPanelMapper_coordinatesAreIndependentPerPanel() {
        // Web パネル: 1440×900、zoom=0.5 で表示。
        let webMapper = CoordinateMapper(
            viewOrigin: .zero,
            zoom: 0.5,
            imageScale: 1.0
        )
        // App パネル: 1170×2532、zoom=0.2 で表示。
        let appMapper = CoordinateMapper(
            viewOrigin: .zero,
            zoom: 0.2,
            imageScale: 1.0
        )

        // 同じビュー座標点を各パネルの Image Coordinate に変換すると異なる値になる。
        let viewRect = CGRect(x: 100, y: 100, width: 200, height: 80)
        let webImageRect = webMapper.viewToImage(viewRect)
        let appImageRect = appMapper.viewToImage(viewRect)

        XCTAssertEqual(webImageRect.x, 200, accuracy: 0.01)  // 100 / 0.5 = 200
        XCTAssertEqual(appImageRect.x, 500, accuracy: 0.01)  // 100 / 0.2 = 500
        XCTAssertNotEqual(webImageRect.x, appImageRect.x,
                          "パネル別 mapper は独立していなければならない（座標系の絶対分離）")
    }
}

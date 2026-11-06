import XCTest
import CoreGraphics
@testable import PatchLens

/// variants の版別矩形を Inspector の数値欄（画像座標 px）で精密に指定する経路。
/// single / before-after の `setAnnotationRect` と同じ検証規則を、版ごとに独立して適用する。
@MainActor
final class VariantRectNumericEditTests: XCTestCase {
    private func makeViewModel() -> (ProjectViewModel, Annotation.ID) {
        let vm = ProjectViewModel()
        vm.newProject(mode: .variants)
        vm.project.images = [
            ImageAsset(id: "v1", role: .source, path: "/dev/null/web.png", width: 1440, height: 900, scale: 2,
                       variant: VariantRef(key: "v1", label: "Web")),
            ImageAsset(id: "v2", role: .source, path: "/dev/null/app.png", width: 1170, height: 2532, scale: 3,
                       variant: VariantRef(key: "v2", label: "App")),
        ]
        let annotation = vm.addVariantRectAnnotation(
            imageRect: RectValue(x: 10, y: 20, width: 100, height: 40), variantKey: "v1")!
        vm.project.annotations[0].variantRects?.append(
            VariantRect(variantKey: "v2", rect: RectValue(x: 5, y: 5, width: 50, height: 50), callout: nil))
        return (vm, annotation.id)
    }

    private func variantRect(_ vm: ProjectViewModel, _ id: Annotation.ID, _ key: String) -> RectValue? {
        vm.project.annotations.first { $0.id == id }?.variantRects?.first { $0.variantKey == key }?.rect
    }

    func testNumericEditUpdatesOnlyTheChosenVariant() {
        let (vm, id) = makeViewModel()

        vm.setAnnotationRect(RectValue(x: 12, y: 24, width: 120, height: 48), for: .variant(key: "v1"), id: id)

        XCTAssertEqual(variantRect(vm, id, "v1"), RectValue(x: 12, y: 24, width: 120, height: 48))
        XCTAssertEqual(variantRect(vm, id, "v2"), RectValue(x: 5, y: 5, width: 50, height: 50), "他の版は変えない")
        XCTAssertNil(vm.project.annotations[0].targetRect, "variants 注釈に共通矩形を作らない")
    }

    func testInvalidValuesAreIgnored() {
        let (vm, id) = makeViewModel()
        let before = vm.project

        vm.setAnnotationRect(RectValue(x: 0, y: 0, width: 0.5, height: 40), for: .variant(key: "v1"), id: id)
        vm.setAnnotationRect(RectValue(x: .infinity, y: 0, width: 10, height: 10), for: .variant(key: "v1"), id: id)
        vm.setAnnotationRect(RectValue(x: 0, y: 0, width: 10, height: 10), for: .variant(key: "missing"), id: id)

        XCTAssertEqual(vm.project, before)
    }

    func testMoveSourceVariantRecomputesDelta() {
        let (vm, id) = makeViewModel()
        vm.project.annotations[0].variantRects = [
            VariantRect(variantKey: "v1", rect: RectValue(x: 0, y: 0, width: 10, height: 10), callout: nil)
        ]
        vm.project.annotations[0].type = .move
        vm.project.annotations[0].destinationRect = RectValue(x: 100, y: 0, width: 10, height: 10)
        vm.project.annotations[0].moveDelta = MoveDelta(dx: 100, dy: 0)

        vm.setAnnotationRect(RectValue(x: 40, y: 0, width: 10, height: 10), for: .variant(key: "v1"), id: id)

        XCTAssertEqual(vm.project.annotations[0].moveDelta, MoveDelta(dx: 60, dy: 0))
    }

    func testNumericEditIsOneUndoStep() {
        let (vm, id) = makeViewModel()
        vm.commitUndoCheckpoint()

        vm.setAnnotationRect(RectValue(x: 30, y: 30, width: 30, height: 30), for: .variant(key: "v2"), id: id)
        vm.undo()

        XCTAssertEqual(variantRect(vm, id, "v2"), RectValue(x: 5, y: 5, width: 50, height: 50))
    }
}

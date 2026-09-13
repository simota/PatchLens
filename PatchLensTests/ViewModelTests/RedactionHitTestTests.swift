import XCTest
import CoreGraphics
@testable import PatchLens

/// `redactionID(atViewPoint:mapper:)` のヒット判定の回帰テスト。
/// マスクの外側に置かれる ID バッジを、端やズーム後でも見た位置から掴めることを保証する。
final class RedactionHitTestTests: XCTestCase {

    @MainActor
    private func makeVMWithRedaction() -> (ProjectViewModel, String) {
        let vm = ProjectViewModel()
        vm.newProject(mode: .single)
        let redaction = Redaction(
            id: "M1",
            rect: RectValue(x: 100, y: 100, width: 50, height: 40),
            style: .blur,
            radius: 12
        )
        vm.project.redactions = [redaction]
        return (vm, redaction.id)
    }

    /// マスク矩形内部のクリックでヒットする（従来動作）。
    @MainActor
    func testHitInsideMaskRect() {
        let (vm, id) = makeVMWithRedaction()
        let mapper = CoordinateMapper(viewOrigin: .zero, zoom: 1.0, imageScale: 1.0)
        XCTAssertEqual(vm.redactionID(atViewPoint: CGPoint(x: 120, y: 115), mapper: mapper), id)
    }

    /// マスク左上の外側に配置されたバッジのクリックでもヒットする。
    @MainActor
    func testHitOnBadgeOverhangOutsideMaskRect() {
        let (vm, id) = makeVMWithRedaction()
        let mapper = CoordinateMapper(viewOrigin: .zero, zoom: 1.0, imageScale: 1.0)
        // バッジは (63,70)〜(96,96) に描かれ、対象矩形と重ならない。
        XCTAssertEqual(vm.redactionID(atViewPoint: CGPoint(x: 92, y: 92), mapper: mapper), id)
    }

    @MainActor
    func testHitBadgeBelowSmallMaskAtImageOrigin() {
        let (vm, id) = makeVMWithRedaction()
        vm.project.redactions[0].rect = RectValue(x: 0, y: 0, width: 12, height: 8)
        // 上側の余白がないため、バッジはマスクの下へ退避する。
        XCTAssertEqual(vm.redactionID(atViewPoint: CGPoint(x: 16, y: 25), mapper: CoordinateMapper()), id)
    }

    @MainActor
    func testLongBadgeHitAfterZoomAndPan() {
        let (vm, _) = makeVMWithRedaction()
        vm.project.redactions[0].id = "M12345"
        let mapper = CoordinateMapper(viewOrigin: CGPoint(x: 80, y: 40), zoom: 0.5, imageScale: 1)
        // マスクは (130,90) から始まり、固定 pt のバッジはその左上にある。
        XCTAssertEqual(vm.redactionID(atViewPoint: CGPoint(x: 70, y: 70), mapper: mapper), "M12345")
        XCTAssertNil(vm.redactionID(atViewPoint: CGPoint(x: 30, y: 30), mapper: mapper))
    }

    /// バッジからもマスクからも離れた点はヒットしない。
    @MainActor
    func testMissFarFromMaskAndBadge() {
        let (vm, _) = makeVMWithRedaction()
        let mapper = CoordinateMapper(viewOrigin: .zero, zoom: 1.0, imageScale: 1.0)
        XCTAssertNil(vm.redactionID(atViewPoint: CGPoint(x: 300, y: 300), mapper: mapper))
        XCTAssertNil(vm.redactionID(atViewPoint: CGPoint(x: 60, y: 60), mapper: mapper))
    }
}

import XCTest
import CoreGraphics
@testable import PatchLens

/// `redactionID(atViewPoint:mapper:)` のヒット判定の回帰テスト。
/// ID バッジは rect 左上角を中心に描かれ約半分がマスク外へはみ出すため
/// （RedactionLayerView.maskBadge）、バッジ領域のクリックでも掴めることを保証する。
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

    /// マスク外へはみ出したバッジ部分（左上角の上側）のクリックでもヒットする。
    @MainActor
    func testHitOnBadgeOverhangOutsideMaskRect() {
        let (vm, id) = makeVMWithRedaction()
        let mapper = CoordinateMapper(viewOrigin: .zero, zoom: 1.0, imageScale: 1.0)
        // バッジは (100,100) を中心に描かれるため、マスク矩形外のすぐ上左でも当たる。
        XCTAssertEqual(vm.redactionID(atViewPoint: CGPoint(x: 92, y: 92), mapper: mapper), id)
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

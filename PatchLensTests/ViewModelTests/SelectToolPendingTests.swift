import XCTest
import CoreGraphics
@testable import PatchLens

/// `selectTool` が途中状態（relation / correspondence の 1 点目）をクリアすることの回帰テスト。
/// 持ち越すと異種パネル・異種モードを跨いだ誤結合が生じる（docs/spec/17）。
final class SelectToolPendingTests: XCTestCase {

    @MainActor
    func testSwitchingToolClearsPendingCorrespondence() {
        let vm = ProjectViewModel()
        vm.newProject(mode: .variants)
        vm.canvasState.tool = .correspondence
        vm.pendingCorrespondenceReference = CorrespondenceEndpoint(
            imageRef: ImageRef(kind: .variant, value: "web"),
            rect: RectValue(x: 0, y: 0, width: 10, height: 10))

        vm.selectTool(.rectangle)

        XCTAssertEqual(vm.canvasState.tool, .rectangle)
        XCTAssertNil(vm.pendingCorrespondenceReference, "1点目の pending は別ツールへの切替でクリアされるべき")
    }

    @MainActor
    func testSwitchingToolClearsPendingRelation() {
        let vm = ProjectViewModel()
        vm.newProject(mode: .single)
        vm.canvasState.tool = .relation
        vm.pendingRelationFromID = "A1"

        vm.selectTool(.pin)

        XCTAssertEqual(vm.canvasState.tool, .pin)
        XCTAssertNil(vm.pendingRelationFromID, "relation の起点 pending は別ツールへの切替でクリアされるべき")
    }
}

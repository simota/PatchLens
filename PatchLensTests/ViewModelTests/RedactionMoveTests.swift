import XCTest
import CoreGraphics
@testable import PatchLens

/// 掴んだマスク（Redaction）の移動の回帰テスト。
/// 移動はドラッグ開始時の rect からの総変位で決まり、イベントごとの差分を積み上げない。
/// 選択のためのクリック（タップ判定内の揺れ）でマスクがずれると、覆っていた領域の端が
/// 書き出し画像に露出しうる。
final class RedactionMoveTests: XCTestCase {

    @MainActor
    private func makeVM() -> ProjectViewModel {
        let vm = ProjectViewModel()
        vm.newProject(mode: .single)
        vm.project.redactions = [Redaction(
            id: "M1",
            rect: RectValue(x: 100, y: 100, width: 50, height: 40),
            style: .blur,
            radius: 12
        )]
        return vm
    }

    /// 総変位をビュー→画像のスケールで換算して、開始 rect から平行移動する。
    @MainActor
    func testMoveUsesTotalTranslationFromStartRect() {
        let vm = makeVM()
        let original = vm.project.redactions[0].rect
        // zoom 0.5 / imageScale 2 では 1pt のビュー変位が 4px の画像変位になる。
        let mapper = CoordinateMapper(viewOrigin: .zero, zoom: 0.5, imageScale: 2.0)

        // 同じドラッグの onChanged が続けて届いても、最後の総変位だけが効く。
        vm.moveGrabbedRedaction(id: "M1", from: original, viewTranslation: CGSize(width: 5, height: 0), mapper: mapper)
        vm.moveGrabbedRedaction(id: "M1", from: original, viewTranslation: CGSize(width: 10, height: -2), mapper: mapper)

        XCTAssertEqual(vm.project.redactions[0].rect, RectValue(x: 140, y: 92, width: 50, height: 40))
    }

    /// タップ判定内の揺れで呼び出し側が `.zero` を渡すと、途中で動いた分も含めて元の位置に戻る。
    @MainActor
    func testZeroTranslationRestoresStartRect() {
        let vm = makeVM()
        let original = vm.project.redactions[0].rect
        let mapper = CoordinateMapper(viewOrigin: .zero, zoom: 0.25, imageScale: 2.0)

        vm.moveGrabbedRedaction(id: "M1", from: original, viewTranslation: CGSize(width: 4, height: 0), mapper: mapper)
        vm.moveGrabbedRedaction(id: "M1", from: original, viewTranslation: .zero, mapper: mapper)

        XCTAssertEqual(vm.project.redactions[0].rect, original)
    }

    /// 掴み開始から 1 度も動かさないタップでは、マスクを書き換えない。
    @MainActor
    func testTapWithoutMovementLeavesMaskUntouched() {
        let vm = makeVM()
        let before = vm.project
        let mapper = CoordinateMapper(viewOrigin: .zero, zoom: 1.0, imageScale: 1.0)

        vm.moveGrabbedRedaction(id: "M1", from: before.redactions[0].rect, viewTranslation: .zero, mapper: mapper)

        XCTAssertEqual(vm.project, before)
    }

    /// 存在しない ID は何もしない。
    @MainActor
    func testUnknownIDIsIgnored() {
        let vm = makeVM()
        let before = vm.project
        vm.moveGrabbedRedaction(
            id: "M9",
            from: RectValue(x: 0, y: 0, width: 1, height: 1),
            viewTranslation: CGSize(width: 10, height: 10),
            mapper: CoordinateMapper()
        )
        XCTAssertEqual(vm.project, before)
    }
}

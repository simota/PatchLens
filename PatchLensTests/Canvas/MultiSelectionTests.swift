import XCTest
import CoreGraphics
@testable import PatchLens

@MainActor
final class MultiSelectionTests: XCTestCase {
    func testMultiSelectionToggleAndClear() {
        let vm = ProjectViewModel(project: .empty(mode: .single))
        let mapper = CoordinateMapper()

        let a1 = vm.addRectangleAnnotation(viewRect: CGRect(x: 10, y: 10, width: 50, height: 50), mapper: mapper)
        let a2 = vm.addRectangleAnnotation(viewRect: CGRect(x: 100, y: 100, width: 50, height: 50), mapper: mapper)

        XCTAssertEqual(vm.selectedAnnotationIDs, [a2.id])

        // Shift + Click で a1 を追加選択
        vm.selectAnnotation(a1.id, multiSelect: true)
        XCTAssertEqual(vm.selectedAnnotationIDs, [a1.id, a2.id])

        // 一括削除
        vm.deleteSelectedAnnotations()
        XCTAssertTrue(vm.project.annotations.isEmpty)
        XCTAssertTrue(vm.selectedAnnotationIDs.isEmpty)
    }

    func testMarqueeSelectionIntersectsAnnotations() {
        let vm = ProjectViewModel(project: .empty(mode: .single))
        let mapper = CoordinateMapper()

        let a1 = vm.addRectangleAnnotation(viewRect: CGRect(x: 10, y: 10, width: 50, height: 50), mapper: mapper)
        _ = vm.addRectangleAnnotation(viewRect: CGRect(x: 200, y: 200, width: 50, height: 50), mapper: mapper)

        // a1 だけを覆うラバーバンド領域
        let marquee = CGRect(x: 0, y: 0, width: 70, height: 70)
        vm.selectAnnotations(inViewRect: marquee, mapper: mapper)

        XCTAssertEqual(vm.selectedAnnotationIDs, [a1.id])
    }
}

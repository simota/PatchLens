import XCTest
import CoreGraphics
@testable import PatchLens

/// 一つの move 注釈を複数パネルで編集しても、移動先の座標系を変更しない。
final class MovePanelOwnershipTests: XCTestCase {
    private let panelPairs: [(AnnotationRectRole, AnnotationRectRole)] = [
        (.before, .after), (.after, .before), (.variant(key: "v1"), .variant(key: "v2"))
    ]

    @MainActor
    func testMovingOtherPanelPreservesDestinationAndOwnerMovementUpdatesDelta() throws {
        for (owner, other) in panelPairs {
            let vm = try makeViewModel(owner: owner, other: other)
            let initial = vm.project.annotations[0]

            vm.moveAnnotation(
                id: initial.id, viewTranslation: CGSize(width: 10, height: 20),
                mapper: CoordinateMapper(), rectRole: other, enableSnap: false
            )

            let otherMoved = vm.project.annotations[0]
            XCTAssertNotEqual(vm.rect(of: otherMoved, for: other), vm.rect(of: initial, for: other))
            XCTAssertEqual(otherMoved.destinationRect, initial.destinationRect)
            XCTAssertEqual(otherMoved.moveDelta, initial.moveDelta)
            XCTAssertTrue(vm.moveDestinationApplies(to: otherMoved, for: owner))
            XCTAssertFalse(vm.moveDestinationApplies(to: otherMoved, for: other))

            vm.moveAnnotation(
                id: initial.id, viewTranslation: CGSize(width: 10, height: 20),
                mapper: CoordinateMapper(), rectRole: owner, enableSnap: false
            )

            let ownerMoved = vm.project.annotations[0]
            XCTAssertEqual(ownerMoved.destinationRect, initial.destinationRect)
            XCTAssertEqual(ownerMoved.moveDelta, MoveDelta(dx: 190, dy: 40))
            XCTAssertTrue(vm.moveDestinationApplies(to: ownerMoved, for: owner))
            XCTAssertFalse(vm.moveDestinationApplies(to: ownerMoved, for: other))
        }
    }

    @MainActor
    func testResizingOtherComparisonPanelPreservesMoveCoordinateSpace() throws {
        for (owner, other) in panelPairs.prefix(2) {
            let vm = try makeViewModel(owner: owner, other: other)
            let initial = vm.project.annotations[0]
            let imageBounds = CGRect(x: 0, y: 0, width: 600, height: 600)

            vm.resizeAnnotation(
                id: initial.id, from: try XCTUnwrap(vm.rect(of: initial, for: other)),
                handle: .bottomRight, toViewPoint: CGPoint(x: 500, y: 500),
                mapper: CoordinateMapper(), rectRole: other, imageBounds: imageBounds
            )

            let otherResized = vm.project.annotations[0]
            XCTAssertNotEqual(vm.rect(of: otherResized, for: other), vm.rect(of: initial, for: other))
            XCTAssertEqual(otherResized.destinationRect, initial.destinationRect)
            XCTAssertEqual(otherResized.moveDelta, initial.moveDelta)
            XCTAssertTrue(vm.moveDestinationApplies(to: otherResized, for: owner))
            XCTAssertFalse(vm.moveDestinationApplies(to: otherResized, for: other))

            vm.resizeAnnotation(
                id: initial.id, from: try XCTUnwrap(vm.rect(of: initial, for: owner)),
                handle: .bottomRight, toViewPoint: CGPoint(x: 144, y: 136),
                mapper: CoordinateMapper(), rectRole: owner, imageBounds: imageBounds
            )

            let ownerResized = vm.project.annotations[0]
            XCTAssertEqual(ownerResized.moveDelta, MoveDelta(dx: 190, dy: 50))
            XCTAssertEqual(ownerResized.destinationRect, initial.destinationRect)
            XCTAssertTrue(vm.moveDestinationApplies(to: ownerResized, for: owner))
        }
    }

    @MainActor
    func testRedrawingVariantRectUpdatesOnlyItsOwnMoveDelta() throws {
        let owner = AnnotationRectRole.variant(key: "v1")
        let other = AnnotationRectRole.variant(key: "v2")
        let vm = try makeViewModel(owner: owner, other: other)
        let initial = vm.project.annotations[0]

        vm.addOrUpdateVariantRect(
            annotationID: initial.id, variantKey: "v2",
            viewRect: CGRect(x: 200, y: 300, width: 80, height: 60), mapper: CoordinateMapper()
        )
        XCTAssertEqual(vm.project.annotations[0].moveDelta, initial.moveDelta)
        XCTAssertTrue(vm.moveDestinationApplies(to: vm.project.annotations[0], for: owner))

        vm.addOrUpdateVariantRect(
            annotationID: initial.id, variantKey: "v1",
            viewRect: CGRect(x: 100, y: 100, width: 100, height: 80), mapper: CoordinateMapper()
        )
        let changed = vm.project.annotations[0]
        XCTAssertEqual(changed.destinationRect, initial.destinationRect)
        XCTAssertEqual(changed.moveDelta, MoveDelta(dx: 150, dy: 20))
        XCTAssertTrue(vm.moveDestinationApplies(to: changed, for: owner))
        XCTAssertFalse(vm.moveDestinationApplies(to: changed, for: other))
    }

    @MainActor
    private func makeViewModel(owner: AnnotationRectRole, other: AnnotationRectRole) throws -> ProjectViewModel {
        let mode: ProjectMode
        if case .variant = owner { mode = .variants } else { mode = .beforeAfter }
        let vm = ProjectViewModel(project: .empty(mode: mode))
        let annotation = try XCTUnwrap(vm.addMoveAnnotation(
            from: CGPoint(x: 100, y: 100), to: CGPoint(x: 300, y: 160),
            mapper: CoordinateMapper(), rectRole: owner
        ))
        let otherRect = RectValue(x: 400, y: 400, width: 48, height: 32)
        switch other {
        case .before: vm.project.annotations[0].beforeRect = otherRect
        case .after: vm.project.annotations[0].afterRect = otherRect
        case .variant(let key):
            vm.addOrUpdateVariantRect(
                annotationID: annotation.id, variantKey: key,
                viewRect: CoordinateMapper().imageToView(otherRect), mapper: CoordinateMapper()
            )
        case .target: XCTFail("Only comparison panels are used in this fixture")
        }
        return vm
    }
}

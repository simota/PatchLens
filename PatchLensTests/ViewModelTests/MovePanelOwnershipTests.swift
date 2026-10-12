import XCTest
import CoreGraphics
@testable import PatchLens

/// 一つの move 注釈を複数パネルで編集しても、移動先の座標系を変更しない。
final class MovePanelOwnershipTests: XCTestCase {
    private let panelPairs: [(AnnotationRectRole, AnnotationRectRole)] = [
        (.before, .after), (.after, .before), (.variant(key: "v1"), .variant(key: "v2")),
        (.target, .before), (.before, .target)
    ]
    private let sourceRoles: [AnnotationRectRole] = [.target, .before, .after, .variant(key: "v1"), .variant(key: "v2")]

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
    func testMovingSingleSourceWithoutDeltaDerivesItForEveryPanelRole() throws {
        for owner in sourceRoles {
            let vm = try makeViewModel(owner: owner)
            vm.project.annotations[0].moveDelta = nil
            let initial = vm.project.annotations[0]
            XCTAssertTrue(vm.moveDestinationApplies(to: initial, for: owner))
            for other in sourceRoles where other != owner {
                XCTAssertFalse(vm.moveDestinationApplies(to: initial, for: other))
            }

            if case .variant(let key) = owner {
                vm.moveVariantRect(
                    annotationID: initial.id, variantKey: key,
                    viewTranslation: CGSize(width: 10, height: 20), mapper: CoordinateMapper()
                )
            } else {
                vm.moveAnnotation(
                    id: initial.id, viewTranslation: CGSize(width: 10, height: 20),
                    mapper: CoordinateMapper(), rectRole: owner, enableSnap: false
                )
            }

            let moved = vm.project.annotations[0]
            XCTAssertEqual(moved.destinationRect, initial.destinationRect)
            XCTAssertEqual(moved.moveDelta, MoveDelta(dx: 190, dy: 40))
            XCTAssertTrue(vm.moveDestinationApplies(to: moved, for: owner))
        }
    }

    @MainActor
    func testResizingSingleSourceWithoutDeltaDerivesItForTargetBeforeAndAfter() throws {
        for owner in sourceRoles.prefix(3) {
            let vm = try makeViewModel(owner: owner)
            vm.project.annotations[0].moveDelta = nil
            let initial = vm.project.annotations[0]

            vm.resizeAnnotation(
                id: initial.id, from: try XCTUnwrap(vm.rect(of: initial, for: owner)),
                handle: .bottomRight, toViewPoint: CGPoint(x: 144, y: 136),
                mapper: CoordinateMapper(), rectRole: owner,
                imageBounds: CGRect(x: 0, y: 0, width: 600, height: 600)
            )

            let resized = vm.project.annotations[0]
            XCTAssertEqual(resized.destinationRect, initial.destinationRect)
            XCTAssertEqual(resized.moveDelta, MoveDelta(dx: 190, dy: 50))
            XCTAssertTrue(vm.moveDestinationApplies(to: resized, for: owner))
        }
    }

    @MainActor
    func testMissingDeltaWithMultipleSourcesDoesNotChooseAPanelDuringEditing() throws {
        for owner in sourceRoles {
            for other in sourceRoles where other != owner {
                let vm = try makeViewModel(owner: owner, other: other)
                vm.project.annotations[0].moveDelta = nil
                let initial = vm.project.annotations[0]
                XCTAssertFalse(vm.moveDestinationApplies(to: initial, for: owner))
                XCTAssertFalse(vm.moveDestinationApplies(to: initial, for: other))

                vm.moveAnnotation(
                    id: initial.id, viewTranslation: CGSize(width: 10, height: 20),
                    mapper: CoordinateMapper(), rectRole: owner, enableSnap: false
                )
                XCTAssertNil(vm.project.annotations[0].moveDelta)

                if case .variant(let key) = owner {
                    vm.addOrUpdateVariantRect(
                        annotationID: initial.id, variantKey: key,
                        viewRect: CGRect(x: 100, y: 100, width: 100, height: 80), mapper: CoordinateMapper()
                    )
                } else {
                    vm.resizeAnnotation(
                        id: initial.id, from: try XCTUnwrap(vm.rect(of: vm.project.annotations[0], for: owner)),
                        handle: .bottomRight, toViewPoint: CGPoint(x: 144, y: 136),
                        mapper: CoordinateMapper(), rectRole: owner,
                        imageBounds: CGRect(x: 0, y: 0, width: 600, height: 600)
                    )
                }
                XCTAssertNil(vm.project.annotations[0].moveDelta)
                XCTAssertEqual(vm.project.annotations[0].destinationRect, initial.destinationRect)
            }
        }
    }

    @MainActor
    func testRedrawingAndLinkingVariantPreservesDerivableMissingDelta() throws {
        let owner = AnnotationRectRole.variant(key: "v1")
        let other = AnnotationRectRole.variant(key: "v2")
        let vm = try makeViewModel(owner: owner)
        vm.project.annotations[0].moveDelta = nil
        let initial = vm.project.annotations[0]

        vm.addOrUpdateVariantRect(
            annotationID: initial.id, variantKey: "v1",
            viewRect: CGRect(x: 100, y: 100, width: 100, height: 80), mapper: CoordinateMapper()
        )
        XCTAssertEqual(vm.project.annotations[0].moveDelta, MoveDelta(dx: 150, dy: 20))

        // 単独パネルの旧形式に戻し、別パネルをリンクする前に導出値を保存することを検証する。
        vm.project.annotations[0].moveDelta = nil
        vm.addOrUpdateVariantRect(
            annotationID: initial.id, variantKey: "v2",
            viewRect: CGRect(x: 400, y: 400, width: 48, height: 32), mapper: CoordinateMapper()
        )
        XCTAssertEqual(vm.project.annotations[0].moveDelta, MoveDelta(dx: 150, dy: 20))
        vm.moveVariantRect(
            annotationID: initial.id, variantKey: "v2",
            viewTranslation: CGSize(width: 10, height: 20), mapper: CoordinateMapper()
        )
        XCTAssertEqual(vm.project.annotations[0].moveDelta, MoveDelta(dx: 150, dy: 20))
        XCTAssertEqual(vm.project.annotations[0].destinationRect, initial.destinationRect)

        let restored = try JSONDecoder().decode(ProjectDocument.self, from: JSONEncoder().encode(vm.project))
        let linked = try XCTUnwrap(restored.annotations.first)
        XCTAssertTrue(vm.moveDestinationApplies(to: linked, for: owner))
        XCTAssertFalse(vm.moveDestinationApplies(to: linked, for: other))
    }

    @MainActor
    func testRemovingLastVariantBeforeRelinkingPreservesDerivableMissingDelta() throws {
        let vm = try makeViewModel(owner: .variant(key: "v1"))
        vm.project.annotations[0].moveDelta = nil
        let initial = vm.project.annotations[0]

        vm.removeVariantRect(annotationID: initial.id, variantKey: "v1")
        XCTAssertEqual(vm.project.annotations[0].moveDelta, MoveDelta(dx: 200, dy: 60))
        vm.addOrUpdateVariantRect(
            annotationID: initial.id, variantKey: "v2",
            viewRect: CGRect(x: 400, y: 400, width: 48, height: 32), mapper: CoordinateMapper()
        )

        let relinked = vm.project.annotations[0]
        XCTAssertEqual(relinked.moveDelta, MoveDelta(dx: 200, dy: 60))
        XCTAssertEqual(relinked.destinationRect, initial.destinationRect)
        XCTAssertFalse(vm.moveDestinationApplies(to: relinked, for: .variant(key: "v2")))
    }

    @MainActor
    func testUnrepresentableDerivedDeltaIsNotAddedAndProjectRemainsSaveable() throws {
        let vm = try makeViewModel(owner: .variant(key: "v1"))
        vm.project.annotations[0].variantRects = [VariantRect(
            variantKey: "v1", rect: RectValue(x: -6e18, y: 0, width: 40, height: 32), callout: nil
        )]
        vm.project.annotations[0].destinationRect = RectValue(x: 6e18, y: 0, width: 40, height: 32)
        vm.project.annotations[0].moveDelta = nil
        let id = vm.project.annotations[0].id

        vm.moveVariantRect(
            annotationID: id, variantKey: "v1",
            viewTranslation: CGSize(width: 10, height: 20), mapper: CoordinateMapper()
        )
        XCTAssertNil(vm.project.annotations[0].moveDelta)
        vm.addOrUpdateVariantRect(
            annotationID: id, variantKey: "v1",
            viewRect: CGRect(x: -6e18, y: 100, width: 40, height: 32), mapper: CoordinateMapper()
        )
        XCTAssertNil(vm.project.annotations[0].moveDelta)
        vm.addOrUpdateVariantRect(
            annotationID: id, variantKey: "v2",
            viewRect: CGRect(x: 400, y: 400, width: 48, height: 32), mapper: CoordinateMapper()
        )
        XCTAssertNil(vm.project.annotations[0].moveDelta)

        let package = FileManager.default.temporaryDirectory
            .appendingPathComponent("missing-move-delta-\(UUID().uuidString).patchlens")
        defer { try? FileManager.default.removeItem(at: package) }
        let store = ProjectStore()
        try store.save(vm.project, to: package)
        let restored = try store.load(from: package)
        XCTAssertNil(restored.annotations.first?.moveDelta)
        XCTAssertEqual(restored.annotations.first?.destinationRect, vm.project.annotations[0].destinationRect)
    }

    @MainActor
    private func makeViewModel(owner: AnnotationRectRole, other: AnnotationRectRole? = nil) throws -> ProjectViewModel {
        let mode: ProjectMode
        switch owner {
        case .variant: mode = .variants
        case .target: mode = .single
        case .before, .after: mode = .beforeAfter
        }
        let vm = ProjectViewModel(project: .empty(mode: mode))
        let annotation = try XCTUnwrap(vm.addMoveAnnotation(
            from: CGPoint(x: 100, y: 100), to: CGPoint(x: 300, y: 160),
            mapper: CoordinateMapper(), rectRole: owner
        ))
        guard let other else { return vm }
        let otherRect = RectValue(x: 400, y: 400, width: 48, height: 32)
        switch other {
        case .before: vm.project.annotations[0].beforeRect = otherRect
        case .after: vm.project.annotations[0].afterRect = otherRect
        case .variant(let key):
            vm.addOrUpdateVariantRect(
                annotationID: annotation.id, variantKey: key,
                viewRect: CoordinateMapper().imageToView(otherRect), mapper: CoordinateMapper()
            )
        case .target: vm.project.annotations[0].targetRect = otherRect
        }
        return vm
    }
}

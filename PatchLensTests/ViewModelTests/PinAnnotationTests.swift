import XCTest
import CoreGraphics
@testable import PatchLens

/// addPinAnnotation / updateDoNotChange の振る舞いテスト（docs/spec/07 / 10）。
final class PinAnnotationTests: XCTestCase {

    // MARK: - addPinAnnotation: sequential IDs

    /// 連続してピンを落とすと A1, A2, A3 と採番される。
    @MainActor
    func testPinAnnotation_SequentialIDs() throws {
        let vm = ProjectViewModel()
        let mapper = CoordinateMapper(viewOrigin: .zero, zoom: 1.0, imageScale: 1.0)

        let a1 = try XCTUnwrap(vm.addPinAnnotation(atViewPoint: CGPoint(x: 10, y: 20), mapper: mapper))
        let a2 = try XCTUnwrap(vm.addPinAnnotation(atViewPoint: CGPoint(x: 50, y: 60), mapper: mapper))
        let a3 = try XCTUnwrap(vm.addPinAnnotation(atViewPoint: CGPoint(x: 90, y: 80), mapper: mapper))

        XCTAssertEqual(a1.id, "A1")
        XCTAssertEqual(a2.id, "A2")
        XCTAssertEqual(a3.id, "A3")
        XCTAssertEqual(vm.project.annotations.count, 3)
    }

    // MARK: - addPinAnnotation: target rect size and centering (identity mapper)

    /// identity mapper でクリック点 (100, 200)。targetRect は 32×32 でクリック点を中心とする。
    @MainActor
    func testPinAnnotation_TargetRectCenteredOnClickPoint_IdentityMapper() throws {
        let vm = ProjectViewModel()
        let mapper = CoordinateMapper(viewOrigin: .zero, zoom: 1.0, imageScale: 1.0)
        let clickPoint = CGPoint(x: 100, y: 200)

        let annotation = try XCTUnwrap(vm.addPinAnnotation(atViewPoint: clickPoint, mapper: mapper))

        // size
        XCTAssertEqual(annotation.targetRect?.width ?? 0, 32, accuracy: 0.001)
        XCTAssertEqual(annotation.targetRect?.height ?? 0, 32, accuracy: 0.001)

        // centering: x = click.x - 16 = 84, y = click.y - 16 = 184
        XCTAssertEqual(annotation.targetRect?.x ?? -1, 84, accuracy: 0.001)
        XCTAssertEqual(annotation.targetRect?.y ?? -1, 184, accuracy: 0.001)
    }

    // MARK: - addPinAnnotation: target rect with zoom mapper

    /// zoom=2 mapper でクリック点 (100, 200)。
    /// viewToImage → center=(50, 100)、targetRect: x=34, y=84, w=32, h=32。
    @MainActor
    func testPinAnnotation_TargetRectCenteredOnClickPoint_ZoomMapper() throws {
        let vm = ProjectViewModel()
        let mapper = CoordinateMapper(viewOrigin: .zero, zoom: 2.0, imageScale: 1.0)
        let clickPoint = CGPoint(x: 100, y: 200)

        let annotation = try XCTUnwrap(vm.addPinAnnotation(atViewPoint: clickPoint, mapper: mapper))

        // image-coord center = (100/2, 200/2) = (50, 100)
        XCTAssertEqual(annotation.targetRect?.width ?? 0, 32, accuracy: 0.001)
        XCTAssertEqual(annotation.targetRect?.height ?? 0, 32, accuracy: 0.001)
        XCTAssertEqual(annotation.targetRect?.x ?? -1, 34, accuracy: 0.001)   // 50 - 16
        XCTAssertEqual(annotation.targetRect?.y ?? -1, 84, accuracy: 0.001)   // 100 - 16
    }

    // MARK: - addPinAnnotation: pan offset mapper

    /// viewOrigin=(40, 60), zoom=1, imageScale=1 でクリック点 (100, 200)。
    /// image-coord center = (60, 140)、targetRect: x=44, y=124, w=32, h=32。
    @MainActor
    func testPinAnnotation_TargetRectCenteredOnClickPoint_PanMapper() throws {
        let vm = ProjectViewModel()
        let mapper = CoordinateMapper(viewOrigin: CGPoint(x: 40, y: 60), zoom: 1.0, imageScale: 1.0)
        let clickPoint = CGPoint(x: 100, y: 200)

        let annotation = try XCTUnwrap(vm.addPinAnnotation(atViewPoint: clickPoint, mapper: mapper))

        // image-coord x = (100 - 40) / 1 = 60, y = (200 - 60) / 1 = 140
        XCTAssertEqual(annotation.targetRect?.x ?? -1, 44, accuracy: 0.001)   // 60 - 16
        XCTAssertEqual(annotation.targetRect?.y ?? -1, 124, accuracy: 0.001)  // 140 - 16
        XCTAssertEqual(annotation.targetRect?.width ?? 0, 32, accuracy: 0.001)
        XCTAssertEqual(annotation.targetRect?.height ?? 0, 32, accuracy: 0.001)
    }

    // MARK: - addPinAnnotation: selectedAnnotationID updates

    @MainActor
    func testPinAnnotation_SetsSelectedAnnotationID() throws {
        let vm = ProjectViewModel()
        let mapper = CoordinateMapper()
        XCTAssertNil(vm.selectedAnnotationID)

        let annotation = try XCTUnwrap(vm.addPinAnnotation(atViewPoint: .zero, mapper: mapper))

        XCTAssertEqual(vm.selectedAnnotationID, annotation.id)
    }

    // MARK: - updateDoNotChange: sets flag

    @MainActor
    func testUpdateDoNotChange_SetsFlag() throws {
        let vm = ProjectViewModel()
        let mapper = CoordinateMapper()
        let annotation = try XCTUnwrap(vm.addPinAnnotation(atViewPoint: .zero, mapper: mapper))
        XCTAssertFalse(annotation.doNotChange)

        vm.updateDoNotChange(true, for: annotation.id)

        let updated = vm.project.annotations.first { $0.id == annotation.id }
        XCTAssertNotNil(updated)
        XCTAssertTrue(updated!.doNotChange)
    }

    // MARK: - updateDoNotChange: syncs type to constraint when true

    @MainActor
    func testUpdateDoNotChange_TruePromotesToConstraintType() throws {
        let vm = ProjectViewModel()
        let mapper = CoordinateMapper()
        let annotation = try XCTUnwrap(vm.addPinAnnotation(atViewPoint: .zero, mapper: mapper))
        // initial type is .layout (from pin)
        XCTAssertEqual(annotation.type, .layout)

        vm.updateDoNotChange(true, for: annotation.id)

        let updated = vm.project.annotations.first { $0.id == annotation.id }
        XCTAssertEqual(updated?.type, .constraint)
    }

    // MARK: - updateDoNotChange: reverts type from constraint when false

    @MainActor
    func testUpdateDoNotChange_FalseRevertsConstraintType() throws {
        let vm = ProjectViewModel()
        let mapper = CoordinateMapper()
        let annotation = try XCTUnwrap(vm.addPinAnnotation(atViewPoint: .zero, mapper: mapper))
        vm.updateDoNotChange(true, for: annotation.id)

        vm.updateDoNotChange(false, for: annotation.id)

        let reverted = vm.project.annotations.first { $0.id == annotation.id }
        XCTAssertFalse(reverted!.doNotChange)
        // type reverts from constraint to layout
        XCTAssertEqual(reverted?.type, .layout)
    }

    // MARK: - updateDoNotChange: Codable round-trip preserves flag

    @MainActor
    func testUpdateDoNotChange_CodableRoundTrip() throws {
        let vm = ProjectViewModel()
        let mapper = CoordinateMapper()
        let annotation = try XCTUnwrap(vm.addPinAnnotation(atViewPoint: CGPoint(x: 50, y: 50), mapper: mapper))
        vm.updateInstruction("Keep navbar unchanged.", for: annotation.id)
        vm.updateDoNotChange(true, for: annotation.id)

        let data = try JSONEncoder().encode(vm.project)
        let decoded = try JSONDecoder().decode(ProjectDocument.self, from: data)

        let decodedAnnotation = decoded.annotations.first { $0.id == annotation.id }
        XCTAssertNotNil(decodedAnnotation)
        XCTAssertTrue(decodedAnnotation!.doNotChange)
        XCTAssertEqual(decodedAnnotation?.type, .constraint)
        XCTAssertEqual(decodedAnnotation?.instruction, "Keep navbar unchanged.")
    }
}

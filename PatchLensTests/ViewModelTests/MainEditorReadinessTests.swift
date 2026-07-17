import XCTest
import CoreGraphics
@testable import PatchLens

final class MainEditorReadinessTests: XCTestCase {
    private func annotation(
        id: String,
        status: AnnotationStatus,
        instruction: String = "Increase the card spacing to 24px.",
        exclusionReason: String? = nil
    ) -> Annotation {
        Annotation(
            id: id,
            type: .layout,
            mode: .single,
            targetRect: RectValue(x: 20, y: 20, width: 220, height: 180),
            beforeRect: nil,
            afterRect: nil,
            callout: nil,
            instruction: instruction,
            before: nil,
            after: nil,
            priority: .medium,
            classification: nil,
            doNotChange: false,
            tags: [],
            status: status,
            exclusionReason: exclusionReason
        )
    }

    @MainActor
    func testReadinessPartitionsAnnotationsAndBlocksCandidate() {
        let vm = ProjectViewModel()
        vm.project.images = [ImageAsset(
            id: "source",
            role: .source,
            path: "synthetic.png",
            width: 800,
            height: 600,
            scale: 1,
            alignmentOffset: nil,
            variant: nil
        )]
        vm.project.annotations = [
            annotation(id: "A1", status: .confirmed),
            annotation(id: "A2", status: .candidate, instruction: ""),
            annotation(id: "A3", status: .ignored, exclusionReason: "Duplicate of A1")
        ]

        XCTAssertEqual(vm.exportReadiness.includedCount, 1)
        XCTAssertEqual(vm.exportReadiness.needsWorkCount, 1)
        XCTAssertEqual(vm.exportReadiness.excludedCount, 1)
        XCTAssertFalse(vm.exportReadiness.canExport)
        XCTAssertTrue(vm.exportReadiness.blockingReason?.contains("1 annotation") == true)
    }

    @MainActor
    func testIgnoredAnnotationRequiresNonWhitespaceReason() {
        let vm = ProjectViewModel()
        vm.project.annotations = [annotation(id: "A1", status: .ignored, exclusionReason: "   ")]

        XCTAssertEqual(vm.exportReadiness.invalidExclusionCount, 1)
        vm.updateExclusionReason("Outside the requested scope", for: "A1")
        XCTAssertEqual(vm.exportReadiness.invalidExclusionCount, 0)
        XCTAssertEqual(vm.exportReadiness.excludedCount, 1)
    }

    func testExclusionReasonRoundTripsAndLegacyDecodeDefaultsToNil() throws {
        let original = annotation(id: "A1", status: .ignored, exclusionReason: "Intentional legacy element")
        let decoded = try JSONDecoder().decode(Annotation.self, from: JSONEncoder().encode(original))
        XCTAssertEqual(decoded.exclusionReason, "Intentional legacy element")

        let legacy = """
        {
          "id":"A2", "type":"layout", "mode":"single",
          "instruction":"Keep", "priority":"medium", "status":"ignored"
        }
        """.data(using: .utf8)!
        XCTAssertNil(try JSONDecoder().decode(Annotation.self, from: legacy).exclusionReason)
    }

    @MainActor
    func testIgnoredAnnotationRemainsSelectableOnCanvas() {
        let vm = ProjectViewModel()
        vm.project.annotations = [annotation(id: "A1", status: .ignored, exclusionReason: "Not part of task")]
        let hit = vm.annotationID(
            atViewPoint: CGPoint(x: 40, y: 40),
            mapper: CoordinateMapper(viewOrigin: .zero, zoom: 1, imageScale: 1)
        )
        XCTAssertEqual(hit, "A1")
    }
}

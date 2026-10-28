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

    /// 提案系 warning（missing-zoom / too-many-annotations）は表示するが Export は止めない（docs/spec/03, 09）。
    @MainActor
    func testAdvisoryWarningsDoNotBlockExport() {
        let vm = ProjectViewModel()
        vm.project.images = [ImageAsset(
            id: "source", role: .source, path: "synthetic.png",
            width: 2000, height: 4000, scale: 1, alignmentOffset: nil, variant: nil
        )]
        vm.project.annotations = (1...11).map { index in
            var item = annotation(id: "A\(index)", status: .confirmed)
            item.targetRect = RectValue(x: 20, y: CGFloat(index) * 300, width: 220, height: 40)
            return item
        }

        let codes = Set(vm.liveDiagnostics.map(\.code))
        XCTAssertTrue(codes.contains("missing-zoom"))
        XCTAssertTrue(codes.contains("too-many-annotations"))
        XCTAssertEqual(vm.exportReadiness.blockingDiagnosticCount,
                       vm.liveDiagnostics.filter(\.blocksExport).count)
        XCTAssertFalse(vm.liveDiagnostics.contains { $0.code == "missing-zoom" && $0.blocksExport })
        XCTAssertFalse(vm.liveDiagnostics.contains { $0.code == "too-many-annotations" && $0.blocksExport })
    }

    func testTypeRequiredFieldWarningStillBlocksExport() {
        let diagnostic = ReadabilityDiagnostics.Diagnostic(
            severity: .warning, code: "type-required-field", message: "", annotationID: "A1")
        XCTAssertTrue(diagnostic.blocksExport)
        XCTAssertFalse(ReadabilityDiagnostics.Diagnostic(
            severity: .info, code: "no-constraint", message: "", annotationID: nil).blocksExport)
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

    /// 理由を消した・空白だけにした状態を保存しても、schema 違反の空文字を書かない。
    @MainActor
    func testBlankExclusionReasonIsStoredAsMissing() throws {
        let vm = ProjectViewModel()
        vm.project.annotations = [annotation(id: "A1", status: .ignored, exclusionReason: "Out of scope")]

        for blank in ["", "   ", " \n\t"] {
            vm.updateExclusionReason(blank, for: "A1")
            XCTAssertNil(vm.project.annotations[0].exclusionReason)
            let json = try XCTUnwrap(JSONSerialization.jsonObject(
                with: JSONEncoder().encode(vm.project.annotations[0])) as? [String: Any])
            XCTAssertNil(json["exclusionReason"])
            XCTAssertEqual(vm.exportReadiness.invalidExclusionCount, 1)
        }

        vm.updateExclusionReason(" Duplicate of A2\n", for: "A1")
        XCTAssertEqual(vm.project.annotations[0].exclusionReason, " Duplicate of A2\n")
    }

    func testBlankExclusionReasonFromOlderFileDecodesAsMissing() throws {
        let saved = """
        {
          "id":"A2", "type":"layout", "mode":"single", "instruction":"Keep",
          "priority":"medium", "status":"ignored", "exclusionReason":"  "
        }
        """.data(using: .utf8)!
        XCTAssertNil(try JSONDecoder().decode(Annotation.self, from: saved).exclusionReason)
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

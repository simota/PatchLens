import XCTest
import CoreGraphics
@testable import PatchLens

/// JSONRenderer の出力スキーマ整合性テスト（J-1）。
final class JSONRendererTests: XCTestCase {

    // MARK: - Helpers

    private func makeProject(annotations: [Annotation] = []) -> ProjectDocument {
        var project = ProjectDocument.empty()
        project.schemaVersion = "1.0.0"
        project.screenName = "Login"
        project.goal = "Fix spacing"
        project.annotations = annotations
        return project
    }

    private func makeAnnotation(
        id: String,
        priority: AnnotationPriority = .medium,
        doNotChange: Bool = false,
        targetRect: RectValue? = RectValue(x: 10, y: 20, width: 100, height: 50)
    ) -> Annotation {
        Annotation(
            id: id, type: .spacing, mode: .single,
            targetRect: targetRect, beforeRect: nil, afterRect: nil, callout: nil,
            instruction: "Instruction for \(id).",
            before: nil, after: nil, priority: priority,
            classification: nil, doNotChange: doNotChange, tags: [], status: .confirmed
        )
    }

    private func decode(_ data: Data) throws -> [String: Any] {
        try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    // MARK: - J-1: top-level fields

    func testTopLevelMetadataPresent() throws {
        let project = makeProject()
        let data = try JSONRenderer().render(project: project, imageSize: CGSize(width: 1440, height: 900))
        let json = try decode(data)

        XCTAssertEqual(json["schemaVersion"] as? String, "1.0.0")
        XCTAssertEqual(json["screenName"] as? String, "Login")
        XCTAssertEqual(json["imageWidth"] as? Int, 1440)
        XCTAssertEqual(json["imageHeight"] as? Int, 900)
    }

    func testTopLevelMetadata_ZeroWhenImageSizeOmitted() throws {
        let project = makeProject()
        let data = try JSONRenderer().render(project: project)
        let json = try decode(data)
        XCTAssertEqual(json["imageWidth"] as? Int, 0)
        XCTAssertEqual(json["imageHeight"] as? Int, 0)
    }

    // MARK: - J-1: per-annotation doNotChange field

    func testAnnotationDoNotChangeField_False() throws {
        let project = makeProject(annotations: [makeAnnotation(id: "A1", doNotChange: false)])
        let data = try JSONRenderer().render(project: project, imageSize: .zero)
        let json = try decode(data)
        let annotations = try XCTUnwrap(json["annotations"] as? [[String: Any]])
        let a1 = try XCTUnwrap(annotations.first)
        XCTAssertEqual(a1["doNotChange"] as? Bool, false)
    }

    func testAnnotationDoNotChangeField_True() throws {
        let project = makeProject(annotations: [makeAnnotation(id: "A1", doNotChange: true)])
        let data = try JSONRenderer().render(project: project, imageSize: .zero)
        let json = try decode(data)
        let annotations = try XCTUnwrap(json["annotations"] as? [[String: Any]])
        let a1 = try XCTUnwrap(annotations.first)
        XCTAssertEqual(a1["doNotChange"] as? Bool, true)
    }

    // MARK: - Regression: existing fields still present

    func testExistingFields_StillPresent() throws {
        let project = makeProject(annotations: [makeAnnotation(id: "A1")])
        let data = try JSONRenderer().render(project: project, imageSize: CGSize(width: 800, height: 600))
        let json = try decode(data)

        // top-level existing fields
        XCTAssertNotNil(json["goal"], "goal must be present")
        XCTAssertNotNil(json["mode"], "mode must be present")
        XCTAssertNotNil(json["annotations"], "annotations must be present")

        // per-annotation existing fields
        let annotations = try XCTUnwrap(json["annotations"] as? [[String: Any]])
        let a1 = try XCTUnwrap(annotations.first)
        XCTAssertNotNil(a1["id"], "id must be present")
        XCTAssertNotNil(a1["type"], "type must be present")
        XCTAssertNotNil(a1["instruction"], "instruction must be present")
        XCTAssertNotNil(a1["priority"], "priority must be present")
        XCTAssertNotNil(a1["rect"], "rect must be present (existing field)")
    }

    // MARK: - Move annotation fields (docs/spec/09)

    func testMoveAnnotationEmitsDestinationFields() throws {
        let move = Annotation(
            id: "A5", type: .move, mode: .single,
            targetRect: RectValue(x: 80, y: 300, width: 160, height: 44),
            beforeRect: nil, afterRect: nil, callout: nil,
            instruction: "Move into header.",
            before: nil, after: nil, priority: .high,
            classification: nil, doNotChange: false, tags: [], status: .confirmed,
            shape: .rect,
            destinationRect: RectValue(x: 400, y: 120, width: 160, height: 44),
            destinationAnchor: DestinationAnchor(relativeTo: "header", placement: .insideEnd),
            moveDelta: MoveDelta(dx: 320, dy: -180)
        )
        let project = makeProject(annotations: [move])
        let data = try JSONRenderer().render(project: project, imageSize: .zero)
        let json = try decode(data)
        let annotations = try XCTUnwrap(json["annotations"] as? [[String: Any]])
        let a5 = try XCTUnwrap(annotations.first)

        let dest = try XCTUnwrap(a5["destinationRect"] as? [String: Any])
        XCTAssertEqual(dest["x"] as? Double, 400)
        let anchor = try XCTUnwrap(a5["destinationAnchor"] as? [String: Any])
        XCTAssertEqual(anchor["placement"] as? String, "inside-end")
        let delta = try XCTUnwrap(a5["moveDelta"] as? [String: Any])
        XCTAssertEqual(delta["dx"] as? Double, 320)
    }

    func testNonMoveAnnotationOmitsDestinationFields() throws {
        let project = makeProject(annotations: [makeAnnotation(id: "A1")])
        let data = try JSONRenderer().render(project: project, imageSize: .zero)
        let json = try decode(data)
        let annotations = try XCTUnwrap(json["annotations"] as? [[String: Any]])
        let a1 = try XCTUnwrap(annotations.first)
        XCTAssertNil(a1["destinationRect"], "non-move annotation must not carry destinationRect")
        XCTAssertNil(a1["moveDelta"], "non-move annotation must not carry moveDelta")
    }

    // MARK: - Valid JSON

    func testOutputIsValidJSON() throws {
        let project = makeProject(annotations: [makeAnnotation(id: "A1"), makeAnnotation(id: "A2", doNotChange: true)])
        let data = try JSONRenderer().render(project: project, imageSize: CGSize(width: 1000, height: 700))
        XCTAssertNoThrow(try JSONSerialization.jsonObject(with: data), "output must be valid JSON")
    }

    func testIgnoredAnnotationIsExcludedFromAnnotationsButRecordedWithReason() throws {
        var ignored = makeAnnotation(id: "A2")
        ignored.status = .ignored
        ignored.exclusionReason = "Duplicate of the primary trace"
        let data = try JSONRenderer().render(project: makeProject(annotations: [ignored]))
        let json = try decode(data)

        XCTAssertEqual((json["annotations"] as? [[String: Any]])?.count, 0)
        let excluded = try XCTUnwrap(json["excludedAnnotations"] as? [[String: Any]])
        XCTAssertEqual(excluded.first?["id"] as? String, "A1")
        XCTAssertEqual(excluded.first?["reason"] as? String, "Duplicate of the primary trace")
    }
}

import XCTest
@testable import PatchLens

/// Annotation の JSON encode/decode 往復（docs/spec/10 テスト対象）。
final class AnnotationCodableTests: XCTestCase {
    func testAnnotationRoundTrip() throws {
        let annotation = Annotation(
            id: "A1",
            type: .spacing,
            mode: .single,
            targetRect: RectValue(x: 660, y: 520, width: 360, height: 48),
            beforeRect: nil,
            afterRect: nil,
            callout: nil,
            instruction: "Move the primary button 24px downward.",
            before: nil,
            after: nil,
            priority: .high,
            classification: nil,
            doNotChange: false,
            tags: ["spacing", "button"],
            status: .confirmed
        )

        let data = try JSONEncoder().encode(annotation)
        let decoded = try JSONDecoder().decode(Annotation.self, from: data)

        XCTAssertEqual(annotation, decoded)
    }

    func testMoveAnnotationRoundTrip() throws {
        let annotation = Annotation(
            id: "A5",
            type: .move,
            mode: .single,
            targetRect: RectValue(x: 80, y: 300, width: 160, height: 44),
            beforeRect: nil,
            afterRect: nil,
            callout: nil,
            instruction: "Move the Login button into the header, right-aligned.",
            before: nil,
            after: nil,
            priority: .high,
            classification: nil,
            doNotChange: false,
            tags: ["move"],
            status: .confirmed,
            shape: .rect,
            destinationRect: RectValue(x: 400, y: 120, width: 160, height: 44),
            destinationAnchor: DestinationAnchor(relativeTo: "header", placement: .insideEnd),
            moveDelta: MoveDelta(dx: 320, dy: -180)
        )

        let data = try JSONEncoder().encode(annotation)
        let decoded = try JSONDecoder().decode(Annotation.self, from: data)

        XCTAssertEqual(annotation, decoded)
        XCTAssertEqual(decoded.destinationRect, RectValue(x: 400, y: 120, width: 160, height: 44))
        XCTAssertEqual(decoded.destinationAnchor?.placement, .insideEnd)
        XCTAssertEqual(decoded.moveDelta, MoveDelta(dx: 320, dy: -180))
    }

    /// `destinationAnchor.placement` の raw 値が docs/schemas の enum と一致する。
    func testDestinationAnchorPlacementRawValue() throws {
        let anchor = DestinationAnchor(relativeTo: "header", placement: .insideEnd)
        let data = try JSONEncoder().encode(anchor)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(json["placement"] as? String, "inside-end")
    }

    func testProjectDocumentEmptyRoundTrip() throws {
        let project = ProjectDocument.empty()
        let data = try JSONEncoder().encode(project)
        let decoded = try JSONDecoder().decode(ProjectDocument.self, from: data)
        XCTAssertEqual(project.schemaVersion, decoded.schemaVersion)
        XCTAssertEqual(project.mode, decoded.mode)
    }

    // MARK: - RectValue.overlaps

    /// 面積のある重なり → true（B の左辺が A の内部にある）。
    func testRectValue_Overlaps_AreaOverlap_ReturnsTrue() {
        let a = RectValue(x: 0, y: 0, width: 100, height: 100)
        let b = RectValue(x: 50, y: 50, width: 100, height: 100)
        XCTAssertTrue(a.overlaps(b), "rects with area overlap must return true")
        XCTAssertTrue(b.overlaps(a), "overlaps must be symmetric")
    }

    /// 境界接触のみ（辺が一致）→ false。
    func testRectValue_Overlaps_EdgeTouch_ReturnsFalse() {
        // a の右辺 (x=100) == b の左辺 (x=100)。辺接触は面積ゼロなので false。
        let a = RectValue(x: 0, y: 0, width: 100, height: 100)
        let b = RectValue(x: 100, y: 0, width: 100, height: 100)
        XCTAssertFalse(a.overlaps(b), "edge-touch (zero-area intersection) must return false")
        XCTAssertFalse(b.overlaps(a), "overlaps must be symmetric for edge-touch")
    }

    /// 完全分離 → false。
    func testRectValue_Overlaps_FullySeparate_ReturnsFalse() {
        let a = RectValue(x: 0, y: 0, width: 50, height: 50)
        let b = RectValue(x: 200, y: 200, width: 50, height: 50)
        XCTAssertFalse(a.overlaps(b), "non-overlapping rects must return false")
    }

    /// 一方が他方を完全に内包 → true。
    func testRectValue_Overlaps_ContainedInside_ReturnsTrue() {
        let outer = RectValue(x: 0, y: 0, width: 200, height: 200)
        let inner = RectValue(x: 50, y: 50, width: 50, height: 50)
        XCTAssertTrue(outer.overlaps(inner), "fully contained rect must return true")
        XCTAssertTrue(inner.overlaps(outer), "containment overlaps must be symmetric")
    }
}

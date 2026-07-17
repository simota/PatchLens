import XCTest
import CoreGraphics
@testable import PatchLens

/// relation ツール（2注釈間の関係, docs/spec/07）の Codable / humanInstruction /
/// 状態機械 / レンダラ・フィルタのリグレッションテスト。
final class RelationTests: XCTestCase {

    // MARK: - Helpers

    /// 指定 ID・矩形・status を持つ最小の注釈。identity mapper でその矩形中心が
    /// そのまま view 座標になるため、relationTap のヒットテストに使える。
    private func makeAnnotation(
        id: String,
        rect: RectValue,
        status: AnnotationStatus = .confirmed
    ) -> Annotation {
        Annotation(
            id: id, type: .layout, mode: .single,
            targetRect: rect, beforeRect: nil, afterRect: nil, callout: nil,
            instruction: "Instruction for \(id).",
            before: nil, after: nil, priority: .medium,
            classification: nil, doNotChange: false, tags: [], status: status
        )
    }

    private func makeProject(
        annotations: [Annotation] = [],
        relations: [Relation] = []
    ) -> ProjectDocument {
        var project = ProjectDocument.empty()
        project.annotations = annotations
        project.relations = relations
        return project
    }

    private func center(of rect: RectValue) -> CGPoint {
        CGPoint(x: rect.x + rect.width / 2, y: rect.y + rect.height / 2)
    }

    // MARK: - Codable: back-compat (missing "relations" key → [])

    func testDecode_MissingRelationsKey_DefaultsToEmpty() throws {
        // relations キーを意図的に省略した project.json 相当。
        let json = """
        {
          "id": "550e8400-e29b-41d4-a716-446655440000",
          "schemaVersion": "1.0.0",
          "title": "Legacy Project",
          "goal": "Fix spacing",
          "mode": "single",
          "images": [],
          "annotations": [],
          "diffGroups": [],
          "zoomInsets": [],
          "exportConfig": {
            "template": "codingAgentPatch",
            "outputWidth": 1440,
            "outputScale": 2.0,
            "includeMarkdown": true,
            "includeJSON": true,
            "includeSourceImages": true,
            "includeCoordinatesFooter": true,
            "includeZoomedDetails": true,
            "numberingStyle": "A1",
            "showGrid": false,
            "showLegend": true
          }
        }
        """.data(using: .utf8)!

        let decoded = try JSONDecoder().decode(ProjectDocument.self, from: json)

        XCTAssertEqual(decoded.relations, [],
                       "missing 'relations' key must decode as [] for backward compat")
    }

    // MARK: - Codable: round-trip with relations

    func testRoundTrip_RelationsPreserved() throws {
        let relations = [
            Relation(id: "R1", from: "A1", to: "A2", kind: .align, axis: .left),
            Relation(id: "R2", from: "A2", to: "A3", kind: .matchSize, axis: nil, note: "keep widths"),
        ]
        let project = makeProject(relations: relations)

        let encoded = try JSONEncoder().encode(project)
        let decoded = try JSONDecoder().decode(ProjectDocument.self, from: encoded)

        XCTAssertEqual(decoded.relations, relations,
                       "relations must survive encode → decode unchanged")
    }

    // MARK: - humanInstruction phrasing per RelationKind

    func testHumanInstruction_AlignUsesAxis() {
        let top = Relation(id: "R1", from: "A1", to: "A2", kind: .align, axis: .top)
        XCTAssertEqual(top.humanInstruction, "Align A2 to A1 on the top edge")

        let left = Relation(id: "R1", from: "A1", to: "A2", kind: .align, axis: .left)
        XCTAssertEqual(left.humanInstruction, "Align A2 to A1 on the left edge")
    }

    func testHumanInstruction_AlignWithoutAxisDefaultsToTop() {
        let r = Relation(id: "R1", from: "A1", to: "A2", kind: .align, axis: nil)
        XCTAssertEqual(r.humanInstruction, "Align A2 to A1 on the top edge",
                       "align with nil axis must fall back to top edge")
    }

    func testHumanInstruction_NonAlignKindsIgnoreAxis() {
        // axis を渡しても align 以外の文言は変わらない。
        let cases: [(RelationKind, String)] = [
            (.equalSpacing, "Make A2 use the same spacing as A1"),
            (.matchSize,    "Match the size of A2 to A1"),
            (.sameStyle,    "Give A2 the same style as A1"),
            (.keepRatio,    "Keep the size ratio between A1 and A2"),
        ]
        for (kind, expected) in cases {
            let r = Relation(id: "R1", from: "A1", to: "A2", kind: kind, axis: .bottom)
            XCTAssertEqual(r.humanInstruction, expected,
                           "\(kind) must ignore axis and read '\(expected)'")
        }
    }

    // MARK: - relationTap state machine

    /// A1 と A2 を別々の矩形に置き、identity mapper でそれぞれの中心をタップする。
    @MainActor
    func testRelationTap_FirstTapSetsPending_SecondTapCreatesAlignTop() {
        let a1 = makeAnnotation(id: "A1", rect: RectValue(x: 0, y: 0, width: 40, height: 40))
        let a2 = makeAnnotation(id: "A2", rect: RectValue(x: 200, y: 200, width: 40, height: 40))
        let vm = ProjectViewModel()
        vm.project.annotations = [a1, a2]
        let mapper = CoordinateMapper(viewOrigin: .zero, zoom: 1.0, imageScale: 1.0)

        // 1st tap on A1 → pending set, no relation yet
        let first = vm.relationTap(atViewPoint: center(of: a1.targetRect!), mapper: mapper)
        XCTAssertNil(first, "first tap must not create a relation")
        XCTAssertEqual(vm.pendingRelationFromID, "A1")
        XCTAssertTrue(vm.project.relations.isEmpty)

        // 2nd tap on A2 (different) → creates R1 align/top
        let created = vm.relationTap(atViewPoint: center(of: a2.targetRect!), mapper: mapper)
        let r = try! XCTUnwrap(created, "second tap on a different annotation must create a relation")
        XCTAssertEqual(r.id, "R1")
        XCTAssertEqual(r.from, "A1")
        XCTAssertEqual(r.to, "A2")
        XCTAssertEqual(r.kind, .align)
        XCTAssertEqual(r.axis, .top)
        XCTAssertEqual(vm.project.relations, [r])
        XCTAssertNil(vm.pendingRelationFromID, "pending must clear after creation")
    }

    @MainActor
    func testRelationTap_SameAnnotationIgnored() {
        let a1 = makeAnnotation(id: "A1", rect: RectValue(x: 0, y: 0, width: 40, height: 40))
        let vm = ProjectViewModel()
        vm.project.annotations = [a1]
        let mapper = CoordinateMapper(viewOrigin: .zero, zoom: 1.0, imageScale: 1.0)

        _ = vm.relationTap(atViewPoint: center(of: a1.targetRect!), mapper: mapper)
        let second = vm.relationTap(atViewPoint: center(of: a1.targetRect!), mapper: mapper)

        XCTAssertNil(second, "tapping the same annotation twice must not create a relation")
        XCTAssertTrue(vm.project.relations.isEmpty)
        XCTAssertEqual(vm.pendingRelationFromID, "A1",
                       "a same-annotation second tap leaves pending intact (no self-relation)")
    }

    @MainActor
    func testRelationTap_EmptySpaceCancelsPending() {
        let a1 = makeAnnotation(id: "A1", rect: RectValue(x: 0, y: 0, width: 40, height: 40))
        let vm = ProjectViewModel()
        vm.project.annotations = [a1]
        let mapper = CoordinateMapper(viewOrigin: .zero, zoom: 1.0, imageScale: 1.0)

        _ = vm.relationTap(atViewPoint: center(of: a1.targetRect!), mapper: mapper)
        XCTAssertEqual(vm.pendingRelationFromID, "A1")

        // tap on empty space (far from any annotation)
        let result = vm.relationTap(atViewPoint: CGPoint(x: 1000, y: 1000), mapper: mapper)

        XCTAssertNil(result)
        XCTAssertNil(vm.pendingRelationFromID, "empty-space tap must cancel pending")
        XCTAssertTrue(vm.project.relations.isEmpty)
    }

    // MARK: - nextRelationID sequence

    @MainActor
    func testRelationTap_NextRelationIDSequence_R1ThenR2() {
        let a1 = makeAnnotation(id: "A1", rect: RectValue(x: 0, y: 0, width: 40, height: 40))
        let a2 = makeAnnotation(id: "A2", rect: RectValue(x: 200, y: 0, width: 40, height: 40))
        let a3 = makeAnnotation(id: "A3", rect: RectValue(x: 400, y: 0, width: 40, height: 40))
        let vm = ProjectViewModel()
        vm.project.annotations = [a1, a2, a3]
        let mapper = CoordinateMapper(viewOrigin: .zero, zoom: 1.0, imageScale: 1.0)

        _ = vm.relationTap(atViewPoint: center(of: a1.targetRect!), mapper: mapper)
        let r1 = vm.relationTap(atViewPoint: center(of: a2.targetRect!), mapper: mapper)
        _ = vm.relationTap(atViewPoint: center(of: a2.targetRect!), mapper: mapper)
        let r2 = vm.relationTap(atViewPoint: center(of: a3.targetRect!), mapper: mapper)

        // ID は R1, R2 と採番され、注釈の A* ID には影響されない。
        XCTAssertEqual(r1?.id, "R1")
        XCTAssertEqual(r2?.id, "R2")
        XCTAssertEqual(vm.project.relations.map(\.id), ["R1", "R2"])
    }

    // MARK: - updateRelationKind / updateRelationAxis

    @MainActor
    func testUpdateRelationKind_ClearsAxisWhenLeavingAlign_RestoresWhenEntering() {
        let vm = ProjectViewModel()
        vm.project.relations = [Relation(id: "R1", from: "A1", to: "A2", kind: .align, axis: .left)]

        // leaving align → axis cleared
        vm.updateRelationKind(.matchSize, for: "R1")
        XCTAssertEqual(vm.project.relations[0].kind, .matchSize)
        XCTAssertNil(vm.project.relations[0].axis, "leaving align must clear axis")

        // re-entering align → axis restored to .top
        vm.updateRelationKind(.align, for: "R1")
        XCTAssertEqual(vm.project.relations[0].kind, .align)
        XCTAssertEqual(vm.project.relations[0].axis, .top, "entering align must restore .top axis")
    }

    @MainActor
    func testUpdateRelationAxis_MutatesAxis() {
        let vm = ProjectViewModel()
        vm.project.relations = [Relation(id: "R1", from: "A1", to: "A2", kind: .align, axis: .top)]

        vm.updateRelationAxis(.bottom, for: "R1")

        XCTAssertEqual(vm.project.relations[0].axis, .bottom)
    }

    // MARK: - deleteAnnotation cleans dangling relations + clears matching pending

    @MainActor
    func testDeleteAnnotation_RemovesReferencingRelations_AndClearsPending() {
        let a1 = makeAnnotation(id: "A1", rect: RectValue(x: 0, y: 0, width: 40, height: 40))
        let a2 = makeAnnotation(id: "A2", rect: RectValue(x: 200, y: 0, width: 40, height: 40))
        let a3 = makeAnnotation(id: "A3", rect: RectValue(x: 400, y: 0, width: 40, height: 40))
        let vm = ProjectViewModel()
        vm.project.annotations = [a1, a2, a3]
        vm.project.relations = [
            Relation(id: "R1", from: "A1", to: "A2", kind: .align, axis: .top),   // references A1 (from)
            Relation(id: "R2", from: "A3", to: "A1", kind: .matchSize),           // references A1 (to)
            Relation(id: "R3", from: "A2", to: "A3", kind: .sameStyle),           // unrelated to A1
        ]
        vm.pendingRelationFromID = "A1"

        vm.deleteAnnotation(id: "A1")

        XCTAssertEqual(vm.project.relations.map(\.id), ["R3"],
                       "relations referencing A1 (from OR to) must be removed; unrelated ones survive")
        XCTAssertNil(vm.pendingRelationFromID, "pending must clear when it matches the deleted annotation")
        XCTAssertFalse(vm.project.annotations.contains { $0.id == "A1" })
    }

    @MainActor
    func testDeleteAnnotation_LeavesNonMatchingPendingIntact() {
        let a1 = makeAnnotation(id: "A1", rect: RectValue(x: 0, y: 0, width: 40, height: 40))
        let a2 = makeAnnotation(id: "A2", rect: RectValue(x: 200, y: 0, width: 40, height: 40))
        let vm = ProjectViewModel()
        vm.project.annotations = [a1, a2]
        vm.pendingRelationFromID = "A2"

        vm.deleteAnnotation(id: "A1")

        XCTAssertEqual(vm.pendingRelationFromID, "A2",
                       "deleting a different annotation must not clear an unrelated pending")
    }

    // MARK: - Renderer filtering: dangling relations omitted, confirmed ones rendered

    func testJSONRenderer_OmitsRelationWithNonConfirmedEndpoint() throws {
        let a1 = makeAnnotation(id: "A1", rect: RectValue(x: 0, y: 0, width: 40, height: 40), status: .confirmed)
        let a2 = makeAnnotation(id: "A2", rect: RectValue(x: 200, y: 0, width: 40, height: 40), status: .candidate)
        let project = makeProject(
            annotations: [a1, a2],
            relations: [Relation(id: "R1", from: "A1", to: "A2", kind: .align, axis: .top)]
        )

        let data = try JSONRenderer().render(project: project, imageSize: .zero)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let relations = try XCTUnwrap(json["relations"] as? [[String: Any]])

        XCTAssertTrue(relations.isEmpty,
                      "a relation whose endpoint is not confirmed must be omitted from JSON")
    }

    func testJSONRenderer_OmitsRelationWithMissingEndpoint() throws {
        // A2 が存在しない（削除済み相当）。
        let a1 = makeAnnotation(id: "A1", rect: RectValue(x: 0, y: 0, width: 40, height: 40))
        let project = makeProject(
            annotations: [a1],
            relations: [Relation(id: "R1", from: "A1", to: "A2", kind: .align, axis: .top)]
        )

        let data = try JSONRenderer().render(project: project, imageSize: .zero)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let relations = try XCTUnwrap(json["relations"] as? [[String: Any]])

        XCTAssertTrue(relations.isEmpty,
                      "a relation referencing a deleted annotation must be omitted from JSON")
    }

    func testJSONRenderer_RendersFullyConfirmedRelationWithCorrectShape() throws {
        let a1 = makeAnnotation(id: "A1", rect: RectValue(x: 0, y: 0, width: 40, height: 40))
        let a2 = makeAnnotation(id: "A2", rect: RectValue(x: 200, y: 0, width: 40, height: 40))
        let project = makeProject(
            annotations: [a1, a2],
            relations: [Relation(id: "R1", from: "A1", to: "A2", kind: .align, axis: .left)]
        )

        let data = try JSONRenderer().render(project: project, imageSize: .zero)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let relations = try XCTUnwrap(json["relations"] as? [[String: Any]])
        let r1 = try XCTUnwrap(relations.first)

        XCTAssertEqual(relations.count, 1)
        XCTAssertEqual(r1["id"] as? String, "R1")
        XCTAssertEqual(r1["from"] as? String, "A1")
        XCTAssertEqual(r1["to"] as? String, "A2")
        // JSON キーは "relation"（"kind" ではない）。
        XCTAssertEqual(r1["relation"] as? String, "align")
        XCTAssertEqual(r1["axis"] as? String, "left")
        XCTAssertNil(r1["kind"], "JSON must use the 'relation' key, not 'kind'")
    }

    func testMarkdownRenderer_OmitsDanglingRelation_NoRelationsSection() throws {
        let a1 = makeAnnotation(id: "A1", rect: RectValue(x: 0, y: 0, width: 40, height: 40), status: .confirmed)
        let a2 = makeAnnotation(id: "A2", rect: RectValue(x: 200, y: 0, width: 40, height: 40), status: .ignored)
        let project = makeProject(
            annotations: [a1, a2],
            relations: [Relation(id: "R1", from: "A1", to: "A2", kind: .align, axis: .top)]
        )

        let md = try MarkdownRenderer().render(project: project, imageSize: .zero)

        XCTAssertFalse(md.contains("## Relations"),
                       "MD must omit the Relations section when no relation has both endpoints confirmed")
        XCTAssertFalse(md.contains("R1:"))
    }

    func testMarkdownRenderer_RendersConfirmedRelationWithHumanInstruction() throws {
        let a1 = makeAnnotation(id: "A1", rect: RectValue(x: 0, y: 0, width: 40, height: 40))
        let a2 = makeAnnotation(id: "A2", rect: RectValue(x: 200, y: 0, width: 40, height: 40))
        let project = makeProject(
            annotations: [a1, a2],
            relations: [Relation(id: "R1", from: "A1", to: "A2", kind: .align, axis: .top)]
        )

        let md = try MarkdownRenderer().render(project: project, imageSize: .zero)

        XCTAssertTrue(md.contains("## Relations"))
        XCTAssertTrue(md.contains("- R1: Align A2 to A1 on the top edge"),
                      "MD Relations line must read '- <id>: <humanInstruction>'")
    }
}

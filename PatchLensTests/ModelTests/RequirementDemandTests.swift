import XCTest
import CoreGraphics
@testable import PatchLens

/// 要件レビュー由来の R-2(Relation.value) / R-4(nextRelationKind sticky) /
/// R-5(ConstraintReason) のユニットテスト。純粋なモデル / レンダラ / VM のコアを固定する。
final class RequirementDemandTests: XCTestCase {

    // MARK: - Helpers

    private func makeAnnotation(
        id: String,
        rect: RectValue? = RectValue(x: 0, y: 0, width: 40, height: 40),
        instruction: String = "Instruction for thing.",
        doNotChange: Bool = false,
        constraintReason: ConstraintReason? = nil,
        status: AnnotationStatus = .confirmed
    ) -> Annotation {
        Annotation(
            id: id, type: doNotChange ? .constraint : .layout, mode: .single,
            targetRect: rect, beforeRect: nil, afterRect: nil, callout: nil,
            instruction: instruction,
            before: nil, after: nil, priority: .medium,
            classification: nil, doNotChange: doNotChange, tags: [], status: status,
            constraintReason: constraintReason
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

    // MARK: - R-2: Relation.value — humanInstruction suffix

    func testHumanInstruction_AppendsTargetSuffixWhenValueSet() {
        let r = Relation(id: "R1", from: "A1", to: "A2", kind: .matchSize, value: "24px")
        XCTAssertEqual(r.humanInstruction, "Match the size of A2 to A1 (target: 24px)")
    }

    func testHumanInstruction_NoSuffixWhenValueNilOrEmpty() {
        let nilValue = Relation(id: "R1", from: "A1", to: "A2", kind: .matchSize, value: nil)
        XCTAssertEqual(nilValue.humanInstruction, "Match the size of A2 to A1")

        let emptyValue = Relation(id: "R1", from: "A1", to: "A2", kind: .matchSize, value: "")
        XCTAssertEqual(emptyValue.humanInstruction, "Match the size of A2 to A1",
                       "empty value must not add a (target: ) suffix")
    }

    func testHumanInstruction_ValueSuffixOnAlignKeepsAxis() {
        let r = Relation(id: "R1", from: "A1", to: "A2", kind: .align, axis: .top, value: "0px")
        XCTAssertEqual(r.humanInstruction, "Align A2 to A1 on the top edge (target: 0px)")
    }

    // MARK: - R-2: Relation.value — JSON round-trip and legacy decode

    func testRelationValue_RoundTrips() throws {
        let r = Relation(id: "R1", from: "A1", to: "A2", kind: .matchSize, value: "space.400")
        let decoded = try JSONDecoder().decode(Relation.self, from: JSONEncoder().encode(r))
        XCTAssertEqual(decoded.value, "space.400")
        XCTAssertEqual(decoded, r)
    }

    func testRelationValue_OmittedFromJSONWhenNil() throws {
        let r = Relation(id: "R1", from: "A1", to: "A2", kind: .align, axis: .top, value: nil)
        let json = try XCTUnwrap(
            JSONSerialization.jsonObject(with: try JSONEncoder().encode(r)) as? [String: Any]
        )
        XCTAssertNil(json["value"], "nil value must be absent from the encoded Relation JSON")
    }

    func testRelationValue_PresentInJSONWhenSet() throws {
        let r = Relation(id: "R1", from: "A1", to: "A2", kind: .matchSize, value: "24px")
        let json = try XCTUnwrap(
            JSONSerialization.jsonObject(with: try JSONEncoder().encode(r)) as? [String: Any]
        )
        XCTAssertEqual(json["value"] as? String, "24px")
    }

    func testRelationValue_LegacyDecodeWithoutValueKeyIsNil() throws {
        // value キーを持たない旧 JSON は合成 Codable により nil として復元される。
        let legacy = """
        { "id": "R1", "from": "A1", "to": "A2", "kind": "matchSize" }
        """.data(using: .utf8)!
        let decoded = try JSONDecoder().decode(Relation.self, from: legacy)
        XCTAssertNil(decoded.value, "missing 'value' key must decode as nil")
    }

    // MARK: - R-2: AgentRelation.value emission via JSONRenderer

    func testJSONRenderer_EmitsRelationValueWhenSet() throws {
        let a1 = makeAnnotation(id: "A1")
        let a2 = makeAnnotation(id: "A2")
        let project = makeProject(
            annotations: [a1, a2],
            relations: [Relation(id: "R1", from: "A1", to: "A2", kind: .matchSize, value: "24px")]
        )
        let data = try JSONRenderer().render(project: project, imageSize: .zero)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let r1 = try XCTUnwrap((json["relations"] as? [[String: Any]])?.first)
        XCTAssertEqual(r1["value"] as? String, "24px")
    }

    func testJSONRenderer_OmitsRelationValueWhenNil() throws {
        let a1 = makeAnnotation(id: "A1")
        let a2 = makeAnnotation(id: "A2")
        let project = makeProject(
            annotations: [a1, a2],
            relations: [Relation(id: "R1", from: "A1", to: "A2", kind: .align, axis: .top)]
        )
        let data = try JSONRenderer().render(project: project, imageSize: .zero)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let r1 = try XCTUnwrap((json["relations"] as? [[String: Any]])?.first)
        XCTAssertNil(r1["value"], "AgentRelation must omit value when the relation has none")
    }

    // MARK: - R-2: ProjectViewModel.updateRelationValue trimming

    @MainActor
    func testUpdateRelationValue_TrimsAndStoresNonEmpty() {
        let vm = ProjectViewModel()
        vm.project.relations = [Relation(id: "R1", from: "A1", to: "A2", kind: .matchSize)]
        vm.updateRelationValue("  24px  ", for: "R1")
        XCTAssertEqual(vm.project.relations[0].value, "24px", "value must be whitespace-trimmed")
    }

    @MainActor
    func testUpdateRelationValue_WhitespaceOnlyStoredAsNil() {
        let vm = ProjectViewModel()
        vm.project.relations = [Relation(id: "R1", from: "A1", to: "A2", kind: .matchSize, value: "old")]
        vm.updateRelationValue("   ", for: "R1")
        XCTAssertNil(vm.project.relations[0].value, "whitespace-only value must be stored as nil")

        vm.updateRelationValue("set", for: "R1")
        vm.updateRelationValue("", for: "R1")
        XCTAssertNil(vm.project.relations[0].value, "empty value must clear to nil")
    }

    // MARK: - R-4: nextRelationKind sticky default

    @MainActor
    func testNextRelationKind_DefaultsToAlign() {
        XCTAssertEqual(ProjectViewModel().nextRelationKind, .align)
    }

    @MainActor
    func testRelationTap_UsesNextRelationKindForNewRelation() {
        let a1 = makeAnnotation(id: "A1", rect: RectValue(x: 0, y: 0, width: 40, height: 40))
        let a2 = makeAnnotation(id: "A2", rect: RectValue(x: 200, y: 200, width: 40, height: 40))
        let vm = ProjectViewModel()
        vm.project.annotations = [a1, a2]
        vm.nextRelationKind = .matchSize           // ツールバーで matchSize を選んだ状態
        let mapper = CoordinateMapper(viewOrigin: .zero, zoom: 1.0, imageScale: 1.0)

        _ = vm.relationTap(atViewPoint: center(of: a1.targetRect!), mapper: mapper)
        let created = vm.relationTap(atViewPoint: center(of: a2.targetRect!), mapper: mapper)

        let r = try! XCTUnwrap(created)
        XCTAssertEqual(r.kind, .matchSize, "created relation must inherit nextRelationKind")
        XCTAssertNil(r.axis, "non-align kind must have nil axis")
    }

    @MainActor
    func testUpdateRelationKind_SetsStickyDefault_NextRelationInherits() {
        let a1 = makeAnnotation(id: "A1", rect: RectValue(x: 0, y: 0, width: 40, height: 40))
        let a2 = makeAnnotation(id: "A2", rect: RectValue(x: 200, y: 200, width: 40, height: 40))
        let a3 = makeAnnotation(id: "A3", rect: RectValue(x: 400, y: 400, width: 40, height: 40))
        let vm = ProjectViewModel()
        vm.project.annotations = [a1, a2, a3]
        vm.project.relations = [Relation(id: "R1", from: "A1", to: "A2", kind: .align, axis: .top)]
        let mapper = CoordinateMapper(viewOrigin: .zero, zoom: 1.0, imageScale: 1.0)

        // R1 を sameStyle に変更 → sticky default も sameStyle になる。
        vm.updateRelationKind(.sameStyle, for: "R1")
        XCTAssertEqual(vm.nextRelationKind, .sameStyle)

        // 次に作る relation は sameStyle を継承し、axis は nil。
        _ = vm.relationTap(atViewPoint: center(of: a1.targetRect!), mapper: mapper)
        let created = vm.relationTap(atViewPoint: center(of: a3.targetRect!), mapper: mapper)
        let r = try! XCTUnwrap(created)
        XCTAssertEqual(r.kind, .sameStyle)
        XCTAssertNil(r.axis)
    }

    // MARK: - R-5: ConstraintReason — Codable

    func testAnnotation_LegacyDecodeWithoutConstraintReasonIsNil() throws {
        // constraintReason キーを持たない旧 JSON は nil として復元される。
        let legacy = """
        {
          "id": "A1", "type": "constraint", "mode": "single",
          "instruction": "Keep the logo.", "priority": "high",
          "doNotChange": true, "tags": [], "status": "confirmed"
        }
        """.data(using: .utf8)!
        let decoded = try JSONDecoder().decode(Annotation.self, from: legacy)
        XCTAssertNil(decoded.constraintReason, "missing constraintReason must decode as nil")
    }

    func testAnnotation_ConstraintReasonRoundTrips() throws {
        let a = makeAnnotation(id: "A1", doNotChange: true, constraintReason: .legalLock)
        let decoded = try JSONDecoder().decode(Annotation.self, from: try JSONEncoder().encode(a))
        XCTAssertEqual(decoded.constraintReason, .legalLock)
        XCTAssertEqual(decoded, a)
    }

    // MARK: - R-5: ConstraintReason.displayName hyphen mapping

    func testConstraintReason_DisplayNameMapping() {
        let expected: [ConstraintReason: String] = [
            .brandLock: "brand-lock",
            .legalLock: "legal-lock",
            .layoutLock: "layout-lock",
            .accessibility: "accessibility",
            .dataIntegrity: "data-integrity",
            .other: "other",
        ]
        for reason in ConstraintReason.allCases {
            XCTAssertEqual(reason.displayName, expected[reason],
                           "\(reason) displayName must be the hyphenated form")
        }
    }

    // MARK: - R-5: JSONRenderer reason emission

    func testJSONRenderer_EmitsReasonOnlyWhenDoNotChangeTrue() throws {
        // doNotChange=true + reason set → reason 出力。
        let locked = makeAnnotation(id: "A1", doNotChange: true, constraintReason: .brandLock)
        let data = try JSONRenderer().render(project: makeProject(annotations: [locked]))
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let a1 = try XCTUnwrap((json["annotations"] as? [[String: Any]])?.first)
        XCTAssertEqual(a1["reason"] as? String, "brandLock")
    }

    func testJSONRenderer_OmitsReasonWhenDoNotChangeFalse() throws {
        // doNotChange=false なのに reason がセットされていても出力しない。
        var a = makeAnnotation(id: "A1", doNotChange: false)
        a.constraintReason = .brandLock          // 矛盾状態を強制
        let data = try JSONRenderer().render(project: makeProject(annotations: [a]))
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let a1 = try XCTUnwrap((json["annotations"] as? [[String: Any]])?.first)
        XCTAssertNil(a1["reason"], "reason must be omitted when doNotChange is false")
    }

    // MARK: - R-5: MarkdownRenderer "Do not change" reason suffix

    func testMarkdownRenderer_AppendsReasonSuffix() throws {
        let locked = makeAnnotation(
            id: "A1", instruction: "Keep the brand logo.",
            doNotChange: true, constraintReason: .brandLock
        )
        let md = try MarkdownRenderer().render(project: makeProject(annotations: [locked]), imageSize: .zero)
        XCTAssertTrue(md.contains("## Do not change"))
        XCTAssertTrue(md.contains("- A1: Keep the brand logo. (reason: brand-lock)"),
                      "MD constraint line must append ' (reason: <displayName>)'")
    }

    func testMarkdownRenderer_NoReasonSuffixWhenReasonNil() throws {
        let locked = makeAnnotation(id: "A1", instruction: "Keep this.", doNotChange: true)
        let md = try MarkdownRenderer().render(project: makeProject(annotations: [locked]), imageSize: .zero)
        XCTAssertTrue(md.contains("- A1: Keep this."))
        XCTAssertFalse(md.contains("(reason:"), "no reason → no suffix")
    }

    // MARK: - R-5: VM updateConstraintReason / clear on doNotChange off

    @MainActor
    func testUpdateConstraintReason_SetsReason() {
        let vm = ProjectViewModel()
        vm.project.annotations = [makeAnnotation(id: "A1", doNotChange: true)]
        vm.updateConstraintReason(.accessibility, for: "A1")
        XCTAssertEqual(vm.project.annotations[0].constraintReason, .accessibility)
    }

    @MainActor
    func testUpdateDoNotChange_OffClearsConstraintReason() {
        // doNotChange を解除すると理由も破棄される（type が constraint だった場合）。
        let vm = ProjectViewModel()
        vm.project.annotations = [makeAnnotation(id: "A1", doNotChange: true, constraintReason: .layoutLock)]

        vm.updateDoNotChange(false, for: "A1")

        XCTAssertFalse(vm.project.annotations[0].doNotChange)
        XCTAssertNil(vm.project.annotations[0].constraintReason,
                     "turning doNotChange off must clear the constraintReason")
    }
}

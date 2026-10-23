import XCTest
@testable import PatchLens

/// NumericDelta の Codable / 後方互換 / レンダラ出力 / ViewModel のリグレッションテスト。
/// (docs/spec/07 — feat/numeric-delta Step 7)
final class NumericDeltaTests: XCTestCase {

    // MARK: - Helpers

    private func makeAnnotation(
        id: String = "A1",
        numericDelta: NumericDelta? = nil
    ) -> Annotation {
        Annotation(
            id: id, type: .spacing, mode: .single,
            targetRect: RectValue(x: 0, y: 0, width: 100, height: 40),
            beforeRect: nil, afterRect: nil, callout: nil,
            instruction: "Test instruction.",
            before: nil, after: nil, priority: .medium,
            classification: nil, doNotChange: false, tags: [], status: .confirmed,
            numericDelta: numericDelta
        )
    }

    private func makeProject(annotations: [Annotation] = []) -> ProjectDocument {
        var project = ProjectDocument.empty()
        project.annotations = annotations
        return project
    }

    // MARK: - 1. NumericDelta Codable round-trip

    func testNumericDelta_RoundTrip_AllFieldsPreserved() throws {
        let delta = NumericDelta(property: "padding", beforeValue: 8.0, afterValue: 16.0, unit: "px")
        let annotation = makeAnnotation(numericDelta: delta)

        let data = try JSONEncoder().encode(annotation)
        let decoded = try JSONDecoder().decode(Annotation.self, from: data)

        XCTAssertEqual(decoded.numericDelta?.property, "padding")
        XCTAssertEqual(decoded.numericDelta?.beforeValue, 8.0)
        XCTAssertEqual(decoded.numericDelta?.afterValue, 16.0)
        XCTAssertEqual(decoded.numericDelta?.unit, "px")
    }

    // MARK: - 2. 後方互換: numericDelta フィールドなし → nil

    func testAnnotationDecode_MissingNumericDeltaKey_IsNil() throws {
        let json = """
        {
          "id": "A1",
          "type": "spacing",
          "mode": "single",
          "targetRect": {"x": 0, "y": 0, "width": 100, "height": 40},
          "instruction": "Legacy annotation.",
          "priority": "medium",
          "doNotChange": false,
          "tags": [],
          "status": "confirmed"
        }
        """.data(using: .utf8)!

        let decoded = try JSONDecoder().decode(Annotation.self, from: json)

        XCTAssertNil(decoded.numericDelta,
                     "annotation JSON without 'numericDelta' key must decode with numericDelta == nil")
    }

    // MARK: - 3. JSONRenderer: nil のときキー省略、設定時に値が出る

    func testJSONRenderer_NumericDeltaNil_KeyAbsent() throws {
        let project = makeProject(annotations: [makeAnnotation(numericDelta: nil)])

        let data = try JSONRenderer().render(project: project, imageSize: .zero)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let annotations = try XCTUnwrap(json["annotations"] as? [[String: Any]])
        let first = try XCTUnwrap(annotations.first)

        XCTAssertNil(first["numericDelta"],
                     "numericDelta must be absent from JSON when the annotation has no delta")
    }

    func testJSONRenderer_NumericDeltaSet_ValuePresent() throws {
        let delta = NumericDelta(property: "font-size", beforeValue: 14.0, afterValue: 16.0, unit: "pt")
        let project = makeProject(annotations: [makeAnnotation(numericDelta: delta)])

        let data = try JSONRenderer().render(project: project, imageSize: .zero)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let annotations = try XCTUnwrap(json["annotations"] as? [[String: Any]])
        let first = try XCTUnwrap(annotations.first)
        let nd = try XCTUnwrap(first["numericDelta"] as? [String: Any],
                               "numericDelta must be present in JSON when the annotation has a delta")

        XCTAssertEqual(nd["property"] as? String, "font-size")
        XCTAssertEqual(nd["beforeValue"] as? Double, 14.0)
        XCTAssertEqual(nd["afterValue"] as? Double, 16.0)
        XCTAssertEqual(nd["unit"] as? String, "pt")
    }

    // MARK: - 4. MarkdownRenderer: Delta 行が出る・整数整形・小数保持

    func testMarkdownRenderer_NumericDelta_DeltaLinePresent() throws {
        let delta = NumericDelta(property: "padding", beforeValue: 8.0, afterValue: 16.0, unit: "px")
        let project = makeProject(annotations: [makeAnnotation(numericDelta: delta)])

        let md = try MarkdownRenderer().render(project: project, imageSize: .zero)

        XCTAssertTrue(md.contains("Delta: padding"),
                      "Markdown must contain a 'Delta: padding …' line when numericDelta is set")
    }

    func testMarkdownRenderer_IntegerValues_NoDecimalPoint() throws {
        // 8.0 → "8"、16.0 → "16"（".0" なし）
        let delta = NumericDelta(property: "padding", beforeValue: 8.0, afterValue: 16.0, unit: "px")
        let project = makeProject(annotations: [makeAnnotation(numericDelta: delta)])

        let md = try MarkdownRenderer().render(project: project, imageSize: .zero)

        XCTAssertTrue(md.contains("Delta: padding 8px -> 16px"),
                      "integer values must render without decimal point (8 not 8.0)")
        XCTAssertFalse(md.contains("8.0px"),
                       "8.0 must not appear as '8.0px' in output")
    }

    func testMarkdownRenderer_FractionalValues_DecimalPreserved() throws {
        // 1.5 → "1.5"（小数点あり）
        let delta = NumericDelta(property: "border-radius", beforeValue: 1.5, afterValue: 4.0, unit: "px")
        let project = makeProject(annotations: [makeAnnotation(numericDelta: delta)])

        let md = try MarkdownRenderer().render(project: project, imageSize: .zero)

        XCTAssertTrue(md.contains("Delta: border-radius 1.5px -> 4px"),
                      "fractional before value must preserve decimal (1.5 not 1 or 2)")
    }

    func testMarkdownRenderer_NoNumericDelta_NoDeltaLine() throws {
        let project = makeProject(annotations: [makeAnnotation(numericDelta: nil)])

        let md = try MarkdownRenderer().render(project: project, imageSize: .zero)

        // moveDelta の "Delta: dx=…" と区別するため "Delta: " を含まないことを確認する。
        // (move 以外の type=spacing で moveDelta は出ない)
        XCTAssertFalse(md.contains("Delta: "),
                       "no Delta line must appear when numericDelta is nil on a non-move annotation")
    }

    // MARK: - 5. ProjectViewModel.updateNumericDelta

    @MainActor
    func testUpdateNumericDelta_SetsValue() {
        let vm = ProjectViewModel()
        vm.project.annotations = [makeAnnotation(id: "A1")]
        let delta = NumericDelta(property: "gap", beforeValue: 4.0, afterValue: 8.0, unit: "px")

        vm.updateNumericDelta(delta, for: "A1")

        XCTAssertEqual(vm.project.annotations.first?.numericDelta, delta,
                       "updateNumericDelta must write the given delta to the matching annotation")
    }

    @MainActor
    func testUpdateNumericDelta_NilClearsDelta() {
        let existing = NumericDelta(property: "gap", beforeValue: 4.0, afterValue: 8.0, unit: "px")
        let vm = ProjectViewModel()
        vm.project.annotations = [makeAnnotation(id: "A1", numericDelta: existing)]

        vm.updateNumericDelta(nil, for: "A1")

        XCTAssertNil(vm.project.annotations.first?.numericDelta,
                     "updateNumericDelta(nil) must clear an existing delta")
    }

    @MainActor
    func testUpdateNumericDelta_NonFiniteValuesAreRejected() throws {
        let existing = NumericDelta(property: "gap", beforeValue: 4.0, afterValue: 8.0, unit: "px")
        let vm = ProjectViewModel()
        vm.project.annotations = [makeAnnotation(id: "A1", numericDelta: existing)]

        for value in [Double.infinity, -Double.infinity, Double.nan] {
            vm.updateNumericDelta(NumericDelta(property: "gap", beforeValue: value, afterValue: 8, unit: "px"), for: "A1")
            vm.updateNumericDelta(NumericDelta(property: "gap", beforeValue: 4, afterValue: value, unit: "px"), for: "A1")
        }

        XCTAssertEqual(vm.project.annotations.first?.numericDelta, existing)
        // 受理された値は annotations.json として書ける。
        XCTAssertNoThrow(try JSONEncoder().encode(vm.project))
    }

    @MainActor
    func testUpdateNumericDelta_UnknownIDIsNoOp() {
        let vm = ProjectViewModel()
        vm.project.annotations = [makeAnnotation(id: "A1")]

        vm.updateNumericDelta(NumericDelta(property: "x", beforeValue: 0, afterValue: 1, unit: ""), for: "Z99")

        XCTAssertNil(vm.project.annotations.first?.numericDelta,
                     "updateNumericDelta with an unknown ID must not modify any annotation")
    }
}

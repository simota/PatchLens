import XCTest
@testable import PatchLens

/// Changes 一覧の検索・状態絞り込み（表示専用）。
final class AnnotationListFilterTests: XCTestCase {

    private func annotation(_ id: String, instruction: String = "", status: AnnotationStatus = .confirmed,
                            type: AnnotationType = .layout, doNotChange: Bool = false,
                            tags: [String] = [], exclusionReason: String? = nil,
                            before: String? = nil, after: String? = nil) -> Annotation {
        Annotation(id: id, type: type, mode: .single,
                   targetRect: RectValue(x: 0, y: 0, width: 10, height: 10),
                   beforeRect: nil, afterRect: nil, callout: nil, instruction: instruction,
                   before: before, after: after, priority: .medium, classification: nil,
                   doNotChange: doNotChange, tags: tags, status: status, exclusionReason: exclusionReason)
    }

    private func project(_ annotations: [Annotation]) -> ProjectDocument {
        var project = ProjectDocument.empty()
        project.annotations = annotations
        return project
    }

    func testInactiveFilterReturnsAllAnnotationsInOrder() {
        let doc = project([annotation("A1"), annotation("A2")])
        let filter = AnnotationListFilter(query: "   ", scope: .all)
        XCTAssertFalse(filter.isActive)
        XCTAssertEqual(filter.apply(to: doc).map(\.id), ["A1", "A2"])
    }

    func testQueryMatchesInstructionValuesAndTagsCaseAndWidthInsensitively() {
        let doc = project([
            annotation("A1", instruction: "Increase padding of the Login button"),
            annotation("A2", instruction: "ヘッダーの余白を詰める", tags: ["header"]),
            annotation("A3", instruction: "Change copy", before: "Sign in", after: "Log in")
        ])
        XCTAssertEqual(AnnotationListFilter(query: "LOGIN").apply(to: doc).map(\.id), ["A1"])
        XCTAssertEqual(AnnotationListFilter(query: "余白").apply(to: doc).map(\.id), ["A2"])
        XCTAssertEqual(AnnotationListFilter(query: "ＨＥＡＤＥＲ").apply(to: doc).map(\.id), ["A2"], "全角半角を区別しない")
        XCTAssertEqual(AnnotationListFilter(query: "sign").apply(to: doc).map(\.id), ["A3"], "変更前後の値も対象")
        XCTAssertEqual(AnnotationListFilter(query: "copy log").apply(to: doc).map(\.id), ["A3"], "複数語は AND")
        XCTAssertEqual(AnnotationListFilter(query: "copy missing").apply(to: doc).map(\.id), [])
    }

    func testDisplayLabelTermMatchesExactlyByDisplayOrderNotInternalID() {
        // 内部 ID（A5, A12）と表示ラベル（A1, A2）は異なり得る。照合は表示ラベルで行う。
        var annotations = (1...12).map { annotation("A\($0 + 10)", instruction: "item \($0)") }
        annotations[0] = annotation("A5", instruction: "first")
        let doc = project(annotations)
        XCTAssertEqual(AnnotationListFilter(query: "a1").apply(to: doc).map(\.id), ["A5"],
                       "A1 は A10〜A12 を部分一致で拾わない")
        XCTAssertEqual(AnnotationListFilter(query: "Ａ１２").apply(to: doc).map(\.instruction), ["item 12"])
    }

    func testScopesFollowExportReadinessRules() {
        let doc = project([
            annotation("A1", status: .candidate),
            annotation("A2", status: .confirmed),
            annotation("A3", status: .ignored, exclusionReason: "  "),
            annotation("A4", status: .ignored, exclusionReason: "Out of scope"),
            annotation("A5", status: .confirmed, type: .constraint, doNotChange: true)
        ])
        XCTAssertEqual(AnnotationListFilter(scope: .needsReview).apply(to: doc).map(\.id), ["A1", "A3"],
                       "Needs work と理由のない Excluded が要確認")
        XCTAssertEqual(AnnotationListFilter(scope: .included).apply(to: doc).map(\.id), ["A2", "A5"])
        XCTAssertEqual(AnnotationListFilter(scope: .excluded).apply(to: doc).map(\.id), ["A3", "A4"])
        XCTAssertEqual(AnnotationListFilter(scope: .doNotChange).apply(to: doc).map(\.id), ["A5"])
        XCTAssertEqual(AnnotationListFilter(query: "scope", scope: .excluded).apply(to: doc).map(\.id), ["A4"],
                       "状態と検索語を同時に適用し、除外理由も検索できる")
    }

    func testVariantLabelsAndOverridesAreSearchable() {
        var item = annotation("A1", instruction: "Align icons")
        item.variantRects = [VariantRect(variantKey: "v2", rect: RectValue(x: 0, y: 0, width: 4, height: 4))]
        item.variantInstructions = [VariantInstruction(variantKey: "v2", instruction: "Use 12px gap on tablet")]
        let filter = AnnotationListFilter(query: "Tablet")
        XCTAssertTrue(filter.matches(item, displayLabel: "A1", variantLabels: [:]), "版別指示も対象")
        XCTAssertTrue(AnnotationListFilter(query: "iPad").matches(item, displayLabel: "A1", variantLabels: ["v2": "iPad"]),
                      "適用先の版ラベルも対象")
        XCTAssertFalse(AnnotationListFilter(query: "iPhone").matches(item, displayLabel: "A1", variantLabels: ["v2": "iPad"]))
    }
}

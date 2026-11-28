import XCTest
@testable import PatchLens

/// ID の解析と採番の規則（`SequentialID`、`ProjectDocument.issueAnnotationID`）。
/// ProjectViewModel / AnnotationClipboard / DiffGroupEditor / VerifyContract / ProjectDocument の decode が
/// 同じ規則を使うため、規則そのものをここで固定する。
final class SequentialIDTests: XCTestCase {

    // MARK: - number(of:prefix:)

    func testNumber_ReadsDigitsAfterPrefix() {
        XCTAssertEqual(SequentialID.number(of: "A12", prefix: "A"), 12)
        XCTAssertEqual(SequentialID.number(of: "D1", prefix: "D"), 1)
    }

    func testNumber_RejectsOtherPrefixAndNonNumericRest() {
        XCTAssertNil(SequentialID.number(of: "B12", prefix: "A"))
        XCTAssertNil(SequentialID.number(of: "a12", prefix: "A"))
        XCTAssertNil(SequentialID.number(of: "A", prefix: "A"))
        XCTAssertNil(SequentialID.number(of: "A1x", prefix: "A"))
        XCTAssertNil(SequentialID.number(of: "", prefix: "A"))
    }

    /// 従来の `Int(id.dropFirst())` と同じく、符号は Int(_:) の規則で読む（正負の判定は呼び出し側）。
    func testNumber_KeepsIntParsingRulesForSigns() {
        XCTAssertEqual(SequentialID.number(of: "A-3", prefix: "A"), -3)
        XCTAssertEqual(SequentialID.number(of: "A+3", prefix: "A"), 3)
        XCTAssertEqual(SequentialID.number(of: "A0", prefix: "A"), 0)
    }

    // MARK: - nextReusable(prefix:existing:)

    func testNextReusable_EmptyStartsAtOne() {
        XCTAssertEqual(SequentialID.nextReusable(prefix: "R", existing: [String]()), "R1")
    }

    func testNextReusable_UsesMaximumPlusOneAndDoesNotFillGaps() {
        XCTAssertEqual(SequentialID.nextReusable(prefix: "Z", existing: ["Z1", "Z3"]), "Z4")
    }

    /// 最大の番号が削除されれば、その番号は再び使われる（A 以外は再利用を許す）。
    func testNextReusable_ReusesDeletedMaximum() {
        XCTAssertEqual(SequentialID.nextReusable(prefix: "C", existing: ["C1"]), "C2")
    }

    func testNextReusable_IgnoresOtherPrefixesNonNumericAndNonPositive() {
        let ids = ["D9", "M", "Mx", "M0", "M-4", "M2"]
        XCTAssertEqual(SequentialID.nextReusable(prefix: "M", existing: ids), "M3")
    }

    func testNextReusable_AtIntMaxFallsBackToSmallestFreePositive() {
        let ids = ["R\(Int.max)", "R1", "R2", "R4"]
        XCTAssertEqual(SequentialID.nextReusable(prefix: "R", existing: ids), "R3")
    }

    /// 採番の呼び出し元（クリップボード・差分候補）が従来どおりの結果を返すこと。
    func testCallers_UseTheSameRule() {
        XCTAssertEqual(AnnotationClipboard.nextReusableID(prefix: "R", ids: ["R2", "R\(Int.max)"]), "R1")
        let rect = RectValue(x: 0, y: 0, width: 1, height: 1)
        let groups = [DiffGroup(id: "D2", status: .candidate, beforeRect: rect, afterRect: rect,
                                diffPixels: 1, classification: "changed", confidence: 1)]
        XCTAssertEqual(DiffGroupEditor.nextGroupID(existing: groups, reserved: ["D5"]), "D6")
    }

    // MARK: - issueAnnotationID

    func testIssueAnnotationID_AdvancesCounter() {
        var project = ProjectDocument.empty()
        project.annotationSeq = 4
        XCTAssertTrue(project.canIssueAnnotationID)
        XCTAssertEqual(project.issueAnnotationID(), "A5")
        XCTAssertEqual(project.annotationSeq, 5)
    }

    func testIssueAnnotationID_LastNumberIsIssuedThenStops() {
        var project = ProjectDocument.empty()
        project.annotationSeq = Int.max - 1
        XCTAssertEqual(project.issueAnnotationID(), "A\(Int.max)")
        XCTAssertFalse(project.canIssueAnnotationID)
        XCTAssertNil(project.issueAnnotationID())
        XCTAssertEqual(project.annotationSeq, Int.max, "発行できないときはカウンタを変えない")
    }

    func testIssueAnnotationID_NegativeCounterIsRejected() {
        var project = ProjectDocument.empty()
        project.annotationSeq = -1
        XCTAssertFalse(project.canIssueAnnotationID)
        XCTAssertNil(project.issueAnnotationID())
        XCTAssertEqual(project.annotationSeq, -1)
    }
}

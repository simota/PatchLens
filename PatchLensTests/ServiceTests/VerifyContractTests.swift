import XCTest
@testable import PatchLens

/// `patchlens verify` の stdout コントラクト（docs/spec/15「ヘッドレス verify コントラクト」,
/// docs/schemas/verify_result.schema.json）を組み立てる `VerifyContract` の単体テスト。
/// GUI を介さない純粋関数なので、終了コード優先順位・ID 昇順ソート・unclearRate・summary の
/// 算術をここで直接検証する。
final class VerifyContractTests: XCTestCase {

    private func verdict(_ id: String, _ v: Verdict, ratio: Double = 0.5) -> ConformanceVerdict {
        ConformanceVerdict(annotationID: id, verdict: v, changedPixelRatio: ratio, source: .auto)
    }

    private let alignment = AlignmentResult(offset: PointValue(x: 3, y: -2), scale: 1.0, confidence: 0.9)

    // MARK: - Exit code priority matrix (docs/spec/15 「終了コードと優先順位」)

    func testExitCode_ViolatedBeatsUnclear() {
        let verdicts = [verdict("A1", .violated), verdict("A2", .unclear), verdict("A3", .satisfied)]
        XCTAssertEqual(VerifyContract.exitCode(for: verdicts), .violated,
                       "violated must win regardless of unclear presence (priority: violated > unclear)")
    }

    func testExitCode_UnclearWithoutViolated_IsInconclusive() {
        let verdicts = [verdict("A1", .unclear), verdict("A2", .satisfied)]
        XCTAssertEqual(VerifyContract.exitCode(for: verdicts), .inconclusive)
    }

    func testExitCode_AllSatisfied_IsPass() {
        let verdicts = [verdict("A1", .satisfied), verdict("A2", .satisfied)]
        XCTAssertEqual(VerifyContract.exitCode(for: verdicts), .pass)
    }

    func testExitCode_EmptyVerdicts_IsVacuousPass() {
        XCTAssertEqual(VerifyContract.exitCode(for: []), .pass,
                       "no gradable annotations must be a vacuous pass (0), not violated/unclear")
    }

    func testExitCode_RawValuesMatchSpecTable() {
        // docs/spec/15: 0=pass, 1=violated, 2=inconclusive, 3=invalid contract.
        XCTAssertEqual(VerifyContract.ExitCode.pass.rawValue, 0)
        XCTAssertEqual(VerifyContract.ExitCode.violated.rawValue, 1)
        XCTAssertEqual(VerifyContract.ExitCode.inconclusive.rawValue, 2)
        XCTAssertEqual(VerifyContract.ExitCode.invalidContract.rawValue, 3)
    }

    // MARK: - Verdict array ID-ascending ordering

    func testSortedAscending_NumericOrder_NotLexicographic() {
        // 文字列辞書順だと "A10" が "A2" より前に来てしまう罠を避ける。
        let verdicts = [verdict("A10", .satisfied), verdict("A2", .satisfied), verdict("A1", .satisfied)]
        let sorted = VerifyContract.sortedAscending(verdicts)
        XCTAssertEqual(sorted.map(\.annotationID), ["A1", "A2", "A10"])
    }

    /// 想定外の採番方式（"A" 接頭辞でない ID）が紛れ込んでも落ちない。数値化できる "A<n>" は
    /// 数値昇順を保ち、数値化できない ID はすべてその後ろへ回して文字列辞書順にする
    /// （docs comment: 「数値化できない ID は数値 ID より後ろへ回し、同格同士は文字列順で安定させる」）。
    func testSortedAscending_MixedPrefixes_NumericIDsFirst_NonNumericFallBackLexicographic() {
        let verdicts = [
            verdict("B1", .satisfied), verdict("A2", .satisfied),
            verdict("7", .satisfied), verdict("A10", .satisfied)
        ]
        let sorted = VerifyContract.sortedAscending(verdicts)
        XCTAssertEqual(sorted.map(\.annotationID), ["A2", "A10", "7", "B1"],
                       "numeric A<n> IDs sort first in numeric order; malformed IDs fall back to lexicographic order after them")
    }

    /// "A" 単独（接尾辞なし）・空文字列など極端な malformed ID でもクラッシュせず非数値バケットへ落ちる。
    func testSortedAscending_MalformedIDs_NoDigitSuffix_DoesNotCrash() {
        let verdicts = [verdict("A2", .satisfied), verdict("A", .satisfied), verdict("", .satisfied)]
        let sorted = VerifyContract.sortedAscending(verdicts)
        XCTAssertEqual(sorted.first?.annotationID, "A2", "the one well-formed numeric ID must sort first")
        XCTAssertEqual(Set(sorted.dropFirst().map(\.annotationID)), Set(["A", ""]))
    }

    /// 同一数値・異なる文字列表現（"A02" vs "A2"）は数値タイに落ちるので、文字列辞書順でタイブレークする。
    func testSortedAscending_SameNumericValue_TieBreaksLexicographically() {
        let verdicts = [verdict("A2", .satisfied), verdict("A02", .satisfied)]
        let sorted = VerifyContract.sortedAscending(verdicts)
        XCTAssertEqual(sorted.map(\.annotationID), ["A02", "A2"], "numeric tie must break lexicographically ('0' < '2')")
    }

    func testBuildResult_VerdictsAreIDAscending() {
        let verdicts = [verdict("A3", .satisfied), verdict("A1", .satisfied), verdict("A2", .satisfied)]
        let result = VerifyContract.buildResult(alignment: alignment, verdicts: verdicts)
        XCTAssertEqual(result.verdicts.map(\.annotationID), ["A1", "A2", "A3"])
    }

    // MARK: - Summary counts consistent with verdicts

    func testSummary_CountsMatchArray() {
        let verdicts = [
            verdict("A1", .satisfied), verdict("A2", .satisfied),
            verdict("A3", .violated),
            verdict("A4", .unclear), verdict("A5", .unclear), verdict("A6", .unclear)
        ]
        let summary = VerifyContract.summary(verdicts)
        XCTAssertEqual(summary.satisfied, 2)
        XCTAssertEqual(summary.violated, 1)
        XCTAssertEqual(summary.unclear, 3)
        XCTAssertEqual(summary.satisfied + summary.violated + summary.unclear, verdicts.count,
                       "summary counts must agree with the verdicts array (schema requirement)")
    }

    func testBuildResult_SummaryAgreesWithVerdictsArray() {
        let verdicts = [verdict("A1", .satisfied), verdict("A2", .violated), verdict("A3", .unclear)]
        let result = VerifyContract.buildResult(alignment: alignment, verdicts: verdicts)
        let summary = try! XCTUnwrap(result.summary)
        XCTAssertEqual(summary.satisfied, result.verdicts.filter { $0.verdict == .satisfied }.count)
        XCTAssertEqual(summary.violated, result.verdicts.filter { $0.verdict == .violated }.count)
        XCTAssertEqual(summary.unclear, result.verdicts.filter { $0.verdict == .unclear }.count)
    }

    // MARK: - unclearRate math

    func testUnclearRate_Fraction() {
        let verdicts = [
            verdict("A1", .satisfied), verdict("A2", .violated),
            verdict("A3", .unclear), verdict("A4", .satisfied)
        ]
        XCTAssertEqual(VerifyContract.unclearRate(verdicts), 0.25, accuracy: 0.0001)
    }

    func testUnclearRate_AllUnclear_IsOne() {
        let verdicts = [verdict("A1", .unclear), verdict("A2", .unclear)]
        XCTAssertEqual(VerifyContract.unclearRate(verdicts), 1.0, accuracy: 0.0001)
    }

    func testUnclearRate_EmptyVerdicts_IsZero() {
        XCTAssertEqual(VerifyContract.unclearRate([]), 0)
    }

    // MARK: - buildResult wiring

    func testBuildResult_CarriesAlignmentAndVersion() {
        let result = VerifyContract.buildResult(alignment: alignment, verdicts: [])
        XCTAssertEqual(result.contractVersion, "1.0")
        XCTAssertEqual(result.alignment.scale, 1.0)
        XCTAssertEqual(result.alignment.confidence, 0.9)
        XCTAssertEqual(result.alignment.offset.x, 3)
        XCTAssertEqual(result.alignment.offset.y, -2)
        XCTAssertEqual(result.unclearRate, 0)
        XCTAssertTrue(result.verdicts.isEmpty)
    }

    // MARK: - Contract JSON round-trip matching the schema's required fields

    func testJSON_ContainsAllSchemaRequiredFields() throws {
        let verdicts = [verdict("A1", .satisfied), verdict("A2", .unclear)]
        let result = VerifyContract.buildResult(alignment: alignment, verdicts: verdicts)

        let data = try JSONEncoder().encode(result)
        let obj = try XCTUnwrap(try JSONSerialization.jsonObject(with: data) as? [String: Any])

        // schema top-level required: contractVersion, alignment, unclearRate, verdicts.
        for key in ["contractVersion", "alignment", "unclearRate", "verdicts"] {
            XCTAssertNotNil(obj[key], "top-level required field '\(key)' missing from stdout JSON")
        }

        let alignmentObj = try XCTUnwrap(obj["alignment"] as? [String: Any])
        for key in ["scale", "confidence", "offset"] {
            XCTAssertNotNil(alignmentObj[key], "alignment required field '\(key)' missing")
        }
        let offsetObj = try XCTUnwrap(alignmentObj["offset"] as? [String: Any])
        XCTAssertNotNil(offsetObj["x"])
        XCTAssertNotNil(offsetObj["y"])

        let verdictArray = try XCTUnwrap(obj["verdicts"] as? [[String: Any]])
        XCTAssertEqual(verdictArray.count, 2)
        for item in verdictArray {
            for key in ["annotationID", "verdict", "changedPixelRatio", "source"] {
                XCTAssertNotNil(item[key], "verdict item required field '\(key)' missing")
            }
        }
    }

    /// `docs/schemas/verify_result.schema.json` の型/enum/範囲制約をハンドロールで検証する
    /// （外部 JSON Schema バリデータ依存なし）。`testJSON_ContainsAllSchemaRequiredFields` は
    /// キーの存在だけを見るが、こちらは実際の値がスキーマの enum / minimum / maximum を
    /// 満たすことまで確認する。
    func testJSON_ValuesSatisfySchemaEnumsAndRanges() throws {
        let verdicts = [
            verdict("A1", .satisfied, ratio: 0.31),
            verdict("A2", .violated, ratio: 1.0),
            verdict("A3", .unclear, ratio: 0.0)
        ]
        let scaledAlignment = AlignmentResult(offset: PointValue(x: -5.5, y: 12), scale: 2.0, confidence: 0.82)
        let result = VerifyContract.buildResult(alignment: scaledAlignment, verdicts: verdicts)

        let data = try JSONEncoder().encode(result)
        let obj = try XCTUnwrap(try JSONSerialization.jsonObject(with: data) as? [String: Any])

        // alignment.scale: exclusiveMinimum 0.
        let alignmentObj = try XCTUnwrap(obj["alignment"] as? [String: Any])
        let scale = try XCTUnwrap(alignmentObj["scale"] as? Double)
        XCTAssertGreaterThan(scale, 0, "schema requires alignment.scale > 0 (exclusiveMinimum)")

        // alignment.confidence: 0...1.
        let confidence = try XCTUnwrap(alignmentObj["confidence"] as? Double)
        XCTAssertGreaterThanOrEqual(confidence, 0)
        XCTAssertLessThanOrEqual(confidence, 1)

        // unclearRate: 0...1.
        let unclearRate = try XCTUnwrap(obj["unclearRate"] as? Double)
        XCTAssertGreaterThanOrEqual(unclearRate, 0)
        XCTAssertLessThanOrEqual(unclearRate, 1)

        let verdictArray = try XCTUnwrap(obj["verdicts"] as? [[String: Any]])
        for item in verdictArray {
            let v = try XCTUnwrap(item["verdict"] as? String)
            XCTAssertTrue(["satisfied", "violated", "unclear"].contains(v),
                          "verdict '\(v)' must be one of the schema enum values")
            let source = try XCTUnwrap(item["source"] as? String)
            XCTAssertTrue(["auto", "human"].contains(source),
                          "source '\(source)' must be one of the schema enum values")
            let ratio = try XCTUnwrap(item["changedPixelRatio"] as? Double)
            XCTAssertGreaterThanOrEqual(ratio, 0)
            XCTAssertLessThanOrEqual(ratio, 1)
        }

        // summary is optional but when present its keys/types must match schema.
        if let summary = obj["summary"] as? [String: Any] {
            for key in ["satisfied", "violated", "unclear"] {
                let count = try XCTUnwrap(summary[key] as? Int, "summary.\(key) must be a non-negative integer")
                XCTAssertGreaterThanOrEqual(count, 0)
            }
        }
    }

    func testJSON_RoundTripsThroughCodable() throws {
        let verdicts = [verdict("A1", .satisfied), verdict("A2", .violated), verdict("A3", .unclear)]
        let result = VerifyContract.buildResult(alignment: alignment, verdicts: verdicts)

        let data = try JSONEncoder().encode(result)
        let decoded = try JSONDecoder().decode(VerifyContract.ResultPayload.self, from: data)

        XCTAssertEqual(decoded, result)
    }
}

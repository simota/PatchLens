import XCTest
import CoreGraphics
@testable import PatchLens

/// 差分候補の統合・分割の純粋ロジック（docs/spec/08 Merge / Split、FR-007）。
final class DiffGroupEditorTests: XCTestCase {

    private func group(_ id: String, _ rect: RectValue, pixels: Int = 100,
                       status: AnnotationStatus = .candidate,
                       classification: String = "changed") -> DiffGroup {
        DiffGroup(id: id, status: status, beforeRect: rect, afterRect: rect,
                  diffPixels: pixels, classification: classification, confidence: 0.5)
    }

    // MARK: - nextGroupID

    func testNextGroupIDUsesMaximumPlusOneAndIgnoresNonNumericIDs() {
        let groups = [group("D2", RectValue(x: 0, y: 0, width: 1, height: 1)),
                      group("D7", RectValue(x: 0, y: 0, width: 1, height: 1)),
                      group("X9", RectValue(x: 0, y: 0, width: 1, height: 1))]
        XCTAssertEqual(DiffGroupEditor.nextGroupID(existing: groups), "D8")
        XCTAssertEqual(DiffGroupEditor.nextGroupID(existing: groups, reserved: ["D8"]), "D9")
        XCTAssertEqual(DiffGroupEditor.nextGroupID(existing: []), "D1")
    }

    func testNextGroupIDFallsBackWhenMaximumIsIntMax() {
        let groups = [group("D\(Int.max)", RectValue(x: 0, y: 0, width: 1, height: 1)),
                      group("D1", RectValue(x: 0, y: 0, width: 1, height: 1))]
        XCTAssertEqual(DiffGroupEditor.nextGroupID(existing: groups), "D2")
    }

    // MARK: - merge

    func testMergeUnionsRectsSumsPixelsAndRecomputesDensity() throws {
        let groups = [
            group("D1", RectValue(x: 10, y: 10, width: 10, height: 10), pixels: 100),
            group("D2", RectValue(x: 100, y: 100, width: 5, height: 5), pixels: 25),
            group("D3", RectValue(x: 30, y: 0, width: 10, height: 30), pixels: 300)
        ]
        let result = try XCTUnwrap(DiffGroupEditor.merge(["D1", "D3"], in: groups))

        XCTAssertEqual(result.merged.id, "D4", "新しい ID は既存最大 + 1 で、他候補を振り直さない")
        XCTAssertEqual(result.merged.status, .candidate)
        XCTAssertEqual(result.merged.afterRect, RectValue(x: 10, y: 0, width: 30, height: 30))
        XCTAssertEqual(result.merged.beforeRect, RectValue(x: 10, y: 0, width: 30, height: 30))
        XCTAssertEqual(result.merged.diffPixels, 400)
        XCTAssertEqual(result.merged.confidence, 400.0 / 900.0, accuracy: 1e-9)
        XCTAssertEqual(result.groups.map(\.id), ["D4", "D2"], "統合結果は先頭候補の位置へ入り、他は順序を保つ")
    }

    func testMergeKeepsSharedClassificationAndFallsBackOtherwise() throws {
        let rect = RectValue(x: 0, y: 0, width: 4, height: 4)
        let same = [group("D1", rect, classification: "added"), group("D2", rect, classification: "added")]
        XCTAssertEqual(try XCTUnwrap(DiffGroupEditor.merge(["D1", "D2"], in: same)).merged.classification, "added")
        let mixed = [group("D1", rect, classification: "added"), group("D2", rect, classification: "removed")]
        XCTAssertEqual(try XCTUnwrap(DiffGroupEditor.merge(["D1", "D2"], in: mixed)).merged.classification, "changed")
    }

    func testMergeRejectsFewerThanTwoUnknownOrResolvedGroups() {
        let rect = RectValue(x: 0, y: 0, width: 4, height: 4)
        let groups = [group("D1", rect), group("D2", rect, status: .confirmed), group("D3", rect, status: .ignored),
                      group("D4", rect)]
        XCTAssertNil(DiffGroupEditor.merge(["D1"], in: groups))
        XCTAssertNil(DiffGroupEditor.merge(["D1", "D2"], in: groups), "採用済み候補は注釈との対応を壊すため統合しない")
        XCTAssertNil(DiffGroupEditor.merge(["D1", "D3"], in: groups))
        XCTAssertNil(DiffGroupEditor.merge(["D1", "D99"], in: groups), "存在しない ID を含む指定は全体を拒否する")
        XCTAssertNotNil(DiffGroupEditor.merge(["D1", "D4"], in: groups))
    }

    func testMergeSaturatesPixelCountInsteadOfOverflowing() throws {
        let rect = RectValue(x: 0, y: 0, width: 4, height: 4)
        let groups = [group("D1", rect, pixels: Int.max), group("D2", rect, pixels: 10)]
        let merged = try XCTUnwrap(DiffGroupEditor.merge(["D1", "D2"], in: groups)).merged
        XCTAssertEqual(merged.diffPixels, Int.max)
        XCTAssertEqual(merged.confidence, 1, "密度は 0...1 に収める")
    }

    // MARK: - replace (split)

    func testReplaceOffsetsPartsToImageCoordinatesAndAssignsFreshIDs() throws {
        let parent = group("D2", RectValue(x: 100, y: 50, width: 60, height: 20))
        let groups = [group("D1", RectValue(x: 0, y: 0, width: 4, height: 4)), parent,
                      group("D3", RectValue(x: 200, y: 0, width: 4, height: 4))]
        let parts = [
            group("D1", RectValue(x: 0, y: 0, width: 20, height: 20), pixels: 300),
            group("D2", RectValue(x: 40, y: 0, width: 30, height: 20), pixels: 200)
        ]
        let result = try XCTUnwrap(DiffGroupEditor.replace("D2", with: parts, origin: (x: 100, y: 50), in: groups))

        XCTAssertEqual(result.parts.map(\.id), ["D4", "D5"])
        XCTAssertEqual(result.groups.map(\.id), ["D1", "D4", "D5", "D3"])
        XCTAssertEqual(result.parts[0].afterRect, RectValue(x: 100, y: 50, width: 20, height: 20))
        XCTAssertEqual(result.parts[1].afterRect, RectValue(x: 140, y: 50, width: 20, height: 20),
                       "親候補の範囲からはみ出す部分はクランプする")
        XCTAssertEqual(result.parts[1].beforeRect, result.parts[1].afterRect)
        XCTAssertTrue(result.parts.allSatisfy { $0.status == .candidate })
    }

    func testReplaceRejectsSinglePartAndResolvedParent() {
        let parent = group("D1", RectValue(x: 0, y: 0, width: 40, height: 40))
        let one = [group("D1", RectValue(x: 0, y: 0, width: 10, height: 10))]
        XCTAssertNil(DiffGroupEditor.replace("D1", with: one, origin: (x: 0, y: 0), in: [parent]))
        let two = one + [group("D2", RectValue(x: 20, y: 20, width: 10, height: 10))]
        var confirmed = parent
        confirmed.status = .confirmed
        XCTAssertNil(DiffGroupEditor.replace("D1", with: two, origin: (x: 0, y: 0), in: [confirmed]))
        XCTAssertNil(DiffGroupEditor.replace("D9", with: two, origin: (x: 0, y: 0), in: [parent]))
    }

    // MARK: - cropRect / splitCellSizes

    func testCropRectClampsToImageAndRejectsEmptyRegions() {
        XCTAssertEqual(DiffGroupEditor.cropRect(for: RectValue(x: -5, y: 2.5, width: 20, height: 10),
                                                imageWidth: 10, imageHeight: 10),
                       CGRect(x: 0, y: 2, width: 10, height: 8))
        XCTAssertNil(DiffGroupEditor.cropRect(for: RectValue(x: 20, y: 0, width: 5, height: 5),
                                              imageWidth: 10, imageHeight: 10))
        XCTAssertNil(DiffGroupEditor.cropRect(for: RectValue(x: 0, y: 0, width: 0, height: 5),
                                              imageWidth: 10, imageHeight: 10))
    }

    func testSplitCellSizesHalveDownToTwoPixels() {
        XCTAssertEqual(DiffGroupEditor.splitCellSizes(from: 8), [4, 2])
        XCTAssertEqual(DiffGroupEditor.splitCellSizes(from: 32), [16, 8, 4, 2])
        XCTAssertEqual(DiffGroupEditor.splitCellSizes(from: 2), [2], "最小セル幅でも 1 回は統合距離 0 で試す")
        XCTAssertEqual(DiffGroupEditor.splitCellSizes(from: .nan), [])
    }
}

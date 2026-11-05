import XCTest
import CoreGraphics
@testable import PatchLens

/// 複数注釈の複製・並び替えの純粋ロジック（AnnotationBatchEditor）。
final class AnnotationBatchEditorTests: XCTestCase {

    // MARK: - Reorder

    func testMoveUpShiftsSelectedBlockByOneAndKeepsRelativeOrder() {
        let ids = ["A1", "A2", "A3", "A4", "A5"]
        XCTAssertEqual(AnnotationBatchEditor.reorderedIDs(ids, moving: ["A3", "A4"], .up),
                       ["A1", "A3", "A4", "A2", "A5"])
        XCTAssertEqual(AnnotationBatchEditor.reorderedIDs(ids, moving: ["A2", "A4"], .up),
                       ["A2", "A1", "A4", "A3", "A5"])
    }

    func testMoveDownShiftsSelectedBlockByOne() {
        let ids = ["A1", "A2", "A3", "A4", "A5"]
        XCTAssertEqual(AnnotationBatchEditor.reorderedIDs(ids, moving: ["A2", "A3"], .down),
                       ["A1", "A4", "A2", "A3", "A5"])
    }

    func testSelectionPinnedAtEdgeDoesNotMoveButOthersDo() {
        let ids = ["A1", "A2", "A3", "A4"]
        // 先頭に詰まった A1 は動かず、離れた A3 だけが 1 つ上がる。
        XCTAssertEqual(AnnotationBatchEditor.reorderedIDs(ids, moving: ["A1", "A3"], .up),
                       ["A1", "A3", "A2", "A4"])
        XCTAssertEqual(AnnotationBatchEditor.reorderedIDs(ids, moving: ["A2", "A4"], .down),
                       ["A1", "A3", "A2", "A4"])
    }

    func testNoChangeReturnsNil() {
        let ids = ["A1", "A2", "A3"]
        XCTAssertNil(AnnotationBatchEditor.reorderedIDs(ids, moving: ["A1"], .up))
        XCTAssertNil(AnnotationBatchEditor.reorderedIDs(ids, moving: ["A1", "A2"], .top))
        XCTAssertNil(AnnotationBatchEditor.reorderedIDs(ids, moving: ["A3"], .down))
        XCTAssertNil(AnnotationBatchEditor.reorderedIDs(ids, moving: ["A3"], .bottom))
        XCTAssertNil(AnnotationBatchEditor.reorderedIDs(ids, moving: [], .up))
        XCTAssertNil(AnnotationBatchEditor.reorderedIDs(ids, moving: ["A9"], .top), "unknown IDs are ignored")
        XCTAssertNil(AnnotationBatchEditor.reorderedIDs(ids, moving: ["A1", "A2", "A3"], .down), "moving everything changes nothing")
    }

    func testTopAndBottomGatherSelectionInOriginalOrder() {
        let ids = ["A1", "A2", "A3", "A4", "A5"]
        XCTAssertEqual(AnnotationBatchEditor.reorderedIDs(ids, moving: ["A4", "A2"], .top),
                       ["A2", "A4", "A1", "A3", "A5"])
        XCTAssertEqual(AnnotationBatchEditor.reorderedIDs(ids, moving: ["A4", "A2"], .bottom),
                       ["A1", "A3", "A5", "A2", "A4"])
    }

    func testReorderedIndicesIsAPermutation() {
        let flags = [false, true, false, true, true, false]
        for move in AnnotationOrderMove.allCases {
            guard let order = AnnotationBatchEditor.reorderedIndices(isMoving: flags, move) else { continue }
            XCTAssertEqual(order.sorted(), Array(flags.indices), "\(move) must neither drop nor duplicate elements")
        }
    }

    // MARK: - Duplicate delta

    func testDeltaMovesDownRightWhenThereIsRoom() {
        let delta = AnnotationBatchEditor.duplicateDelta(
            for: RectValue(x: 10, y: 10, width: 20, height: 20), imageSize: CGSize(width: 100, height: 100))
        XCTAssertEqual(delta, CGSize(width: 16, height: 16))
    }

    func testDeltaFlipsAxisThatWouldLeaveTheImage() {
        let delta = AnnotationBatchEditor.duplicateDelta(
            for: RectValue(x: 70, y: 20, width: 20, height: 75), imageSize: CGSize(width: 100, height: 100))
        XCTAssertEqual(delta, CGSize(width: -16, height: -16))
    }

    func testDeltaIsZeroWhenNeitherDirectionFits() {
        let delta = AnnotationBatchEditor.duplicateDelta(
            for: RectValue(x: 0, y: 0, width: 100, height: 100), imageSize: CGSize(width: 100, height: 100))
        XCTAssertEqual(delta, .zero)
    }

    func testDeltaWithUnknownImageSizeMovesDownRight() {
        XCTAssertEqual(AnnotationBatchEditor.duplicateDelta(for: RectValue(x: 5, y: 5, width: 5, height: 5), imageSize: nil),
                       CGSize(width: 16, height: 16))
        XCTAssertEqual(AnnotationBatchEditor.duplicateDelta(for: nil, imageSize: CGSize(width: 10, height: 10)),
                       CGSize(width: 16, height: 16))
    }

    // MARK: - Duplicate content

    private func annotation(id: String = "A1", mode: ProjectMode = .single) -> Annotation {
        Annotation(
            id: id, type: .spacing, mode: mode,
            targetRect: RectValue(x: 10, y: 20, width: 30, height: 40),
            beforeRect: nil, afterRect: nil,
            callout: Callout(labelPosition: PointValue(x: 1, y: 2),
                             arrowStart: PointValue(x: 3, y: 4),
                             arrowEnd: PointValue(x: 5, y: 6)),
            instruction: "Increase padding to 16px", before: "8px", after: "16px",
            priority: .high, classification: "spacing", doNotChange: false,
            tags: ["button"], status: .ignored, exclusionReason: "out of scope",
            shape: .freehand, pathPoints: [PointValue(x: 10, y: 20), PointValue(x: 40, y: 60)],
            destinationRect: RectValue(x: 50, y: 20, width: 30, height: 40),
            moveDelta: MoveDelta(dx: 40, dy: 0),
            numericDelta: NumericDelta(property: "padding", beforeValue: 8, afterValue: 16, unit: "px")
        )
    }

    func testDuplicateKeepsContentAndOffsetsAllTargetGeometryTogether() {
        let source = annotation()
        let copy = AnnotationBatchEditor.duplicate(source, newID: "A7") { _ in CGSize(width: 200, height: 200) }

        XCTAssertEqual(copy.id, "A7")
        XCTAssertEqual(copy.instruction, source.instruction)
        XCTAssertEqual(copy.type, source.type)
        XCTAssertEqual(copy.priority, source.priority)
        XCTAssertEqual(copy.before, source.before)
        XCTAssertEqual(copy.after, source.after)
        XCTAssertEqual(copy.numericDelta, source.numericDelta)
        XCTAssertEqual(copy.tags, source.tags)
        XCTAssertEqual(copy.shape, source.shape)
        XCTAssertEqual(copy.moveDelta, source.moveDelta, "moveDelta is relative and must not change")

        XCTAssertEqual(copy.targetRect, RectValue(x: 26, y: 36, width: 30, height: 40))
        XCTAssertEqual(copy.destinationRect, RectValue(x: 66, y: 36, width: 30, height: 40))
        XCTAssertEqual(copy.pathPoints, [PointValue(x: 26, y: 36), PointValue(x: 56, y: 76)])
        XCTAssertEqual(copy.callout?.labelPosition, PointValue(x: 17, y: 18))
        XCTAssertEqual(copy.callout?.arrowEnd, PointValue(x: 21, y: 22))
    }

    func testDuplicateNeedsReviewAndDropsExclusionReason() {
        let copy = AnnotationBatchEditor.duplicate(annotation(), newID: "A2") { _ in nil }
        XCTAssertEqual(copy.status, .candidate)
        XCTAssertNil(copy.exclusionReason)
    }

    func testDuplicateKeepsDoNotChangeAndReason() {
        var source = annotation()
        source.type = .constraint
        source.doNotChange = true
        source.constraintReason = .brandLock
        let copy = AnnotationBatchEditor.duplicate(source, newID: "A2") { _ in nil }
        XCTAssertTrue(copy.doNotChange)
        XCTAssertEqual(copy.constraintReason, .brandLock)
        XCTAssertEqual(copy.type, .constraint)
    }

    func testDuplicateOffsetsBeforeAndAfterInTheirOwnImages() {
        var source = annotation(mode: .beforeAfter)
        source.targetRect = nil
        source.destinationRect = nil
        source.pathPoints = nil
        source.callout = nil
        source.beforeRect = RectValue(x: 10, y: 10, width: 20, height: 20)
        // after 画像は狭く、右へずらすとはみ出す。
        source.afterRect = RectValue(x: 30, y: 10, width: 20, height: 20)
        let copy = AnnotationBatchEditor.duplicate(source, newID: "A2") { role in
            switch role {
            case .before: return CGSize(width: 200, height: 200)
            case .after: return CGSize(width: 55, height: 200)
            default: return nil
            }
        }
        XCTAssertEqual(copy.beforeRect, RectValue(x: 26, y: 26, width: 20, height: 20))
        XCTAssertEqual(copy.afterRect, RectValue(x: 14, y: 26, width: 20, height: 20))
        XCTAssertNil(copy.targetRect)
    }

    func testDuplicateOffsetsEachVariantRectWithItsCallout() {
        var source = annotation(mode: .variants)
        source.targetRect = nil
        source.destinationRect = nil
        source.pathPoints = nil
        source.callout = nil
        source.variantRects = [
            VariantRect(variantKey: "web", rect: RectValue(x: 0, y: 0, width: 10, height: 10),
                        callout: Callout(labelPosition: PointValue(x: 0, y: 0),
                                         arrowStart: PointValue(x: 0, y: 0),
                                         arrowEnd: PointValue(x: 0, y: 0))),
            VariantRect(variantKey: "app", rect: RectValue(x: 85, y: 0, width: 10, height: 10), callout: nil)
        ]
        let copy = AnnotationBatchEditor.duplicate(source, newID: "A2") { role in
            role == .variant(key: "app") ? CGSize(width: 100, height: 100) : CGSize(width: 500, height: 500)
        }
        XCTAssertEqual(copy.variantRects?[0].rect, RectValue(x: 16, y: 16, width: 10, height: 10))
        XCTAssertEqual(copy.variantRects?[0].callout?.arrowEnd, PointValue(x: 16, y: 16))
        XCTAssertEqual(copy.variantRects?[1].rect, RectValue(x: 69, y: 16, width: 10, height: 10))
        XCTAssertEqual(copy.variantRects?.map(\.variantKey), ["web", "app"])
    }

    func testPersistabilityRejectsUnrepresentableCopies() {
        var source = annotation()
        source.targetRect = RectValue(x: CGFloat(Int.max), y: 0, width: 1, height: 1)
        let copy = AnnotationBatchEditor.duplicate(source, newID: "A2") { _ in nil }
        XCTAssertFalse(AnnotationBatchEditor.isPersistable(copy))
        XCTAssertTrue(AnnotationBatchEditor.isPersistable(annotation()))
    }
}

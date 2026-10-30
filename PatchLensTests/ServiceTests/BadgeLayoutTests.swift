import XCTest
import CoreGraphics
@testable import PatchLens

/// バッジ衝突回避ヘルパー（docs/spec/05・spec/18 P4）の単体テスト。
final class BadgeLayoutTests: XCTestCase {

    func testOutsideBadgeRectPrefersTopLeftOutsideTarget() {
        let target = CGRect(x: 100, y: 100, width: 80, height: 40)
        let result = BadgeLayout.outsideBadgeRect(
            target: target,
            badgeSize: CGSize(width: 30, height: 20),
            gap: 4
        )
        XCTAssertEqual(result, CGRect(x: 66, y: 76, width: 30, height: 20))
        XCTAssertFalse(result.intersects(target), "バッジは対象矩形と交差しない")
    }

    func testOutsideBadgeRectUsesContainedCandidateNearLeftEdge() {
        let target = CGRect(x: 10, y: 100, width: 80, height: 40)
        let bounds = CGRect(x: 0, y: 0, width: 240, height: 240)
        let result = BadgeLayout.outsideBadgeRect(
            target: target,
            badgeSize: CGSize(width: 30, height: 20),
            gap: 4,
            bounds: bounds
        )
        XCTAssertTrue(bounds.contains(result), "bounds があるときは収まる候補を優先する")
        XCTAssertFalse(result.intersects(target), "左端付近でも対象矩形を隠さない")
        XCTAssertEqual(result.origin.y, 76, accuracy: 0.001)
    }

    func testOutsideBadgeRectFallsBelowWhenTopIsUnavailable() {
        let target = CGRect(x: 100, y: 8, width: 80, height: 40)
        let bounds = CGRect(x: 0, y: 0, width: 240, height: 240)
        let result = BadgeLayout.outsideBadgeRect(
            target: target,
            badgeSize: CGSize(width: 30, height: 20),
            gap: 4,
            bounds: bounds
        )
        XCTAssertTrue(bounds.contains(result), "上側に置けないときも bounds 内へ置く")
        XCTAssertGreaterThanOrEqual(result.minY, target.maxY + 4)
        XCTAssertFalse(result.intersects(target), "下側退避でも対象矩形を隠さない")
    }

    func testCanvasBadgeRemainsVisibleForSmallTargetAtImageOrigin() {
        let target = CGRect(x: 0, y: 0, width: 12, height: 8)
        let badge = BadgeLayout.canvasBadgeRect(target: target, label: "M1")
        XCTAssertGreaterThanOrEqual(badge.minX, 0)
        XCTAssertGreaterThanOrEqual(badge.minY, 0)
        XCTAssertFalse(badge.intersects(target), "小さな左上マスクでも ID が対象内容を隠さない")
        XCTAssertEqual(badge.size, CGSize(width: 33, height: 26))
    }

    func testCanvasBadgeAccommodatesLongIDsAtLeftEdge() {
        let target = CGRect(x: 1, y: 100, width: 10, height: 10)
        let badge = BadgeLayout.canvasBadgeRect(target: target, label: "D123456")
        XCTAssertGreaterThanOrEqual(badge.minX, 0)
        XCTAssertGreaterThan(badge.width, target.width)
        XCTAssertLessThan(badge.maxY, target.minY)
        XCTAssertFalse(badge.intersects(target))
    }

    func testCanvasBadgeUsesRightSideWhenTopAndBottomAreClipped() {
        let target = CGRect(x: 0, y: 0, width: 80, height: 200)
        let bounds = CGRect(x: 0, y: 0, width: 300, height: 220)
        let badge = BadgeLayout.canvasBadgeRect(target: target, label: "M1", bounds: bounds)

        XCTAssertTrue(bounds.contains(badge), "下端まで伸びた対象でも、右側に収まる ID を選ぶ")
        XCTAssertFalse(badge.intersects(target))
        XCTAssertEqual(badge.minX, target.maxX + 4)
        XCTAssertEqual(badge.midY, target.midY)
    }

    func testCanvasBadgeUsesLeftSideNearBottomRightBoundary() {
        let target = CGRect(x: 280, y: 0, width: 20, height: 180)
        let bounds = CGRect(x: 0, y: 0, width: 300, height: 200)
        let badge = BadgeLayout.canvasBadgeRect(target: target, label: "D1234", bounds: bounds)

        XCTAssertTrue(bounds.contains(badge), "右端と下端の両方を実際の panel 境界で判定する")
        XCTAssertFalse(badge.intersects(target))
        XCTAssertEqual(badge.maxX, target.minX - 4)
        XCTAssertEqual(badge.midY, target.midY)
    }

    func testNonIntersectingDesiredIsUnchanged() {
        var placed: [CGRect] = [CGRect(x: 0, y: 0, width: 40, height: 30)]
        let desired = CGRect(x: 200, y: 200, width: 40, height: 30)
        let result = BadgeLayout.resolvedBadgeOrigin(desired: desired, placed: &placed, step: 34)
        XCTAssertEqual(result, desired, "非交差なら矩形は変化しない")
        XCTAssertTrue(placed.contains(desired), "確定矩形は placed に追加される")
    }

    func testIntersectingDesiredIsOffsetDownward() {
        var placed: [CGRect] = [CGRect(x: 100, y: 100, width: 40, height: 30)]
        let desired = CGRect(x: 100, y: 100, width: 40, height: 30) // 同一 → 交差
        let step: CGFloat = 34
        let result = BadgeLayout.resolvedBadgeOrigin(desired: desired, placed: &placed, step: step)
        XCTAssertEqual(result.origin.x, desired.origin.x, "横位置は維持される")
        XCTAssertGreaterThan(result.origin.y, desired.origin.y, "交差時は下方向にずれる")
        XCTAssertFalse(result.intersects(placed[0]), "ずらした結果は既存矩形と交差しない")
    }

    func testMultipleBadgesStackWithoutOverlap() {
        var placed: [CGRect] = []
        let base = CGRect(x: 50, y: 50, width: 40, height: 30)
        let step: CGFloat = 34
        let r1 = BadgeLayout.resolvedBadgeOrigin(desired: base, placed: &placed, step: step)
        let r2 = BadgeLayout.resolvedBadgeOrigin(desired: base, placed: &placed, step: step)
        let r3 = BadgeLayout.resolvedBadgeOrigin(desired: base, placed: &placed, step: step)
        XCTAssertFalse(r1.intersects(r2), "1 番目と 2 番目は重ならない")
        XCTAssertFalse(r2.intersects(r3), "2 番目と 3 番目は重ならない")
        XCTAssertFalse(r1.intersects(r3), "1 番目と 3 番目は重ならない")
        XCTAssertEqual(placed.count, 3)
    }

    func testBadgeBlockedTwiceBySameNeighbourStillLandsInFreeSpace() {
        // 固定 step で下げると A1 が 2 回続けて塞ぎ、placed 件数 + 1 回の上限で A2 に重なったまま確定していた。
        let step: CGFloat = 38
        var placed: [CGRect] = [
            CGRect(x: 0, y: 95, width: 40, height: 34),   // A1
            CGRect(x: 0, y: 171, width: 40, height: 34)   // A2
        ]
        let existing = placed
        let desired = CGRect(x: 0, y: 62, width: 40, height: 34)
        let result = BadgeLayout.resolvedBadgeOrigin(desired: desired, placed: &placed, step: step)
        for rect in existing {
            XCTAssertFalse(result.intersects(rect), "確定位置は既存バッジのどれとも重ならない")
        }
        XCTAssertEqual(result.origin.y, 133, "A1 の直下（gap 4）の空きに留まり、A2 の先まで飛ばない")
    }

    func testIdenticalBadgeMovesDownByExactlyOneStep() {
        var placed: [CGRect] = [CGRect(x: 100, y: 100, width: 40, height: 30)]
        let desired = CGRect(x: 100, y: 100, width: 40, height: 30)
        let result = BadgeLayout.resolvedBadgeOrigin(desired: desired, placed: &placed, step: 34)
        XCTAssertEqual(result.origin.y, 134)
    }

    func testZeroStepDoesNotLoopAndAppends() {
        var placed: [CGRect] = [CGRect(x: 0, y: 0, width: 40, height: 30)]
        let desired = CGRect(x: 0, y: 0, width: 40, height: 30)
        let result = BadgeLayout.resolvedBadgeOrigin(desired: desired, placed: &placed, step: 0)
        XCTAssertEqual(result, desired, "step<=0 は回避せずそのまま確定する（無限ループ防止）")
        XCTAssertEqual(placed.count, 2)
    }
}

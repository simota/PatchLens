import XCTest
@testable import PatchLens

/// 移動の変位の表記（キャンバス・annotated.png・human_summary.md で共通の `MoveDelta.signedText`）。
final class MoveDeltaTextTests: XCTestCase {
    func testSignedText_PositiveNegativeAndZero() {
        XCTAssertEqual(MoveDelta.signedText(12), "+12")
        XCTAssertEqual(MoveDelta.signedText(-3), "-3")
        XCTAssertEqual(MoveDelta.signedText(0), "+0")
    }

    /// 丸めは `.rounded()`（0.5 は 0 から遠い方）。-0.4 は 0 に丸まり `+0` と書く。
    func testSignedText_RoundsToNearestInteger() {
        XCTAssertEqual(MoveDelta.signedText(2.5), "+3")
        XCTAssertEqual(MoveDelta.signedText(-2.5), "-3")
        XCTAssertEqual(MoveDelta.signedText(-0.4), "+0")
    }
}

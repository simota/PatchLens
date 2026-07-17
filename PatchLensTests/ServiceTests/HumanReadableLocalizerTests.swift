import XCTest
@testable import PatchLens

/// `HumanReadableLocalizer` の純粋ロジック単体テスト（docs/spec/18）。
/// 主眼は日本語含有判定（`missing-variant-label-ja` 等の入力検査で利用）。
final class HumanReadableLocalizerTests: XCTestCase {

    // MARK: - containsJapaneseChars

    func testContainsJapaneseChars() {
        XCTAssertTrue(HumanReadableLocalizer.containsJapaneseChars("こんにちは"))
        XCTAssertTrue(HumanReadableLocalizer.containsJapaneseChars("カタカナ"))
        XCTAssertTrue(HumanReadableLocalizer.containsJapaneseChars("漢字"))
        XCTAssertTrue(HumanReadableLocalizer.containsJapaneseChars("Mixed 日本語 text"))
        XCTAssertFalse(HumanReadableLocalizer.containsJapaneseChars("English only 123"))
        XCTAssertFalse(HumanReadableLocalizer.containsJapaneseChars(""))
    }
}

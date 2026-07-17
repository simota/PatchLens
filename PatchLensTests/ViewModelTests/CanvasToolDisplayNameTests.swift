import XCTest
@testable import PatchLens

/// ツールバーのツールチップ／アクセシビリティに使う `CanvasTool.displayName` の網羅性テスト。
/// 全ツールが非空かつ一意な名前を持つことを保証する（ツールチップが空にならない）。
final class CanvasToolDisplayNameTests: XCTestCase {

    func testEveryToolHasNonEmptyDisplayName() {
        for tool in CanvasTool.allCases {
            XCTAssertFalse(tool.displayName.trimmingCharacters(in: .whitespaces).isEmpty,
                           "\(tool) の displayName が空")
        }
    }

    func testDisplayNamesAreUnique() {
        let names = CanvasTool.allCases.map { $0.displayName }
        XCTAssertEqual(Set(names).count, names.count, "displayName に重複がある: \(names)")
    }

    func testKnownToolNames() {
        XCTAssertEqual(CanvasTool.select.displayName, "Select")
        XCTAssertEqual(CanvasTool.correspondence.displayName, "Correspondence")
        XCTAssertEqual(CanvasTool.zoomInset.displayName, "Zoom Inset")
    }

    /// UX-1: 各ツールの単一キー・ショートカットが一意であること（衝突すると意図しないツールが選ばれる）。
    func testKeyboardShortcutKeysAreUnique() {
        let keys = CanvasTool.allCases.compactMap { $0.keyboardShortcutKey }
        XCTAssertEqual(Set(keys).count, keys.count, "keyboardShortcutKey に重複がある: \(keys)")
    }

    /// 全ツールにショートカットが割り当たっていること（UX-1 の対象13種すべて）。
    func testEveryToolHasKeyboardShortcut() {
        for tool in CanvasTool.allCases {
            XCTAssertNotNil(tool.keyboardShortcutKey, "\(tool) にショートカットキーが未割り当て")
        }
    }

    func testKnownKeyboardShortcuts() {
        XCTAssertEqual(CanvasTool.select.keyboardShortcutKey, "v")
        XCTAssertEqual(CanvasTool.rectangle.keyboardShortcutKey, "r")
        XCTAssertEqual(CanvasTool.constraint.keyboardShortcutKey, "c")
        XCTAssertEqual(CanvasTool.correspondence.keyboardShortcutKey, "x")
    }
}

import XCTest
@testable import PatchLens

/// D&D 画像判定の拡張子フィルタテスト。
final class ImageDropLoaderTests: XCTestCase {
    func testIsImageFile_AcceptsCommonImageExtensions() {
        for ext in ["png", "jpg", "jpeg", "gif", "tiff", "heic"] {
            let url = URL(fileURLWithPath: "/tmp/sample.\(ext)")
            XCTAssertTrue(ImageDropLoader.isImageFile(url), "\(ext) should be treated as image")
        }
    }

    func testIsImageFile_RejectsNonImageExtensions() {
        for ext in ["txt", "json", "pdf", "swift", ""] {
            let url = URL(fileURLWithPath: "/tmp/sample.\(ext)")
            XCTAssertFalse(ImageDropLoader.isImageFile(url), "\(ext) should not be treated as image")
        }
    }
}

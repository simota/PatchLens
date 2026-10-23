import XCTest
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
@testable import PatchLens

/// ProjectStore が `.patchlens` を自己完結パッケージとして保存・読込できることのテスト（docs/spec/10）。
final class ProjectStorePackagingTests: XCTestCase {

    private func tempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("patchlens-store-tests")
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    /// テスト用に実体のある PNG を書き出す。
    private func makePNG(at url: URL, width: Int = 8, height: Int = 8) throws {
        let cs = CGColorSpaceCreateDeviceRGB()
        let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                            bytesPerRow: 0, space: cs,
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.setFillColor(CGColor(red: 0.2, green: 0.5, blue: 0.8, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let image = ctx.makeImage()!
        let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(dest, image, nil)
        XCTAssertTrue(CGImageDestinationFinalize(dest))
    }

    private func imageAsset(id: String, path: String) -> ImageAsset {
        ImageAsset(id: id, role: .source, path: path, width: 8, height: 8, scale: 1, alignmentOffset: nil)
    }

    /// 保存でソース画像がパッケージ内へコピーされ、project.json には相対パスが書かれる。
    func testSaveCopiesImageAndStoresRelativePath() throws {
        let root = try tempDir()
        let srcURL = root.appendingPathComponent("original-source.png")
        try makePNG(at: srcURL)

        var project = ProjectDocument.empty()
        project.images = [imageAsset(id: "source", path: srcURL.path)]

        let pkg = root.appendingPathComponent("proj.patchlens", isDirectory: true)
        try ProjectStore().save(project, to: pkg)

        // images/ にコピーされている。
        let copied = pkg.appendingPathComponent("images/original-source.png")
        XCTAssertTrue(FileManager.default.fileExists(atPath: copied.path), "image must be copied into package")

        // project.json には相対パスが書かれている（JSONEncoder は `/` を `\/` とエスケープするため正規化して照合）。
        let raw = try String(contentsOf: pkg.appendingPathComponent("project.json"), encoding: .utf8)
        let json = raw.replacingOccurrences(of: "\\/", with: "/")
        XCTAssertTrue(json.contains("images/original-source.png"), "project.json must store package-relative path")
        XCTAssertFalse(json.contains(root.path), "project.json must not leak the absolute source directory")
    }

    /// 読込で相対パスがパッケージ基準の絶対パスへ解決され、実ファイルを指す。
    func testLoadResolvesRelativePathToExistingFile() throws {
        let root = try tempDir()
        let srcURL = root.appendingPathComponent("shot.png")
        try makePNG(at: srcURL)

        var project = ProjectDocument.empty()
        project.title = "Packaged"
        project.images = [imageAsset(id: "source", path: srcURL.path)]

        let pkg = root.appendingPathComponent("proj.patchlens", isDirectory: true)
        let store = ProjectStore()
        try store.save(project, to: pkg)

        let loaded = try store.load(from: pkg)
        XCTAssertEqual(loaded.title, "Packaged")
        let loadedPath = try XCTUnwrap(loaded.images.first?.path)
        XCTAssertTrue(loadedPath.hasPrefix("/"), "loaded path must be absolute")
        XCTAssertTrue(loadedPath.hasPrefix(pkg.path), "loaded path must point inside the package")
        XCTAssertTrue(FileManager.default.fileExists(atPath: loadedPath), "resolved path must exist on disk")
    }

    /// 元ソースを削除してもパッケージから読み込める（自己完結・可搬）。
    func testPackageIsSelfContainedAfterSourceDeleted() throws {
        let root = try tempDir()
        let srcURL = root.appendingPathComponent("temp-source.png")
        try makePNG(at: srcURL)

        var project = ProjectDocument.empty()
        project.images = [imageAsset(id: "source", path: srcURL.path)]

        let pkg = root.appendingPathComponent("proj.patchlens", isDirectory: true)
        let store = ProjectStore()
        try store.save(project, to: pkg)

        // 元ソースを削除しても…
        try FileManager.default.removeItem(at: srcURL)

        let loaded = try store.load(from: pkg)
        let loadedPath = try XCTUnwrap(loaded.images.first?.path)
        XCTAssertTrue(FileManager.default.fileExists(atPath: loadedPath), "package copy must survive source deletion")
    }

    /// 同名ファイルが複数あっても衝突せず別名で取り込まれる。
    func testDuplicateFilenamesAreDeduplicated() throws {
        let root = try tempDir()
        let dirA = root.appendingPathComponent("a"); let dirB = root.appendingPathComponent("b")
        try FileManager.default.createDirectory(at: dirA, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: dirB, withIntermediateDirectories: true)
        let a = dirA.appendingPathComponent("image.png"); let b = dirB.appendingPathComponent("image.png")
        try makePNG(at: a); try makePNG(at: b)

        var project = ProjectDocument.empty(mode: .variants)
        project.images = [
            ImageAsset(id: "v1", role: .source, path: a.path, width: 8, height: 8, scale: 1, alignmentOffset: nil, variant: VariantRef(key: "v1", label: "A")),
            ImageAsset(id: "v2", role: .source, path: b.path, width: 8, height: 8, scale: 1, alignmentOffset: nil, variant: VariantRef(key: "v2", label: "B"))
        ]

        let pkg = root.appendingPathComponent("proj.patchlens", isDirectory: true)
        let store = ProjectStore()
        try store.save(project, to: pkg)
        let loaded = try store.load(from: pkg)

        let paths = loaded.images.map { $0.path }
        XCTAssertEqual(Set(paths).count, 2, "two distinct files must be stored")
        for p in paths { XCTAssertTrue(FileManager.default.fileExists(atPath: p), "each variant image must exist: \(p)") }
    }

    /// 上書き保存時、asset が指すパッケージ内 images/ のソースが（サンドボックス等で）存在確認に
    /// 失敗しても、その画像を prune で削除しない。パスは相対化されて project.json に残る。
    /// 「開く→保存→再度開く」で画像が消える不具合の核となる経路を守る。
    func testSaveKeepsReferencedImageEvenWhenSourceCheckFails() throws {
        let root = try tempDir()
        let pkg = root.appendingPathComponent("proj.patchlens", isDirectory: true)
        let imagesDir = pkg.appendingPathComponent("images", isDirectory: true)
        try FileManager.default.createDirectory(at: imagesDir, withIntermediateDirectories: true)

        // パッケージ内に実在する参照画像を置く。
        let kept = imagesDir.appendingPathComponent("keep.png")
        try makePNG(at: kept)

        // asset.path をパッケージ内 images/keep.png の「絶対パス」にする（load 直後の状態を模す）。
        var project = ProjectDocument.empty()
        project.title = "ReopenSafe"
        project.images = [imageAsset(id: "source", path: kept.path)]

        try ProjectStore().save(project, to: pkg)

        // 参照画像は prune で消えていない。
        XCTAssertTrue(FileManager.default.fileExists(atPath: kept.path),
                      "参照中の images/keep.png は上書き保存後も残る")
        // project.json には相対パスが書かれている（可搬性維持）。
        let raw = try String(contentsOf: pkg.appendingPathComponent("project.json"), encoding: .utf8)
        let json = raw.replacingOccurrences(of: "\\/", with: "/")
        XCTAssertTrue(json.contains("images/keep.png"), "パスは相対化されて保存される")
    }

    /// 旧形式の絶対パスが、移動前のパッケージ内 images/ を指したまま開いて保存しても、
    /// 現在のパッケージに残る同名の実体を prune で削除しない（参照は書き換えない）。
    func testSaveKeepsImageNamedByStaleAbsolutePathFromMovedPackage() throws {
        let root = try tempDir()
        let pkg = root.appendingPathComponent("Moved.patchlens", isDirectory: true)
        let imagesDir = pkg.appendingPathComponent("images", isDirectory: true)
        try FileManager.default.createDirectory(at: imagesDir, withIntermediateDirectories: true)
        let onlyCopy = imagesDir.appendingPathComponent("shot.png")
        try makePNG(at: onlyCopy)

        let stalePath = root.appendingPathComponent("Old.patchlens/images/shot.png").path
        XCTAssertFalse(FileManager.default.fileExists(atPath: stalePath))
        var project = ProjectDocument.empty()
        project.images = [imageAsset(id: "source", path: stalePath)]

        let store = ProjectStore()
        try store.save(project, to: pkg)

        XCTAssertTrue(FileManager.default.fileExists(atPath: onlyCopy.path),
                      "the only copy of the image must survive the save")
        XCTAssertEqual(try store.load(from: pkg).images.first?.path, stalePath,
                       "a missing absolute path is kept as is, not relinked to a same-named file")
    }

    /// 同一パッケージへ画像を差し替えて再保存すると、旧画像が孤児として残らず prune される。
    /// かつ load→save の往復後もパッケージ内画像（ソースが自分自身）を失わない。
    func testResaveReplacingImagePrunesOrphan() throws {
        let root = try tempDir()
        let firstSrc = root.appendingPathComponent("first.png")
        try makePNG(at: firstSrc)

        var project = ProjectDocument.empty()
        project.images = [imageAsset(id: "source", path: firstSrc.path)]

        let pkg = root.appendingPathComponent("proj.patchlens", isDirectory: true)
        let store = ProjectStore()
        try store.save(project, to: pkg)

        // 別画像へ差し替えて同じパッケージへ再保存。
        let secondSrc = root.appendingPathComponent("second.png")
        try makePNG(at: secondSrc)
        var replaced = try store.load(from: pkg)
        replaced.images = [imageAsset(id: "source", path: secondSrc.path)]
        try store.save(replaced, to: pkg)

        let imagesDir = pkg.appendingPathComponent("images")
        let remaining = try FileManager.default.contentsOfDirectory(atPath: imagesDir.path)
        XCTAssertEqual(remaining, ["second.png"], "差し替え前の first.png は孤児として prune されるべき")

        let reloaded = try store.load(from: pkg)
        let p = try XCTUnwrap(reloaded.images.first?.path)
        XCTAssertTrue(FileManager.default.fileExists(atPath: p), "再保存後もパッケージ内画像を失わない")
    }

    /// 同一パッケージへ無変更で再保存（load→save）してもパッケージ内ソースを消さない（自己コピーの順序保護）。
    func testResaveSamePackageKeepsImages() throws {
        let root = try tempDir()
        let srcURL = root.appendingPathComponent("shot.png")
        try makePNG(at: srcURL)
        var project = ProjectDocument.empty()
        project.images = [imageAsset(id: "source", path: srcURL.path)]

        let pkg = root.appendingPathComponent("proj.patchlens", isDirectory: true)
        let store = ProjectStore()
        try store.save(project, to: pkg)

        let loaded = try store.load(from: pkg)   // path はパッケージ内 images/ の絶対パス
        try store.save(loaded, to: pkg)          // 自分自身がソース。prune が先行するとソース消失するが…

        let reloaded = try store.load(from: pkg)
        let p = try XCTUnwrap(reloaded.images.first?.path)
        XCTAssertTrue(FileManager.default.fileExists(atPath: p), "自己コピーの再保存で画像を失ってはならない")
    }

    /// 空プロジェクト（画像なし）も従来どおり往復できる（後方互換）。
    func testEmptyProjectRoundTrip() throws {
        let pkg = try tempDir().appendingPathComponent("empty.patchlens", isDirectory: true)
        var project = ProjectDocument.empty()
        project.title = "Empty"
        let store = ProjectStore()
        try store.save(project, to: pkg)
        let loaded = try store.load(from: pkg)
        XCTAssertEqual(loaded.title, "Empty")
        XCTAssertTrue(loaded.images.isEmpty)
    }
}

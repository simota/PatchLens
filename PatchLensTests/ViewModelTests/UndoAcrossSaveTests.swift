import XCTest
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
@testable import PatchLens

/// 保存境界を跨ぐ Undo の回帰テスト。
/// 保存時のパス付け替え（外部ソース → パッケージ images/）は Undo 履歴の既存エントリへも
/// 波及しなければならない。波及しないと、undo が保存前の外部パスを復元し、外部ソースが
/// 消えた後の再保存で「ソース欠落 → pruneOrphanImages がパッケージ内の唯一のコピーを削除」
/// という不可逆なデータ損失になる。
final class UndoAcrossSaveTests: XCTestCase {

    private func tempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("patchlens-undo-across-save")
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func makePNG(at url: URL, width: Int = 32, height: Int = 24) throws {
        let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                            bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.setFillColor(CGColor(red: 0.5, green: 0.5, blue: 0.5, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let image = ctx.makeImage()!
        let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(dest, image, nil)
        XCTAssertTrue(CGImageDestinationFinalize(dest))
    }

    /// 取り込み → 保存 → 外部ソース削除 → （無関係な編集の）Undo → 再保存 で、
    /// パッケージ内の画像コピーが prune で失われないこと。
    @MainActor
    func testUndoAcrossSaveDoesNotResurrectStaleImagePaths() throws {
        let root = try tempDir()
        let external = root.appendingPathComponent("shot.png")
        try makePNG(at: external)
        let pkg = root.appendingPathComponent("proj.patchlens", isDirectory: true)

        let vm = ProjectViewModel()
        vm.newProject(mode: .single)
        vm.project.images = [
            ImageAsset(id: "source", role: .source, path: external.path,
                       width: 32, height: 24, scale: 1, alignmentOffset: nil)
        ]
        vm.commitUndoCheckpoint()

        // タイトル編集で保存前の undo エントリ（外部パスを保持）を積む。
        vm.project.title = "Edited"
        vm.commitUndoCheckpoint()
        XCTAssertTrue(vm.canUndo)

        try vm.saveProject(to: pkg)
        let packagedImage = pkg.appendingPathComponent("images/shot.png")
        XCTAssertTrue(FileManager.default.fileExists(atPath: packagedImage.path))

        // 外部ソースは以後消え得る（ドロップ元の削除・移動を模倣）。
        try FileManager.default.removeItem(at: external)

        // 保存境界を跨いで undo しても、画像参照は保存先パッケージのパスを指し続ける。
        vm.undo()
        XCTAssertEqual(vm.project.images.first?.path, packagedImage.path,
                       "undo が保存前の外部パスを復元してはならない（履歴も付け替え済みであること）")

        // 再保存してもパッケージ内の唯一のコピーが prune で消えない。
        try vm.saveProject(to: pkg)
        XCTAssertTrue(FileManager.default.fileExists(atPath: packagedImage.path),
                      "再保存で images/shot.png が orphan として削除されてはならない")
    }

    /// redo スタック側のエントリも保存時に付け替えられること。
    @MainActor
    func testRedoEntriesAreRemappedOnSave() throws {
        let root = try tempDir()
        let external = root.appendingPathComponent("shot.png")
        try makePNG(at: external)
        let pkg = root.appendingPathComponent("proj.patchlens", isDirectory: true)

        let vm = ProjectViewModel()
        vm.newProject(mode: .single)
        vm.project.images = [
            ImageAsset(id: "source", role: .source, path: external.path,
                       width: 32, height: 24, scale: 1, alignmentOffset: nil)
        ]
        vm.commitUndoCheckpoint()
        vm.project.title = "Edited"
        vm.commitUndoCheckpoint()
        vm.undo()
        XCTAssertTrue(vm.canRedo)

        try vm.saveProject(to: pkg)
        let packagedImage = pkg.appendingPathComponent("images/shot.png")
        try FileManager.default.removeItem(at: external)

        vm.redo()
        XCTAssertEqual(vm.project.images.first?.path, packagedImage.path,
                       "redo エントリも保存時にパッケージパスへ付け替えられていること")
        try vm.saveProject(to: pkg)
        XCTAssertTrue(FileManager.default.fileExists(atPath: packagedImage.path))
    }

    @MainActor
    func testDeletedVariantImageSurvivesSaveAndUndo() throws {
        let root = try tempDir()
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appendingPathComponent("variant.png")
        try makePNG(at: source)
        var project = ProjectDocument.empty(mode: .variants)
        project.images = [ImageAsset(id: "v1", role: .source, path: source.path,
                                     width: 32, height: 24, scale: 1, alignmentOffset: nil,
                                     variant: VariantRef(key: "v1", label: "Web"))]
        let vm = ProjectViewModel(project: project)
        let packageURL = root.appendingPathComponent("project.patchlens", isDirectory: true)
        try vm.saveProject(to: packageURL)
        let savedPath = try XCTUnwrap(vm.project.images.first).path
        try FileManager.default.removeItem(at: source)

        vm.deleteVariant(key: "v1")
        vm.commitUndoCheckpoint()
        try vm.saveProject(to: packageURL)
        XCTAssertTrue(vm.project.images.isEmpty)
        XCTAssertTrue(FileManager.default.fileExists(atPath: savedPath))

        vm.undo()
        XCTAssertEqual(vm.project.images.first?.path, savedPath)
        XCTAssertNotNil(vm.image(forVariantKey: "v1"))
    }

    @MainActor
    func testSaveAsCopiesImagesReferencedOnlyByUndoHistory() throws {
        let root = try tempDir()
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appendingPathComponent("variant.png")
        try makePNG(at: source)
        var project = ProjectDocument.empty(mode: .variants)
        project.images = [ImageAsset(id: "v1", role: .source, path: source.path,
                                     width: 32, height: 24, scale: 1, alignmentOffset: nil,
                                     variant: VariantRef(key: "v1", label: "Web"))]
        let vm = ProjectViewModel(project: project)
        let originalPackage = root.appendingPathComponent("original.patchlens", isDirectory: true)
        let newPackage = root.appendingPathComponent("copy.patchlens", isDirectory: true)
        try vm.saveProject(to: originalPackage)
        try FileManager.default.removeItem(at: source)
        vm.deleteVariant(key: "v1")
        vm.commitUndoCheckpoint()

        try vm.saveProject(to: newPackage)
        try FileManager.default.removeItem(at: originalPackage)
        XCTAssertTrue(try ProjectStore().load(from: newPackage).images.isEmpty,
                      "履歴だけが参照する画像を保存済みドキュメントのパネルへ追加しない")

        vm.undo()
        let restoredPath = try XCTUnwrap(vm.project.images.first).path
        XCTAssertTrue(restoredPath.hasPrefix(newPackage.path + "/"))
        XCTAssertNotNil(vm.image(forVariantKey: "v1"))
        try vm.saveProject(to: newPackage)
        XCTAssertTrue(FileManager.default.fileExists(atPath: restoredPath))
    }

    @MainActor
    func testImagesHeldOnlyByDiscardedUndoHistoryArePruned() throws {
        let root = try tempDir()
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appendingPathComponent("variant.png")
        try makePNG(at: source)
        var project = ProjectDocument.empty(mode: .variants)
        project.images = [ImageAsset(id: "v1", role: .source, path: source.path,
                                     width: 32, height: 24, scale: 1, alignmentOffset: nil,
                                     variant: VariantRef(key: "v1", label: "Web"))]
        let vm = ProjectViewModel(project: project)
        let packageURL = root.appendingPathComponent("project.patchlens", isDirectory: true)
        try vm.saveProject(to: packageURL)
        let savedPath = try XCTUnwrap(vm.project.images.first).path
        vm.deleteVariant(key: "v1")
        vm.commitUndoCheckpoint()
        try vm.saveProject(to: packageURL)
        XCTAssertTrue(FileManager.default.fileExists(atPath: savedPath))

        vm.history.reset(to: vm.project)
        try vm.saveProject(to: packageURL)

        XCTAssertFalse(FileManager.default.fileExists(atPath: savedPath))
    }
}

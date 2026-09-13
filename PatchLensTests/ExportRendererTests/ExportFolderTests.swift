import XCTest
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
@testable import PatchLens

/// エクスポートが「名前付きの単一フォルダ」へまとまり、README.md を入口として含むことの回帰テスト。
/// フォルダ名はタイトル+タイムスタンプで非破壊（毎回別フォルダ）。
final class ExportFolderTests: XCTestCase {

    private func tempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("patchlens-export-folder")
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func makePNG(at url: URL, width: Int = 40, height: Int = 30) throws {
        let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                            bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.setFillColor(CGColor(red: 0.4, green: 0.6, blue: 0.8, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let image = ctx.makeImage()!
        let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(dest, image, nil)
        XCTAssertTrue(CGImageDestinationFinalize(dest))
    }

    // MARK: - Folder name

    func testFolderNameSanitizesTitleAndAppendsTimestamp() {
        var project = ProjectDocument.empty()
        project.title = "My / Project: v2"
        let date = Date(timeIntervalSince1970: 1_700_000_000) // 固定で決定的に
        let name = ExportRenderer.exportFolderName(for: project, date: date)

        // 実装と同じ formatter で期待タイムスタンプを再現（TZ 依存を吸収）。
        let fmt = DateFormatter()
        fmt.locale = Locale(identifier: "en_US_POSIX")
        fmt.dateFormat = "yyyy-MM-dd_HHmm"
        XCTAssertEqual(name, "My-Project-v2_\(fmt.string(from: date))")
        XCTAssertFalse(name.contains("/"), "パス区切りは含まれない")
        XCTAssertFalse(name.contains(":"), "予約文字は含まれない")
    }

    func testFolderNameFallsBackToUntitled() {
        var project = ProjectDocument.empty()
        project.title = "   "
        let name = ExportRenderer.exportFolderName(for: project, date: Date(timeIntervalSince1970: 0))
        XCTAssertTrue(name.hasPrefix("Untitled_"), "空タイトルは Untitled にフォールバック: \(name)")
    }

    @MainActor
    func testExportDirectoryReservationAvoidsExistingFilesAndFolders() throws {
        let parent = try tempDir()
        defer { try? FileManager.default.removeItem(at: parent) }
        let existingFile = parent.appendingPathComponent("Repeated")
        let contents = Data("existing export".utf8)
        try contents.write(to: existingFile)
        let vm = ProjectViewModel()

        let first = try vm.createExportDirectory(in: parent, folderName: "Repeated")
        let second = try vm.createExportDirectory(in: parent, folderName: "Repeated")

        XCTAssertEqual(first.lastPathComponent, "Repeated_2")
        XCTAssertEqual(second.lastPathComponent, "Repeated_3")
        XCTAssertEqual(try Data(contentsOf: existingFile), contents)
        var isDirectory: ObjCBool = false
        XCTAssertTrue(FileManager.default.fileExists(atPath: first.path, isDirectory: &isDirectory))
        XCTAssertTrue(isDirectory.boolValue)
    }

    // MARK: - Folder packaging

    /// ViewModel.export は選んだ親の直下に専用フォルダを作り、その中へ一式（README含む）を書く。
    @MainActor
    func testExportCreatesNamedSubfolderWithReadme() async throws {
        let parent = try tempDir()
        let src = parent.appendingPathComponent("shot.png")
        try makePNG(at: src)

        let vm = ProjectViewModel()
        vm.newProject(mode: .single)
        vm.project.title = "Login Fix"
        vm.project.images = [
            ImageAsset(id: "source", role: .source, path: src.path,
                       width: 40, height: 30, scale: 1, alignmentOffset: nil)
        ]

        let result = try await vm.export(to: parent)

        // 親直下に1つだけ専用フォルダができ、ファイルは親に撒かれていない。
        let parentEntries = try FileManager.default.contentsOfDirectory(atPath: parent.path)
            .filter { $0 != "shot.png" }
        XCTAssertEqual(parentEntries.count, 1, "親には専用フォルダが1つだけ作られる: \(parentEntries)")
        XCTAssertEqual(result.folderURL.deletingLastPathComponent().path, parent.path)
        XCTAssertTrue(result.folderURL.lastPathComponent.hasPrefix("Login-Fix_"))

        let fm = FileManager.default
        XCTAssertTrue(fm.fileExists(atPath: result.readmePath.path), "README.md が入口として存在する")
        XCTAssertTrue(fm.fileExists(atPath: result.manifestPath.path), "manifest.json が機械可読契約として存在する")
        XCTAssertTrue(fm.fileExists(atPath: result.annotatedImagePath.path))
        XCTAssertTrue(fm.fileExists(atPath: result.markdownPath.path))
        XCTAssertTrue(fm.fileExists(atPath: result.annotationsJsonPath.path))

        // README は読む順序と各ファイルの役割を含み、manifest.json も列挙する。
        let readme = try String(contentsOf: result.readmePath, encoding: .utf8)
        XCTAssertTrue(readme.contains("PatchLens Export"))
        XCTAssertTrue(readme.contains("manifest.json"))
        XCTAssertTrue(readme.contains("instructions.md"))
        XCTAssertTrue(readme.contains("annotated.png"))
        XCTAssertTrue(readme.contains("annotations.json"))
        XCTAssertTrue(readme.contains("Read in this order"))

        // manifest.json は機械可読契約として最低限のフィールドを持つ。
        let manifestData = try Data(contentsOf: result.manifestPath)
        let manifest = try XCTUnwrap(JSONSerialization.jsonObject(with: manifestData) as? [String: Any])
        XCTAssertEqual(manifest["mode"] as? String, "single")
        XCTAssertEqual((manifest["readOrder"] as? [String])?.first, "manifest.json")
        let img = try XCTUnwrap(manifest["image"] as? [String: Any])
        XCTAssertEqual(img["width"] as? Int, 40)
        XCTAssertEqual(img["height"] as? Int, 30)
    }

    /// 同一親へ2回エクスポートしても上書きされず、別フォルダになる（非破壊）。
    @MainActor
    func testReExportIsNonDestructive() async throws {
        let parent = try tempDir()
        let src = parent.appendingPathComponent("shot.png")
        try makePNG(at: src)

        let vm = ProjectViewModel()
        vm.newProject(mode: .single)
        vm.project.title = "Iter"
        vm.project.images = [
            ImageAsset(id: "source", role: .source, path: src.path,
                       width: 40, height: 30, scale: 1, alignmentOffset: nil)
        ]

        let first = try await vm.export(to: parent)
        // 同名・同じ分でも以前の成果物を上書きしないこと。
        let second = try await vm.export(to: parent)

        XCTAssertNotEqual(first.folderURL.path, second.folderURL.path, "再エクスポートは別フォルダ")
        XCTAssertTrue(FileManager.default.fileExists(atPath: first.readmePath.path), "初回フォルダは残る")
        XCTAssertTrue(FileManager.default.fileExists(atPath: second.readmePath.path))
    }
}

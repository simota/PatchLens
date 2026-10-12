import XCTest
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
@testable import PatchLens

/// MVP コアパイプラインの不変受け入れテスト。
/// このファイルはループ中 sha256 で固定される。production 実装側を変更して green にすること。
final class MVPAcceptanceTests: XCTestCase {

    // MARK: - Helpers

    /// 指定サイズの単色 PNG を一時ファイルに書き出して URL を返す。
    private func makeFixturePNG(width: Int, height: Int) throws -> URL {
        let cs = CGColorSpace(name: CGColorSpace.sRGB)!
        let ctx = CGContext(
            data: nil, width: width, height: height,
            bitsPerComponent: 8, bytesPerRow: 0, space: cs,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        ctx.setFillColor(CGColor(red: 0.2, green: 0.4, blue: 0.8, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let image = ctx.makeImage()!

        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("fixture-\(width)x\(height)-\(UUID().uuidString).png")
        let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(dest, image, nil)
        guard CGImageDestinationFinalize(dest) else {
            throw NSError(domain: "fixture", code: 1)
        }
        return url
    }

    private func tempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("patchlens-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func sampleProject(imagePath: String) -> ProjectDocument {
        var project = ProjectDocument.empty()
        project.goal = "Acceptance sample"
        project.images = [
            ImageAsset(id: "source", role: .source, path: imagePath,
                       width: 800, height: 600, scale: 1.0, alignmentOffset: nil)
        ]
        project.annotations = [
            Annotation(id: "A1", type: .spacing, mode: .single,
                       targetRect: RectValue(x: 100, y: 120, width: 200, height: 48),
                       beforeRect: nil, afterRect: nil, callout: nil,
                       instruction: "Move the button down 24px.",
                       before: nil, after: nil, priority: .high,
                       classification: nil, doNotChange: false, tags: [], status: .confirmed)
        ]
        return project
    }

    // MARK: - AC1

    func testAC1_ProjectStoreRoundTrip() throws {
        let dir = try tempDir().appendingPathComponent("proj.patchlens", isDirectory: true)
        var project = ProjectDocument.empty()
        project.title = "Round trip"
        project.goal = "verify persistence"

        let store = ProjectStore()
        try store.save(project, to: dir)
        let loaded = try store.load(from: dir)

        XCTAssertEqual(loaded.schemaVersion, project.schemaVersion)
        XCTAssertEqual(loaded.mode, project.mode)
        XCTAssertEqual(loaded.title, project.title)
        XCTAssertEqual(loaded.goal, project.goal)
    }

    // MARK: - AC2

    func testAC2_ImageImportDimensions() async throws {
        let url = try makeFixturePNG(width: 320, height: 200)
        let result = try await ImageImportService().loadImage(at: url)
        XCTAssertEqual(result.image.width, 320)
        XCTAssertEqual(result.image.height, 200)
        XCTAssertEqual(result.asset.width, 320)
        XCTAssertEqual(result.asset.height, 200)
    }

    // MARK: - AC3

    @MainActor
    func testAC3_ViewModelLoadsImage() async throws {
        let url = try makeFixturePNG(width: 640, height: 480)
        let vm = ProjectViewModel()
        try await vm.loadImage(at: url)

        XCTAssertEqual(vm.project.images.count, 1)
        XCTAssertNotNil(vm.image(for: .source))
    }

    // MARK: - AC4

    @MainActor
    func testAC4_AddRectangleAnnotationMapsToImageCoords() throws {
        let vm = ProjectViewModel()
        let mapper = CoordinateMapper(viewOrigin: .zero, zoom: 1.0, imageScale: 1.0)

        let annotation = try XCTUnwrap(vm.addRectangleAnnotation(
            viewRect: CGRect(x: 10, y: 20, width: 100, height: 40),
            mapper: mapper
        ))

        XCTAssertEqual(vm.project.annotations.count, 1)
        XCTAssertEqual(annotation.id, "A1")
        XCTAssertEqual(annotation.status, .candidate)
        XCTAssertEqual(annotation.targetRect, RectValue(x: 10, y: 20, width: 100, height: 40))
        XCTAssertEqual(vm.selectedAnnotationID, "A1")
    }

    // MARK: - AC5

    @MainActor
    func testAC5_UpdateInstructionConfirms() throws {
        let vm = ProjectViewModel()
        let mapper = CoordinateMapper()
        let annotation = try XCTUnwrap(vm.addRectangleAnnotation(
            viewRect: CGRect(x: 0, y: 0, width: 50, height: 50), mapper: mapper))

        vm.updateInstruction("Increase spacing to 32px.", for: annotation.id)

        let updated = vm.project.annotations.first { $0.id == annotation.id }
        XCTAssertEqual(updated?.instruction, "Increase spacing to 32px.")
        XCTAssertEqual(updated?.status, .confirmed)
    }

    // MARK: - AC6

    func testAC6_RenderImageProducesSizedCGImage() async throws {
        let url = try makeFixturePNG(width: 800, height: 600)
        let project = sampleProject(imagePath: url.path)
        var config = ExportConfig.default
        config.template = .codingAgentPatch
        config.outputWidth = 1440
        // outputScale defaults to 2.0 → expected pixel width = 1440 * 2 = 2880

        let image = try await ExportRenderer().renderImage(project: project, config: config)
        let expectedWidth = Int((Double(config.outputWidth) * config.outputScale).rounded())
        XCTAssertEqual(image.width, expectedWidth)
        XCTAssertGreaterThan(image.height, 0)
    }

    // MARK: - AC7

    func testAC7_ExportPackageWritesThreeFiles() async throws {
        let url = try makeFixturePNG(width: 800, height: 600)
        let project = sampleProject(imagePath: url.path)
        let outDir = try tempDir()

        let result = try await ExportRenderer().exportPackage(
            project: project, config: .default, to: outDir)

        let fm = FileManager.default
        XCTAssertTrue(fm.fileExists(atPath: result.annotatedImagePath.path), "annotated.png missing")
        XCTAssertTrue(fm.fileExists(atPath: result.markdownPath.path), "instructions.md missing")
        XCTAssertTrue(fm.fileExists(atPath: result.annotationsJsonPath.path), "annotations.json missing")

        let data = try Data(contentsOf: result.annotationsJsonPath)
        let json = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        XCTAssertNotNil(json?["annotations"], "annotations.json must contain 'annotations'")
    }
}

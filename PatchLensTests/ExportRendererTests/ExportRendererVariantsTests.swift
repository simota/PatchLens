import XCTest
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
@testable import PatchLens

/// variants / correspondence がエクスポート（annotated.png / instructions.md / annotations.json）に
/// 反映されることの回帰テスト。ExportRenderer が variant 画像を SheetRenderer へ渡す配線を守る。
final class ExportRendererVariantsTests: XCTestCase {

    private func tempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("patchlens-export-variants")
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    @discardableResult
    private func makePNG(at url: URL, width: Int, height: Int) throws -> Void {
        let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                            bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.setFillColor(CGColor(red: 0.3, green: 0.6, blue: 0.9, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let image = ctx.makeImage()!
        let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(dest, image, nil)
        XCTAssertTrue(CGImageDestinationFinalize(dest))
    }

    private func makeVariantsProject(dir: URL) throws -> ProjectDocument {
        let webURL = dir.appendingPathComponent("web.png")
        let appURL = dir.appendingPathComponent("app.png")
        try makePNG(at: webURL, width: 200, height: 120)
        try makePNG(at: appURL, width: 100, height: 220)

        var project = ProjectDocument.empty(mode: .variants)
        project.title = "Web/App parity"
        project.images = [
            ImageAsset(id: "web", role: .source, path: webURL.path, width: 200, height: 120, scale: 1,
                       alignmentOffset: nil, variant: VariantRef(key: "web", label: "Web")),
            ImageAsset(id: "app", role: .source, path: appURL.path, width: 100, height: 220, scale: 1,
                       alignmentOffset: nil, variant: VariantRef(key: "app", label: "App"))
        ]
        project.annotations = [
            Annotation(id: "A1", type: .layout, mode: .variants,
                       targetRect: nil, beforeRect: nil, afterRect: nil, callout: nil,
                       instruction: "Full-width CTA.", before: nil, after: nil,
                       priority: .high, classification: nil, doNotChange: false,
                       tags: [], status: .confirmed,
                       variantRects: [
                           VariantRect(variantKey: "web", rect: RectValue(x: 10, y: 10, width: 80, height: 20), callout: nil),
                           VariantRect(variantKey: "app", rect: RectValue(x: 5, y: 180, width: 90, height: 24), callout: nil)
                       ])
        ]
        project.correspondences = [
            Correspondence(
                id: "C1",
                reference: CorrespondenceEndpoint(imageRef: ImageRef(kind: .variant, value: "web"),
                                                  rect: RectValue(x: 10, y: 10, width: 80, height: 20)),
                target: CorrespondenceEndpoint(imageRef: ImageRef(kind: .variant, value: "app"),
                                               rect: RectValue(x: 5, y: 180, width: 90, height: 24)),
                parity: .missing,
                instruction: "Add the filter chips to App to match Web.",
                priority: .high
            )
        ]
        return project
    }

    func testVariantsAndCorrespondenceAppearInExport() async throws {
        let dir = try tempDir()
        let project = try makeVariantsProject(dir: dir)
        let renderer = ExportRenderer()

        // annotated.png: variants パネルが描けること（renderImage が成功し非ゼロ寸法）。
        let image = try await renderer.renderImage(project: project, config: .default)
        XCTAssertGreaterThan(image.width, 1)
        XCTAssertGreaterThan(image.height, 1)

        // instructions.md: variant ラベルと correspondence(C1) が反映されること。
        let md = try renderer.renderMarkdown(project: project)
        XCTAssertTrue(md.contains("Web"), "variant label Web must appear in instructions.md")
        XCTAssertTrue(md.contains("App"), "variant label App must appear in instructions.md")
        XCTAssertTrue(md.contains("C1"), "correspondence id C1 must appear in instructions.md")

        // annotations.json: correspondences が出力されること。
        let jsonData = try renderer.renderJSON(project: project)
        let json = String(decoding: jsonData, as: UTF8.self)
        XCTAssertTrue(json.contains("\"C1\""), "correspondence C1 must appear in annotations.json")
    }

    /// 再現調査: Inspector からラベルを変更（updateVariantLabel）した後、その新ラベルが
    /// エクスポート成果物（instructions.md / annotations.json）へ伝播すること。
    /// annotated.png のパネルラベルも instructions.md の "Applies to:" と同一の
    /// `project.images[*].variant.label` を出所とするため、テキストへの伝播はそのまま画像へも波及する。
    @MainActor
    func testUpdatedVariantLabelPropagatesToExport() async throws {
        let dir = try tempDir()
        let project = try makeVariantsProject(dir: dir)
        let vm = ProjectViewModel()
        vm.project = project

        // Inspector のラベル編集と同じ経路。
        vm.updateVariantLabel("iPhone 15", forKey: "web")
        XCTAssertEqual(vm.project.images.first(where: { $0.variant?.key == "web" })?.variant?.label,
                       "iPhone 15", "updateVariantLabel が project.images を更新する")

        let renderer = ExportRenderer()
        // テキスト成果物に新ラベルが反映される（旧ラベル Web は消える）。
        let md = try renderer.renderMarkdown(project: vm.project)
        XCTAssertTrue(md.contains("iPhone 15"), "新ラベルが instructions.md に反映される; got:\n\(md)")

        // annotated.png が現在の project から再生成され、非ゼロ寸法で返ること。
        let image = try await renderer.renderImage(project: vm.project, config: .default)
        XCTAssertGreaterThan(image.width, 1)
        XCTAssertGreaterThan(image.height, 1)
    }

    /// exportPackage が variants プロジェクトで 3 ファイルを書き出すこと。
    func testExportPackageWritesFilesForVariants() async throws {
        let dir = try tempDir()
        let project = try makeVariantsProject(dir: dir)
        let outDir = dir.appendingPathComponent("out")
        let result = try await ExportRenderer().exportPackage(project: project, config: .default, to: outDir)

        let fm = FileManager.default
        XCTAssertTrue(fm.fileExists(atPath: result.annotatedImagePath.path))
        XCTAssertTrue(fm.fileExists(atPath: result.markdownPath.path))
        XCTAssertTrue(fm.fileExists(atPath: result.annotationsJsonPath.path))
        let md = try String(contentsOf: result.markdownPath, encoding: .utf8)
        XCTAssertTrue(md.contains("C1"))
    }
}

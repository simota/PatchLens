import XCTest
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
@testable import PatchLens

/// Human-readable mode の Export 全体回帰テスト（docs/spec/18）。
/// LLM 向け既存出力は byte-identical を保ち、includeHumanReadable=true のときだけ追加生成される。
final class HumanReadableExportFolderTests: XCTestCase {

    // MARK: - Helpers

    private func tempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("patchlens-human-export-folder")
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

    @MainActor
    private func makeProject(parent: URL, includeHumanReadable: Bool, title: String = "HR Test") throws -> ProjectViewModel {
        let src = parent.appendingPathComponent("shot.png")
        if !FileManager.default.fileExists(atPath: src.path) {
            try makePNG(at: src)
        }
        let vm = ProjectViewModel()
        vm.newProject(mode: .single)
        vm.project.title = title
        vm.project.goal = "日本語の目的文を設定する"
        vm.project.images = [
            ImageAsset(id: "source", role: .source, path: src.path,
                       width: 40, height: 30, scale: 1, alignmentOffset: nil)
        ]
        vm.project.exportConfig.includeHumanReadable = includeHumanReadable
        return vm
    }

    // MARK: - OFF: byte-identical with existing output

    @MainActor
    func testIncludeHumanReadableFalseOmitsHumanFiles() async throws {
        let parent = try tempDir()
        let vm = try makeProject(parent: parent, includeHumanReadable: false)

        let result = try await vm.export(to: parent)
        let fm = FileManager.default

        XCTAssertNil(result.humanSummaryPath)
        XCTAssertNil(result.humanAnnotatedImagePath)
        XCTAssertNil(result.humanReadableError)

        XCTAssertFalse(fm.fileExists(atPath: result.folderURL.appendingPathComponent("human_summary.md").path),
                       "OFF: human_summary.md は出力されない")
        XCTAssertFalse(fm.fileExists(atPath: result.folderURL.appendingPathComponent("human_annotated.png").path),
                       "OFF: human_annotated.png は出力されない")

        let readme = try String(contentsOf: result.readmePath, encoding: .utf8)
        XCTAssertFalse(readme.contains("For design reviewers"),
                       "OFF: README から人間向け節は省略される（byte-identical 維持）")
        XCTAssertFalse(readme.contains("human_summary.md"))
    }

    // MARK: - ON: both files produced + README references them

    @MainActor
    func testIncludeHumanReadableTrueProducesBothFilesAndReadmeReference() async throws {
        let parent = try tempDir()
        let vm = try makeProject(parent: parent, includeHumanReadable: true)

        let result = try await vm.export(to: parent)
        let fm = FileManager.default

        XCTAssertNotNil(result.humanSummaryPath)
        XCTAssertNotNil(result.humanAnnotatedImagePath)
        XCTAssertNil(result.humanReadableError, "best-effort 成功パスではエラーは nil")

        XCTAssertTrue(fm.fileExists(atPath: result.humanSummaryPath!.path))
        XCTAssertTrue(fm.fileExists(atPath: result.humanAnnotatedImagePath!.path))

        let readme = try String(contentsOf: result.readmePath, encoding: .utf8)
        XCTAssertTrue(readme.contains("For design reviewers (optional)"))
        XCTAssertTrue(readme.contains("human_summary.md"))
        XCTAssertTrue(readme.contains("human_annotated.png"))

        // 既存 LLM 向けファイルも引き続き存在する。
        XCTAssertTrue(fm.fileExists(atPath: result.annotatedImagePath.path))
        XCTAssertTrue(fm.fileExists(atPath: result.markdownPath.path))
        XCTAssertTrue(fm.fileExists(atPath: result.annotationsJsonPath.path))
    }

    // MARK: - Template × includeHumanReadable orthogonality (2×2 smoke)

    @MainActor
    func testCodingAgentPatchTemplateOffStillProducesLLMOnly() async throws {
        let parent = try tempDir()
        let vm = try makeProject(parent: parent, includeHumanReadable: false)
        vm.project.exportConfig.template = .codingAgentPatch

        let result = try await vm.export(to: parent)
        XCTAssertNil(result.humanSummaryPath)
        XCTAssertNil(result.humanAnnotatedImagePath)
    }

    @MainActor
    func testCodingAgentPatchTemplateOnProducesHumanReadable() async throws {
        let parent = try tempDir()
        let vm = try makeProject(parent: parent, includeHumanReadable: true)
        vm.project.exportConfig.template = .codingAgentPatch

        let result = try await vm.export(to: parent)
        XCTAssertNotNil(result.humanSummaryPath)
        XCTAssertNotNil(result.humanAnnotatedImagePath)
    }

    @MainActor
    func testPixelDiffTemplateOffStillProducesLLMOnly() async throws {
        // pixelDiff は beforeAfter モードの画像が必要なため、画像ペアを用意する。
        let parent = try tempDir()
        let before = parent.appendingPathComponent("before.png")
        let after = parent.appendingPathComponent("after.png")
        try makePNG(at: before)
        try makePNG(at: after)

        let vm = ProjectViewModel()
        vm.newProject(mode: .beforeAfter)
        vm.project.title = "PixelDiff Off"
        vm.project.goal = "Before/After 検証"
        vm.project.images = [
            ImageAsset(id: "before", role: .before, path: before.path,
                       width: 40, height: 30, scale: 1, alignmentOffset: nil),
            ImageAsset(id: "after", role: .after, path: after.path,
                       width: 40, height: 30, scale: 1, alignmentOffset: nil)
        ]
        vm.project.exportConfig.template = .pixelDiff
        vm.project.exportConfig.includeHumanReadable = false

        let result = try await vm.export(to: parent)
        XCTAssertNil(result.humanSummaryPath)
        XCTAssertNil(result.humanAnnotatedImagePath)
    }

    @MainActor
    func testPixelDiffTemplateOnProducesHumanReadable() async throws {
        let parent = try tempDir()
        let before = parent.appendingPathComponent("before.png")
        let after = parent.appendingPathComponent("after.png")
        try makePNG(at: before)
        try makePNG(at: after)

        let vm = ProjectViewModel()
        vm.newProject(mode: .beforeAfter)
        vm.project.title = "PixelDiff On"
        vm.project.goal = "Before/After の人間向け版"
        vm.project.images = [
            ImageAsset(id: "before", role: .before, path: before.path,
                       width: 40, height: 30, scale: 1, alignmentOffset: nil),
            ImageAsset(id: "after", role: .after, path: after.path,
                       width: 40, height: 30, scale: 1, alignmentOffset: nil)
        ]
        vm.project.exportConfig.template = .pixelDiff
        vm.project.exportConfig.includeHumanReadable = true

        let result = try await vm.export(to: parent)
        XCTAssertNotNil(result.humanSummaryPath)
        XCTAssertNotNil(result.humanAnnotatedImagePath)
    }
}

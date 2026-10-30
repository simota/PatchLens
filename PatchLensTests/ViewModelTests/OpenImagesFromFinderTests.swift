import XCTest
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
@testable import PatchLens

/// Finder の「このアプリケーションで開く」で渡された画像から新規プロジェクトを作る経路。
/// 枚数でモードが決まり、ファイル名順に並べて取り込む。
final class OpenImagesFromFinderTests: XCTestCase {

    private func makeFixturePNG(named name: String, width: Int = 40, height: Int = 30) throws -> URL {
        let cs = CGColorSpace(name: CGColorSpace.sRGB)!
        let ctx = CGContext(
            data: nil, width: width, height: height,
            bitsPerComponent: 8, bytesPerRow: 0, space: cs,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        ctx.setFillColor(CGColor(red: 0, green: 0, blue: 1, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("finder-open-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent(name)
        let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(dest, ctx.makeImage()!, nil)
        guard CGImageDestinationFinalize(dest) else { throw NSError(domain: "fixture", code: 1) }
        return url
    }

    @MainActor
    func testOneImage_StartsSingleProject() async throws {
        let url = try makeFixturePNG(named: "screen.png")
        let vm = ProjectViewModel()
        vm.newProject(mode: .variants)

        try await vm.newProject(fromImagesAt: [url])

        XCTAssertEqual(vm.project.mode, .single)
        XCTAssertEqual(vm.project.images.map(\.role), [.source])
        XCTAssertEqual(vm.project.images.first?.path, url.path)
        XCTAssertNil(vm.currentFileURL, "Finder から始めた画像プロジェクトは保存先を持たない")
    }

    @MainActor
    func testTwoImages_StartBeforeAfterInFilenameOrder() async throws {
        let before = try makeFixturePNG(named: "01-before.png")
        let after = try makeFixturePNG(named: "02-after.png")
        let vm = ProjectViewModel()

        // Finder は選択順を保証しないため、逆順で渡してもファイル名順になること。
        try await vm.newProject(fromImagesAt: [after, before])

        XCTAssertEqual(vm.project.mode, .beforeAfter)
        XCTAssertEqual(vm.project.images.first { $0.role == .before }?.path, before.path)
        XCTAssertEqual(vm.project.images.first { $0.role == .after }?.path, after.path)
    }

    @MainActor
    func testThreeImages_StartVariantsInFilenameOrder() async throws {
        let urls = try ["c.png", "a.png", "b.png"].map { try makeFixturePNG(named: $0) }
        let vm = ProjectViewModel()

        try await vm.newProject(fromImagesAt: urls)

        XCTAssertEqual(vm.project.mode, .variants)
        XCTAssertEqual(vm.project.images.map { URL(fileURLWithPath: $0.path).lastPathComponent },
                       ["a.png", "b.png", "c.png"])
        XCTAssertEqual(vm.project.images.compactMap { $0.variant?.key }, ["v1", "v2", "v3"])
    }

    /// 読めない画像が混ざっていたら、開いていたプロジェクトを置き換えない（openProject と同じ順序）。
    /// 以前は新規プロジェクトへ切り替えてから読み込んだため、空や片方だけのプロジェクトが残った。
    @MainActor
    func testUnreadableImage_KeepsCurrentProject() async throws {
        let good = try makeFixturePNG(named: "01-before.png")
        let bad = good.deletingLastPathComponent().appendingPathComponent("02-after.png")
        try Data("not an image".utf8).write(to: bad)
        let vm = ProjectViewModel()
        vm.newProject(mode: .variants)
        vm.project.title = "Work in progress"

        do {
            try await vm.newProject(fromImagesAt: [good, bad])
            XCTFail("読めない画像があれば throw する")
        } catch {}

        XCTAssertEqual(vm.project.mode, .variants)
        XCTAssertEqual(vm.project.title, "Work in progress")
        XCTAssertTrue(vm.project.images.isEmpty)
    }

    @MainActor
    func testUnreadableThirdImage_DoesNotLeavePartialVariants() async throws {
        let urls = try ["a.png", "b.png"].map { try makeFixturePNG(named: $0) }
        let bad = urls[0].deletingLastPathComponent().appendingPathComponent("c.png")
        try Data().write(to: bad)
        let vm = ProjectViewModel()
        vm.newProject(mode: .single)

        do {
            try await vm.newProject(fromImagesAt: urls + [bad])
            XCTFail("読めない画像があれば throw する")
        } catch {}

        XCTAssertEqual(vm.project.mode, .single)
        XCTAssertTrue(vm.project.images.isEmpty, "読めた分だけの variants プロジェクトを作らない")
    }
}

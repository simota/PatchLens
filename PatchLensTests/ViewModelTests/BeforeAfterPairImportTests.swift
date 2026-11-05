import XCTest
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
@testable import PatchLens

/// エディタで before / after の 2 枚を同時に開く経路（Open Image・ドロップ）の原子性。
@MainActor
final class BeforeAfterPairImportTests: XCTestCase {

    private func makePNG(named name: String, gray: CGFloat) throws -> URL {
        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!
        let context = CGContext(data: nil, width: 40, height: 30, bitsPerComponent: 8, bytesPerRow: 0,
                                space: colorSpace, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.setFillColor(CGColor(red: gray, green: gray, blue: gray, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 40, height: 30))
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("pair-import-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent(name)
        let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(destination, context.makeImage()!, nil)
        guard CGImageDestinationFinalize(destination) else { throw NSError(domain: "fixture", code: 1) }
        return url
    }

    func testPairImportReplacesBothSlots() async throws {
        let before = try makePNG(named: "before.png", gray: 0.2)
        let after = try makePNG(named: "after.png", gray: 0.8)
        let vm = ProjectViewModel(project: .empty(mode: .beforeAfter))

        try await vm.importBeforeAfterPair(before: before, after: after)

        XCTAssertEqual(vm.project.mode, .beforeAfter)
        XCTAssertEqual(vm.project.images.first { $0.role == .before }?.path, before.path)
        XCTAssertEqual(vm.project.images.first { $0.role == .after }?.path, after.path)
    }

    /// after が読めなければ before も差し替えない。以前は before だけが新しい画像になり、
    /// 古い after と組み合わさった比較ペアと、破棄された差分候補が残った。
    func testUnreadableAfterLeavesExistingPairAndCandidatesUntouched() async throws {
        let oldBefore = try makePNG(named: "old-before.png", gray: 0.1)
        let oldAfter = try makePNG(named: "old-after.png", gray: 0.9)
        let vm = ProjectViewModel(project: .empty(mode: .beforeAfter))
        try await vm.importBeforeAfterPair(before: oldBefore, after: oldAfter)
        let rect = RectValue(x: 0, y: 0, width: 10, height: 10)
        vm.project.diffGroups = [DiffGroup(id: "D1", status: .candidate, beforeRect: rect, afterRect: rect,
                                           diffPixels: 100, classification: "changed", confidence: 1)]
        let snapshot = vm.project

        let newBefore = try makePNG(named: "new-before.png", gray: 0.3)
        let bad = newBefore.deletingLastPathComponent().appendingPathComponent("broken.png")
        try Data("not an image".utf8).write(to: bad)

        do {
            try await vm.importBeforeAfterPair(before: newBefore, after: bad)
            XCTFail("読めない after があれば throw する")
        } catch {}

        XCTAssertEqual(vm.project, snapshot, "失敗時は画像・差分候補を含めドキュメントを変更しない")
    }

    func testSingleProjectWithWorkIsNotConvertedByPairImport() async throws {
        let source = try makePNG(named: "source.png", gray: 0.5)
        let vm = ProjectViewModel(project: .empty(mode: .single))
        try await vm.loadImage(at: source)
        vm.project.annotations = [Annotation(
            id: "A1", type: .layout, mode: .single, targetRect: RectValue(x: 0, y: 0, width: 5, height: 5),
            beforeRect: nil, afterRect: nil, callout: nil, instruction: "Keep", before: nil, after: nil,
            priority: .medium, classification: nil, doNotChange: false, tags: [], status: .confirmed
        )]
        let snapshot = vm.project

        do {
            try await vm.importBeforeAfterPair(before: try makePNG(named: "b.png", gray: 0.1),
                                               after: try makePNG(named: "a.png", gray: 0.9))
            XCTFail("注釈のある single は before/after へ変換しない")
        } catch {}

        XCTAssertEqual(vm.project, snapshot)
    }
}

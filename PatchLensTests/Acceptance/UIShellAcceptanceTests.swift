import XCTest
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
@testable import PatchLens

/// UI シェルの不変受け入れテスト。
/// メニュー/パネル/ドラッグ&ドロップ等の UI シェルが呼ぶ「コマンド層」を固定する。
/// UI シェル自体（NSOpenPanel/fileImporter 等）は build + 非回帰 + critic で担保し、
/// ロジックはここで pin する。ループ中 sha256 固定。production 実装側を変更して green に。
final class UIShellAcceptanceTests: XCTestCase {

    private func makeFixturePNG(width: Int, height: Int) throws -> URL {
        let cs = CGColorSpace(name: CGColorSpace.sRGB)!
        let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                            bytesPerRow: 0, space: cs,
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.setFillColor(CGColor(red: 0.3, green: 0.5, blue: 0.7, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("uishell-\(UUID().uuidString).png")
        let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(dest, ctx.makeImage()!, nil)
        guard CGImageDestinationFinalize(dest) else { throw NSError(domain: "fx", code: 1) }
        return url
    }

    private func tempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("uishell-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    // RAC1: New Project（File > New が呼ぶ）
    @MainActor
    func testRAC1_NewProjectResetsState() throws {
        let vm = ProjectViewModel()
        _ = vm.addRectangleAnnotation(from: .zero, to: CGPoint(x: 30, y: 30), mapper: CoordinateMapper())
        XCTAssertEqual(vm.project.annotations.count, 1)

        vm.newProject(mode: .beforeAfter)

        XCTAssertTrue(vm.project.annotations.isEmpty)
        XCTAssertEqual(vm.project.mode, .beforeAfter)
        XCTAssertNil(vm.selectedAnnotationID)
    }

    // RAC2: Save → Open round-trip（File > Save / Open が呼ぶ）
    @MainActor
    func testRAC2_SaveOpenRoundTrip() throws {
        let vm = ProjectViewModel()
        vm.project.title = "Round Trip"
        _ = vm.addRectangleAnnotation(from: CGPoint(x: 10, y: 10), to: CGPoint(x: 60, y: 50),
                                      mapper: CoordinateMapper())
        vm.updateInstruction("keep me", for: vm.project.annotations[0].id)

        let dir = try tempDir().appendingPathComponent("p.patchlens", isDirectory: true)
        try vm.saveProject(to: dir)

        let vm2 = ProjectViewModel()
        try vm2.openProject(at: dir)

        XCTAssertEqual(vm2.project.title, "Round Trip")
        XCTAssertEqual(vm2.project.annotations.count, 1)
        XCTAssertEqual(vm2.project.annotations.first?.instruction, "keep me")
    }

    // RAC3: Delete Annotation（Delete キー / inspector が呼ぶ）
    @MainActor
    func testRAC3_DeleteAnnotationClearsSelection() throws {
        let vm = ProjectViewModel()
        let a = try XCTUnwrap(vm.addRectangleAnnotation(from: .zero, to: CGPoint(x: 40, y: 40), mapper: CoordinateMapper()))
        XCTAssertEqual(vm.selectedAnnotationID, a.id)

        vm.deleteAnnotation(id: a.id)

        XCTAssertTrue(vm.project.annotations.isEmpty)
        XCTAssertNil(vm.selectedAnnotationID)
    }

    // RAC4: Accept All Diff Groups（Detect Diffs 後の一括採用が呼ぶ）
    @MainActor
    func testRAC4_AcceptAllDiffGroupsConverts() throws {
        let vm = ProjectViewModel(project: .empty(mode: .beforeAfter))
        vm.project.diffGroups = [
            DiffGroup(id: "D1", status: .candidate,
                      beforeRect: RectValue(x: 10, y: 10, width: 50, height: 30),
                      afterRect: RectValue(x: 12, y: 10, width: 60, height: 30),
                      diffPixels: 900, classification: "changed", confidence: 0.7),
            DiffGroup(id: "D2", status: .candidate,
                      beforeRect: RectValue(x: 100, y: 80, width: 40, height: 40),
                      afterRect: RectValue(x: 100, y: 80, width: 40, height: 40),
                      diffPixels: 400, classification: "changed", confidence: 0.5)
        ]

        vm.acceptAllDiffGroups()

        XCTAssertEqual(vm.project.annotations.count, 2)
        XCTAssertTrue(vm.project.annotations.allSatisfy { $0.mode == .beforeAfter })
    }

    // RAC5: Batch Import（複数選択 / ドラッグ&ドロップが呼ぶ）
    @MainActor
    func testRAC5_ImportImagesBatch() async throws {
        let before = try makeFixturePNG(width: 320, height: 240)
        let after = try makeFixturePNG(width: 320, height: 240)
        let vm = ProjectViewModel(project: .empty(mode: .beforeAfter))

        try await vm.importImages(at: [before], as: .before)
        try await vm.importImages(at: [after], as: .after)

        XCTAssertEqual(vm.project.images.count, 2)
        XCTAssertNotNil(vm.image(for: .before))
        XCTAssertNotNil(vm.image(for: .after))
    }
}

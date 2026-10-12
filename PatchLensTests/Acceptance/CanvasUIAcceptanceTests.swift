import XCTest
import SwiftUI
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
@testable import PatchLens

/// マイルストーン3（Canvas UI 配線）の不変受け入れテスト。
/// 描画は「差分スナップショット」で検証する（空 canvas と内容入り canvas のビットマップ差分）。
/// ループ中 sha256 で固定される。production 実装側を変更して green にすること。
final class CanvasUIAcceptanceTests: XCTestCase {

    private let canvasSize = CGSize(width: 600, height: 450)

    // MARK: - fixtures

    private func makeFixturePNG(width: Int, height: Int) throws -> URL {
        let cs = CGColorSpace(name: CGColorSpace.sRGB)!
        let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                            bytesPerRow: 0, space: cs,
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        // 斜めグラデ風に塗ってレイヤ描画差分を出しやすくする
        for y in 0..<height {
            for x in 0..<width {
                ctx.setFillColor(CGColor(red: CGFloat(x) / CGFloat(width),
                                         green: CGFloat(y) / CGFloat(height),
                                         blue: 0.6, alpha: 1))
                ctx.fill(CGRect(x: x, y: y, width: 1, height: 1))
            }
        }
        let image = ctx.makeImage()!
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("canvas-fixture-\(UUID().uuidString).png")
        let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(dest, image, nil)
        guard CGImageDestinationFinalize(dest) else { throw NSError(domain: "fixture", code: 1) }
        return url
    }

    private func tempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("canvas-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    // MARK: - snapshot helpers

    @MainActor
    private func renderCanvas(_ viewModel: ProjectViewModel) throws -> [UInt8] {
        let view = AnnotatedCanvasView(viewModel: viewModel)
            .frame(width: canvasSize.width, height: canvasSize.height)
        let renderer = ImageRenderer(content: view)
        renderer.scale = 1
        guard let cg = renderer.cgImage else { throw NSError(domain: "render", code: 1) }
        return rgba(from: cg, width: Int(canvasSize.width), height: Int(canvasSize.height))
    }

    private func rgba(from image: CGImage, width: Int, height: Int) -> [UInt8] {
        let bytesPerRow = width * 4
        var buf = [UInt8](repeating: 0, count: height * bytesPerRow)
        let cs = CGColorSpace(name: CGColorSpace.sRGB)!
        let ctx = buf.withUnsafeMutableBytes {
            CGContext(data: $0.baseAddress, width: width, height: height, bitsPerComponent: 8,
                      bytesPerRow: bytesPerRow, space: cs,
                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        }
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return buf
    }

    /// 2 ビットマップで明確に異なるピクセル数（各色チャンネル差の合計が閾値超）。
    private func differingPixels(_ a: [UInt8], _ b: [UInt8]) -> Int {
        guard a.count == b.count else { return Int.max }
        var count = 0
        var i = 0
        while i < a.count {
            let d = abs(Int(a[i]) - Int(b[i])) + abs(Int(a[i+1]) - Int(b[i+1])) + abs(Int(a[i+2]) - Int(b[i+2]))
            if d > 24 { count += 1 }
            i += 4
        }
        return count
    }

    private func sampleAnnotation(_ id: String, rect: RectValue) -> Annotation {
        Annotation(id: id, type: .layout, mode: .single, targetRect: rect,
                   beforeRect: nil, afterRect: nil, callout: nil,
                   instruction: "Annotation \(id)", before: nil, after: nil,
                   priority: .high, classification: nil, doNotChange: false,
                   tags: [], status: .confirmed)
    }

    // MARK: - AC15

    @MainActor
    func testAC15_DragCreatesNormalizedAnnotation() throws {
        let vm = ProjectViewModel()
        let mapper = CoordinateMapper(viewOrigin: .zero, zoom: 1, imageScale: 1)
        // 始点 > 終点（右下→左上ドラッグ）でも正の矩形になること
        let a = try XCTUnwrap(vm.addRectangleAnnotation(from: CGPoint(x: 150, y: 120), to: CGPoint(x: 50, y: 40), mapper: mapper))

        XCTAssertEqual(vm.project.annotations.count, 1)
        XCTAssertEqual(a.status, .candidate)
        XCTAssertEqual(a.targetRect, RectValue(x: 50, y: 40, width: 100, height: 80))
        XCTAssertEqual(vm.selectedAnnotationID, a.id)
    }

    // MARK: - AC16

    @MainActor
    func testAC16_HitTestSelectsAnnotation() throws {
        let vm = ProjectViewModel()
        let mapper = CoordinateMapper(viewOrigin: .zero, zoom: 1, imageScale: 1)
        let a = try XCTUnwrap(vm.addRectangleAnnotation(from: CGPoint(x: 100, y: 100), to: CGPoint(x: 200, y: 160), mapper: mapper))

        XCTAssertEqual(vm.annotationID(atViewPoint: CGPoint(x: 150, y: 130), mapper: mapper), a.id)
        XCTAssertNil(vm.annotationID(atViewPoint: CGPoint(x: 10, y: 10), mapper: mapper))
    }

    // MARK: - AC17

    @MainActor
    func testAC17_InspectorEditUpdatesAnnotation() throws {
        let vm = ProjectViewModel()
        let mapper = CoordinateMapper()
        let a = try XCTUnwrap(vm.addRectangleAnnotation(from: .zero, to: CGPoint(x: 50, y: 50), mapper: mapper))

        vm.updateAnnotation(id: a.id, type: .spacing, priority: .low)

        let updated = vm.project.annotations.first { $0.id == a.id }
        XCTAssertEqual(updated?.type, .spacing)
        XCTAssertEqual(updated?.priority, .low)
    }

    // MARK: - AC18

    @MainActor
    func testAC18_ExportCommandWritesPackage() async throws {
        let url = try makeFixturePNG(width: 800, height: 600)
        let vm = ProjectViewModel()
        try await vm.loadImage(at: url)
        _ = vm.addRectangleAnnotation(from: CGPoint(x: 10, y: 10), to: CGPoint(x: 80, y: 60),
                                      mapper: CoordinateMapper())
        vm.updateInstruction("Move down.", for: vm.project.annotations[0].id)

        let outDir = try tempDir()
        let result = try await vm.export(to: outDir)

        let fm = FileManager.default
        XCTAssertTrue(fm.fileExists(atPath: result.annotatedImagePath.path))
        XCTAssertTrue(fm.fileExists(atPath: result.markdownPath.path))
        XCTAssertTrue(fm.fileExists(atPath: result.annotationsJsonPath.path))
    }

    // MARK: - AC19（ImageLayer 配線：画像なし vs 画像あり）

    @MainActor
    func testAC19_ImageLayerRendersLoadedImage() async throws {
        let empty = try renderCanvas(ProjectViewModel())

        let url = try makeFixturePNG(width: 800, height: 600)
        let vm = ProjectViewModel()
        try await vm.loadImage(at: url)
        let withImage = try renderCanvas(vm)

        let diff = differingPixels(empty, withImage)
        XCTAssertGreaterThan(diff, 1000, "image-loaded canvas must differ from empty canvas (ImageLayer not wired)")
    }

    // MARK: - AC20（AnnotationLayer 配線：画像のみ vs 画像+確定注釈）

    @MainActor
    func testAC20_AnnotationLayerRendersAnnotation() async throws {
        let url = try makeFixturePNG(width: 800, height: 600)

        let vmImage = ProjectViewModel()
        try await vmImage.loadImage(at: url)
        let imageOnly = try renderCanvas(vmImage)

        let vmAnnotated = ProjectViewModel()
        try await vmAnnotated.loadImage(at: url)
        vmAnnotated.project.annotations = [
            sampleAnnotation("A1", rect: RectValue(x: 200, y: 150, width: 360, height: 240))
        ]
        let annotated = try renderCanvas(vmAnnotated)

        let diff = differingPixels(imageOnly, annotated)
        XCTAssertGreaterThan(diff, 100, "annotated canvas must differ from image-only canvas (AnnotationLayer not wired)")
    }
}

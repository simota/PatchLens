import XCTest
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
@testable import PatchLens

/// exportPackage の source-images/ コピーが Redaction（ブラーマスク）を焼き込むことの回帰テスト。
/// 原本の素通しコピー（copyItem）に戻ると、annotated.png ではマスクされている PII が
/// 同じパッケージ内の source-images/ から漏れる（docs/spec/09 §Redaction）。
final class SourceImageRedactionTests: XCTestCase {

    private func tempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("patchlens-source-image-redaction")
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    /// 左半分が赤・右半分が青の 2 トーン PNG を書き出す（ブラーで境界が混色する）。
    private func makeTwoTonePNG(at url: URL, width: Int, height: Int) throws {
        let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                            bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: width / 2, height: height))
        ctx.setFillColor(CGColor(red: 0, green: 0, blue: 1, alpha: 1))
        ctx.fill(CGRect(x: width / 2, y: 0, width: width - width / 2, height: height))
        let image = ctx.makeImage()!
        let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(dest, image, nil)
        XCTAssertTrue(CGImageDestinationFinalize(dest))
    }

    private func makeProject(sourceURL: URL, redactions: [Redaction]) -> ProjectDocument {
        var project = ProjectDocument.empty()
        project.title = "Redaction leak guard"
        project.images = [
            ImageAsset(id: "src", role: .source, path: sourceURL.path, width: 200, height: 120, scale: 1,
                       alignmentOffset: nil, variant: nil)
        ]
        project.annotations = [
            Annotation(id: "A1", type: .layout, mode: .single,
                       targetRect: RectValue(x: 10, y: 10, width: 40, height: 20),
                       beforeRect: nil, afterRect: nil, callout: nil,
                       instruction: "Align header.", before: nil, after: nil,
                       priority: .high, classification: nil, doNotChange: false,
                       tags: [], status: .confirmed)
        ]
        project.redactions = redactions
        return project
    }

    /// 画像の (x, y) ピクセルを RGBA で読み出す（Image Coordinate: 原点=左上）。
    private func pixel(of image: CGImage, x: Int, y: Int) -> [UInt8] {
        var data = [UInt8](repeating: 0, count: 4)
        let ctx = CGContext(data: &data, width: 1, height: 1, bitsPerComponent: 8,
                            bytesPerRow: 4, space: CGColorSpaceCreateDeviceRGB(),
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        // 1x1 コンテキストへ対象ピクセルが原点に来るよう平行移動して描画する。
        // CGContext は左下原点のため y を反転する。
        ctx.draw(image, in: CGRect(x: -CGFloat(x), y: CGFloat(y) - CGFloat(image.height - 1),
                                   width: CGFloat(image.width), height: CGFloat(image.height)))
        return data
    }

    private func loadImage(at url: URL) throws -> CGImage {
        let source = try XCTUnwrap(CGImageSourceCreateWithURL(url as CFURL, nil))
        return try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))
    }

    func testSourceImageCopyBurnsInRedaction() async throws {
        let dir = try tempDir()
        let sourceURL = dir.appendingPathComponent("source.png")
        try makeTwoTonePNG(at: sourceURL, width: 200, height: 120)

        // 赤/青境界（x=100）を跨ぐブラーマスク。
        let redaction = Redaction(id: "M1", rect: RectValue(x: 80, y: 40, width: 40, height: 40),
                                  style: .blur, radius: 10)
        let project = makeProject(sourceURL: sourceURL, redactions: [redaction])
        XCTAssertTrue(ExportConfig.default.includeSourceImages,
                      "前提: includeSourceImages はデフォルト有効")

        let outDir = dir.appendingPathComponent("out")
        let result = try await ExportRenderer().exportPackage(project: project, config: .default, to: outDir)

        let copyURL = outDir.appendingPathComponent("source-images/source.png")
        XCTAssertTrue(FileManager.default.fileExists(atPath: copyURL.path))
        XCTAssertEqual(result.sourceImageCopies, [copyURL])

        // マスク領域中央（境界ピクセル）はブラーで赤/青が混色し、原本と一致しない。
        let original = try loadImage(at: sourceURL)
        let copied = try loadImage(at: copyURL)
        XCTAssertEqual(copied.width, original.width)
        XCTAssertEqual(copied.height, original.height)
        let manifest = try XCTUnwrap(JSONSerialization.jsonObject(
            with: Data(contentsOf: result.manifestPath)) as? [String: Any])
        let mappings = try XCTUnwrap(manifest["sourceImages"] as? [[String: Any]])
        XCTAssertEqual(mappings.count, 1)
        let mapping = try XCTUnwrap(mappings.first)
        XCTAssertEqual(mapping["imageRef"] as? [String: String], ["kind": "role", "value": "source"])
        XCTAssertEqual(mapping["file"] as? String, "source-images/source.png")
        XCTAssertEqual(mapping["width"] as? Int, copied.width)
        XCTAssertEqual(mapping["height"] as? Int, copied.height)
        let originalPixel = pixel(of: original, x: 99, y: 60)
        let copiedPixel = pixel(of: copied, x: 99, y: 60)
        XCTAssertNotEqual(copiedPixel, originalPixel,
                          "source-images コピーは Redaction 焼き込み済みでなければならない（素通しコピー禁止）")

        // マスク領域外は原本と同一ピクセルのまま。
        XCTAssertEqual(pixel(of: copied, x: 10, y: 10), pixel(of: original, x: 10, y: 10))
    }

    func testSourceImageCopyWithoutRedactionsIsByteIdentical() async throws {
        let dir = try tempDir()
        let sourceURL = dir.appendingPathComponent("source.png")
        try makeTwoTonePNG(at: sourceURL, width: 200, height: 120)
        let project = makeProject(sourceURL: sourceURL, redactions: [])

        let outDir = dir.appendingPathComponent("out")
        _ = try await ExportRenderer().exportPackage(project: project, config: .default, to: outDir)

        let copyURL = outDir.appendingPathComponent("source-images/source.png")
        XCTAssertEqual(try Data(contentsOf: copyURL), try Data(contentsOf: sourceURL),
                       "Redaction が無いときは従来どおり素通しコピー（byte-identical）")
    }
}

import XCTest
import CoreGraphics
@testable import PatchLens

final class ImageAssetDimensionValidationTests: XCTestCase {
    func testDecodeRejectsNonpositiveAndUnrepresentableDimensions() throws {
        for value in [-1, 0, Int.max - 511, Int.max] {
            for asset in [makeAsset(width: value, height: 16), makeAsset(width: 16, height: value)] {
                let data = try JSONEncoder().encode(asset)
                XCTAssertThrowsError(try JSONDecoder().decode(ImageAsset.self, from: data))
            }
        }
    }

    /// schema（`minimum: 1`）が拒否する scale を読み込まない。読み込むと manifest.json に
    /// `image.scale: 0` が出て、論理座標へ割り戻すエージェントがゼロ除算する。
    func testDecodeRejectsScaleBelowOne() throws {
        for scale in [0.0, -2.0, 0.5] {
            var asset = makeAsset(width: 1440, height: 900)
            asset.scale = scale
            let data = try JSONEncoder().encode(asset)
            XCTAssertThrowsError(try JSONDecoder().decode(ImageAsset.self, from: data), "scale=\(scale)")
        }
        for scale in [1.0, 2.0, 3.0] {
            var asset = makeAsset(width: 1440, height: 900)
            asset.scale = scale
            let decoded = try JSONDecoder().decode(ImageAsset.self, from: JSONEncoder().encode(asset))
            XCTAssertEqual(decoded.scale, scale)
        }
    }

    func testProjectDecodeRejectsInvalidSourceAndVerifyDimensions() throws {
        let asset = makeAsset(width: Int.max, height: 16)
        for isVerifyImage in [false, true] {
            var project = ProjectDocument.empty()
            if isVerifyImage {
                project.verifyImageRef = asset
            } else {
                project.images = [asset]
            }
            let data = try JSONEncoder().encode(project)
            XCTAssertThrowsError(try JSONDecoder().decode(ProjectDocument.self, from: data))
        }
    }

    func testLegacyImageWithoutOptionalFieldsStillDecodes() throws {
        let data = Data(#"{"id":"source","role":"source","path":"images/missing.png","width":1440,"height":900,"scale":2}"#.utf8)

        let asset = try JSONDecoder().decode(ImageAsset.self, from: data)

        XCTAssertEqual(asset.width, 1440)
        XCTAssertEqual(asset.height, 900)
        XCTAssertNil(asset.alignmentOffset)
        XCTAssertNil(asset.variant)
    }

    func testImageMetadataRoundTripPreservesOptionalFields() throws {
        var asset = makeAsset(width: 1440, height: 900)
        asset.scale = 2
        asset.alignmentOffset = PointValue(x: -12.25, y: 4.5)
        asset.variant = VariantRef(key: "web", label: "Web")

        let decoded = try JSONDecoder().decode(ImageAsset.self, from: JSONEncoder().encode(asset))

        XCTAssertEqual(decoded, asset)
    }

    func testRepresentableUpperBoundaryStillDecodes() throws {
        // この次の整数は Double で 2^63 へ丸まり、Int に戻せない。
        let asset = makeAsset(width: Int.max - 512, height: 1)

        let decoded = try JSONDecoder().decode(ImageAsset.self, from: JSONEncoder().encode(asset))

        XCTAssertEqual(decoded.width, asset.width)
        XCTAssertNotNil(Int(exactly: CGFloat(decoded.width)))
    }

    func testMissingImageMetadataRemainsSafeForAllTextExportDimensions() throws {
        // 2^63 未満で最大の Double 整数。画像ファイル不在でも各出力の Int 変換が成功する。
        let dimension = Int.max - 1023
        var project = ProjectDocument.empty()
        project.images = [makeAsset(width: dimension, height: 1)]
        let decoded = try JSONDecoder().decode(ProjectDocument.self, from: JSONEncoder().encode(project))

        let markdown = try ExportRenderer().renderMarkdown(project: decoded)
        XCTAssertTrue(markdown.contains("Canvas: \(dimension) x 1 (image pixels, origin top-left)"))

        let json = try JSONSerialization.jsonObject(with: ExportRenderer().renderJSON(project: decoded)) as? [String: Any]
        XCTAssertEqual(json?["imageWidth"] as? Int, dimension)
        XCTAssertEqual(json?["imageHeight"] as? Int, 1)

        let imageSize = CGSize(width: try XCTUnwrap(decoded.images.first).width, height: 1)
        let manifestData = try ManifestRenderer().render(
            project: decoded, imageSize: imageSize, scale: 1,
            hasConformance: false, hasSourceImages: false,
            hasHumanSummary: false, hasHumanAnnotatedImage: false)
        let manifest = try JSONSerialization.jsonObject(with: manifestData) as? [String: Any]
        let image = try XCTUnwrap(manifest?["image"] as? [String: Any])
        XCTAssertEqual(image["width"] as? Int, dimension)
        XCTAssertEqual(image["height"] as? Int, 1)
    }

    private func makeAsset(width: Int, height: Int) -> ImageAsset {
        ImageAsset(id: "source", role: .source,
                   path: FileManager.default.temporaryDirectory.appendingPathComponent("missing-\(UUID().uuidString).png").path,
                   width: width, height: height, scale: 1, alignmentOffset: nil)
    }
}

import XCTest
@testable import PatchLens

/// variants モード（docs/spec/16）のモデル Codable 往復と後方互換のテスト。
final class VariantCodableTests: XCTestCase {

    // MARK: - Annotation (variantRects / variantInstructions)

    func testAnnotationVariantRectsRoundTrip() throws {
        let annotation = Annotation(
            id: "A1",
            type: .layout,
            mode: .variants,
            targetRect: nil,
            beforeRect: nil,
            afterRect: nil,
            callout: nil,
            instruction: "Make the primary CTA full-width and align it to the form content.",
            before: nil,
            after: nil,
            priority: .high,
            classification: nil,
            doNotChange: false,
            tags: ["cta"],
            status: .confirmed,
            variantRects: [
                VariantRect(variantKey: "web", rect: RectValue(x: 640, y: 120, width: 420, height: 56), callout: nil),
                VariantRect(variantKey: "app", rect: RectValue(x: 32, y: 880, width: 1106, height: 96), callout: nil)
            ],
            variantInstructions: [
                VariantInstruction(variantKey: "web", instruction: "Full-width within the 720px form column."),
                VariantInstruction(variantKey: "app", instruction: "Full-bleed with 16px side margins.")
            ]
        )

        let data = try JSONEncoder().encode(annotation)
        let decoded = try JSONDecoder().decode(Annotation.self, from: data)

        XCTAssertEqual(annotation, decoded)
        XCTAssertEqual(decoded.variantRects?.count, 2)
        XCTAssertEqual(decoded.variantRects?.first?.variantKey, "web")
        XCTAssertEqual(decoded.variantInstructions?.last?.variantKey, "app")
    }

    /// 空白だけの版別指示は読み込み時に除く。全件空白なら nil（エディタで空にした場合と同じ）。
    /// 残すと共通 instruction を空文で上書きし、annotations.json に空の指示を書き出す。
    func testBlankVariantInstructionsAreDroppedOnDecode() throws {
        func decode(_ instructions: String) throws -> Annotation {
            let json = """
            {
              "id": "A1", "type": "layout", "mode": "variants", "instruction": "Shared",
              "priority": "high", "doNotChange": false, "tags": [], "status": "confirmed",
              "variantRects": [
                { "variantKey": "web", "rect": { "x": 0, "y": 0, "width": 10, "height": 10 } },
                { "variantKey": "app", "rect": { "x": 0, "y": 0, "width": 10, "height": 10 } }
              ],
              "variantInstructions": \(instructions)
            }
            """
            return try JSONDecoder().decode(Annotation.self, from: Data(json.utf8))
        }

        let mixed = try decode(#"[{ "variantKey": "web", "instruction": "  \n" }, { "variantKey": "app", "instruction": "App only" }]"#)
        XCTAssertEqual(mixed.variantInstructions, [VariantInstruction(variantKey: "app", instruction: "App only")])

        let allBlank = try decode(#"[{ "variantKey": "web", "instruction": " " }]"#)
        XCTAssertNil(allBlank.variantInstructions)

        let empty = try decode("[]")
        XCTAssertNil(empty.variantInstructions)
    }

    /// variant フィールド欠落の旧注釈 JSON は nil 復元される（後方互換）。
    func testAnnotationWithoutVariantFieldsDecodesNil() throws {
        let json = """
        {
          "id": "A1",
          "type": "layout",
          "mode": "single",
          "targetRect": { "x": 0, "y": 0, "width": 10, "height": 10 },
          "instruction": "x",
          "priority": "high",
          "doNotChange": false,
          "tags": [],
          "status": "confirmed",
          "shape": "rect"
        }
        """.data(using: .utf8)!

        let decoded = try JSONDecoder().decode(Annotation.self, from: json)
        XCTAssertNil(decoded.variantRects)
        XCTAssertNil(decoded.variantInstructions)
    }

    // MARK: - ImageAsset (variant)

    func testImageAssetVariantRoundTrip() throws {
        let asset = ImageAsset(
            id: "web",
            role: .source,
            path: "images/web.png",
            width: 1440,
            height: 900,
            scale: 2,
            alignmentOffset: nil,
            variant: VariantRef(key: "web", label: "Web")
        )

        let data = try JSONEncoder().encode(asset)
        let decoded = try JSONDecoder().decode(ImageAsset.self, from: data)

        XCTAssertEqual(asset, decoded)
        XCTAssertEqual(decoded.variant?.key, "web")
        XCTAssertEqual(decoded.variant?.label, "Web")
    }

    /// variant 欠落の旧画像 JSON は nil 復元される（後方互換）。
    func testImageAssetWithoutVariantDecodesNil() throws {
        let json = """
        { "id": "source", "role": "source", "path": "a.png", "width": 1, "height": 1, "scale": 1 }
        """.data(using: .utf8)!
        let decoded = try JSONDecoder().decode(ImageAsset.self, from: json)
        XCTAssertNil(decoded.variant)
    }

    // MARK: - ZoomInset (variantCropRects)

    func testZoomInsetVariantCropRectsRoundTrip() throws {
        let zoom = ZoomInset(
            id: "Z1",
            annotationId: "A1",
            title: "CTA width",
            beforeCropRect: nil,
            afterCropRect: nil,
            variantCropRects: [
                VariantCropRect(variantKey: "web", cropRect: RectValue(x: 620, y: 100, width: 460, height: 96)),
                VariantCropRect(variantKey: "app", cropRect: RectValue(x: 16, y: 860, width: 1138, height: 136))
            ],
            magnification: 2.0,
            caption: "Full width on both."
        )

        let data = try JSONEncoder().encode(zoom)
        let decoded = try JSONDecoder().decode(ZoomInset.self, from: data)

        XCTAssertEqual(zoom, decoded)
        XCTAssertEqual(decoded.variantCropRects?.count, 2)
    }

    // MARK: - ProjectDocument (variants mode)

    func testProjectDocumentVariantsModeRoundTrip() throws {
        var project = ProjectDocument.empty(mode: .variants)
        project.images = [
            ImageAsset(id: "web", role: .source, path: "images/web.png", width: 1440, height: 900, scale: 2, alignmentOffset: nil, variant: VariantRef(key: "web", label: "Web")),
            ImageAsset(id: "app", role: .source, path: "images/app.png", width: 1170, height: 2532, scale: 3, alignmentOffset: nil, variant: VariantRef(key: "app", label: "App"))
        ]
        project.annotations = [
            Annotation(
                id: "A1", type: .layout, mode: .variants,
                targetRect: nil, beforeRect: nil, afterRect: nil, callout: nil,
                instruction: "Full-width CTA.", before: nil, after: nil,
                priority: .high, classification: nil, doNotChange: false,
                tags: [], status: .confirmed,
                variantRects: [
                    VariantRect(variantKey: "web", rect: RectValue(x: 640, y: 120, width: 420, height: 56), callout: nil),
                    VariantRect(variantKey: "app", rect: RectValue(x: 32, y: 880, width: 1106, height: 96), callout: nil)
                ]
            )
        ]

        let data = try JSONEncoder().encode(project)
        let decoded = try JSONDecoder().decode(ProjectDocument.self, from: data)

        XCTAssertEqual(decoded.mode, .variants)
        XCTAssertEqual(decoded.images.count, 2)
        XCTAssertEqual(decoded.images.first?.variant?.key, "web")
        XCTAssertEqual(decoded.annotations.first?.variantRects?.count, 2)
    }
}

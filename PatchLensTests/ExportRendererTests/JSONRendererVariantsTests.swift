import XCTest
import CoreGraphics
@testable import PatchLens

/// JSONRenderer の variants モード出力テスト（docs/spec/16）。
final class JSONRendererVariantsTests: XCTestCase {

    // MARK: - Helpers

    private func makeVariantsProject(annotations: [Annotation]) -> ProjectDocument {
        var project = ProjectDocument.empty()
        project.mode = .variants
        project.schemaVersion = "1.2.0"
        project.screenName = "Sign up"
        project.goal = "CTA alignment"
        project.images = [
            ImageAsset(id: "web", role: .source, path: "images/web.png",
                       width: 1440, height: 900, scale: 2.0, alignmentOffset: nil,
                       variant: VariantRef(key: "web", label: "Web")),
            ImageAsset(id: "app", role: .source, path: "images/app.png",
                       width: 390, height: 844, scale: 3.0, alignmentOffset: nil,
                       variant: VariantRef(key: "app", label: "App"))
        ]
        project.annotations = annotations
        return project
    }

    private func decode(_ data: Data) throws -> [String: Any] {
        try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    private func annotationsArray(_ json: [String: Any]) throws -> [[String: Any]] {
        try XCTUnwrap(json["annotations"] as? [[String: Any]])
    }

    // MARK: - mode フィールドが "variants" で出力されること

    func testVariants_ModeFieldIsVariants() throws {
        let project = makeVariantsProject(annotations: [])
        let data = try JSONRenderer().render(project: project)
        let json = try decode(data)
        XCTAssertEqual(json["mode"] as? String, "variants",
                       "mode field must be 'variants' in variants mode output; got: \(json["mode"] ?? "nil")")
    }

    // MARK: - variants: キー → ラベル・寸法の対応表

    /// variantRects / Correspondence の variantKey が、instructions.md の版ラベル（Applies to）の
    /// どれを指すかを annotations.json だけで引ける。版ごとの画像寸法も出す。
    func testVariants_PayloadListsPanelsWithLabelAndSize() throws {
        let project = makeVariantsProject(annotations: [])
        let json = try decode(try JSONRenderer().render(project: project))

        let variants = try XCTUnwrap(json["variants"] as? [[String: Any]], "variants mode must list its panels")
        XCTAssertEqual(variants.map { $0["key"] as? String }, ["web", "app"], "パネルの並び順を保つ")
        XCTAssertEqual(variants.map { $0["label"] as? String }, ["Web", "App"])
        XCTAssertEqual(variants.map { $0["imageWidth"] as? Int }, [1440, 390])
        XCTAssertEqual(variants.map { $0["imageHeight"] as? Int }, [900, 844])
    }

    /// single / beforeAfter では variants キー自体を出さない（既存出力の形を変えない）。
    func testNonVariantModesOmitVariantsKey() throws {
        for mode in [ProjectMode.single, .beforeAfter] {
            var project = ProjectDocument.empty()
            project.mode = mode
            let json = try decode(try JSONRenderer().render(project: project))
            XCTAssertNil(json["variants"], "\(mode) must not emit variants")
        }
    }

    // MARK: - variantRects が注釈に出力され���こと

    func testVariants_AnnotationContainsVariantRects() throws {
        let ann = Annotation(
            id: "A1", type: .layout, mode: .variants,
            targetRect: nil, beforeRect: nil, afterRect: nil, callout: nil,
            instruction: "Make CTA full-width.",
            before: nil, after: nil, priority: .high,
            classification: nil, doNotChange: false, tags: [], status: .confirmed,
            variantRects: [
                VariantRect(variantKey: "web", rect: RectValue(x: 640, y: 120, width: 420, height: 56)),
                VariantRect(variantKey: "app", rect: RectValue(x: 32, y: 880, width: 326, height: 56))
            ]
        )
        let project = makeVariantsProject(annotations: [ann])
        let data = try JSONRenderer().render(project: project)
        let json = try decode(data)
        let annotations = try annotationsArray(json)
        let a1 = try XCTUnwrap(annotations.first { $0["id"] as? String == "A1" })

        // variantRects が出力されていること。
        let variantRects = try XCTUnwrap(a1["variantRects"] as? [[String: Any]],
                                         "A1 must have variantRects array in variants mode output")
        XCTAssertEqual(variantRects.count, 2, "A1 must have 2 variantRects")

        // rect フィールドが nil であること（variants モードでは rect は使わない）。
        XCTAssertNil(a1["rect"], "rect must be nil for variants mode annotations; got: \(a1["rect"] ?? "nil")")
    }

    // MARK: - variantInstructions が注釈に出力され��こと

    func testVariants_AnnotationContainsVariantInstructions() throws {
        let ann = Annotation(
            id: "A1", type: .layout, mode: .variants,
            targetRect: nil, beforeRect: nil, afterRect: nil, callout: nil,
            instruction: "Make CTA full-width.",
            before: nil, after: nil, priority: .high,
            classification: nil, doNotChange: false, tags: [], status: .confirmed,
            variantRects: [
                VariantRect(variantKey: "web", rect: RectValue(x: 640, y: 120, width: 420, height: 56))
            ],
            variantInstructions: [
                VariantInstruction(variantKey: "web", instruction: "Full-width within the 720px column.")
            ]
        )
        let project = makeVariantsProject(annotations: [ann])
        let data = try JSONRenderer().render(project: project)
        let json = try decode(data)
        let annotations = try annotationsArray(json)
        let a1 = try XCTUnwrap(annotations.first { $0["id"] as? String == "A1" })

        let variantInstructions = try XCTUnwrap(a1["variantInstructions"] as? [[String: Any]],
                                                "A1 must have variantInstructions in variants mode output")
        XCTAssertEqual(variantInstructions.count, 1)
        let vi = try XCTUnwrap(variantInstructions.first)
        XCTAssertEqual(vi["variantKey"] as? String, "web")
        XCTAssertEqual(vi["instruction"] as? String, "Full-width within the 720px column.")
    }

    // MARK: - single モードでは variantRects が出力されないこと（リグレッション確認）

    func testSingleMode_NoVariantRectsInOutput() throws {
        var project = ProjectDocument.empty()
        project.mode = .single
        project.annotations = [
            Annotation(
                id: "A1", type: .spacing, mode: .single,
                targetRect: RectValue(x: 10, y: 20, width: 100, height: 50),
                beforeRect: nil, afterRect: nil, callout: nil,
                instruction: "Fix spacing.",
                before: nil, after: nil, priority: .medium,
                classification: nil, doNotChange: false, tags: [], status: .confirmed
            )
        ]
        let data = try JSONRenderer().render(project: project)
        let json = try decode(data)
        let annotations = try annotationsArray(json)
        let a1 = try XCTUnwrap(annotations.first)
        XCTAssertNil(a1["variantRects"],
                     "single mode annotations must not have variantRects; got: \(a1["variantRects"] ?? "nil")")
        // rect は単一モードでは出力されること。
        XCTAssertNotNil(a1["rect"],
                        "single mode annotation must have rect field; got: \(a1["rect"] ?? "nil")")
    }
}

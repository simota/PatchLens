import XCTest
import CoreGraphics
@testable import PatchLens

/// F2 — manifest.json（機械可読の消費契約）の回帰テスト（docs/spec/09）。
final class ManifestRendererTests: XCTestCase {

    private func decode(_ data: Data) throws -> [String: Any] {
        try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    private func annotation(_ id: String, rect: RectValue?, status: AnnotationStatus = .confirmed) -> Annotation {
        Annotation(
            id: id, type: .layout, mode: .single,
            targetRect: rect, beforeRect: nil, afterRect: nil, callout: nil,
            instruction: "", before: nil, after: nil,
            priority: .medium, classification: nil,
            doNotChange: false, tags: [], status: status
        )
    }

    // MARK: - 基本構造: 座標系 / image / readOrder / sourceOfTruth

    func testManifestCoreContract() throws {
        var project = ProjectDocument.empty(mode: .single)
        project.annotations = [annotation("A1", rect: RectValue(x: 10, y: 20, width: 30, height: 40))]

        let data = try ManifestRenderer().render(
            project: project, imageSize: CGSize(width: 1440, height: 900), scale: 2,
            hasConformance: false, hasSourceImages: false, hasHumanSummary: false, hasHumanAnnotatedImage: false)
        let json = try decode(data)

        XCTAssertEqual(json["mode"] as? String, "single")
        XCTAssertEqual(json["generator"] as? String, "PatchLens")
        let coord = try XCTUnwrap(json["coordinateSystem"] as? [String: Any])
        XCTAssertEqual(coord["origin"] as? String, "top-left")
        XCTAssertEqual(coord["unit"] as? String, "image-pixel")
        let image = try XCTUnwrap(json["image"] as? [String: Any])
        XCTAssertEqual(image["width"] as? Int, 1440)
        XCTAssertEqual(image["height"] as? Int, 900)
        XCTAssertEqual(image["scale"] as? Double, 2)

        let readOrder = try XCTUnwrap(json["readOrder"] as? [String])
        XCTAssertEqual(readOrder.first, "manifest.json", "エージェントは manifest を最初に読む")
        XCTAssertEqual(readOrder, ["manifest.json", "instructions.md", "annotated.png", "annotations.json"])

        let sot = try XCTUnwrap(json["sourceOfTruth"] as? [String: Any])
        XCTAssertEqual(sot["geometry"] as? String, "annotations.json")
        XCTAssertEqual(sot["intent"] as? String, "instructions.md")
        XCTAssertNil(json["sourceImages"], "旧呼び出しは対応表を出さず、既存契約を維持する")
    }

    func testSourceImageMappingsPreserveExactReferenceAndFinalFilename() throws {
        let mapping = ManifestRenderer.ManifestSourceImage(
            imageRef: ImageRef(kind: .variant, value: "日本語/Web"),
            file: "source-images/variant-日本語-Web-2.png", width: 800, height: 600)
        let data = try ManifestRenderer().render(
            project: .empty(mode: .variants), imageSize: CGSize(width: 800, height: 600), scale: 1,
            hasConformance: false, hasSourceImages: true, hasHumanSummary: false,
            hasHumanAnnotatedImage: false, sourceImages: [mapping])
        let json = try decode(data)
        XCTAssertEqual(json["schemaVersion"] as? String, "1.0.0", "任意フィールド追加で旧読取側を拒否させない")
        let mappings = try XCTUnwrap(json["sourceImages"] as? [[String: Any]])
        let value = try XCTUnwrap(mappings.first)
        XCTAssertEqual(Set(value.keys), ["imageRef", "file", "width", "height"], "元のローカルパスを出力しない")
        XCTAssertEqual(value["imageRef"] as? [String: String], ["kind": "variant", "value": "日本語/Web"])
        XCTAssertEqual(value["file"] as? String, "source-images/variant-日本語-Web-2.png")
        XCTAssertEqual(value["width"] as? Int, 800)
        XCTAssertEqual(value["height"] as? Int, 600)
    }

    func testExplicitEmptySourceImageMappingsAreNotOmitted() throws {
        let data = try ManifestRenderer().render(
            project: .empty(), imageSize: CGSize(width: 100, height: 100), scale: 1,
            hasConformance: false, hasSourceImages: false, hasHumanSummary: false,
            hasHumanAnnotatedImage: false, sourceImages: [])
        let json = try decode(data)
        let mappings = try XCTUnwrap(json["sourceImages"] as? [Any])
        XCTAssertTrue(mappings.isEmpty, "対応表が存在する場合は受領側でファイル名を推測しない")
    }

    // MARK: - 確定注釈のみが ID→rect マップに載る（annotations.json と同じ規則）

    func testOnlyConfirmedAnnotationsInMap() throws {
        var project = ProjectDocument.empty(mode: .single)
        project.annotations = [
            annotation("A1", rect: RectValue(x: 0, y: 0, width: 10, height: 10), status: .confirmed),
            annotation("A2", rect: RectValue(x: 5, y: 5, width: 10, height: 10), status: .candidate),
            annotation("A3", rect: RectValue(x: 9, y: 9, width: 10, height: 10), status: .ignored)
        ]

        let data = try ManifestRenderer().render(
            project: project, imageSize: CGSize(width: 100, height: 100), scale: 1,
            hasConformance: false, hasSourceImages: false, hasHumanSummary: false, hasHumanAnnotatedImage: false)
        let json = try decode(data)
        let anns = try XCTUnwrap(json["annotations"] as? [[String: Any]])

        XCTAssertEqual(anns.count, 1, "confirmed のみ")
        XCTAssertEqual(anns.first?["id"] as? String, "A1")
        let rect = try XCTUnwrap(anns.first?["rect"] as? [String: Any])
        XCTAssertEqual(rect["width"] as? Double, 10)
    }

    // MARK: - 存在条件: 書き出したファイルだけが files / readOrder に載る

    func testOptionalFilesReflectedWhenPresent() throws {
        let project = ProjectDocument.empty(mode: .single)

        let data = try ManifestRenderer().render(
            project: project, imageSize: CGSize(width: 100, height: 100), scale: 1,
            hasConformance: true, hasSourceImages: true, hasHumanSummary: true, hasHumanAnnotatedImage: true)
        let json = try decode(data)
        let fileNames = try XCTUnwrap(json["files"] as? [[String: Any]]).compactMap { $0["name"] as? String }
        let readOrder = try XCTUnwrap(json["readOrder"] as? [String])

        XCTAssertTrue(fileNames.contains("conformance.md"))
        XCTAssertTrue(fileNames.contains("source-images/"))
        XCTAssertTrue(fileNames.contains("human_summary.md"))
        XCTAssertTrue(readOrder.contains("conformance.md"), "conformance は読み順に含まれる")
        XCTAssertFalse(readOrder.contains("source-images/"), "source-images はレビュー資料で読み順外")
    }

    func testOptionalFilesAbsentByDefault() throws {
        let project = ProjectDocument.empty(mode: .single)
        let data = try ManifestRenderer().render(
            project: project, imageSize: CGSize(width: 100, height: 100), scale: 1,
            hasConformance: false, hasSourceImages: false, hasHumanSummary: false, hasHumanAnnotatedImage: false)
        let json = try decode(data)
        let fileNames = try XCTUnwrap(json["files"] as? [[String: Any]]).compactMap { $0["name"] as? String }
        XCTAssertFalse(fileNames.contains("conformance.md"))
        XCTAssertFalse(fileNames.contains("source-images/"))
        XCTAssertEqual(Set(fileNames), ["manifest.json", "instructions.md", "annotated.png", "annotations.json"])
    }

    // MARK: - variants モードでは rect を持たない（geometry は annotations.json の variantRects）

    func testVariantsModeOmitsRect() throws {
        var project = ProjectDocument.empty(mode: .variants)
        project.annotations = [annotation("A1", rect: RectValue(x: 1, y: 1, width: 2, height: 2))]
        // variants の注釈は本来 variantRects を使うが、ここでは mode 分岐で rect が落ちることを検証。

        let data = try ManifestRenderer().render(
            project: project, imageSize: CGSize(width: 100, height: 100), scale: 1,
            hasConformance: false, hasSourceImages: false, hasHumanSummary: false, hasHumanAnnotatedImage: false)
        let json = try decode(data)
        let anns = try XCTUnwrap(json["annotations"] as? [[String: Any]])
        XCTAssertEqual(json["mode"] as? String, "variants")
        XCTAssertNil(anns.first?["rect"], "variants では rect を出さない")
    }

    // MARK: - Glossary: type / actionVerb の語彙定義が enum の全ケースを網羅する

    /// glossary.type は AnnotationType.allCases と 1 対 1（値の追加漏れがないことを保証する）。
    func testGlossaryTypeCoversAllAnnotationTypeCases() throws {
        let project = ProjectDocument.empty(mode: .single)
        let data = try ManifestRenderer().render(
            project: project, imageSize: CGSize(width: 100, height: 100), scale: 1,
            hasConformance: false, hasSourceImages: false, hasHumanSummary: false, hasHumanAnnotatedImage: false)
        let json = try decode(data)
        let glossary = try XCTUnwrap(json["glossary"] as? [String: Any])
        let typeGlossary = try XCTUnwrap(glossary["type"] as? [String: String])

        let expectedKeys = Set(AnnotationType.allCases.map(\.rawValue))
        XCTAssertEqual(Set(typeGlossary.keys), expectedKeys,
                       "glossary.type must exhaustively cover every AnnotationType case")
        for (_, meaning) in typeGlossary {
            XCTAssertFalse(meaning.isEmpty, "every glossary entry must carry a non-empty meaning")
        }
    }

    /// glossary.actionVerb は ParityKind（Correspondence.actionVerb の由来）の全ケースを網羅し、
    /// 値そのものは Correspondence.actionVerb と一致する（ADD/ALIGN/REMOVE/MATCH）。
    func testGlossaryActionVerbCoversAllParityKindCases() throws {
        let project = ProjectDocument.empty(mode: .single)
        let data = try ManifestRenderer().render(
            project: project, imageSize: CGSize(width: 100, height: 100), scale: 1,
            hasConformance: false, hasSourceImages: false, hasHumanSummary: false, hasHumanAnnotatedImage: false)
        let json = try decode(data)
        let glossary = try XCTUnwrap(json["glossary"] as? [String: Any])
        let actionVerbGlossary = try XCTUnwrap(glossary["actionVerb"] as? [String: String])

        let expectedKeys = Set(ParityKind.allCases.map(\.actionVerbRawValue))
        XCTAssertEqual(expectedKeys, ["ADD", "ALIGN", "REMOVE", "MATCH"])
        XCTAssertEqual(Set(actionVerbGlossary.keys), expectedKeys,
                       "glossary.actionVerb must exhaustively cover every actionVerb produced by Correspondence")
        for (_, meaning) in actionVerbGlossary {
            XCTAssertFalse(meaning.isEmpty, "every glossary entry must carry a non-empty meaning")
        }
    }
}

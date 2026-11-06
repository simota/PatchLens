import XCTest
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
@testable import PatchLens

/// 画像ごとのマスク（`Redaction.imageRef`, docs/spec/07・09）の回帰テスト。
/// before/after・variants では、パネルで描いたマスクをその画像だけに焼き込み、
/// 画像指定の無い（旧・single の）マスクは従来どおり全画像へ適用する。
final class PerImageRedactionTests: XCTestCase {

    private let beforeRef = ImageRef(kind: .role, value: "before")
    private let afterRef = ImageRef(kind: .role, value: "after")

    // MARK: - Fixtures

    private func temporaryDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("patchlens-per-image-redaction")
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    /// 左半分が赤・右半分が青の PNG（境界 x=width/2 を跨ぐブラーで画素が変わる）。
    private func writeTwoTonePNG(to url: URL, width: Int = 200, height: Int = 120) throws {
        let context = try XCTUnwrap(CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width / 2, height: height))
        context.setFillColor(CGColor(red: 0, green: 0, blue: 1, alpha: 1))
        context.fill(CGRect(x: width / 2, y: 0, width: width - width / 2, height: height))
        let image = try XCTUnwrap(context.makeImage())
        let destination = try XCTUnwrap(CGImageDestinationCreateWithURL(
            url as CFURL, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, nil)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
    }

    private var config: ExportConfig {
        var config = ExportConfig.default
        config.outputWidth = 400
        config.outputScale = 1
        config.includeHumanReadable = false
        config.includeZoomedDetails = false
        return config
    }

    /// 赤/青の境界（x=100）を跨ぐマスク。
    private func boundaryMask(id: String, imageRef: ImageRef?) -> Redaction {
        Redaction(id: id, rect: RectValue(x: 80, y: 40, width: 40, height: 40), style: .blur, radius: 10, imageRef: imageRef)
    }

    private func beforeAfterProject(in directory: URL, redactions: [Redaction]) throws -> ProjectDocument {
        let beforeURL = directory.appendingPathComponent("before-input.png")
        let afterURL = directory.appendingPathComponent("after-input.png")
        try writeTwoTonePNG(to: beforeURL)
        try writeTwoTonePNG(to: afterURL)
        var project = ProjectDocument.empty(mode: .beforeAfter)
        project.title = "Per-image masks"
        project.images = [
            ImageAsset(id: "before", role: .before, path: beforeURL.path, width: 200, height: 120, scale: 1,
                       alignmentOffset: nil, variant: nil),
            ImageAsset(id: "after", role: .after, path: afterURL.path, width: 200, height: 120, scale: 1,
                       alignmentOffset: nil, variant: nil),
        ]
        project.redactions = redactions
        return project
    }

    private func copiedFile(_ name: String, in result: ExportResult) throws -> URL {
        try XCTUnwrap(result.sourceImageCopies?.first { $0.lastPathComponent == name }, "\(name) が同梱されていない")
    }

    // MARK: - Model

    func testAppliesToMatchesRoleAndVariantTargets() {
        let before = ImageAsset(id: "b", role: .before, path: "/b.png", width: 10, height: 10, scale: 1,
                                alignmentOffset: nil, variant: nil)
        let after = ImageAsset(id: "a", role: .after, path: "/a.png", width: 10, height: 10, scale: 1,
                               alignmentOffset: nil, variant: nil)
        let web = ImageAsset(id: "v1", role: .source, path: "/v1.png", width: 10, height: 10, scale: 1,
                             alignmentOffset: nil, variant: VariantRef(key: "v1", label: "Web"))

        let all = boundaryMask(id: "M1", imageRef: nil)
        XCTAssertTrue(all.applies(to: before) && all.applies(to: after) && all.applies(to: web),
                      "画像指定の無いマスクは全画像へ適用する（旧プロジェクト互換）")

        let afterOnly = boundaryMask(id: "M2", imageRef: afterRef)
        XCTAssertFalse(afterOnly.applies(to: before))
        XCTAssertTrue(afterOnly.applies(to: after))
        XCTAssertFalse(afterOnly.applies(to: web))

        let webOnly = boundaryMask(id: "M3", imageRef: ImageRef(kind: .variant, value: "v1"))
        XCTAssertTrue(webOnly.applies(to: web))
        XCTAssertFalse(webOnly.applies(to: after))

        // variants の画像は role=source を持つが、role 指定のマスクは variant 画像に当てない。
        let sourceRole = boundaryMask(id: "M4", imageRef: ImageRef(kind: .role, value: "source"))
        XCTAssertFalse(sourceRole.applies(to: web))

        var project = ProjectDocument.empty(mode: .beforeAfter)
        project.images = [before, after]
        // webOnly はこのプロジェクトのどの画像にも当たらないため、取りこぼさないよう全画像へ適用される。
        project.redactions = [all, afterOnly, webOnly]
        XCTAssertEqual(project.redactionsApplying(to: before).map(\.id), ["M1", "M3"])
        XCTAssertEqual(project.redactionsApplying(to: after).map(\.id), ["M1", "M2", "M3"])
        XCTAssertEqual(project.redactionsApplying(to: nil).map(\.id), ["M1", "M2", "M3"],
                       "適用先の画像が不明なときは取りこぼさないよう全マスクを返す")
    }

    func testMaskWhoseTargetMatchesNoImageAppliesEverywhere() {
        // 例: single プロジェクトに before 向けのマスク（手で編集された project.json）。
        // single のキャンバスでは隠れて見えるため、書き出しでも焼き込む（取りこぼしの方向へ倒さない）。
        let source = ImageAsset(id: "s", role: .source, path: "/s.png", width: 10, height: 10, scale: 1,
                                alignmentOffset: nil, variant: nil)
        var project = ProjectDocument.empty(mode: .single)
        project.images = [source]
        project.redactions = [boundaryMask(id: "M1", imageRef: beforeRef)]
        XCTAssertEqual(project.redactionsApplying(to: source).map(\.id), ["M1"])
    }

    func testMaskWithoutImageRefEncodesWithoutTheKey() throws {
        let data = try JSONEncoder().encode(boundaryMask(id: "M1", imageRef: nil))
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertNil(object["imageRef"], "single の project.json は従来と同じ内容を保つ")
    }

    func testImageRefRoundTripsThroughProjectJSON() throws {
        var project = ProjectDocument.empty(mode: .beforeAfter)
        project.redactions = [boundaryMask(id: "M1", imageRef: afterRef), boundaryMask(id: "M2", imageRef: nil)]
        let decoded = try JSONDecoder().decode(ProjectDocument.self, from: JSONEncoder().encode(project))
        XCTAssertEqual(decoded.redactions, project.redactions)
    }

    func testUnknownMaskTargetIsRejectedOnOpen() throws {
        var project = ProjectDocument.empty(mode: .beforeAfter)
        project.redactions = [boundaryMask(id: "M1", imageRef: ImageRef(kind: .role, value: "aftr"))]
        let data = try JSONEncoder().encode(project)
        XCTAssertThrowsError(try JSONDecoder().decode(ProjectDocument.self, from: data),
                             "どの画像にも当たらないマスクを黙って無視すると個人情報が出力される")

        project.redactions = [boundaryMask(id: "M1", imageRef: ImageRef(kind: .variant, value: ""))]
        XCTAssertThrowsError(try JSONDecoder().decode(ProjectDocument.self, from: JSONEncoder().encode(project)))
    }

    // MARK: - Export

    func testAfterOnlyMaskBlursAfterCopyAndKeepsBeforeByteIdentical() async throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let project = try beforeAfterProject(in: directory, redactions: [boundaryMask(id: "M1", imageRef: afterRef)])

        let result = try await ExportRenderer().exportPackage(
            project: project, config: config, to: directory.appendingPathComponent("export"))

        let beforeCopy = try copiedFile("before.png", in: result)
        let afterCopy = try copiedFile("after.png", in: result)
        XCTAssertEqual(try Data(contentsOf: beforeCopy), try Data(contentsOf: URL(fileURLWithPath: project.images[0].path)),
                       "after だけに向けたマスクは before のコピーへ焼き込まない（原本のバイト列を保つ）")
        XCTAssertNotEqual(try Data(contentsOf: afterCopy), try Data(contentsOf: URL(fileURLWithPath: project.images[1].path)),
                          "after のコピーにはマスクを焼き込む")
        XCTAssertTrue(FileManager.default.fileExists(atPath: result.annotatedImagePath.path))
    }

    func testLegacyMaskWithoutTargetStillAppliesToBothImages() async throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let project = try beforeAfterProject(in: directory, redactions: [boundaryMask(id: "M1", imageRef: nil)])

        let result = try await ExportRenderer().exportPackage(
            project: project, config: config, to: directory.appendingPathComponent("export"))

        for (name, index) in [("before.png", 0), ("after.png", 1)] {
            XCTAssertNotEqual(try Data(contentsOf: copiedFile(name, in: result)),
                              try Data(contentsOf: URL(fileURLWithPath: project.images[index].path)),
                              "\(name): 画像指定の無いマスクは従来どおり全画像へ焼き込む")
        }
    }

    func testAnnotatedImageDiffersWhenMaskMovesBetweenPanels() async throws {
        // 同じ座標のマスクでも、before に向けた場合と after に向けた場合で annotated.png が変わる
        // （= 各パネルの画像へ別々に焼き込まれている）。
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let onBefore = try beforeAfterProject(in: directory, redactions: [boundaryMask(id: "M1", imageRef: beforeRef)])
        var onAfter = onBefore
        onAfter.redactions = [boundaryMask(id: "M1", imageRef: afterRef)]

        let first = try await ExportRenderer().exportPackage(
            project: onBefore, config: config, to: directory.appendingPathComponent("export-before"))
        let second = try await ExportRenderer().exportPackage(
            project: onAfter, config: config, to: directory.appendingPathComponent("export-after"))
        XCTAssertNotEqual(try Data(contentsOf: first.annotatedImagePath), try Data(contentsOf: second.annotatedImagePath))
    }

    func testVariantMaskOnlyAffectsItsPanel() async throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        var project = ProjectDocument.empty(mode: .variants)
        for key in ["v1", "v2"] {
            let url = directory.appendingPathComponent("\(key)-input.png")
            try writeTwoTonePNG(to: url)
            project.images.append(ImageAsset(id: key, role: .source, path: url.path, width: 200, height: 120, scale: 1,
                                             alignmentOffset: nil, variant: VariantRef(key: key, label: key.uppercased())))
        }
        project.redactions = [boundaryMask(id: "M1", imageRef: ImageRef(kind: .variant, value: "v2"))]

        let result = try await ExportRenderer().exportPackage(
            project: project, config: config, to: directory.appendingPathComponent("export"))

        XCTAssertEqual(try Data(contentsOf: copiedFile("variant-v1.png", in: result)),
                       try Data(contentsOf: URL(fileURLWithPath: project.images[0].path)))
        XCTAssertNotEqual(try Data(contentsOf: copiedFile("variant-v2.png", in: result)),
                          try Data(contentsOf: URL(fileURLWithPath: project.images[1].path)))
    }
}

/// キャンバス側（ViewModel）のマスクの作成先・表示・ヒット判定・従属削除。
final class PerImageRedactionEditingTests: XCTestCase {

    @MainActor
    func testMaskImageRefFollowsThePanel() {
        let vm = ProjectViewModel()
        XCTAssertNil(vm.maskImageRef(for: .target), "single のマスクは従来どおり画像指定を持たない")
        XCTAssertEqual(vm.maskImageRef(for: .before), ImageRef(kind: .role, value: "before"))
        XCTAssertEqual(vm.maskImageRef(for: .after), ImageRef(kind: .role, value: "after"))
        XCTAssertEqual(vm.maskImageRef(for: .variant(key: "v3")), ImageRef(kind: .variant, value: "v3"))
    }

    @MainActor
    func testMaskDrawnOnAfterPanelIsOnlyVisibleAndHittableThere() {
        let vm = ProjectViewModel()
        vm.newProject(mode: .beforeAfter)
        let mapper = CoordinateMapper(viewOrigin: .zero, zoom: 1, imageScale: 1)
        let mask = vm.addRedaction(from: CGPoint(x: 100, y: 100), to: CGPoint(x: 160, y: 140), mapper: mapper,
                                   imageRef: vm.maskImageRef(for: .after))

        XCTAssertEqual(mask.imageRef, ImageRef(kind: .role, value: "after"))
        XCTAssertEqual(vm.redactions(visibleOn: vm.maskImageRef(for: .after)).map(\.id), [mask.id])
        XCTAssertTrue(vm.redactions(visibleOn: vm.maskImageRef(for: .before)).isEmpty)
        XCTAssertEqual(vm.redactions(visibleOn: nil).map(\.id), [mask.id], "single のキャンバス（nil）は全マスクを表示する")

        let inside = CGPoint(x: 120, y: 120)
        XCTAssertEqual(vm.redactionID(atViewPoint: inside, mapper: mapper, panel: vm.maskImageRef(for: .after)), mask.id)
        XCTAssertNil(vm.redactionID(atViewPoint: inside, mapper: mapper, panel: vm.maskImageRef(for: .before)),
                     "before パネルの同じ位置をクリックしても after のマスクを掴まない")

        vm.selectTool(.pan)
        XCTAssertFalse(vm.adoptSelectToolIfObjectTapped(atViewPoint: inside, mapper: mapper, rectRole: .before))
        XCTAssertTrue(vm.adoptSelectToolIfObjectTapped(atViewPoint: inside, mapper: mapper, rectRole: .after))
        XCTAssertEqual(vm.selectedRedactionID, mask.id)
    }

    @MainActor
    func testLegacyMaskIsVisibleOnEveryPanel() {
        let vm = ProjectViewModel()
        vm.newProject(mode: .beforeAfter)
        vm.project.redactions = [Redaction(id: "M1", rect: RectValue(x: 0, y: 0, width: 20, height: 20), style: .blur, radius: 12)]
        XCTAssertEqual(vm.redactions(visibleOn: vm.maskImageRef(for: .before)).map(\.id), ["M1"])
        XCTAssertEqual(vm.redactions(visibleOn: vm.maskImageRef(for: .after)).map(\.id), ["M1"])
        XCTAssertEqual(vm.maskTargetLabel(for: vm.project.redactions[0]), "All images")
    }

    @MainActor
    func testRedactionToolIsSelectableInBeforeAfterAndVariants() {
        let vm = ProjectViewModel()
        for mode in [ProjectMode.beforeAfter, .variants] {
            vm.newProject(mode: mode)
            vm.selectTool(.redaction)
            XCTAssertEqual(vm.canvasState.tool, .redaction, "\(mode) でもマスクを描ける")
        }
    }

    @MainActor
    func testTargetOptionsFollowTheProjectMode() {
        let vm = ProjectViewModel()
        vm.newProject(mode: .single)
        XCTAssertTrue(vm.maskTargetOptions().isEmpty, "single は適用先を選ばせない（常に画像 1 枚）")

        vm.newProject(mode: .beforeAfter)
        XCTAssertEqual(vm.maskTargetOptions().map { $0.label }, ["All images", "Before", "After"])
        XCTAssertEqual(vm.maskTargetOptions().map { $0.imageRef },
                       [nil, ImageRef(kind: .role, value: "before"), ImageRef(kind: .role, value: "after")])

        vm.newProject(mode: .variants)
        vm.project.images = [VariantRef(key: "v1", label: "Web"), VariantRef(key: "v2", label: "")].map { variant in
            ImageAsset(id: variant.key, role: .source, path: "/tmp/\(variant.key).png", width: 10, height: 10, scale: 1,
                       alignmentOffset: nil, variant: variant)
        }
        XCTAssertEqual(vm.maskTargetOptions().map { $0.label }, ["All images", "Web", "v2"],
                       "ラベルの無い版はキーで示す")
    }

    @MainActor
    func testRetargetingMaskMovesItBetweenPanelsAndToAllImages() {
        let vm = ProjectViewModel()
        vm.newProject(mode: .beforeAfter)
        let before = ImageRef(kind: .role, value: "before")
        let after = ImageRef(kind: .role, value: "after")
        vm.project.redactions = [Redaction(id: "M1", rect: RectValue(x: 0, y: 0, width: 20, height: 20),
                                           style: .blur, radius: 12, imageRef: before)]
        vm.commitUndoCheckpoint()

        vm.setRedactionImageRef(id: "M1", to: after)
        vm.commitUndoCheckpoint()
        XCTAssertEqual(vm.project.redactions[0].imageRef, after)
        XCTAssertEqual(vm.project.redactions[0].rect, RectValue(x: 0, y: 0, width: 20, height: 20), "矩形は変えない")
        XCTAssertTrue(vm.redactions(visibleOn: before).isEmpty)

        vm.setRedactionImageRef(id: "M1", to: nil)
        vm.commitUndoCheckpoint()
        XCTAssertNil(vm.project.redactions[0].imageRef)
        XCTAssertEqual(vm.redactions(visibleOn: before).map(\.id), ["M1"])
        XCTAssertEqual(vm.redactions(visibleOn: after).map(\.id), ["M1"])

        // 変化が無い・存在しない ID は未保存状態を作らない。
        let snapshot = vm.project
        vm.setRedactionImageRef(id: "M1", to: nil)
        vm.setRedactionImageRef(id: "M9", to: after)
        XCTAssertEqual(vm.project, snapshot)

        vm.undo()
        XCTAssertEqual(vm.project.redactions[0].imageRef, after, "適用先の変更は Undo で戻せる")
    }

    @MainActor
    func testDeletingVariantPanelRemovesItsMasksOnly() {
        let vm = ProjectViewModel()
        vm.newProject(mode: .variants)
        vm.project.images = ["v1", "v2"].map { key in
            ImageAsset(id: key, role: .source, path: "/tmp/\(key).png", width: 100, height: 100, scale: 1,
                       alignmentOffset: nil, variant: VariantRef(key: key, label: key))
        }
        let rect = RectValue(x: 10, y: 10, width: 20, height: 20)
        vm.project.redactions = [
            Redaction(id: "M1", rect: rect, style: .blur, radius: 12, imageRef: ImageRef(kind: .variant, value: "v1")),
            Redaction(id: "M2", rect: rect, style: .blur, radius: 12, imageRef: ImageRef(kind: .variant, value: "v2")),
            Redaction(id: "M3", rect: rect, style: .blur, radius: 12),
        ]
        vm.selectedRedactionID = "M2"

        vm.deleteVariant(key: "v2")

        XCTAssertEqual(vm.project.redactions.map(\.id), ["M1", "M3"],
                       "消えた版に向けたマスクは削除し、他の版・全画像向けのマスクは残す")
        XCTAssertNil(vm.selectedRedactionID)
        XCTAssertEqual(vm.maskTargetLabel(for: vm.project.redactions[0]), "v1")
    }
}

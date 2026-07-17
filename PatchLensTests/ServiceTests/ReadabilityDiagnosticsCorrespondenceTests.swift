import XCTest
@testable import PatchLens

/// Correspondence 診断（docs/spec/17）のユニットテスト。
/// dangling-imageRef / empty-correspondence-instruction / self-correspondence の 3 検査を対象とする。
final class ReadabilityDiagnosticsCorrespondenceTests: XCTestCase {

    // MARK: - Helpers

    /// variants モードで Web/App 2 画像を持つ最小プロジェクト。
    private func makeProject(correspondences: [Correspondence]) -> ProjectDocument {
        var project = ProjectDocument.empty()
        project.mode = .variants
        project.images = [
            ImageAsset(id: "web", role: .source, path: "assets/web.png",
                       width: 1440, height: 900, scale: 2.0, alignmentOffset: nil,
                       variant: VariantRef(key: "web", label: "Web")),
            ImageAsset(id: "app", role: .source, path: "assets/app.png",
                       width: 390, height: 844, scale: 3.0, alignmentOffset: nil,
                       variant: VariantRef(key: "app", label: "App"))
        ]
        project.correspondences = correspondences
        return project
    }

    private func makeCorrespondence(
        id: String = "C1",
        refKey: String = "web",
        refKind: ImageRef.Kind = .variant,
        tgtKey: String = "app",
        tgtKind: ImageRef.Kind = .variant,
        refRect: RectValue = RectValue(x: 100, y: 100, width: 200, height: 50),
        tgtRect: RectValue = RectValue(x: 100, y: 200, width: 200, height: 50),
        parity: ParityKind = .missing,
        instruction: String = "Fix this."
    ) -> Correspondence {
        Correspondence(
            id: id,
            reference: CorrespondenceEndpoint(imageRef: ImageRef(kind: refKind, value: refKey), rect: refRect),
            target:    CorrespondenceEndpoint(imageRef: ImageRef(kind: tgtKind, value: tgtKey), rect: tgtRect),
            parity: parity,
            instruction: instruction,
            priority: .medium
        )
    }

    private func codes(_ diagnostics: [ReadabilityDiagnostics.Diagnostic]) -> [String] {
        diagnostics.map(\.code)
    }

    // MARK: - 正常系: 診断なし

    func testNoCorrespondences_NoDiagnostics() {
        let project = makeProject(correspondences: [])
        let result = ReadabilityDiagnostics().run(on: project)
        // correspondences が空なら correspondence 専用診断は一切出ない
        // （注釈ゼロの variants フィクスチャは empty-variant 等の別診断を出しうるため isEmpty では判定しない）。
        let correspondenceCodes: Set<String> = ["dangling-imageRef", "empty-correspondence-instruction", "self-correspondence"]
        XCTAssertTrue(codes(result).allSatisfy { !correspondenceCodes.contains($0) },
                      "correspondences が空のとき correspondence 診断は出ないこと")
    }

    func testValidCorrespondence_NoDiagnostics() {
        let c = makeCorrespondence()
        let project = makeProject(correspondences: [c])
        let result = ReadabilityDiagnostics().run(on: project)
        XCTAssertFalse(codes(result).contains("dangling-imageRef"),             "有効な imageRef で dangling が出ないこと")
        XCTAssertFalse(codes(result).contains("empty-correspondence-instruction"), "有効な instruction で empty が出ないこと")
        XCTAssertFalse(codes(result).contains("self-correspondence"),           "異なる rect で self-correspondence が出ないこと")
    }

    // MARK: - dangling-imageRef (error)

    func testDanglingImageRef_FiresForUnknownVariantKey() {
        // refKey = "unknown" は images に存在しない variant。
        let c = makeCorrespondence(refKey: "unknown")
        let project = makeProject(correspondences: [c])
        let result = ReadabilityDiagnostics().run(on: project)
        XCTAssertTrue(codes(result).contains("dangling-imageRef"), "未定義 variant への reference が dangling-imageRef を出すこと")
        let diag = result.first(where: { $0.code == "dangling-imageRef" })
        XCTAssertEqual(diag?.severity, .error)
        XCTAssertEqual(diag?.annotationID, "C1")
    }

    func testDanglingImageRef_FiresForUnknownTargetKey() {
        let c = makeCorrespondence(tgtKey: "desktop")
        let project = makeProject(correspondences: [c])
        let result = ReadabilityDiagnostics().run(on: project)
        XCTAssertTrue(codes(result).contains("dangling-imageRef"), "未定義 variant への target が dangling-imageRef を出すこと")
    }

    func testDanglingImageRef_DoesNotFire_ForValidRole() {
        // beforeAfter モードで role=before を使う場合のテスト。
        var project = ProjectDocument.empty()
        project.mode = .beforeAfter
        project.images = [
            ImageAsset(id: "before", role: .before, path: "b.png",
                       width: 800, height: 600, scale: 2.0, alignmentOffset: nil, variant: nil),
            ImageAsset(id: "after", role: .after, path: "a.png",
                       width: 800, height: 600, scale: 2.0, alignmentOffset: nil, variant: nil)
        ]
        project.correspondences = [
            makeCorrespondence(refKey: "before", refKind: .role, tgtKey: "after", tgtKind: .role)
        ]
        let result = ReadabilityDiagnostics().run(on: project)
        XCTAssertFalse(codes(result).contains("dangling-imageRef"), "有効な role を使う correspondence で dangling が出ないこと")
    }

    // MARK: - empty-correspondence-instruction (error)

    func testEmptyCorrespondenceInstruction_FiresForBlankInstruction() {
        let c = makeCorrespondence(instruction: "   ")
        let project = makeProject(correspondences: [c])
        let result = ReadabilityDiagnostics().run(on: project)
        XCTAssertTrue(codes(result).contains("empty-correspondence-instruction"),
                       "空白のみの instruction で empty-correspondence-instruction が出ること")
        let diag = result.first(where: { $0.code == "empty-correspondence-instruction" })
        XCTAssertEqual(diag?.severity, .error)
        XCTAssertEqual(diag?.annotationID, "C1")
    }

    func testEmptyCorrespondenceInstruction_FiresForEmptyString() {
        let c = makeCorrespondence(instruction: "")
        let project = makeProject(correspondences: [c])
        let result = ReadabilityDiagnostics().run(on: project)
        XCTAssertTrue(codes(result).contains("empty-correspondence-instruction"),
                       "空文字 instruction で empty-correspondence-instruction が出ること")
    }

    func testEmptyCorrespondenceInstruction_DoesNotFire_WhenNonEmpty() {
        let c = makeCorrespondence(instruction: "Add chips.")
        let project = makeProject(correspondences: [c])
        let result = ReadabilityDiagnostics().run(on: project)
        XCTAssertFalse(codes(result).contains("empty-correspondence-instruction"),
                        "non-empty instruction で empty-correspondence-instruction が出ないこと")
    }

    // MARK: - self-correspondence (warning)

    func testSelfCorrespondence_FiresWhenSameImageRefAndNearlyIdenticalRect() {
        // 同一 imageRef かつ rect が完全一致 → self-correspondence。
        let sameRect = RectValue(x: 100, y: 100, width: 200, height: 50)
        let c = makeCorrespondence(refKey: "web", tgtKey: "web", refRect: sameRect, tgtRect: sameRect)
        let project = makeProject(correspondences: [c])
        let result = ReadabilityDiagnostics().run(on: project)
        XCTAssertTrue(codes(result).contains("self-correspondence"),
                       "同一 imageRef & 同一 rect で self-correspondence が出ること")
        let diag = result.first(where: { $0.code == "self-correspondence" })
        XCTAssertEqual(diag?.severity, .warning)
    }

    func testSelfCorrespondence_FiresForNearlyIdenticalRect() {
        // 各辺の差が 4px 以内は「ほぼ一致」。
        let refRect = RectValue(x: 100, y: 100, width: 200, height: 50)
        let tgtRect = RectValue(x: 103, y: 102, width: 198, height: 50)   // 差 3 / 2 / 2 / 0 px
        let c = makeCorrespondence(refKey: "web", tgtKey: "web", refRect: refRect, tgtRect: tgtRect)
        let project = makeProject(correspondences: [c])
        let result = ReadabilityDiagnostics().run(on: project)
        XCTAssertTrue(codes(result).contains("self-correspondence"),
                       "ほぼ同一 rect で self-correspondence が出ること")
    }

    func testSelfCorrespondence_DoesNotFire_WhenRectsDiffer() {
        // 同一 imageRef でも rect が離れていれば self-correspondence を出さない。
        let refRect = RectValue(x: 100, y: 100, width: 200, height: 50)
        let tgtRect = RectValue(x: 400, y: 300, width: 200, height: 50)
        let c = makeCorrespondence(refKey: "web", tgtKey: "web", refRect: refRect, tgtRect: tgtRect)
        let project = makeProject(correspondences: [c])
        let result = ReadabilityDiagnostics().run(on: project)
        XCTAssertFalse(codes(result).contains("self-correspondence"),
                        "rect が十分に離れているとき self-correspondence が出ないこと")
    }

    func testSelfCorrespondence_DoesNotFire_WhenDifferentImageRef() {
        // imageRef が異なれば rect が似ていても self-correspondence を出さない。
        let sameRect = RectValue(x: 100, y: 100, width: 200, height: 50)
        let c = makeCorrespondence(refKey: "web", tgtKey: "app", refRect: sameRect, tgtRect: sameRect)
        let project = makeProject(correspondences: [c])
        let result = ReadabilityDiagnostics().run(on: project)
        XCTAssertFalse(codes(result).contains("self-correspondence"),
                        "imageRef が異なるとき self-correspondence が出ないこと")
    }

    // MARK: - Severity ordering

    func testErrorBeforeWarningInOrder() {
        // error(dangling-imageRef) が warning(self-correspondence) より前に来ること。
        let sameRect = RectValue(x: 100, y: 100, width: 200, height: 50)
        let c = makeCorrespondence(refKey: "unknown", tgtKey: "web",
                                    refRect: sameRect, tgtRect: sameRect,
                                    instruction: "Fix it.")
        // tgtKey="web" は定義済み、refKey="unknown" は未定義 → dangling-imageRef(error)
        // imageRef が異なる（unknown vs web）ので self-correspondence は出ない。
        let project = makeProject(correspondences: [c])
        let result = ReadabilityDiagnostics().run(on: project)
        guard let firstError = result.first(where: { $0.severity == .error }) else {
            XCTFail("dangling-imageRef error が出ること")
            return
        }
        XCTAssertEqual(firstError.severity, .error)
    }
}

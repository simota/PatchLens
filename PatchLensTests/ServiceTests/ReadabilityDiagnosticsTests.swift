import XCTest
@testable import PatchLens

/// R-3: 書き出し前の LLM Readability Diagnostics（純粋・モデルのみ）のリグレッションテスト。
/// 4 検査（empty-instruction / dangling-relation / orphan-annotation = warning,
/// duplicate-relation = info）と並び順（warning→info, ID 昇順）を固定する。
final class ReadabilityDiagnosticsTests: XCTestCase {

    // MARK: - Helpers

    private func makeAnnotation(
        id: String,
        rect: RectValue? = RectValue(x: 0, y: 0, width: 100, height: 100),
        instruction: String = "Do the thing.",
        doNotChange: Bool = false,
        status: AnnotationStatus = .confirmed
    ) -> Annotation {
        Annotation(
            id: id, type: doNotChange ? .constraint : .layout, mode: .single,
            targetRect: rect, beforeRect: nil, afterRect: nil, callout: nil,
            instruction: instruction,
            before: nil, after: nil, priority: .medium,
            classification: nil, doNotChange: doNotChange, tags: [], status: status
        )
    }

    /// `includeSilentConstraint=true`（既定）のとき、画面外の場所に無関係な doNotChange 注釈を 1 件足す。
    /// これは他の診断（empty-instruction 等）を検証するテストが `no-constraint`（新設）の混入で
    /// 期待結果を崩さないようにするための「無害な埋め草」。confirmed 数に影響するため
    /// too-many-annotations の閾値を検証するテストでは `includeSilentConstraint: false` を渡す。
    private func makeProject(
        annotations: [Annotation] = [],
        relations: [Relation] = [],
        zoomInsets: [ZoomInset] = [],
        includeSilentConstraint: Bool = true
    ) -> ProjectDocument {
        var project = ProjectDocument.empty()
        project.annotations = (includeSilentConstraint && !annotations.isEmpty)
            ? annotations + [makeSilentConstraint()]
            : annotations
        project.relations = relations
        project.zoomInsets = zoomInsets
        return project
    }

    /// 他の注釈のどの rect とも重ならない場所に置く confirmed doNotChange 注釈。
    /// 自身は何の診断も発生させない（サイズ十分・doNotChange のため type-required-field も対象外）。
    private func makeSilentConstraint(id: String = "ZZZ-filler") -> Annotation {
        makeAnnotation(id: id, rect: RectValue(x: 5000, y: 5000, width: 200, height: 200), doNotChange: true)
    }

    private func makeZoomInset(id: String, annotationId: String) -> ZoomInset {
        ZoomInset(id: id, annotationId: annotationId, title: "Zoom",
                  beforeCropRect: nil, afterCropRect: nil, magnification: 2.0, caption: nil)
    }

    private func codes(_ diagnostics: [ReadabilityDiagnostics.Diagnostic]) -> [String] {
        diagnostics.map(\.code)
    }

    // MARK: - empty project

    func testEmptyProject_NoDiagnostics() {
        let result = ReadabilityDiagnostics().run(on: makeProject())
        XCTAssertEqual(result, [], "an empty project must produce no diagnostics")
    }

    // MARK: - empty-instruction (warning)

    func testEmptyInstruction_FiresForConfirmedWhitespaceOnly() {
        let blank = makeAnnotation(id: "A1", instruction: "   \n\t ")
        let result = ReadabilityDiagnostics().run(on: makeProject(annotations: [blank]))
        XCTAssertEqual(codes(result), ["empty-instruction"])
        XCTAssertEqual(result.first?.severity, .warning)
        XCTAssertEqual(result.first?.annotationID, "A1")
    }

    /// 保護領域の説明を消して確定のまま書き出すと、annotations.json が `"instruction": ""` になり
    /// annotation.schema.json（ルートの minLength 1）に違反し、Markdown にも空の "- A1: " 行が出る。
    /// 書き出しゲートの warning で止める。
    func testEmptyInstruction_FiresForDoNotChange() {
        let constraint = makeAnnotation(id: "A1", instruction: "  ", doNotChange: true)
        let result = ReadabilityDiagnostics().run(on: makeProject(annotations: [constraint]))
        XCTAssertEqual(codes(result), ["empty-instruction"])
        XCTAssertEqual(result.first?.severity, .warning)
        XCTAssertEqual(result.first?.annotationID, "A1")
    }

    func testEmptyInstruction_DoesNotFireForNonConfirmed() {
        let candidate = makeAnnotation(id: "A1", instruction: "", status: .candidate)
        let ignored = makeAnnotation(id: "A2", instruction: "", status: .ignored)
        let result = ReadabilityDiagnostics().run(on: makeProject(annotations: [candidate, ignored]))
        XCTAssertTrue(result.isEmpty, "candidate/ignored annotations must not raise empty-instruction")
    }

    // MARK: - dangling-relation (warning)

    func testDanglingRelation_FiresWhenFromMissing() {
        let a2 = makeAnnotation(id: "A2")
        let project = makeProject(
            annotations: [a2],
            relations: [Relation(id: "R1", from: "A1", to: "A2", kind: .align, axis: .top)]
        )
        let result = ReadabilityDiagnostics().run(on: project)
        XCTAssertEqual(codes(result), ["dangling-relation"])
        XCTAssertEqual(result.first?.annotationID, "R1")
    }

    func testDanglingRelation_FiresWhenEndpointIsCandidate() {
        // 確定済みでない注釈は出力から落ちるため、それを指す relation も dangling。
        let a1 = makeAnnotation(id: "A1")
        let a2 = makeAnnotation(id: "A2", status: .candidate)
        let project = makeProject(
            annotations: [a1, a2],
            relations: [Relation(id: "R1", from: "A1", to: "A2", kind: .matchSize)]
        )
        let result = ReadabilityDiagnostics().run(on: project)
        XCTAssertEqual(codes(result), ["dangling-relation"])
        XCTAssertEqual(result.first?.annotationID, "R1")
    }

    func testDanglingRelation_DoesNotFireWhenBothConfirmed() {
        let a1 = makeAnnotation(id: "A1")
        let a2 = makeAnnotation(id: "A2")
        let project = makeProject(
            annotations: [a1, a2],
            relations: [Relation(id: "R1", from: "A1", to: "A2", kind: .align, axis: .top)]
        )
        let result = ReadabilityDiagnostics().run(on: project)
        XCTAssertTrue(result.isEmpty, "both-confirmed relation must not be dangling")
    }

    // MARK: - orphan-annotation (warning)

    func testOrphanAnnotation_FiresWhenAllRectsNil() {
        let orphan = makeAnnotation(id: "A1", rect: nil)
        let result = ReadabilityDiagnostics().run(on: makeProject(annotations: [orphan]))
        XCTAssertEqual(codes(result), ["orphan-annotation"])
        XCTAssertEqual(result.first?.annotationID, "A1")
    }

    func testOrphanAnnotation_SuppressedWhenOneRectPresent() {
        // beforeRect だけでも空間アンカーがあれば orphan ではない。
        var withBefore = makeAnnotation(id: "A1", rect: nil)
        withBefore.beforeRect = RectValue(x: 1, y: 2, width: 100, height: 100)
        let result = ReadabilityDiagnostics().run(on: makeProject(annotations: [withBefore]))
        XCTAssertTrue(result.isEmpty, "any present rect must suppress orphan-annotation")
    }

    func testOrphanAnnotation_DoesNotFireForNonConfirmed() {
        let candidate = makeAnnotation(id: "A1", rect: nil, status: .candidate)
        let result = ReadabilityDiagnostics().run(on: makeProject(annotations: [candidate]))
        XCTAssertTrue(result.isEmpty, "non-confirmed orphan must not be reported")
    }

    // MARK: - duplicate-relation (info)

    func testDuplicateRelation_ReportsLaterIDForIdenticalTriple() {
        let a1 = makeAnnotation(id: "A1")
        let a2 = makeAnnotation(id: "A2")
        let project = makeProject(
            annotations: [a1, a2],
            relations: [
                Relation(id: "R1", from: "A1", to: "A2", kind: .matchSize),
                Relation(id: "R2", from: "A1", to: "A2", kind: .matchSize),
            ]
        )
        let result = ReadabilityDiagnostics().run(on: project)
        XCTAssertEqual(codes(result), ["duplicate-relation"])
        XCTAssertEqual(result.first?.severity, .info)
        XCTAssertEqual(result.first?.annotationID, "R2",
                       "the later relation id is reported as the duplicate")
    }

    func testDuplicateRelation_SameKindDifferentAxisStillDuplicate() {
        // signature は (from, to, kind) のみ。axis 違いは重複扱い。
        let a1 = makeAnnotation(id: "A1")
        let a2 = makeAnnotation(id: "A2")
        let project = makeProject(
            annotations: [a1, a2],
            relations: [
                Relation(id: "R1", from: "A1", to: "A2", kind: .align, axis: .top),
                Relation(id: "R2", from: "A1", to: "A2", kind: .align, axis: .bottom),
            ]
        )
        let result = ReadabilityDiagnostics().run(on: project)
        XCTAssertEqual(codes(result), ["duplicate-relation"])
        XCTAssertEqual(result.first?.annotationID, "R2")
    }

    func testDuplicateRelation_DifferentKindNotDuplicate() {
        let a1 = makeAnnotation(id: "A1")
        let a2 = makeAnnotation(id: "A2")
        let project = makeProject(
            annotations: [a1, a2],
            relations: [
                Relation(id: "R1", from: "A1", to: "A2", kind: .align, axis: .top),
                Relation(id: "R2", from: "A1", to: "A2", kind: .matchSize),
            ]
        )
        let result = ReadabilityDiagnostics().run(on: project)
        XCTAssertTrue(result.isEmpty, "different kind must not count as a duplicate relation")
    }

    // MARK: - type-required-field (warning)

    /// move で destinationRect/destinationAnchor が双方欠落 → type-required-field 1 件。
    func testTypeRequiredField_Move_BothDestinationMissing_FiresWarning() {
        let ann = Annotation(
            id: "A1", type: .move, mode: .single,
            targetRect: RectValue(x: 0, y: 0, width: 100, height: 100),
            beforeRect: nil, afterRect: nil, callout: nil,
            instruction: "Move it.",
            before: nil, after: nil, priority: .medium,
            classification: nil, doNotChange: false, tags: [], status: .confirmed
        )
        let result = ReadabilityDiagnostics().run(on: makeProject(annotations: [ann]))
        XCTAssertEqual(codes(result).filter { $0 == "type-required-field" }.count, 1)
        XCTAssertEqual(result.first?.annotationID, "A1")
        XCTAssertEqual(result.first?.severity, .warning)
    }

    /// move で destinationAnchor だけ有れば OK（type-required-field は 0 件）。
    func testTypeRequiredField_Move_AnchorOnly_NoDiagnostic() {
        let ann = Annotation(
            id: "A1", type: .move, mode: .single,
            targetRect: RectValue(x: 0, y: 0, width: 100, height: 100),
            beforeRect: nil, afterRect: nil, callout: nil,
            instruction: "Move into header.",
            before: nil, after: nil, priority: .medium,
            classification: nil, doNotChange: false, tags: [], status: .confirmed,
            destinationAnchor: DestinationAnchor(relativeTo: "header", placement: .insideEnd)
        )
        let result = ReadabilityDiagnostics().run(on: makeProject(annotations: [ann]))
        XCTAssertTrue(result.filter { $0.code == "type-required-field" }.isEmpty,
                      "move with destinationAnchor must not raise type-required-field")
    }

    /// copy で before/after 双方欠落 → type-required-field 1 件。
    func testTypeRequiredField_Copy_BothMissing_FiresWarning() {
        let ann = Annotation(
            id: "A1", type: .copy, mode: .single,
            targetRect: RectValue(x: 0, y: 0, width: 100, height: 100),
            beforeRect: nil, afterRect: nil, callout: nil,
            instruction: "Copy it.",
            before: nil, after: nil, priority: .medium,
            classification: nil, doNotChange: false, tags: [], status: .confirmed
        )
        let result = ReadabilityDiagnostics().run(on: makeProject(annotations: [ann]))
        XCTAssertEqual(codes(result).filter { $0 == "type-required-field" }.count, 1)
    }

    /// replace で before/after が空白だけ → 欠落扱いで type-required-field 1 件（behavior の action と同じ規則）。
    func testTypeRequiredField_Replace_WhitespaceOnlyText_FiresWarning() {
        let ann = Annotation(
            id: "A1", type: .replace, mode: .single,
            targetRect: RectValue(x: 0, y: 0, width: 100, height: 100),
            beforeRect: nil, afterRect: nil, callout: nil,
            instruction: "Swap the icon.",
            before: " ", after: "\n\t", priority: .medium,
            classification: nil, doNotChange: false, tags: [], status: .confirmed
        )
        let result = ReadabilityDiagnostics().run(on: makeProject(annotations: [ann]))
        XCTAssertEqual(codes(result).filter { $0 == "type-required-field" }.count, 1)
    }

    /// copy で after だけ有れば OK（0 件）。
    func testTypeRequiredField_Copy_AfterOnly_NoDiagnostic() {
        let ann = Annotation(
            id: "A1", type: .copy, mode: .single,
            targetRect: RectValue(x: 0, y: 0, width: 100, height: 100),
            beforeRect: nil, afterRect: nil, callout: nil,
            instruction: "Copy it.",
            before: nil, after: "New text.", priority: .medium,
            classification: nil, doNotChange: false, tags: [], status: .confirmed
        )
        let result = ReadabilityDiagnostics().run(on: makeProject(annotations: [ann]))
        XCTAssertTrue(result.filter { $0.code == "type-required-field" }.isEmpty,
                      "copy with after set must not raise type-required-field")
    }

    /// behavior で behaviorSpec が nil → type-required-field 1 件。
    func testTypeRequiredField_Behavior_SpecNil_FiresWarning() {
        let ann = Annotation(
            id: "A1", type: .behavior, mode: .single,
            targetRect: RectValue(x: 0, y: 0, width: 100, height: 100),
            beforeRect: nil, afterRect: nil, callout: nil,
            instruction: "Handle click.",
            before: nil, after: nil, priority: .medium,
            classification: nil, doNotChange: false, tags: [], status: .confirmed
        )
        let result = ReadabilityDiagnostics().run(on: makeProject(annotations: [ann]))
        XCTAssertEqual(codes(result).filter { $0 == "type-required-field" }.count, 1)
        XCTAssertEqual(result.first?.code, "type-required-field")
    }

    /// Inspector で trigger だけ選んだ（action が空の）behaviorSpec も欠落扱い。action を入れると解消する。
    func testTypeRequiredField_Behavior_EmptyAction_FiresUntilActionSet() {
        var ann = Annotation(
            id: "A1", type: .behavior, mode: .single,
            targetRect: RectValue(x: 0, y: 0, width: 100, height: 100),
            beforeRect: nil, afterRect: nil, callout: nil,
            instruction: "Handle click.",
            before: nil, after: nil, priority: .medium,
            classification: nil, doNotChange: false, tags: [], status: .confirmed
        )
        ann.behaviorSpec = BehaviorSpec(trigger: .submit, condition: nil, action: "  ")
        XCTAssertEqual(codes(ReadabilityDiagnostics().run(on: makeProject(annotations: [ann])))
            .filter { $0 == "type-required-field" }.count, 1)

        ann.behaviorSpec?.action = "Show an inline error"
        XCTAssertTrue(ReadabilityDiagnostics().run(on: makeProject(annotations: [ann]))
            .filter { $0.code == "type-required-field" }.isEmpty)
    }

    /// type==.constraint で doNotChange==false → type-required-field 1 件。
    func testTypeRequiredField_ConstraintType_DoNotChangeFalse_FiresWarning() {
        let ann = Annotation(
            id: "A1", type: .constraint, mode: .single,
            targetRect: RectValue(x: 0, y: 0, width: 100, height: 100),
            beforeRect: nil, afterRect: nil, callout: nil,
            instruction: "Something.",
            before: nil, after: nil, priority: .medium,
            classification: nil, doNotChange: false, tags: [], status: .confirmed
        )
        let result = ReadabilityDiagnostics().run(on: makeProject(annotations: [ann]))
        XCTAssertEqual(codes(result).filter { $0 == "type-required-field" }.count, 1)
    }

    /// candidate 注釈は type-required-field の対象外（診断されない）。
    func testTypeRequiredField_CandidateStatus_NoDiagnostic() {
        let ann = Annotation(
            id: "A1", type: .move, mode: .single,
            targetRect: RectValue(x: 0, y: 0, width: 100, height: 100),
            beforeRect: nil, afterRect: nil, callout: nil,
            instruction: "Move it.",
            before: nil, after: nil, priority: .medium,
            classification: nil, doNotChange: false, tags: [], status: .candidate
        )
        let result = ReadabilityDiagnostics().run(on: makeProject(annotations: [ann]))
        XCTAssertTrue(result.isEmpty, "candidate annotation must not raise any diagnostic")
    }

    // MARK: - constraint-conflict (warning)

    /// doNotChange の rect が change の targetRect と重複 → constraint-conflict 1 件、ID 昇順。
    func testConstraintConflict_OverlappingRects_FiresWarning() {
        // constraint(doNotChange=true): (0,0,100,100)
        // change(doNotChange=false):    (50,50,100,100)  → 重なり面積あり
        let constraint = makeAnnotation(id: "C1",
                                        rect: RectValue(x: 0, y: 0, width: 100, height: 100),
                                        doNotChange: true)
        let change = Annotation(
            id: "A1", type: .layout, mode: .single,
            targetRect: RectValue(x: 50, y: 50, width: 100, height: 100),
            beforeRect: nil, afterRect: nil, callout: nil,
            instruction: "Do the thing.",
            before: nil, after: nil, priority: .medium,
            classification: nil, doNotChange: false, tags: [], status: .confirmed
        )
        let result = ReadabilityDiagnostics().run(on: makeProject(annotations: [constraint, change]))
        let conflicts = result.filter { $0.code == "constraint-conflict" }
        XCTAssertEqual(conflicts.count, 1)
        XCTAssertEqual(conflicts.first?.severity, .warning)
        XCTAssertEqual(conflicts.first?.annotationID, "C1",
                       "constraint-conflict annotationID must be the constraint's id")
    }

    /// 複数の conflict がある場合、(constraint.id, change.id) が ID 昇順で決定的に列挙される。
    func testConstraintConflict_MultipleConflicts_DeterministicOrder() {
        // constraints: C1, C2 — changes: A1, A2 — C1∩A1, C1∩A2, C2∩A1 の 3 件が重複
        let r = RectValue(x: 0, y: 0, width: 100, height: 100)
        let c1 = makeAnnotation(id: "C1", rect: r, doNotChange: true)
        let c2 = makeAnnotation(id: "C2", rect: r, doNotChange: true)
        let a1 = Annotation(
            id: "A1", type: .layout, mode: .single, targetRect: r,
            beforeRect: nil, afterRect: nil, callout: nil,
            instruction: "Change.", before: nil, after: nil, priority: .medium,
            classification: nil, doNotChange: false, tags: [], status: .confirmed
        )
        let a2 = Annotation(
            id: "A2", type: .spacing, mode: .single, targetRect: r,
            beforeRect: nil, afterRect: nil, callout: nil,
            instruction: "Adjust.", before: nil, after: nil, priority: .medium,
            classification: nil, doNotChange: false, tags: [], status: .confirmed
        )
        let result = ReadabilityDiagnostics().run(on: makeProject(annotations: [c2, c1, a2, a1]))
        let conflicts = result.filter { $0.code == "constraint-conflict" }
        // C1→A1, C1→A2, C2→A1, C2→A2 の 4 件が constraint.id 昇順・change.id 昇順で列挙される。
        XCTAssertEqual(conflicts.count, 4)
        XCTAssertEqual(conflicts.map { $0.annotationID ?? "" }, ["C1", "C1", "C2", "C2"],
                       "conflicts must be enumerated with constraint ids in ascending order")
    }

    /// 境界接触のみ（重なり面積ゼロ）では constraint-conflict は発生しない。
    func testConstraintConflict_EdgeTouchOnly_NoDiagnostic() {
        // constraint の右辺 x=100 == change の左辺 x=100 → 接触のみ、面積なし
        let constraint = makeAnnotation(id: "C1",
                                        rect: RectValue(x: 0, y: 0, width: 100, height: 100),
                                        doNotChange: true)
        let change = Annotation(
            id: "A1", type: .layout, mode: .single,
            targetRect: RectValue(x: 100, y: 0, width: 100, height: 100),
            beforeRect: nil, afterRect: nil, callout: nil,
            instruction: "Do the thing.",
            before: nil, after: nil, priority: .medium,
            classification: nil, doNotChange: false, tags: [], status: .confirmed
        )
        let result = ReadabilityDiagnostics().run(on: makeProject(annotations: [constraint, change]))
        XCTAssertTrue(result.filter { $0.code == "constraint-conflict" }.isEmpty,
                      "edge-touch must not produce a constraint-conflict")
    }

    /// 同じ座標空間の rect 同士だけを比べる。before と after、別 variant の rect は重なって見えても
    /// 別画像なので conflict にしない。同じ variantKey の rect が複数あれば最後の rect で判定する。
    func testConstraintConflict_ComparesOnlySameSpaceAndUsesLastRectPerVariantKey() {
        let overlapping = RectValue(x: 0, y: 0, width: 100, height: 100)
        let elsewhere = RectValue(x: 1000, y: 1000, width: 50, height: 50)
        func annotation(_ id: String, doNotChange: Bool, before: RectValue? = nil, after: RectValue? = nil,
                        variants: [(String, RectValue)]? = nil) -> Annotation {
            Annotation(
                id: id, type: doNotChange ? .constraint : .layout, mode: .variants,
                targetRect: nil, beforeRect: before, afterRect: after, callout: nil,
                instruction: "Instruction.", before: nil, after: nil, priority: .medium,
                classification: nil, doNotChange: doNotChange, tags: [], status: .confirmed,
                variantRects: variants?.map { VariantRect(variantKey: $0.0, rect: $0.1, callout: nil) }
            )
        }
        let annotations = [
            // before と after は別画像: 重ならない。
            annotation("C1", doNotChange: true, before: overlapping),
            annotation("A1", doNotChange: false, after: overlapping),
            // 別 variant 同士は比べない。v1 は最後の rect が重なるため conflict。
            annotation("C2", doNotChange: true, variants: [("v2", overlapping), ("v1", elsewhere), ("v1", overlapping)]),
            annotation("A2", doNotChange: false, variants: [("v1", overlapping), ("v3", overlapping)]),
            // 最初の rect は重なるが、同じキーの最後の rect は重ならない → conflict にしない。
            annotation("C3", doNotChange: true, variants: [("v3", overlapping), ("v3", elsewhere)]),
            // rect を持たない制約は比べない。
            annotation("C4", doNotChange: true)
        ]
        let result = ReadabilityDiagnostics().run(on: makeProject(annotations: annotations))
        let conflicts = result.filter { $0.code == "constraint-conflict" }
        XCTAssertEqual(conflicts.map(\.annotationID), ["C2"])
        XCTAssertEqual(conflicts.first?.message, "A3 (do-not-change) overlaps change A4 — contradictory instruction.")
    }

    // MARK: - missing-zoom (warning)

    /// 確定済み・非 doNotChange・小さい rect（width=50 < 100）で ZoomInset 無し → missing-zoom 1件。
    func testMissingZoom_FiresOnSmallWidthWithNoZoomInset() {
        let small = makeAnnotation(id: "A1", rect: RectValue(x: 0, y: 0, width: 50, height: 200))
        let result = ReadabilityDiagnostics().run(on: makeProject(annotations: [small]))
        let zooms = result.filter { $0.code == "missing-zoom" }
        XCTAssertEqual(zooms.count, 1)
        XCTAssertEqual(zooms.first?.severity, .warning)
        XCTAssertEqual(zooms.first?.annotationID, "A1")
    }

    /// 確定済み・非 doNotChange・小さい rect（height=50 < 100）で ZoomInset 無し → missing-zoom 1件。
    func testMissingZoom_FiresOnSmallHeightWithNoZoomInset() {
        let small = makeAnnotation(id: "A1", rect: RectValue(x: 0, y: 0, width: 200, height: 50))
        let result = ReadabilityDiagnostics().run(on: makeProject(annotations: [small]))
        let zooms = result.filter { $0.code == "missing-zoom" }
        XCTAssertEqual(zooms.count, 1)
        XCTAssertEqual(zooms.first?.annotationID, "A1")
    }

    /// 小さい rect でも対応 ZoomInset が存在すれば missing-zoom は発生しない。
    func testMissingZoom_SuppressedWhenMatchingZoomInsetExists() {
        let small = makeAnnotation(id: "A1", rect: RectValue(x: 0, y: 0, width: 50, height: 50))
        let zoom = makeZoomInset(id: "Z1", annotationId: "A1")
        let result = ReadabilityDiagnostics().run(on: makeProject(annotations: [small], zoomInsets: [zoom]))
        XCTAssertTrue(result.filter { $0.code == "missing-zoom" }.isEmpty,
                      "missing-zoom must be suppressed when a matching ZoomInset exists")
    }

    /// doNotChange 注釈は missing-zoom の対象外（制約は変更不可なので zoom 不要）。
    func testMissingZoom_SuppressedForDoNotChangeAnnotation() {
        let constraint = makeAnnotation(id: "A1",
                                        rect: RectValue(x: 0, y: 0, width: 50, height: 50),
                                        doNotChange: true)
        let result = ReadabilityDiagnostics().run(on: makeProject(annotations: [constraint]))
        XCTAssertTrue(result.filter { $0.code == "missing-zoom" }.isEmpty,
                      "doNotChange annotation must not raise missing-zoom")
    }

    /// rect が 100×100（閾値と同値）では missing-zoom は発生しない（< 100 のみ発火）。
    func testMissingZoom_DoesNotFireAtExactThreshold() {
        let exact = makeAnnotation(id: "A1", rect: RectValue(x: 0, y: 0, width: 100, height: 100))
        let result = ReadabilityDiagnostics().run(on: makeProject(annotations: [exact]))
        XCTAssertTrue(result.filter { $0.code == "missing-zoom" }.isEmpty,
                      "rect at exactly 100×100 must not trigger missing-zoom")
    }

    /// 確定済みでない（candidate）注釈は missing-zoom の対象外。
    func testMissingZoom_SuppressedForNonConfirmedAnnotation() {
        let candidate = makeAnnotation(id: "A1",
                                       rect: RectValue(x: 0, y: 0, width: 50, height: 50),
                                       status: .candidate)
        let result = ReadabilityDiagnostics().run(on: makeProject(annotations: [candidate]))
        XCTAssertTrue(result.filter { $0.code == "missing-zoom" }.isEmpty,
                      "non-confirmed annotation must not raise missing-zoom")
    }

    // MARK: - too-many-annotations (warning)

    /// 確定済み注釈が 10 件では too-many-annotations は発生しない（> 10 のみ発火）。
    func testTooManyAnnotations_DoesNotFireAtExactly10() {
        // includeSilentConstraint: false — 埋め草注釈を足すと confirmed 数が 11 になり閾値検証が崩れるため無効化する。
        let annotations = (1...10).map { makeAnnotation(id: "A\($0)") }
        let result = ReadabilityDiagnostics().run(on: makeProject(annotations: annotations, includeSilentConstraint: false))
        XCTAssertTrue(result.filter { $0.code == "too-many-annotations" }.isEmpty,
                      "exactly 10 confirmed annotations must not raise too-many-annotations")
    }

    /// 確定済み注釈が 11 件（> 10）で too-many-annotations が 1 件発火する。
    func testTooManyAnnotations_FiresAt11() {
        let annotations = (1...11).map { makeAnnotation(id: "A\($0)") }
        let result = ReadabilityDiagnostics().run(on: makeProject(annotations: annotations, includeSilentConstraint: false))
        let tooMany = result.filter { $0.code == "too-many-annotations" }
        XCTAssertEqual(tooMany.count, 1)
        XCTAssertEqual(tooMany.first?.severity, .warning)
        XCTAssertNil(tooMany.first?.annotationID, "too-many-annotations has no specific annotationID")
    }

    /// candidate 注釈は confirmed 数にカウントされないため、confirmed=10 + candidate=5 でも発火しない。
    func testTooManyAnnotations_CandidatesNotCounted() {
        let confirmed = (1...10).map { makeAnnotation(id: "A\($0)") }
        let candidates = (11...15).map { makeAnnotation(id: "A\($0)", status: .candidate) }
        let result = ReadabilityDiagnostics().run(on: makeProject(annotations: confirmed + candidates, includeSilentConstraint: false))
        XCTAssertTrue(result.filter { $0.code == "too-many-annotations" }.isEmpty,
                      "only confirmed annotations count toward the too-many threshold")
    }

    // MARK: - no-constraint (info — spec 09 の扱いは「任意で確認」)

    /// confirmed 注釈が 1 件以上あるのに doNotChange 制約が 0 件 → no-constraint 1件。
    func testNoConstraint_FiresWhenNoDoNotChangeAnnotationExists() {
        let ann = makeAnnotation(id: "A1")
        let result = ReadabilityDiagnostics().run(on: makeProject(annotations: [ann], includeSilentConstraint: false))
        let diags = result.filter { $0.code == "no-constraint" }
        XCTAssertEqual(diags.count, 1)
        XCTAssertEqual(diags.first?.severity, .info)
        XCTAssertNil(diags.first?.annotationID, "no-constraint has no specific annotationID")
    }

    /// 1 件でも doNotChange 制約があれば no-constraint は発生しない。
    func testNoConstraint_DoesNotFireWhenConstraintExists() {
        let change = makeAnnotation(id: "A1")
        let constraint = makeAnnotation(id: "A2", doNotChange: true)
        let result = ReadabilityDiagnostics().run(on: makeProject(annotations: [change, constraint], includeSilentConstraint: false))
        XCTAssertTrue(result.filter { $0.code == "no-constraint" }.isEmpty,
                      "a doNotChange annotation must suppress no-constraint")
    }

    /// 確定済み注釈が 0 件（candidate のみ）では no-constraint は発生しない。
    func testNoConstraint_DoesNotFireWhenNoConfirmedAnnotations() {
        let candidate = makeAnnotation(id: "A1", status: .candidate)
        let result = ReadabilityDiagnostics().run(on: makeProject(annotations: [candidate], includeSilentConstraint: false))
        XCTAssertTrue(result.filter { $0.code == "no-constraint" }.isEmpty,
                      "no confirmed annotations must not raise no-constraint")
    }

    // MARK: - move-destination-offcanvas (warning)

    private func makeSourceImageProject(width: Int = 400, height: Int = 800, annotations: [Annotation] = []) -> ProjectDocument {
        var project = ProjectDocument.empty()
        project.images = [
            ImageAsset(id: "src", role: .source, path: "images/source.png",
                       width: width, height: height, scale: 2.0, alignmentOffset: nil, variant: nil)
        ]
        project.annotations = annotations
        return project
    }

    private func makeMoveAnnotation(
        id: String,
        targetRect: RectValue? = RectValue(x: 0, y: 0, width: 100, height: 100),
        destinationRect: RectValue? = nil,
        status: AnnotationStatus = .confirmed
    ) -> Annotation {
        Annotation(
            id: id, type: .move, mode: .single,
            targetRect: targetRect, beforeRect: nil, afterRect: nil, callout: nil,
            instruction: "Move it.",
            before: nil, after: nil, priority: .medium,
            classification: nil, doNotChange: false, tags: [], status: status,
            destinationRect: destinationRect
        )
    }

    /// destinationRect が画像右端をはみ出す → move-destination-offcanvas 1件。
    func testMoveDestinationOffcanvas_FiresWhenDestinationExceedsImageBounds() {
        let ann = makeMoveAnnotation(id: "A1", destinationRect: RectValue(x: 350, y: 0, width: 100, height: 50))
        let project = makeSourceImageProject(width: 400, height: 800, annotations: [ann])
        let result = ReadabilityDiagnostics().run(on: project)
        let diags = result.filter { $0.code == "move-destination-offcanvas" }
        XCTAssertEqual(diags.count, 1)
        XCTAssertEqual(diags.first?.severity, .warning)
        XCTAssertEqual(diags.first?.annotationID, "A1")
    }

    /// destinationRect が画像範囲内に収まる場合は move-destination-offcanvas は発生しない。
    func testMoveDestinationOffcanvas_DoesNotFireWhenDestinationWithinBounds() {
        let ann = makeMoveAnnotation(id: "A1", destinationRect: RectValue(x: 100, y: 100, width: 100, height: 50))
        let project = makeSourceImageProject(width: 400, height: 800, annotations: [ann])
        let result = ReadabilityDiagnostics().run(on: project)
        XCTAssertTrue(result.filter { $0.code == "move-destination-offcanvas" }.isEmpty,
                      "destination within bounds must not fire move-destination-offcanvas")
    }

    /// destinationAnchor のみ（destinationRect なし）は絶対座標を持たないため move-destination-offcanvas の対象外。
    func testMoveDestinationOffcanvas_DoesNotFireForAnchorOnly() {
        let ann = Annotation(
            id: "A1", type: .move, mode: .single,
            targetRect: RectValue(x: 0, y: 0, width: 100, height: 100),
            beforeRect: nil, afterRect: nil, callout: nil,
            instruction: "Move into header.",
            before: nil, after: nil, priority: .medium,
            classification: nil, doNotChange: false, tags: [], status: .confirmed,
            destinationAnchor: DestinationAnchor(relativeTo: "header", placement: .insideEnd)
        )
        let project = makeSourceImageProject(width: 400, height: 800, annotations: [ann])
        let result = ReadabilityDiagnostics().run(on: project)
        XCTAssertTrue(result.filter { $0.code == "move-destination-offcanvas" }.isEmpty,
                      "destinationAnchor without destinationRect must not fire move-destination-offcanvas")
    }

    // MARK: - move-arrow-crossing (warning)

    /// 2 つの move 矢印（source中心→destination中心）が X 字型に交差する配置 → move-arrow-crossing 1件。
    func testMoveArrowCrossing_FiresWhenArrowsCross() {
        let a1 = makeMoveAnnotation(
            id: "A1",
            targetRect: RectValue(x: 0, y: 0, width: 100, height: 100),        // center (50,50)
            destinationRect: RectValue(x: 200, y: 200, width: 100, height: 100) // center (250,250)
        )
        let a2 = makeMoveAnnotation(
            id: "A2",
            targetRect: RectValue(x: 200, y: 0, width: 100, height: 100),      // center (250,50)
            destinationRect: RectValue(x: 0, y: 200, width: 100, height: 100)   // center (50,250)
        )
        let result = ReadabilityDiagnostics().run(on: makeProject(annotations: [a1, a2]))
        let diags = result.filter { $0.code == "move-arrow-crossing" }
        XCTAssertEqual(diags.count, 1)
        XCTAssertEqual(diags.first?.severity, .warning)
        XCTAssertEqual(diags.first?.annotationID, "A1", "reported against the lower-id annotation of the crossing pair")
    }

    /// 交差しない平行な移動矢印では move-arrow-crossing は発生しない。
    func testMoveArrowCrossing_DoesNotFireForParallelArrows() {
        let a1 = makeMoveAnnotation(
            id: "A1",
            targetRect: RectValue(x: 0, y: 0, width: 100, height: 100),        // center (50,50)
            destinationRect: RectValue(x: 200, y: 0, width: 100, height: 100)   // center (250,50)
        )
        let a2 = makeMoveAnnotation(
            id: "A2",
            targetRect: RectValue(x: 0, y: 200, width: 100, height: 100),      // center (50,250)
            destinationRect: RectValue(x: 200, y: 200, width: 100, height: 100) // center (250,250)
        )
        let result = ReadabilityDiagnostics().run(on: makeProject(annotations: [a1, a2]))
        XCTAssertTrue(result.filter { $0.code == "move-arrow-crossing" }.isEmpty,
                      "parallel non-intersecting arrows must not fire move-arrow-crossing")
    }

    /// destinationRect の無い move（幾何未確定）は move-arrow-crossing の対象外。
    func testMoveArrowCrossing_DoesNotFireWhenDestinationMissing() {
        let a1 = makeMoveAnnotation(id: "A1", destinationRect: RectValue(x: 200, y: 200, width: 100, height: 100))
        let a2 = makeMoveAnnotation(id: "A2", destinationRect: nil)
        let result = ReadabilityDiagnostics().run(on: makeProject(annotations: [a1, a2]))
        XCTAssertTrue(result.filter { $0.code == "move-arrow-crossing" }.isEmpty,
                      "a move without destinationRect has no geometry to cross")
    }

    // MARK: - ordering: warnings before infos, ties by id ascending

    func testOrdering_WarningsBeforeInfos_ThenIDAscending() {
        // orphan(A3, warning) / empty-instruction(A1, warning) / duplicate(R2, info)
        let a1 = makeAnnotation(id: "A1", instruction: "")            // empty-instruction
        let a2 = makeAnnotation(id: "A2")                            // clean endpoint
        let a3 = makeAnnotation(id: "A3", rect: nil)                 // orphan-annotation
        let project = makeProject(
            annotations: [a1, a2, a3],
            relations: [
                Relation(id: "R1", from: "A1", to: "A2", kind: .matchSize),
                Relation(id: "R2", from: "A1", to: "A2", kind: .matchSize), // duplicate (info)
            ]
        )
        let result = ReadabilityDiagnostics().run(on: project)

        // warning が先（A1 empty, A3 orphan を ID 昇順）→ info（R2 duplicate）。
        XCTAssertEqual(codes(result), ["empty-instruction", "orphan-annotation", "duplicate-relation"])
        XCTAssertEqual(result.map(\.severity), [.warning, .warning, .info])
        XCTAssertEqual(result.map(\.annotationID), ["A1", "A3", "R2"])
    }

    // MARK: - too-many-variants (warning, docs/spec/16)

    private func makeVariantsProject(panelCount: Int, annotations: [Annotation] = []) -> ProjectDocument {
        var project = ProjectDocument.empty()
        project.mode = .variants
        project.images = (0..<panelCount).map { i in
            ImageAsset(id: "v\(i)", role: .source, path: "images/v\(i).png",
                       width: 400, height: 800, scale: 2.0, alignmentOffset: nil,
                       variant: VariantRef(key: "v\(i)", label: "V\(i)"))
        }
        project.annotations = annotations
        return project
    }

    /// パネル数が 4 以下では too-many-variants は発生しない。
    func testTooManyVariants_DoesNotFireAt4() {
        let project = makeVariantsProject(panelCount: 4)
        let result = ReadabilityDiagnostics().run(on: project)
        XCTAssertTrue(result.filter { $0.code == "too-many-variants" }.isEmpty,
                      "4 panels must not trigger too-many-variants")
    }

    /// パネル数が 5（> 4）では too-many-variants が warning で 1 件発火する。
    func testTooManyVariants_FiresAt5() {
        let project = makeVariantsProject(panelCount: 5)
        let result = ReadabilityDiagnostics().run(on: project)
        let diags = result.filter { $0.code == "too-many-variants" }
        XCTAssertEqual(diags.count, 1)
        XCTAssertEqual(diags.first?.severity, .warning)
        XCTAssertNil(diags.first?.annotationID)
    }

    // MARK: - empty-variant (info, docs/spec/16)

    /// variant に rect を持つ注釈が 1 件も無い場合に empty-variant が info で発火する。
    func testEmptyVariant_FiresWhenNoAnnotationHasRectForVariant() {
        // v0 には rect あり、v1 には rect なし。
        let ann = Annotation(
            id: "A1", type: .layout, mode: .variants,
            targetRect: nil, beforeRect: nil, afterRect: nil, callout: nil,
            instruction: "Fix button.",
            before: nil, after: nil, priority: .medium,
            classification: nil, doNotChange: false, tags: [], status: .confirmed,
            variantRects: [
                VariantRect(variantKey: "v0", rect: RectValue(x: 0, y: 0, width: 100, height: 50))
            ]
        )
        let project = makeVariantsProject(panelCount: 2, annotations: [ann])
        let result = ReadabilityDiagnostics().run(on: project)
        let empties = result.filter { $0.code == "empty-variant" }
        XCTAssertEqual(empties.count, 1, "v1 has no annotation rects — must fire empty-variant")
        XCTAssertEqual(empties.first?.severity, .info)
    }

    /// 全 variant に rect がある場合は empty-variant は発生しない。
    func testEmptyVariant_DoesNotFireWhenAllVariantsHaveRects() {
        let ann = Annotation(
            id: "A1", type: .layout, mode: .variants,
            targetRect: nil, beforeRect: nil, afterRect: nil, callout: nil,
            instruction: "Fix button.",
            before: nil, after: nil, priority: .medium,
            classification: nil, doNotChange: false, tags: [], status: .confirmed,
            variantRects: [
                VariantRect(variantKey: "v0", rect: RectValue(x: 0, y: 0, width: 100, height: 50)),
                VariantRect(variantKey: "v1", rect: RectValue(x: 0, y: 0, width: 100, height: 50))
            ]
        )
        let project = makeVariantsProject(panelCount: 2, annotations: [ann])
        let result = ReadabilityDiagnostics().run(on: project)
        XCTAssertTrue(result.filter { $0.code == "empty-variant" }.isEmpty,
                      "all variants covered — must not fire empty-variant")
    }

    // MARK: - dangling-variant-ref (error, docs/spec/16)

    /// 注釈の variantKey が未定義の variant を指す場合に dangling-variant-ref が error で発火する。
    func testDanglingVariantRef_FiresForUndefinedVariantKey() {
        let ann = Annotation(
            id: "A1", type: .layout, mode: .variants,
            targetRect: nil, beforeRect: nil, afterRect: nil, callout: nil,
            instruction: "Fix button.",
            before: nil, after: nil, priority: .medium,
            classification: nil, doNotChange: false, tags: [], status: .confirmed,
            variantRects: [
                VariantRect(variantKey: "v0", rect: RectValue(x: 0, y: 0, width: 100, height: 50)),
                VariantRect(variantKey: "unknown", rect: RectValue(x: 0, y: 0, width: 100, height: 50))
            ]
        )
        let project = makeVariantsProject(panelCount: 2, annotations: [ann])
        let result = ReadabilityDiagnostics().run(on: project)
        let danglings = result.filter { $0.code == "dangling-variant-ref" }
        XCTAssertEqual(danglings.count, 1, "unknown variantKey must fire dangling-variant-ref")
        XCTAssertEqual(danglings.first?.severity, .error)
        XCTAssertEqual(danglings.first?.annotationID, "A1")
    }

    /// 全 variantKey が定義済みであれば dangling-variant-ref は発生しない。
    func testDanglingVariantRef_DoesNotFireForDefinedVariantKeys() {
        let ann = Annotation(
            id: "A1", type: .layout, mode: .variants,
            targetRect: nil, beforeRect: nil, afterRect: nil, callout: nil,
            instruction: "Fix button.",
            before: nil, after: nil, priority: .medium,
            classification: nil, doNotChange: false, tags: [], status: .confirmed,
            variantRects: [
                VariantRect(variantKey: "v0", rect: RectValue(x: 0, y: 0, width: 100, height: 50)),
                VariantRect(variantKey: "v1", rect: RectValue(x: 0, y: 0, width: 100, height: 50))
            ]
        )
        let project = makeVariantsProject(panelCount: 2, annotations: [ann])
        let result = ReadabilityDiagnostics().run(on: project)
        XCTAssertTrue(result.filter { $0.code == "dangling-variant-ref" }.isEmpty,
                      "all variantKeys defined — must not fire dangling-variant-ref")
    }

    // MARK: - variant-instruction-without-rect (error, docs/spec/16)

    /// variantInstructions に rect のない版のエントリがある場合に variant-instruction-without-rect が error で発火する。
    func testVariantInstructionWithoutRect_FiresWhenInstructionKeyHasNoRect() {
        let ann = Annotation(
            id: "A1", type: .layout, mode: .variants,
            targetRect: nil, beforeRect: nil, afterRect: nil, callout: nil,
            instruction: "Fix button.",
            before: nil, after: nil, priority: .medium,
            classification: nil, doNotChange: false, tags: [], status: .confirmed,
            variantRects: [
                // v0 のみ rect を持つ。
                VariantRect(variantKey: "v0", rect: RectValue(x: 0, y: 0, width: 100, height: 50))
            ],
            variantInstructions: [
                // v1 に instruction があるが rect が無い。
                VariantInstruction(variantKey: "v1", instruction: "Override instruction for v1.")
            ]
        )
        let project = makeVariantsProject(panelCount: 2, annotations: [ann])
        let result = ReadabilityDiagnostics().run(on: project)
        let diags = result.filter { $0.code == "variant-instruction-without-rect" }
        XCTAssertEqual(diags.count, 1)
        XCTAssertEqual(diags.first?.severity, .error)
        XCTAssertEqual(diags.first?.annotationID, "A1")
    }

    /// variantInstructions の全エントリが対応 rect を持つ場合は発火しない。
    func testVariantInstructionWithoutRect_DoesNotFireWhenAllKeysHaveRects() {
        let ann = Annotation(
            id: "A1", type: .layout, mode: .variants,
            targetRect: nil, beforeRect: nil, afterRect: nil, callout: nil,
            instruction: "Fix button.",
            before: nil, after: nil, priority: .medium,
            classification: nil, doNotChange: false, tags: [], status: .confirmed,
            variantRects: [
                VariantRect(variantKey: "v0", rect: RectValue(x: 0, y: 0, width: 100, height: 50)),
                VariantRect(variantKey: "v1", rect: RectValue(x: 0, y: 0, width: 100, height: 50))
            ],
            variantInstructions: [
                VariantInstruction(variantKey: "v0", instruction: "Override for v0."),
                VariantInstruction(variantKey: "v1", instruction: "Override for v1.")
            ]
        )
        let project = makeVariantsProject(panelCount: 2, annotations: [ann])
        let result = ReadabilityDiagnostics().run(on: project)
        XCTAssertTrue(result.filter { $0.code == "variant-instruction-without-rect" }.isEmpty,
                      "all instruction keys have rects — must not fire variant-instruction-without-rect")
    }

    // MARK: - severity ordering: error before warning before info

    /// error が warning より前に来ること（severity 順）。
    func testOrdering_ErrorBeforeWarning() {
        // dangling-variant-ref (error) + empty-instruction (warning)
        let ann = Annotation(
            id: "A1", type: .layout, mode: .variants,
            targetRect: nil, beforeRect: nil, afterRect: nil, callout: nil,
            instruction: "",  // empty-instruction (warning)
            before: nil, after: nil, priority: .medium,
            classification: nil, doNotChange: false, tags: [], status: .confirmed,
            variantRects: [
                VariantRect(variantKey: "unknown", rect: RectValue(x: 0, y: 0, width: 100, height: 50)) // dangling-variant-ref (error)
            ]
        )
        let project = makeVariantsProject(panelCount: 1, annotations: [ann])
        let result = ReadabilityDiagnostics().run(on: project)
        let errorDiags = result.filter { $0.severity == .error }
        let warnDiags  = result.filter { $0.severity == .warning }
        XCTAssertFalse(errorDiags.isEmpty, "must have at least one error diagnostic")
        XCTAssertFalse(warnDiags.isEmpty,  "must have at least one warning diagnostic")
        let firstError   = try! XCTUnwrap(result.firstIndex { $0.severity == .error })
        let firstWarning = try! XCTUnwrap(result.firstIndex { $0.severity == .warning })
        XCTAssertLessThan(firstError, firstWarning, "error diagnostics must come before warning diagnostics")
    }
}

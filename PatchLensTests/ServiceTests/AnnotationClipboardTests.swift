import XCTest
import CoreGraphics
@testable import PatchLens

/// 変更のコピー＆ペースト（docs/spec/07）。座標の写し方、ID・参照の付け替え、近似の扱い、不正な入力。
final class AnnotationClipboardTests: XCTestCase {

    // MARK: Fixtures

    private func asset(_ id: String, _ role: ImageAsset.Role, _ w: Int, _ h: Int, variant: (String, String)? = nil) -> ImageAsset {
        ImageAsset(id: id, role: role, path: "/tmp/\(id).png", width: w, height: h, scale: 1,
                   alignmentOffset: nil, variant: variant.map { VariantRef(key: $0.0, label: $0.1) })
    }

    private func single(_ w: Int = 400, _ h: Int = 300) -> ProjectDocument {
        var project = ProjectDocument.empty()
        project.images = [asset("current", .source, w, h)]
        return project
    }

    private func beforeAfter(_ w: Int = 400, _ h: Int = 300) -> ProjectDocument {
        var project = ProjectDocument.empty()
        project.mode = .beforeAfter
        project.images = [asset("before", .before, w, h), asset("after", .after, w, h)]
        return project
    }

    private func variants(_ panels: [(String, String, Int, Int)]) -> ProjectDocument {
        var project = ProjectDocument.empty()
        project.mode = .variants
        project.images = panels.map { asset($0.0, .source, $0.2, $0.3, variant: ($0.0, $0.1)) }
        return project
    }

    private func change(_ id: String, mode: ProjectMode = .single, rect: RectValue? = RectValue(x: 40, y: 30, width: 80, height: 20),
                        status: AnnotationStatus = .confirmed, doNotChange: Bool = false) -> Annotation {
        Annotation(id: id, type: doNotChange ? .constraint : .spacing, mode: mode,
                   targetRect: mode == .single ? rect : nil,
                   beforeRect: mode == .beforeAfter ? rect : nil, afterRect: nil, callout: nil,
                   instruction: "Instruction \(id)", before: nil, after: nil, priority: .high,
                   classification: nil, doNotChange: doNotChange, tags: ["tag"], status: status,
                   visibleText: ["Sign in"])
    }

    private func roundTrip(_ clip: AnnotationClipboard.Clip) throws -> AnnotationClipboard.Clip {
        try AnnotationClipboard.decode(AnnotationClipboard.encode(clip))
    }

    // MARK: Copy

    func testClipKeepsProjectOrderAndOnlyRelationsBetweenCopiedChanges() throws {
        var source = single()
        source.annotations = [change("A1"), change("A2"), change("A3")]
        source.annotationSeq = 3
        source.relations = [Relation(id: "R1", from: "A1", to: "A3", kind: .align, axis: .top, note: nil),
                            Relation(id: "R2", from: "A1", to: "A2", kind: .matchSize, axis: nil, note: nil)]
        let clip = try XCTUnwrap(AnnotationClipboard.clip(of: ["A3", "A1"], in: source))
        XCTAssertEqual(clip.annotations.map(\.id), ["A1", "A3"])
        XCTAssertEqual(clip.relations.map(\.id), ["R1"])
        XCTAssertEqual(clip.panels, [AnnotationClipboard.Panel(key: "target", label: nil, width: 400, height: 300)])
        XCTAssertNil(AnnotationClipboard.clip(of: ["missing"], in: source))
    }

    func testPlainTextIsReadableOutsidePatchLens() throws {
        var source = single()
        source.annotations = [change("A1"), change("A2", doNotChange: true)]
        source.annotations[0].instruction = "Increase\n  padding"
        let clip = try XCTUnwrap(AnnotationClipboard.clip(of: ["A1", "A2"], in: source))
        XCTAssertEqual(AnnotationClipboard.plainText(of: clip, labels: ["A1": "A1", "A2": "A2"]),
                       "A1 (Spacing): Increase padding — visible text: \"Sign in\"\nA2 (Do not change): Instruction A2 — visible text: \"Sign in\"")
    }

    // MARK: Paste — same mode

    func testPasteIntoAnotherProjectWithSameSizeKeepsPositionsStatusAndContent() throws {
        var source = single()
        source.annotations = [change("A1"), change("A2", doNotChange: true)]
        source.relations = [Relation(id: "R1", from: "A1", to: "A2", kind: .align, axis: .left, note: "same edge")]
        let clip = try roundTrip(try XCTUnwrap(AnnotationClipboard.clip(of: ["A1", "A2"], in: source)))

        var destination = single()
        destination.annotations = [change("A1")]
        destination.annotationSeq = 7
        destination.relations = [Relation(id: "R1", from: "A1", to: "A1", kind: .align, axis: .top, note: nil)]
        let summary = try AnnotationClipboard.paste(clip, into: &destination)

        XCTAssertEqual(summary.pastedIDs, ["A8", "A9"])
        XCTAssertEqual(destination.annotationSeq, 9)
        XCTAssertEqual(summary.approximatedCount, 0)
        let pasted = destination.annotations.suffix(2)
        XCTAssertEqual(pasted.map(\.targetRect), [RectValue(x: 40, y: 30, width: 80, height: 20), RectValue(x: 40, y: 30, width: 80, height: 20)])
        XCTAssertEqual(pasted.map(\.status), [.confirmed, .confirmed])
        XCTAssertEqual(pasted.last?.doNotChange, true)
        XCTAssertEqual(pasted.first?.visibleText, ["Sign in"])
        XCTAssertEqual(pasted.first?.tags, ["tag"])
        XCTAssertEqual(destination.relations.last, Relation(id: "R2", from: "A8", to: "A9", kind: .align, axis: .left, note: "same edge"))
        XCTAssertEqual(summary.relationCount, 1)
    }

    func testRetinaToNonRetinaScalesUniformlyAndKeepsStatus() throws {
        var source = single(800, 600)
        var a = change("A1", rect: RectValue(x: 100, y: 60, width: 200, height: 40))
        a.callout = Callout(labelPosition: PointValue(x: 10, y: 10), arrowStart: PointValue(x: 20, y: 20), arrowEnd: PointValue(x: 100, y: 60))
        a.type = .move
        a.destinationRect = RectValue(x: 100, y: 200, width: 200, height: 40)
        a.moveDelta = MoveDelta(dx: 0, dy: 140)
        source.annotations = [a]
        let clip = try XCTUnwrap(AnnotationClipboard.clip(of: ["A1"], in: source))
        var destination = single(400, 300)
        let summary = try AnnotationClipboard.paste(clip, into: &destination)
        let pasted = try XCTUnwrap(destination.annotations.first)
        XCTAssertEqual(pasted.targetRect, RectValue(x: 50, y: 30, width: 100, height: 20))
        XCTAssertEqual(pasted.destinationRect, RectValue(x: 50, y: 100, width: 100, height: 20))
        XCTAssertEqual(pasted.moveDelta, MoveDelta(dx: 0, dy: 70))
        XCTAssertEqual(pasted.callout?.arrowEnd, PointValue(x: 50, y: 30))
        XCTAssertEqual(pasted.status, .confirmed)
        XCTAssertEqual(summary.approximatedCount, 0)
    }

    func testDifferentAspectRatioMarksChangesNeedsWorkAndKeepsThemInsideTheImage() throws {
        var source = single(400, 300)
        var excluded = change("A2", rect: RectValue(x: 300, y: 250, width: 100, height: 50), status: .ignored)
        excluded.exclusionReason = "Later"
        source.annotations = [change("A1"), excluded]
        let clip = try XCTUnwrap(AnnotationClipboard.clip(of: ["A1", "A2"], in: source))
        var destination = single(400, 600)
        let summary = try AnnotationClipboard.paste(clip, into: &destination)
        XCTAssertEqual(summary.approximatedCount, 2)
        XCTAssertEqual(destination.annotations.map(\.status), [.candidate, .candidate])
        XCTAssertNil(destination.annotations[1].exclusionReason)
        XCTAssertEqual(destination.annotations[0].targetRect, RectValue(x: 40, y: 60, width: 80, height: 40))
        XCTAssertTrue(summary.message.contains("marked Needs work"), summary.message)
    }

    func testScaledRectThatLeavesTheImageIsPulledInsideAndMarkedApproximate() throws {
        var source = single(400, 300)
        source.annotations = [change("A1", rect: RectValue(x: 380, y: 10, width: 60, height: 20))]
        let clip = try XCTUnwrap(AnnotationClipboard.clip(of: ["A1"], in: source))
        var destination = single(200, 150)
        let summary = try AnnotationClipboard.paste(clip, into: &destination)
        XCTAssertEqual(destination.annotations[0].targetRect, RectValue(x: 170, y: 5, width: 30, height: 10))
        XCTAssertEqual(summary.approximatedCount, 1)
        XCTAssertEqual(destination.annotations[0].status, .candidate)
    }

    func testSameSizeKeepsRectsThatAlreadyExtendPastTheImage() throws {
        var source = single(400, 300)
        source.annotations = [change("A1", rect: RectValue(x: -10, y: 280, width: 50, height: 40))]
        let clip = try XCTUnwrap(AnnotationClipboard.clip(of: ["A1"], in: source))
        var destination = single(400, 300)
        let summary = try AnnotationClipboard.paste(clip, into: &destination)
        XCTAssertEqual(destination.annotations[0].targetRect, RectValue(x: -10, y: 280, width: 50, height: 40))
        XCTAssertEqual(summary.approximatedCount, 0)
    }

    func testPastingIntoTheSameProjectOffsetsLikeDuplicateButKeepsStatus() throws {
        var project = single()
        project.annotations = [change("A1")]
        project.annotationSeq = 1
        let clip = try XCTUnwrap(AnnotationClipboard.clip(of: ["A1"], in: project))
        let summary = try AnnotationClipboard.paste(clip, into: &project)
        XCTAssertEqual(summary.pastedIDs, ["A2"])
        XCTAssertEqual(project.annotations[1].targetRect, RectValue(x: 40 + AnnotationBatchEditor.duplicateStep,
                                                                   y: 30 + AnnotationBatchEditor.duplicateStep, width: 80, height: 20))
        XCTAssertEqual(project.annotations[1].status, .confirmed)
    }

    // MARK: Paste — across modes

    func testSingleToBeforeAfterPlacesRectsOnBeforeAndSkipsSingleOnlyShapes() throws {
        var source = single(400, 300)
        var arrow = change("A2")
        arrow.shape = .arrow
        source.annotations = [change("A1"), arrow]
        let clip = try XCTUnwrap(AnnotationClipboard.clip(of: ["A1", "A2"], in: source))
        var destination = beforeAfter(800, 600)
        let summary = try AnnotationClipboard.paste(clip, into: &destination)
        XCTAssertEqual(summary.pastedIDs.count, 1)
        XCTAssertEqual(summary.skippedCount, 1)
        let pasted = destination.annotations[0]
        XCTAssertEqual(pasted.mode, .beforeAfter)
        XCTAssertNil(pasted.targetRect)
        XCTAssertEqual(pasted.beforeRect, RectValue(x: 80, y: 60, width: 160, height: 40))
        XCTAssertNil(pasted.afterRect)
    }

    func testBeforeAfterToSinglePrefersTheBeforePosition() throws {
        var source = beforeAfter(400, 300)
        var both = change("A1", mode: .beforeAfter)
        both.afterRect = RectValue(x: 0, y: 0, width: 10, height: 10)
        var afterOnly = change("A2", mode: .beforeAfter, rect: nil)
        afterOnly.afterRect = RectValue(x: 5, y: 5, width: 10, height: 10)
        source.annotations = [both, afterOnly]
        let clip = try XCTUnwrap(AnnotationClipboard.clip(of: ["A1", "A2"], in: source))
        var destination = single(400, 300)
        _ = try AnnotationClipboard.paste(clip, into: &destination)
        XCTAssertEqual(destination.annotations.map(\.targetRect),
                       [RectValue(x: 40, y: 30, width: 80, height: 20), RectValue(x: 5, y: 5, width: 10, height: 10)])
        XCTAssertTrue(destination.annotations.allSatisfy { $0.beforeRect == nil && $0.afterRect == nil && $0.mode == .single })
    }

    func testVariantsMatchPanelsByKeyThenLabelAndDropUnmatchedPanels() throws {
        var source = variants([("web", "Web", 1200, 800), ("ios", "iOS", 390, 844), ("android", "Android", 412, 915)])
        var a = change("A1", mode: .variants, rect: nil)
        a.variantRects = [VariantRect(variantKey: "web", rect: RectValue(x: 100, y: 100, width: 200, height: 40), callout: nil),
                          VariantRect(variantKey: "ios", rect: RectValue(x: 10, y: 10, width: 100, height: 20), callout: nil),
                          VariantRect(variantKey: "android", rect: RectValue(x: 10, y: 10, width: 100, height: 20), callout: nil)]
        a.variantInstructions = [VariantInstruction(variantKey: "ios", instruction: "Use SF Symbols"),
                                 VariantInstruction(variantKey: "android", instruction: "Use Material icons")]
        source.annotations = [a]
        let clip = try XCTUnwrap(AnnotationClipboard.clip(of: ["A1"], in: source))
        var destination = variants([("web", "Web", 2400, 1600), ("v2", "IOS", 390, 844)])
        let summary = try AnnotationClipboard.paste(clip, into: &destination)
        let pasted = destination.annotations[0]
        XCTAssertEqual(pasted.variantRects?.map(\.variantKey), ["web", "v2"])
        XCTAssertEqual(pasted.variantRects?.first?.rect, RectValue(x: 200, y: 200, width: 400, height: 80))
        XCTAssertEqual(pasted.variantInstructions, [VariantInstruction(variantKey: "v2", instruction: "Use SF Symbols")])
        XCTAssertEqual(summary.droppedReferenceCount, 2) // android rect + android instruction
        XCTAssertEqual(pasted.status, .confirmed)
    }

    func testVariantsWithNoMatchingPanelAreSkippedAndNothingChanges() throws {
        var source = variants([("web", "Web", 100, 100)])
        var a = change("A1", mode: .variants, rect: nil)
        a.variantRects = [VariantRect(variantKey: "web", rect: RectValue(x: 1, y: 1, width: 10, height: 10), callout: nil)]
        source.annotations = [a]
        let clip = try XCTUnwrap(AnnotationClipboard.clip(of: ["A1"], in: source))
        var destination = variants([("app", "App", 100, 100)])
        let before = destination
        XCTAssertThrowsError(try AnnotationClipboard.paste(clip, into: &destination)) { error in
            XCTAssertEqual(error as? AnnotationClipboard.PasteError, .nothingToPaste(skipped: 1))
        }
        XCTAssertEqual(destination, before)
    }

    func testVariantsAndOtherModesDoNotMix() throws {
        var source = single()
        source.annotations = [change("A1")]
        let clip = try XCTUnwrap(AnnotationClipboard.clip(of: ["A1"], in: source))
        var destination = variants([("web", "Web", 100, 100)])
        XCTAssertThrowsError(try AnnotationClipboard.paste(clip, into: &destination)) { error in
            XCTAssertEqual(error as? AnnotationClipboard.PasteError, .incompatibleModes(from: .single, to: .variants))
        }
    }

    // MARK: References

    func testDestinationAnchorIsRemappedOrDropped() throws {
        var source = single()
        var mover = change("A2")
        mover.type = .move
        mover.destinationAnchor = DestinationAnchor(relativeTo: "A1", placement: .below)
        var orphan = change("A3")
        orphan.type = .move
        orphan.destinationAnchor = DestinationAnchor(relativeTo: "A9", placement: .above)
        source.annotations = [change("A1"), mover, orphan]
        source.relations = [Relation(id: "R1", from: "A1", to: "A9", kind: .align, axis: .top, note: nil)]
        let clip = try XCTUnwrap(AnnotationClipboard.clip(of: ["A1", "A2", "A3"], in: source))
        var destination = single()
        destination.annotationSeq = 4
        let summary = try AnnotationClipboard.paste(clip, into: &destination)
        XCTAssertEqual(destination.annotations[1].destinationAnchor?.relativeTo, "A5")
        XCTAssertNil(destination.annotations[2].destinationAnchor)
        XCTAssertEqual(summary.droppedReferenceCount, 1)
        XCTAssertTrue(destination.relations.isEmpty, "R1 points at an annotation that was not copied")
    }

    func testAnnotationIDLimitStopsWithoutChangingTheProject() throws {
        var source = single()
        source.annotations = [change("A1")]
        let clip = try XCTUnwrap(AnnotationClipboard.clip(of: ["A1"], in: source))
        var destination = single()
        destination.annotationSeq = Int.max
        let before = destination
        XCTAssertThrowsError(try AnnotationClipboard.paste(clip, into: &destination)) { error in
            XCTAssertEqual(error as? AnnotationClipboard.PasteError, .annotationLimitReached)
        }
        XCTAssertEqual(destination, before)
    }

    // MARK: Untrusted pasteboard data

    func testDecodeRejectsMalformedNewerOversizedAndDuplicateData() throws {
        XCTAssertThrowsError(try AnnotationClipboard.decode(Data("not json".utf8))) {
            XCTAssertEqual($0 as? AnnotationClipboard.PasteError, .unreadable)
        }
        XCTAssertThrowsError(try AnnotationClipboard.decode(Data(#"{"formatVersion":2}"#.utf8))) {
            XCTAssertEqual($0 as? AnnotationClipboard.PasteError, .unsupportedVersion(2))
        }
        XCTAssertThrowsError(try AnnotationClipboard.decode(Data(repeating: 32, count: AnnotationClipboard.maxPayloadBytes + 1))) {
            XCTAssertEqual($0 as? AnnotationClipboard.PasteError, .tooLarge)
        }
        var source = single()
        source.annotations = [change("A1")]
        var clip = try XCTUnwrap(AnnotationClipboard.clip(of: ["A1"], in: source))
        clip.annotations.append(clip.annotations[0])
        XCTAssertThrowsError(try AnnotationClipboard.decode(AnnotationClipboard.encode(clip))) {
            XCTAssertEqual($0 as? AnnotationClipboard.PasteError, .unreadable)
        }
        clip.annotations = Array(repeating: clip.annotations[0], count: AnnotationClipboard.maxAnnotations + 1)
            .enumerated().map { var a = $0.element; a.id = "A\($0.offset + 1)"; return a }
        XCTAssertThrowsError(try AnnotationClipboard.decode(AnnotationClipboard.encode(clip))) {
            XCTAssertEqual($0 as? AnnotationClipboard.PasteError, .tooLarge)
        }
    }

    func testPastedProjectSurvivesSaveFormatRoundTrip() throws {
        var source = beforeAfter(800, 600)
        source.annotations = [change("A1", mode: .beforeAfter)]
        let clip = try XCTUnwrap(AnnotationClipboard.clip(of: ["A1"], in: source))
        var destination = single(400, 300)
        _ = try AnnotationClipboard.paste(clip, into: &destination)
        let data = try JSONEncoder().encode(destination)
        XCTAssertEqual(try JSONDecoder().decode(ProjectDocument.self, from: data), destination)
    }
}

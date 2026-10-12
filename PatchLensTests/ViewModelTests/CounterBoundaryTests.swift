import XCTest
import CoreGraphics
@testable import PatchLens

/// 外部プロジェクトが最大整数の ID / round を持っていても、編集と保存を継続できることを確認する。
final class CounterBoundaryTests: XCTestCase {
    private let mapper = CoordinateMapper(viewOrigin: .zero, zoom: 1, imageScale: 1)
    private let start = CGPoint(x: 10, y: 10)
    private let end = CGPoint(x: 50, y: 40)
    private let viewRect = CGRect(x: 10, y: 10, width: 40, height: 30)

    @MainActor
    func testAnnotationGeneratorReturnsLastIDThenStops() {
        var project = ProjectDocument.empty()
        project.annotationSeq = Int.max - 1
        let vm = ProjectViewModel(project: project)

        XCTAssertTrue(vm.canCreateAnnotation)
        XCTAssertEqual(vm.nextAnnotationID(), "A\(Int.max)")
        XCTAssertEqual(vm.project.annotationSeq, Int.max)
        XCTAssertFalse(vm.canCreateAnnotation)
        let exhausted = vm.project
        XCTAssertNil(vm.nextAnnotationID())
        XCTAssertEqual(vm.project, exhausted)
    }

    @MainActor
    func testEveryAnnotationCreationAPIRefusesExhaustionWithoutMutation() {
        let group = diffGroup("D1")
        let factories: [(name: String, mode: ProjectMode, create: (ProjectViewModel) -> Annotation?)] = [
            ("rectangle view", .single, { $0.addRectangleAnnotation(viewRect: self.viewRect, mapper: self.mapper) }),
            ("rectangle points", .beforeAfter, { $0.addRectangleAnnotation(from: self.start, to: self.end, mapper: self.mapper, rectRole: .before) }),
            ("constraint", .single, { $0.addConstraintAnnotation(from: self.start, to: self.end, mapper: self.mapper) }),
            ("pin", .beforeAfter, { $0.addPinAnnotation(atViewPoint: self.start, mapper: self.mapper, rectRole: .after) }),
            ("arrow", .single, { $0.addArrowAnnotation(from: self.start, to: self.end, mapper: self.mapper) }),
            ("text", .single, { $0.addTextAnnotation(atViewPoint: self.start, mapper: self.mapper) }),
            ("freehand", .single, { $0.addFreehandAnnotation(viewPoints: [self.start, self.end], mapper: self.mapper) }),
            ("move", .variants, { $0.addMoveAnnotation(from: self.start, to: self.end, mapper: self.mapper, rectRole: .variant(key: "v1")) }),
            ("variant view", .variants, { $0.addVariantRectAnnotation(viewRect: self.viewRect, variantKey: "v2", mapper: self.mapper) }),
            ("variant image", .variants, { $0.addVariantRectAnnotation(imageRect: RectValue(x: 10, y: 10, width: 40, height: 30), variantKey: "v2") }),
            ("diff", .beforeAfter, { $0.acceptDiffGroup(group) })
        ]

        for factory in factories {
            var project = ProjectDocument.empty(mode: factory.mode)
            project.annotationSeq = Int.max
            project.annotations = [annotation("A1", mode: factory.mode)]
            project.diffGroups = [group]
            let vm = ProjectViewModel(project: project)
            vm.selectedAnnotationID = "A1"
            vm.requestedInstructionFocusID = "A1"
            vm.pendingRelationFromID = "A1"
            vm.activeVariantKey = "v1"
            let history = vm.history.states

            XCTAssertNil(factory.create(vm), factory.name)
            XCTAssertEqual(vm.project, project, factory.name)
            XCTAssertEqual(vm.selectedAnnotationID, "A1", factory.name)
            XCTAssertEqual(vm.selectedAnnotationIDs, ["A1"], factory.name)
            XCTAssertEqual(vm.requestedInstructionFocusID, "A1", factory.name)
            XCTAssertEqual(vm.pendingRelationFromID, "A1", factory.name)
            XCTAssertEqual(vm.activeVariantKey, "v1", factory.name)
            vm.commitUndoCheckpoint()
            XCTAssertEqual(vm.history.states, history, factory.name)
            XCTAssertFalse(vm.canUndo, factory.name)
            XCTAssertFalse(vm.hasUnsavedChanges, factory.name)
        }
    }

    @MainActor
    func testLastAnnotationSurvivesSaveLoadUndoAndRedoWithoutReusingID() throws {
        var project = ProjectDocument.empty()
        project.annotationSeq = Int.max - 1
        let vm = ProjectViewModel(project: project)
        let last = try XCTUnwrap(vm.addRectangleAnnotation(viewRect: viewRect, mapper: mapper))
        XCTAssertEqual(last.id, "A\(Int.max)")
        vm.commitUndoCheckpoint()

        let package = temporaryPackageURL()
        defer { try? FileManager.default.removeItem(at: package) }
        let store = ProjectStore()
        try store.save(vm.project, to: package)
        let reopened = ProjectViewModel(project: try store.load(from: package))
        XCTAssertEqual(reopened.project.annotations.map(\.id), [last.id])
        XCTAssertEqual(reopened.project.annotationSeq, Int.max)
        XCTAssertNil(reopened.addPinAnnotation(atViewPoint: start, mapper: mapper))

        vm.undo()
        XCTAssertTrue(vm.project.annotations.isEmpty)
        XCTAssertEqual(vm.project.annotationSeq, Int.max, "Undo も使用済み番号を再利用しない")
        XCTAssertTrue(vm.canRedo)
        XCTAssertNil(vm.addRectangleAnnotation(viewRect: viewRect, mapper: mapper))
        vm.redo()
        XCTAssertEqual(vm.project.annotations.map(\.id), [last.id], "失敗した追加で Redo を破棄しない")

        vm.deleteAnnotation(id: last.id)
        XCTAssertNil(vm.nextAnnotationID())
        try store.save(vm.project, to: package)
        let deleted = try store.load(from: package)
        XCTAssertTrue(deleted.annotations.isEmpty)
        XCTAssertEqual(deleted.annotationSeq, Int.max, "最後の注釈の削除後も高水位を保存する")
    }

    @MainActor
    func testAcceptAllStopsAtCapacityAndPreservesRemainingCandidates() {
        var project = ProjectDocument.empty(mode: .beforeAfter)
        project.annotationSeq = Int.max - 1
        var ignored = diffGroup("D2")
        ignored.status = .ignored
        project.diffGroups = [diffGroup("D1"), ignored, diffGroup("D3")]
        let vm = ProjectViewModel(project: project)

        vm.acceptAllDiffGroups()

        XCTAssertEqual(vm.project.annotations.map(\.id), ["A\(Int.max)"])
        XCTAssertEqual(vm.project.diffGroups.map(\.status), [.confirmed, .ignored, .candidate])
        XCTAssertEqual(vm.project.diffGroups[2], project.diffGroups[2])
        XCTAssertEqual(vm.selectedAnnotationID, "A\(Int.max)")
        let exhausted = vm.project
        vm.acceptAllDiffGroups()
        XCTAssertEqual(vm.project, exhausted)
    }

    @MainActor
    func testReusableIDsUseMaximumThenLowestUnusedPositiveNumber() {
        let vm = ProjectViewModel()
        setReusableIDs([1, 3], in: vm)
        XCTAssertEqual(nextReusableIDs(in: vm), ["Z4", "R4", "D4", "C4", "M4"])

        setReusableIDs([1, 3, Int.max], in: vm)
        XCTAssertEqual(nextReusableIDs(in: vm), ["Z2", "R2", "D2", "C2", "M2"])

        setReusableIDs([1, 2, 3, Int.max], in: vm)
        XCTAssertEqual(nextReusableIDs(in: vm), ["Z4", "R4", "D4", "C4", "M4"])
    }

    @MainActor
    func testReusableObjectsCanStillBeCreatedAtAnnotationLimit() throws {
        var project = ProjectDocument.empty()
        project.annotationSeq = Int.max
        project.annotations = [annotation("A1"), annotation("A2", x: 100)]
        let vm = ProjectViewModel(project: project)
        setReusableIDs([1, 3, Int.max], in: vm)
        vm.selectedAnnotationID = "A1"

        XCTAssertEqual(vm.addZoomInset(from: start, to: end, mapper: mapper).id, "Z2")
        XCTAssertEqual(vm.addRedaction(from: start, to: end, mapper: mapper).id, "M2")
        XCTAssertNil(vm.relationTap(atViewPoint: CGPoint(x: 5, y: 5), mapper: mapper))
        let relation = try XCTUnwrap(vm.relationTap(atViewPoint: CGPoint(x: 105, y: 5), mapper: mapper))
        XCTAssertEqual(relation.id, "R2")

        XCTAssertNil(vm.correspondenceDrag(viewRect: viewRect, imageRef: ImageRef(kind: .role, value: "before"), mapper: mapper))
        let correspondence = try XCTUnwrap(vm.correspondenceDrag(
            viewRect: viewRect, imageRef: ImageRef(kind: .role, value: "after"), mapper: mapper
        ))
        XCTAssertEqual(correspondence.id, "C2")
        XCTAssertEqual(vm.nextDirectiveID(), "D2")
        XCTAssertEqual(vm.project.annotationSeq, Int.max)
        XCTAssertEqual(vm.project.annotations.count, 2)
    }

    @MainActor
    func testRoundCanReachMaximumAndReopenWhileFurtherAdvancementIsANoOp() throws {
        let suiteName = "counter-boundary-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        defaults.set(true, forKey: FeatureFlags.Key.conformancePass)
        let flags = FeatureFlags(defaults: defaults)
        var project = ProjectDocument.empty(mode: .beforeAfter)
        project.round = Int.max - 1
        project.annotationSeq = 1
        project.annotations = [annotation("A1", mode: .beforeAfter)]
        project.verdicts = [ConformanceVerdict(annotationID: "A1", verdict: .violated, changedPixelRatio: 0, source: .human)]
        project.verifyImageRef = ImageAsset(
            id: "verify", role: .after,
            path: FileManager.default.temporaryDirectory.appendingPathComponent("missing-\(UUID().uuidString).png").path,
            width: 100, height: 100, scale: 1, alignmentOffset: nil
        )
        let vm = ProjectViewModel(project: project, featureFlags: flags)
        XCTAssertTrue(vm.canStartFollowUpRound)

        vm.startFollowUpRound()

        XCTAssertEqual(vm.project.round, Int.max)
        XCTAssertEqual(vm.project.roundHistory.last?.round, Int.max - 1)
        XCTAssertNil(vm.project.verifyImageRef)
        XCTAssertTrue(vm.project.verdicts.isEmpty)
        vm.project.verifyImageRef = project.verifyImageRef
        vm.project.verdicts = project.verdicts
        let exhausted = vm.project
        XCTAssertFalse(vm.canStartFollowUpRound)
        vm.startFollowUpRound()
        XCTAssertEqual(vm.project, exhausted)

        let package = temporaryPackageURL()
        defer { try? FileManager.default.removeItem(at: package) }
        let store = ProjectStore()
        try store.save(vm.project, to: package)
        let reopened = ProjectViewModel(project: try store.load(from: package), featureFlags: flags)
        XCTAssertEqual(reopened.project.round, Int.max)
        XCTAssertFalse(reopened.canStartFollowUpRound)
        let saved = reopened.project
        reopened.startFollowUpRound()
        XCTAssertEqual(reopened.project, saved)
        reopened.overrideVerdict(annotationID: "A1", to: .satisfied)
        XCTAssertEqual(reopened.verdict(for: "A1")?.verdict, .satisfied, "最終ラウンドでも既存の判定を編集できる")
    }

    @MainActor
    func testExhaustionDisablesNewToolsButKeepsExistingEditsAndVariantLinks() throws {
        var project = ProjectDocument.empty()
        project.annotationSeq = Int.max
        project.annotations = [annotation("A1")]
        let vm = ProjectViewModel(project: project)
        for tool in [CanvasTool.pin, .rectangle, .arrow, .text, .freehand, .constraint] {
            XCTAssertFalse(vm.canSelectTool(tool))
        }
        for tool in [CanvasTool.select, .move, .pan, .zoomInset, .redaction, .relation, .correspondence] {
            XCTAssertTrue(vm.canSelectTool(tool))
        }
        vm.selectTool(.pin)
        XCTAssertEqual(vm.canvasState.tool, .select)
        vm.updateInstruction("Keep editing.", for: "A1")
        vm.moveAnnotation(id: "A1", viewTranslation: CGSize(width: 8, height: 9), mapper: mapper, enableSnap: false)
        vm.setMoveDestination(toViewPoint: end, for: "A1", mapper: mapper)
        let edited = try XCTUnwrap(vm.project.annotations.first)
        XCTAssertEqual(edited.instruction, "Keep editing.")
        XCTAssertEqual(edited.targetRect?.x, 8)
        XCTAssertEqual(edited.targetRect?.y, 9)
        XCTAssertNotNil(edited.destinationRect)

        project.mode = .variants
        project.annotations = [annotation("A1", mode: .variants)]
        let variants = ProjectViewModel(project: project)
        XCTAssertFalse(variants.canSelectTool(.rectangle))
        variants.selectedAnnotationID = "A1"
        XCTAssertTrue(variants.canSelectTool(.rectangle))
        variants.addOrUpdateVariantRect(annotationID: "A1", variantKey: "v2", viewRect: viewRect, mapper: mapper)
        XCTAssertEqual(variants.selectedAnnotation?.variantRects?.map(\.variantKey), ["v1", "v2"])
        variants.setMoveDestination(toViewPoint: end, for: "A1", mapper: mapper, rectRole: .variant(key: "v2"))
        XCTAssertNotNil(variants.selectedAnnotation?.destinationRect)
        XCTAssertEqual(variants.project.annotations.count, 1)
        XCTAssertEqual(variants.project.annotationSeq, Int.max)
    }

    private func annotation(_ id: String, mode: ProjectMode = .single, x: CGFloat = 0) -> Annotation {
        let rect = RectValue(x: x, y: 0, width: 20, height: 20)
        return Annotation(
            id: id, type: .layout, mode: mode,
            targetRect: mode == .single ? rect : nil,
            beforeRect: mode == .beforeAfter ? rect : nil, afterRect: nil, callout: nil,
            instruction: "Adjust spacing.", before: nil, after: nil,
            priority: .medium, classification: nil, doNotChange: false, tags: [], status: .confirmed,
            variantRects: mode == .variants ? [VariantRect(variantKey: "v1", rect: rect, callout: nil)] : nil
        )
    }

    private func diffGroup(_ id: String) -> DiffGroup {
        DiffGroup(id: id, status: .candidate,
                  beforeRect: RectValue(x: 10, y: 10, width: 20, height: 20), afterRect: nil,
                  diffPixels: 100, classification: "layout", confidence: 0.8)
    }

    @MainActor
    private func setReusableIDs(_ numbers: [Int], in vm: ProjectViewModel) {
        let rect = RectValue(x: 0, y: 0, width: 20, height: 20)
        let endpoint = CorrespondenceEndpoint(imageRef: ImageRef(kind: .role, value: "source"), rect: rect)
        vm.project.zoomInsets = numbers.map {
            ZoomInset(id: "Z\($0)", annotationId: "A1", title: "", beforeCropRect: nil,
                      afterCropRect: rect, variantCropRects: nil, magnification: 2, caption: nil)
        }
        vm.project.relations = numbers.map { Relation(id: "R\($0)", from: "A1", to: "A2", kind: .align) }
        vm.project.directives = numbers.map { ProjectDirective(id: "D\($0)", type: .modernize) }
        vm.project.correspondences = numbers.map {
            Correspondence(id: "C\($0)", reference: endpoint, target: endpoint, parity: .mismatch, instruction: "")
        }
        vm.project.redactions = numbers.map { Redaction(id: "M\($0)", rect: rect, style: .blur, radius: 12) }
    }

    @MainActor
    private func nextReusableIDs(in vm: ProjectViewModel) -> [String] {
        [vm.nextZoomInsetID(), vm.nextRelationID(), vm.nextDirectiveID(), vm.nextCorrespondenceID(), vm.nextRedactionID()]
    }

    private func temporaryPackageURL() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("counter-boundary-\(UUID().uuidString).patchlens")
    }
}

import XCTest
import CoreGraphics
@testable import PatchLens

/// `deleteVariant(key:)` が variant パネルとそれを参照する従属データ（variantRects /
/// variantInstructions / ZoomInset.variantCropRects / Correspondence の端点）を
/// ダングリングなく掃除し、activeVariantKey を補正することの回帰テスト（docs/spec/16,17）。
final class DeleteVariantTests: XCTestCase {

    @MainActor
    private func makeTwoVariantVM() -> ProjectViewModel {
        let vm = ProjectViewModel()
        vm.newProject(mode: .variants)
        vm.project.images = [
            ImageAsset(id: "web", role: .source, path: "/dev/null/web.png", width: 100, height: 80,
                       scale: 1, alignmentOffset: nil, variant: VariantRef(key: "web", label: "Web")),
            ImageAsset(id: "app", role: .source, path: "/dev/null/app.png", width: 60, height: 120,
                       scale: 1, alignmentOffset: nil, variant: VariantRef(key: "app", label: "App"))
        ]
        vm.activeVariantKey = "web"
        return vm
    }

    /// 画像・キャッシュ・activeVariantKey が更新される。残りの先頭へ寄せる。
    @MainActor
    func testDeleteRemovesImageAndRepointsActiveKey() {
        let vm = makeTwoVariantVM()
        vm.deleteVariant(key: "web")

        XCTAssertEqual(vm.variantAssets.map { $0.variant?.key }, ["app"])
        XCTAssertEqual(vm.activeVariantKey, "app", "アクティブパネルが消えたら残りの先頭へ")
        XCTAssertNil(vm.image(forVariantKey: "web"), "削除した variant の画像は引けない")
    }

    /// 注釈の該当 variant の rect / instruction が除かれ、rect が空になった注釈は削除される。
    @MainActor
    func testDeletePrunesVariantRectsAndEmptyAnnotations() {
        let vm = makeTwoVariantVM()
        // A1: web/app 両方に rect → 片方残る。A2: web のみ → 空になり削除される。
        vm.project.annotations = [
            Annotation(id: "A1", type: .layout, mode: .variants, targetRect: nil, beforeRect: nil,
                       afterRect: nil, callout: nil, instruction: "", before: nil, after: nil,
                       priority: .medium, classification: nil, doNotChange: false, tags: [], status: .confirmed,
                       variantRects: [
                           VariantRect(variantKey: "web", rect: RectValue(x: 1, y: 1, width: 5, height: 5), callout: nil),
                           VariantRect(variantKey: "app", rect: RectValue(x: 2, y: 2, width: 5, height: 5), callout: nil)
                       ],
                       variantInstructions: [VariantInstruction(variantKey: "web", instruction: "web only")]),
            Annotation(id: "A2", type: .layout, mode: .variants, targetRect: nil, beforeRect: nil,
                       afterRect: nil, callout: nil, instruction: "", before: nil, after: nil,
                       priority: .medium, classification: nil, doNotChange: false, tags: [], status: .confirmed,
                       variantRects: [
                           VariantRect(variantKey: "web", rect: RectValue(x: 3, y: 3, width: 5, height: 5), callout: nil)
                       ])
        ]

        vm.deleteVariant(key: "web")

        let a1 = vm.project.annotations.first { $0.id == "A1" }
        XCTAssertNotNil(a1, "両版に rect を持つ A1 は残る")
        XCTAssertEqual(a1?.variantRects?.map { $0.variantKey }, ["app"], "web の rect だけ除かれる")
        XCTAssertNil(a1?.variantInstructions, "web の instruction も除かれ空配列は nil 化")
        XCTAssertNil(vm.project.annotations.first { $0.id == "A2" }, "web のみの A2 は空になり削除される")
    }

    /// その variant を端点に持つ Correspondence は削除される。
    @MainActor
    func testDeleteRemovesCorrespondencesTouchingVariant() {
        let vm = makeTwoVariantVM()
        vm.project.correspondences = [
            Correspondence(
                id: "C1",
                reference: CorrespondenceEndpoint(imageRef: ImageRef(kind: .variant, value: "web"),
                                                  rect: RectValue(x: 0, y: 0, width: 5, height: 5)),
                target: CorrespondenceEndpoint(imageRef: ImageRef(kind: .variant, value: "app"),
                                               rect: RectValue(x: 0, y: 0, width: 5, height: 5)),
                parity: .missing, instruction: "x", priority: .high)
        ]
        vm.selectedCorrespondenceID = "C1"

        vm.deleteVariant(key: "web")

        XCTAssertTrue(vm.project.correspondences.isEmpty, "web を端点に持つ C1 は削除される")
        XCTAssertNil(vm.selectedCorrespondenceID, "選択も解除される")
    }

    /// ZoomInset の variantCropRects が除かれ、空になった inset は削除される。
    @MainActor
    func testDeletePrunesZoomInsetVariantCrops() {
        let vm = makeTwoVariantVM()
        vm.project.zoomInsets = [
            ZoomInset(id: "Z1", annotationId: "A1", title: "z", beforeCropRect: nil, afterCropRect: nil,
                      variantCropRects: [VariantCropRect(variantKey: "web", cropRect: RectValue(x: 0, y: 0, width: 4, height: 4))],
                      magnification: 2, caption: nil)
        ]

        vm.deleteVariant(key: "web")

        XCTAssertTrue(vm.project.zoomInsets.isEmpty, "唯一の variant crop が web だった inset は削除される")
    }
    /// 削除前から rect の無い orphan 注釈（removeVariantRect が意図して残したもの）は、
    /// 無関係なパネルの削除で巻き込まれない。
    @MainActor
    func testDeleteKeepsOrphanAnnotationUnrelatedToDeletedPanel() {
        let vm = makeTwoVariantVM()
        vm.project.annotations = [
            Annotation(id: "A1", type: .layout, mode: .variants, targetRect: nil, beforeRect: nil,
                       afterRect: nil, callout: nil, instruction: "keep me", before: nil, after: nil,
                       priority: .medium, classification: nil, doNotChange: false, tags: [], status: .confirmed,
                       variantRects: [
                           VariantRect(variantKey: "web", rect: RectValue(x: 1, y: 1, width: 5, height: 5), callout: nil)
                       ])
        ]
        vm.removeVariantRect(annotationID: "A1", variantKey: "web")
        XCTAssertNotNil(vm.project.annotations.first { $0.id == "A1" }, "前提: rect を外しても注釈は残る")

        vm.deleteVariant(key: "app")

        let a1 = vm.project.annotations.first { $0.id == "A1" }
        XCTAssertEqual(a1?.instruction, "keep me", "app パネルと無関係な orphan 注釈は残る")
    }

    /// サイドバーからのパネル削除は、直前の編集とは別の Undo ステップになる。
    @MainActor
    func testDeleteAsUndoStepKeepsPrecedingEditSeparate() {
        let vm = makeTwoVariantVM()
        vm.commitUndoCheckpoint()
        vm.project.images[1].variant?.label = "iOS"

        vm.deleteVariantAsUndoStep(key: "web")
        XCTAssertEqual(vm.variantAssets.map { $0.variant?.key }, ["app"])

        vm.undo()
        XCTAssertEqual(vm.variantAssets.map { $0.variant?.key }, ["web", "app"], "Undo でパネルが戻る")
        XCTAssertEqual(vm.variantAssets.last?.variant?.label, "iOS", "直前のラベル変更は巻き戻らない")
    }
}

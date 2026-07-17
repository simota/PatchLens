import XCTest
import CoreGraphics
@testable import PatchLens

/// Correspondence 作成・編集・削除の ViewModel ロジックのユニットテスト（docs/spec/17）。
/// - 2段階作成（reference → target）の正常フロー
/// - 自己参照（同一 ImageRef かつほぼ同一 rect）の拒否
/// - ImageRef 判定（mode 別）
/// - pending キャンセル
/// - 削除・parity/instruction/priority 更新
final class CorrespondenceViewModelTests: XCTestCase {

    // MARK: - fixtures

    /// 1:1 zoom / origin=zero のテスト用 CoordinateMapper（ViewCoord ≡ ImageCoord）。
    private func identityMapper() -> CoordinateMapper {
        CoordinateMapper(viewOrigin: .zero, zoom: 1.0, imageScale: 1.0)
    }

    @MainActor
    private func makeVariantsVM() -> ProjectViewModel {
        let vm = ProjectViewModel()
        vm.newProject(mode: .variants)
        let webAsset = ImageAsset(
            id: "v1", role: .source,
            path: "/dev/null/web.png", width: 1440, height: 900, scale: 2,
            variant: VariantRef(key: "v1", label: "Web")
        )
        let appAsset = ImageAsset(
            id: "v2", role: .source,
            path: "/dev/null/app.png", width: 1170, height: 2532, scale: 3,
            variant: VariantRef(key: "v2", label: "App")
        )
        vm.project.images = [webAsset, appAsset]
        vm.project.mode = .variants
        return vm
    }

    // MARK: - 2段階作成（正常フロー）

    @MainActor
    func testCorrespondenceDrag_twoSteps_createsCorrespondence() {
        let vm = makeVariantsVM()
        let mapper = identityMapper()

        // 1段階目: reference
        let refRef = ImageRef(kind: .variant, value: "v1")
        let refRect = CGRect(x: 100, y: 50, width: 200, height: 80)
        let result1 = vm.correspondenceDrag(viewRect: refRect, imageRef: refRef, mapper: mapper)

        XCTAssertNil(result1, "1段階目は Correspondence を返さない")
        XCTAssertNotNil(vm.pendingCorrespondenceReference, "1段階目後に pending が設定される")
        XCTAssertEqual(vm.pendingCorrespondenceReference?.imageRef.value, "v1")
        XCTAssertEqual(vm.pendingCorrespondenceReference?.rect, RectValue(x: 100, y: 50, width: 200, height: 80))

        // 2段階目: target（別パネル）
        let tgtRef = ImageRef(kind: .variant, value: "v2")
        let tgtRect = CGRect(x: 32, y: 900, width: 1106, height: 64)
        let result2 = vm.correspondenceDrag(viewRect: tgtRect, imageRef: tgtRef, mapper: mapper)

        XCTAssertNotNil(result2, "2段階目は Correspondence を返す")
        XCTAssertNil(vm.pendingCorrespondenceReference, "2段階目後に pending は nil")
        XCTAssertEqual(vm.project.correspondences.count, 1)

        let c = vm.project.correspondences[0]
        XCTAssertTrue(c.id.hasPrefix("C"), "ID は C プレフィックス")
        XCTAssertEqual(c.reference.imageRef.value, "v1")
        XCTAssertEqual(c.target.imageRef.value, "v2")
        XCTAssertEqual(c.parity, .mismatch, "デフォルト parity は mismatch")
        XCTAssertEqual(c.instruction, "", "作成直後は instruction 空")
        XCTAssertEqual(vm.selectedCorrespondenceID, c.id)
    }

    // MARK: - 自己参照拒否

    @MainActor
    func testCorrespondenceDrag_selfReference_isRejected() {
        let vm = makeVariantsVM()
        let mapper = identityMapper()

        let ref = ImageRef(kind: .variant, value: "v1")
        let rect = CGRect(x: 100, y: 50, width: 200, height: 80)

        _ = vm.correspondenceDrag(viewRect: rect, imageRef: ref, mapper: mapper)
        // 同一 imageRef・同一 rect で2段階目 → 拒否
        let result = vm.correspondenceDrag(viewRect: rect, imageRef: ref, mapper: mapper)

        XCTAssertNil(result, "自己参照は拒否される")
        XCTAssertNotNil(vm.pendingCorrespondenceReference, "pending は維持される")
        XCTAssertEqual(vm.project.correspondences.count, 0)
    }

    // MARK: - cancelCorrespondence

    @MainActor
    func testCancelCorrespondence_clearsPending() {
        let vm = makeVariantsVM()
        let mapper = identityMapper()

        let ref = ImageRef(kind: .variant, value: "v1")
        _ = vm.correspondenceDrag(viewRect: CGRect(x: 0, y: 0, width: 100, height: 50), imageRef: ref, mapper: mapper)
        XCTAssertNotNil(vm.pendingCorrespondenceReference)

        vm.cancelCorrespondence()
        XCTAssertNil(vm.pendingCorrespondenceReference, "キャンセル後は pending が nil")
    }

    // MARK: - ImageRef 判定（imageRef(forRole:) / imageRef(forVariantKey:)）

    @MainActor
    func testImageRef_forRole_returnsCorrectRef() {
        let vm = ProjectViewModel()
        vm.newProject(mode: .beforeAfter)
        let beforeRef = vm.imageRef(forRole: .before)
        let afterRef = vm.imageRef(forRole: .after)
        XCTAssertEqual(beforeRef, ImageRef(kind: .role, value: "before"))
        XCTAssertEqual(afterRef, ImageRef(kind: .role, value: "after"))
    }

    @MainActor
    func testImageRef_variantsMode_usesVariantKind() {
        let vm = makeVariantsVM()
        vm.activeVariantKey = "v1"
        let ref = vm.imageRef(forVariantKey: nil)
        XCTAssertEqual(ref.kind, .variant)
        XCTAssertEqual(ref.value, "v1")
    }

    @MainActor
    func testImageRef_singleMode_usesSourceRole() {
        let vm = ProjectViewModel()
        vm.newProject(mode: .single)
        let ref = vm.imageRef(forVariantKey: nil)
        XCTAssertEqual(ref.kind, .role)
        XCTAssertEqual(ref.value, "source")
    }

    // MARK: - ID 連番

    @MainActor
    func testNextCorrespondenceID_incrementsCorrectly() {
        let vm = makeVariantsVM()
        let mapper = identityMapper()

        let ref1 = ImageRef(kind: .variant, value: "v1")
        let ref2 = ImageRef(kind: .variant, value: "v2")

        _ = vm.correspondenceDrag(viewRect: CGRect(x: 0, y: 0, width: 100, height: 50), imageRef: ref1, mapper: mapper)
        _ = vm.correspondenceDrag(viewRect: CGRect(x: 200, y: 200, width: 100, height: 50), imageRef: ref2, mapper: mapper)

        _ = vm.correspondenceDrag(viewRect: CGRect(x: 0, y: 0, width: 50, height: 30), imageRef: ref1, mapper: mapper)
        _ = vm.correspondenceDrag(viewRect: CGRect(x: 300, y: 300, width: 50, height: 30), imageRef: ref2, mapper: mapper)

        XCTAssertEqual(vm.project.correspondences.count, 2)
        XCTAssertEqual(vm.project.correspondences[0].id, "C1")
        XCTAssertEqual(vm.project.correspondences[1].id, "C2")
    }

    // MARK: - 削除・更新

    @MainActor
    func testDeleteCorrespondence_removesFromProject() {
        let vm = makeVariantsVM()
        let mapper = identityMapper()

        _ = vm.correspondenceDrag(viewRect: CGRect(x: 0, y: 0, width: 100, height: 50),
                                  imageRef: ImageRef(kind: .variant, value: "v1"), mapper: mapper)
        _ = vm.correspondenceDrag(viewRect: CGRect(x: 200, y: 200, width: 100, height: 50),
                                  imageRef: ImageRef(kind: .variant, value: "v2"), mapper: mapper)

        let id = vm.project.correspondences[0].id
        vm.selectedCorrespondenceID = id
        vm.deleteCorrespondence(id: id)

        XCTAssertEqual(vm.project.correspondences.count, 0)
        XCTAssertNil(vm.selectedCorrespondenceID, "削除後に選択が解除される")
    }

    @MainActor
    func testUpdateCorrespondenceParity_changesValue() {
        let vm = makeVariantsVM()
        let mapper = identityMapper()

        _ = vm.correspondenceDrag(viewRect: CGRect(x: 0, y: 0, width: 100, height: 50),
                                  imageRef: ImageRef(kind: .variant, value: "v1"), mapper: mapper)
        _ = vm.correspondenceDrag(viewRect: CGRect(x: 200, y: 200, width: 100, height: 50),
                                  imageRef: ImageRef(kind: .variant, value: "v2"), mapper: mapper)

        let id = vm.project.correspondences[0].id
        vm.updateCorrespondenceParity(.missing, for: id)
        XCTAssertEqual(vm.project.correspondences[0].parity, .missing)
    }

    @MainActor
    func testUpdateCorrespondenceInstruction_changesValue() {
        let vm = makeVariantsVM()
        let mapper = identityMapper()

        _ = vm.correspondenceDrag(viewRect: CGRect(x: 0, y: 0, width: 100, height: 50),
                                  imageRef: ImageRef(kind: .variant, value: "v1"), mapper: mapper)
        _ = vm.correspondenceDrag(viewRect: CGRect(x: 200, y: 200, width: 100, height: 50),
                                  imageRef: ImageRef(kind: .variant, value: "v2"), mapper: mapper)

        let id = vm.project.correspondences[0].id
        vm.updateCorrespondenceInstruction("Add filter chips to match Web", for: id)
        XCTAssertEqual(vm.project.correspondences[0].instruction, "Add filter chips to match Web")
    }

    // MARK: - newProject でリセット

    @MainActor
    func testNewProject_resetsPendingAndSelected() {
        let vm = makeVariantsVM()
        let mapper = identityMapper()

        _ = vm.correspondenceDrag(viewRect: CGRect(x: 0, y: 0, width: 100, height: 50),
                                  imageRef: ImageRef(kind: .variant, value: "v1"), mapper: mapper)
        vm.selectedCorrespondenceID = "C1"

        vm.newProject(mode: .single)
        XCTAssertNil(vm.pendingCorrespondenceReference)
        XCTAssertNil(vm.selectedCorrespondenceID)
    }
}

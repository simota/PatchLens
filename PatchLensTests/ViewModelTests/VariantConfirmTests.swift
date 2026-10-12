import XCTest
import CoreGraphics
@testable import PatchLens

/// variants 注釈が instruction 入力で `.confirmed` へ昇格し、エクスポート（confirmed のみ描画）に
/// 反映されることのテスト。版別 instruction だけを入れた場合も確定する（docs/spec/16）。
final class VariantConfirmTests: XCTestCase {

    @MainActor
    private func makeVariantsVMWithAnnotation() throws -> (ProjectViewModel, Annotation.ID) {
        let vm = ProjectViewModel()
        vm.newProject(mode: .variants)
        vm.project.images = [
            ImageAsset(id: "web", role: .source, path: "/dev/null/web.png", width: 1440, height: 900, scale: 2,
                       alignmentOffset: nil, variant: VariantRef(key: "web", label: "Web"))
        ]
        let mapper = CoordinateMapper(viewOrigin: .zero, zoom: 1.0, imageScale: 1.0)
        let ann = try XCTUnwrap(vm.addVariantRectAnnotation(
            viewRect: CGRect(x: 10, y: 10, width: 100, height: 30), variantKey: "web", mapper: mapper))
        return (vm, ann.id)
    }

    /// 新規 variants 注釈は candidate（まだエクスポート対象外）。
    @MainActor
    func testNewVariantAnnotationStartsAsCandidate() throws {
        let (vm, id) = try makeVariantsVMWithAnnotation()
        XCTAssertEqual(vm.project.annotations.first(where: { $0.id == id })?.status, .candidate)
    }

    /// 版別 instruction を入れると confirmed へ昇格する（エクスポートに反映される）。
    @MainActor
    func testVariantInstructionPromotesToConfirmed() throws {
        let (vm, id) = try makeVariantsVMWithAnnotation()
        vm.updateVariantInstruction("Make it full-width.", variantKey: "web", for: id)
        XCTAssertEqual(vm.project.annotations.first(where: { $0.id == id })?.status, .confirmed)
    }

    /// 空文字の版別 instruction では昇格しない（誤確定防止）。
    @MainActor
    func testEmptyVariantInstructionDoesNotPromote() throws {
        let (vm, id) = try makeVariantsVMWithAnnotation()
        vm.updateVariantInstruction("   ", variantKey: "web", for: id)
        XCTAssertEqual(vm.project.annotations.first(where: { $0.id == id })?.status, .candidate)
    }

    /// base instruction（メイン欄）での確定は従来どおり機能する。
    @MainActor
    func testBaseInstructionPromotesToConfirmed() throws {
        let (vm, id) = try makeVariantsVMWithAnnotation()
        vm.updateInstruction("Full-width CTA.", for: id)
        XCTAssertEqual(vm.project.annotations.first(where: { $0.id == id })?.status, .confirmed)
    }
}

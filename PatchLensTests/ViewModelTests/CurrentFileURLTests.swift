import XCTest
import CoreGraphics
@testable import PatchLens

/// 現在ファイル URL の追跡と上書き保存セマンティクスの回帰テスト。
/// 「保存したファイルから開いた場合は ⌘S で上書き保存」を支える contract を守る。
final class CurrentFileURLTests: XCTestCase {

    private func tempPackage() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("patchlens-currentfile")
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("proj.patchlens", isDirectory: true)
    }

    /// 新規プロジェクトは currentFileURL を持たない（未保存）。
    @MainActor
    func testNewProjectHasNoCurrentFile() {
        let vm = ProjectViewModel()
        vm.newProject(mode: .single)
        XCTAssertNil(vm.currentFileURL)
    }

    /// 保存すると保存先が currentFileURL になる（以後 ⌘S で上書きできる起点）。
    @MainActor
    func testSaveRecordsCurrentFile() throws {
        let pkg = try tempPackage()
        let vm = ProjectViewModel()
        vm.newProject(mode: .single)
        vm.project.title = "Saved"
        try vm.saveProject(to: pkg)
        XCTAssertEqual(vm.currentFileURL, pkg)
    }

    /// 開くと、その URL が currentFileURL になる（保存したファイルから開いた状態）。
    @MainActor
    func testOpenRecordsCurrentFile() throws {
        let pkg = try tempPackage()
        let writer = ProjectViewModel()
        writer.newProject(mode: .single)
        writer.project.title = "RoundTrip"
        try writer.saveProject(to: pkg)

        let reader = ProjectViewModel()
        XCTAssertNil(reader.currentFileURL)
        try reader.openProject(at: pkg)
        XCTAssertEqual(reader.currentFileURL, pkg, "開いたファイルが現在ファイルになる")
        XCTAssertEqual(reader.project.title, "RoundTrip")
    }

    /// 開いた後に同じ URL へ上書き保存でき、再ロードで反映される。
    @MainActor
    func testOverwriteSaveToCurrentFile() throws {
        let pkg = try tempPackage()
        let vm = ProjectViewModel()
        vm.newProject(mode: .single)
        vm.project.title = "v1"
        try vm.saveProject(to: pkg)

        // 編集して currentFileURL へ上書き（UI の ⌘S 相当）。
        vm.project.title = "v2"
        let target = try XCTUnwrap(vm.currentFileURL)
        try vm.saveProject(to: target)

        let reloaded = ProjectViewModel()
        try reloaded.openProject(at: pkg)
        XCTAssertEqual(reloaded.project.title, "v2", "上書き保存が反映される")
    }

    /// 新規作成は currentFileURL をクリアする（別プロジェクトを誤って上書きしない）。
    @MainActor
    func testNewProjectClearsCurrentFile() throws {
        let pkg = try tempPackage()
        let vm = ProjectViewModel()
        vm.newProject(mode: .single)
        try vm.saveProject(to: pkg)
        XCTAssertNotNil(vm.currentFileURL)

        vm.newProject(mode: .beforeAfter)
        XCTAssertNil(vm.currentFileURL, "新規作成で現在ファイルはクリアされる")
    }
}

import XCTest
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
@testable import PatchLens

/// 差分候補の統合・分割を、実画像の検出結果から ViewModel 経由で行う（FR-007 / docs/spec/08）。
@MainActor
final class DiffMergeSplitTests: XCTestCase {

    private let blue: (UInt8, UInt8, UInt8) = (51, 102, 204)

    /// 青地に赤い矩形を描いた画像（左上原点）。
    private func makeImage(width: Int, height: Int, blocks: [(x: Int, y: Int, w: Int, h: Int)]) -> CGImage {
        let bytesPerRow = width * 4
        var buffer = [UInt8](repeating: 0, count: height * bytesPerRow)
        for y in 0..<height {
            for x in 0..<width {
                let i = y * bytesPerRow + x * 4
                let inBlock = blocks.contains { x >= $0.x && x < $0.x + $0.w && y >= $0.y && y < $0.y + $0.h }
                let color = inBlock ? (UInt8(255), UInt8(0), UInt8(0)) : blue
                buffer[i] = color.0
                buffer[i + 1] = color.1
                buffer[i + 2] = color.2
                buffer[i + 3] = 255
            }
        }
        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!
        let context = buffer.withUnsafeMutableBytes { pointer -> CGContext in
            CGContext(data: pointer.baseAddress, width: width, height: height, bitsPerComponent: 8,
                      bytesPerRow: bytesPerRow, space: colorSpace,
                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        }
        return context.makeImage()!
    }

    private func writePNG(_ image: CGImage, name: String) throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(name)-\(UUID().uuidString).png")
        let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else { throw NSError(domain: "png", code: 1) }
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }

    /// 2 つの離れた変更を、統合距離を大きくして 1 候補として検出した ViewModel。
    private func makeViewModelWithJoinedCandidate() async throws -> ProjectViewModel {
        let blocks = [(x: 20, y: 20, w: 30, h: 30), (x: 90, y: 20, w: 30, h: 30)]
        let before = try writePNG(makeImage(width: 160, height: 80, blocks: []), name: "before")
        let after = try writePNG(makeImage(width: 160, height: 80, blocks: blocks), name: "after")
        let vm = ProjectViewModel(project: .empty(mode: .beforeAfter))
        try await vm.loadImage(at: before, as: .before)
        try await vm.loadImage(at: after, as: .after)
        var options = DiffOptions.default
        options.mergeDistance = 60
        // 2 ブロックを外接矩形 1 つにまとめると密度が既定下限を下回り得るため、ここでは下限を外す。
        options.minimumDensity = 0
        vm.diffOptions = options
        try await vm.detectDiffs(options: options)
        vm.commitUndoCheckpoint()
        return vm
    }

    private func contains(_ rect: RectValue?, x: CGFloat, y: CGFloat) -> Bool {
        guard let rect else { return false }
        return x >= rect.x && x < rect.x + rect.width && y >= rect.y && y < rect.y + rect.height
    }

    func testSplitSeparatesDisconnectedChangesInsideOneCandidate() async throws {
        let vm = try await makeViewModelWithJoinedCandidate()
        let candidates = vm.project.diffGroups.filter { $0.status == .candidate }
        XCTAssertEqual(candidates.count, 1, "前提: 統合距離 60px で 2 つの変更が 1 候補になる")
        let parent = try XCTUnwrap(candidates.first)

        let parts = try await vm.splitDiffGroup(parent.id)

        XCTAssertEqual(parts.count, 2)
        XCTAssertFalse(vm.project.diffGroups.contains { $0.id == parent.id }, "分割元は部分候補へ置き換わる")
        XCTAssertEqual(vm.project.diffGroups.filter { $0.status == .candidate }.count, 2)
        let sorted = parts.sorted { ($0.afterRect?.x ?? 0) < ($1.afterRect?.x ?? 0) }
        XCTAssertTrue(contains(sorted[0].afterRect, x: 35, y: 35), "左の変更を画像座標で含む")
        XCTAssertFalse(contains(sorted[0].afterRect, x: 105, y: 35))
        XCTAssertTrue(contains(sorted[1].afterRect, x: 105, y: 35), "右の変更を画像座標で含む")
        XCTAssertFalse(contains(sorted[1].afterRect, x: 35, y: 35))
        for part in parts {
            let rect = try XCTUnwrap(part.afterRect)
            let bounds = try XCTUnwrap(parent.afterRect)
            XCTAssertGreaterThanOrEqual(rect.x, bounds.x)
            XCTAssertLessThanOrEqual(rect.x + rect.width, bounds.x + bounds.width)
            XCTAssertGreaterThan(part.diffPixels, 0)
        }
    }

    func testMergeAfterSplitRestoresOneAddableCandidateAndUndoRestores() async throws {
        let vm = try await makeViewModelWithJoinedCandidate()
        let parts = try await vm.splitDiffGroup(try XCTUnwrap(vm.project.diffGroups.first).id)
        XCTAssertEqual(parts.count, 2)
        vm.commitUndoCheckpoint()
        let splitState = vm.project.diffGroups

        for part in parts { vm.toggleDiffGroupSelection(part.id) }
        XCTAssertEqual(Set(vm.mergeableSelectedDiffGroupIDs), Set(parts.map(\.id)))
        let merged = try XCTUnwrap(vm.mergeSelectedDiffGroups())
        vm.commitUndoCheckpoint()

        XCTAssertEqual(vm.project.diffGroups.filter { $0.status == .candidate }.map(\.id), [merged.id])
        XCTAssertTrue(vm.selectedDiffGroupIDs.isEmpty, "統合後は選択を解除する")
        XCTAssertTrue(contains(merged.afterRect, x: 35, y: 35))
        XCTAssertTrue(contains(merged.afterRect, x: 105, y: 35))

        let annotation = try XCTUnwrap(vm.acceptDiffGroup(merged))
        XCTAssertEqual(annotation.afterRect, merged.afterRect, "統合候補は 1 件の注釈として追加できる")

        vm.commitUndoCheckpoint()
        vm.undo()  // 注釈の追加を戻す
        vm.undo()  // 統合を戻す
        XCTAssertEqual(vm.project.diffGroups, splitState, "統合は Undo で分割直後の候補へ戻る")
    }

    func testSplitOfOneConnectedChangeLeavesCandidateUnchanged() async throws {
        let before = try writePNG(makeImage(width: 120, height: 80, blocks: []), name: "before")
        let after = try writePNG(makeImage(width: 120, height: 80, blocks: [(x: 30, y: 20, w: 40, h: 30)]), name: "after")
        let vm = ProjectViewModel(project: .empty(mode: .beforeAfter))
        try await vm.loadImage(at: before, as: .before)
        try await vm.loadImage(at: after, as: .after)
        try await vm.detectDiffs(options: vm.diffOptions)
        let original = vm.project.diffGroups
        let target = try XCTUnwrap(original.first)

        let parts = try await vm.splitDiffGroup(target.id)

        XCTAssertTrue(parts.isEmpty)
        XCTAssertEqual(vm.project.diffGroups, original, "分割できない候補は変更しない")
    }

    func testMergeSelectionIgnoresResolvedAndStaleIDs() {
        let rect = RectValue(x: 0, y: 0, width: 10, height: 10)
        var project = ProjectDocument.empty(mode: .beforeAfter)
        project.diffGroups = [
            DiffGroup(id: "D1", status: .candidate, beforeRect: rect, afterRect: rect,
                      diffPixels: 10, classification: "changed", confidence: 0.1),
            DiffGroup(id: "D2", status: .confirmed, beforeRect: rect, afterRect: rect,
                      diffPixels: 10, classification: "changed", confidence: 0.1)
        ]
        let vm = ProjectViewModel(project: project)
        vm.toggleDiffGroupSelection("D1")
        vm.toggleDiffGroupSelection("D2")
        vm.selectedDiffGroupIDs.insert("D9")

        XCTAssertEqual(vm.mergeableSelectedDiffGroupIDs, ["D1"])
        XCTAssertNil(vm.mergeSelectedDiffGroups(), "候補 1 件では統合しない")
        XCTAssertEqual(vm.project.diffGroups.map(\.id), ["D1", "D2"])
    }
}

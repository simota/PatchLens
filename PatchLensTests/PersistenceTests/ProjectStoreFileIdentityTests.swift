import Foundation
import XCTest
@testable import PatchLens

final class ProjectStoreFileIdentityTests: XCTestCase {
    private let fileManager = FileManager.default
    private var root: URL!

    override func setUpWithError() throws {
        root = fileManager.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try fileManager.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try fileManager.removeItem(at: root)
    }

    func testSavePreservesCurrentVerifyAndHistoryImagesReferencedWithCaseAliases() throws {
        try assertAliasReferencesSurvive(actualStem: "shot", referenceStem: "SHOT")
    }

    func testSavePreservesUnicodeAliasReferencesUsingActualDirectoryEntryNames() throws {
        try assertAliasReferencesSurvive(actualStem: "cafe\u{301}", referenceStem: "CAFÉ")
    }

    private func assertAliasReferencesSurvive(actualStem: String, referenceStem: String) throws {
        let package = root.appendingPathComponent("document.patchlens", isDirectory: true)
        let images = package.appendingPathComponent("images", isDirectory: true)
        try fileManager.createDirectory(at: images, withIntermediateDirectories: true)
        var assets: [ImageAsset] = []
        for role in ["current", "verify", "history"] {
            let actual = images.appendingPathComponent("\(role)-\(actualStem).png")
            let reference = images.appendingPathComponent("\(role)-\(referenceStem).PNG")
            try Data(role.utf8).write(to: actual)
            // Case-insensitive volumes already resolve this spelling to the same file.
            // On case-sensitive volumes, exercise an actual same-inode alias without
            // pretending that the case-insensitive filesystem path was tested.
            if !fileManager.fileExists(atPath: reference.path) {
                print("FILE_IDENTITY_COVERAGE: \(role): case-sensitive hard-link fallback")
                try fileManager.linkItem(at: actual, to: reference)
            } else {
                print("FILE_IDENTITY_COVERAGE: \(role): native filesystem name alias")
            }
            XCTAssertEqual(try Data(contentsOf: reference), Data(role.utf8))
            assets.append(asset(id: role, path: "images/\(reference.lastPathComponent)"))
        }
        let orphan = images.appendingPathComponent("orphan.png")
        try Data("unreferenced".utf8).write(to: orphan)

        var project = ProjectDocument.empty()
        project.images = [assets[0]]
        project.verifyImageRef = assets[1]
        let store = ProjectStore()
        let saved = try store.save(project, to: package, preserving: [assets[2]])
        let stored = try JSONDecoder().decode(ProjectDocument.self,
                                              from: Data(contentsOf: package.appendingPathComponent("project.json")))
        XCTAssertEqual(stored.images, saved.project.images)
        XCTAssertEqual(stored.verifyImageRef, saved.project.verifyImageRef)
        let entries = try fileManager.contentsOfDirectory(atPath: images.path)
        XCTAssertEqual(entries.count, 3, "Only the current, verify, and history image entries remain")
        XCTAssertFalse(fileManager.fileExists(atPath: orphan.path))
        for image in assets {
            let mapped = try XCTUnwrap(saved.absolutePathsBySourcePath[image.path])
            XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: mapped)), Data(image.id.utf8))
            let actualName = URL(fileURLWithPath: mapped).lastPathComponent
            XCTAssertTrue(entries.contains { $0.utf8.elementsEqual(actualName.utf8) },
                          "Stored references must use the exact filesystem spelling for portability")
        }

        let loaded = try store.load(from: package)
        XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: XCTUnwrap(loaded.images.first).path)),
                       Data("current".utf8))
        XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: XCTUnwrap(loaded.verifyImageRef).path)),
                       Data("verify".utf8))
        var history = assets[2]
        history.path = try XCTUnwrap(saved.absolutePathsBySourcePath[history.path])
        let resaved = try store.save(loaded, to: package, preserving: [history])
        XCTAssertEqual(resaved.project, saved.project)
        XCTAssertEqual(try fileManager.contentsOfDirectory(atPath: images.path).count, 3)

        // A history-only image becomes an orphan only once the caller releases it.
        try store.save(loaded, to: package)
        XCTAssertFalse(fileManager.fileExists(atPath: history.path))
        XCTAssertEqual(try fileManager.contentsOfDirectory(atPath: images.path).count, 2)
    }

    func testDistinctFilesAreNotMergedByCaseFoldingAndOnlyOrphansArePruned() throws {
        for keepBoth in [false, true] {
            let package = root.appendingPathComponent("\(keepBoth).patchlens", isDirectory: true)
            let images = package.appendingPathComponent("images", isDirectory: true)
            try fileManager.createDirectory(at: images, withIntermediateDirectories: true)
            let first = images.appendingPathComponent("shot.png")
            try Data("first pixels".utf8).write(to: first)
            let caseVariant = images.appendingPathComponent("SHOT.PNG")
            // Case-insensitive volumes cannot create two independent files with these
            // names. There, use a distinct entry as the negative identity control.
            let second = fileManager.fileExists(atPath: caseVariant.path)
                ? images.appendingPathComponent("other.png") : caseVariant
            print("FILE_IDENTITY_COVERAGE: independent entries: \(first.lastPathComponent), \(second.lastPathComponent)")
            try Data("second pixels".utf8).write(to: second)
            var project = ProjectDocument.empty()
            project.images = [asset(id: "first", path: first.path)]
            if keepBoth { project.images.append(asset(id: "second", path: second.path)) }

            let store = ProjectStore()
            try store.save(project, to: package)
            let loaded = try store.load(from: package)
            XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: XCTUnwrap(loaded.images.first).path)),
                           Data("first pixels".utf8))
            XCTAssertEqual(fileManager.fileExists(atPath: second.path), keepBoth)
            XCTAssertEqual(try fileManager.contentsOfDirectory(atPath: images.path).count, keepBoth ? 2 : 1)
            if keepBoth {
                XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: loaded.images[1].path)),
                               Data("second pixels".utf8))
                XCTAssertNotEqual(loaded.images[0].path, loaded.images[1].path)
            }
        }
    }

    func testExternalHardLinkIsCopiedIntoAnIndependentPackageFile() throws {
        let package = root.appendingPathComponent("document.patchlens", isDirectory: true)
        let images = package.appendingPathComponent("images", isDirectory: true)
        try fileManager.createDirectory(at: images, withIntermediateDirectories: true)
        let external = root.appendingPathComponent("external.png")
        try Data("original pixels".utf8).write(to: external)
        try fileManager.linkItem(at: external, to: images.appendingPathComponent("existing-link.png"))
        var project = ProjectDocument.empty()
        project.images = [asset(id: "current", path: external.path)]

        let store = ProjectStore()
        try store.save(project, to: package)
        let packaged = URL(fileURLWithPath: try XCTUnwrap(store.load(from: package).images.first).path)
        // An in-place write to the external inode must not mutate the package copy.
        let handle = try FileHandle(forWritingTo: external)
        defer { try? handle.close() }
        try handle.truncate(atOffset: 0)
        try handle.write(contentsOf: Data("replaced pixels".utf8))
        XCTAssertEqual(try Data(contentsOf: packaged), Data("original pixels".utf8))
    }

    func testInternalSymbolicLinkStoresTheRegularFileName() throws {
        let package = root.appendingPathComponent("document.patchlens", isDirectory: true)
        let images = package.appendingPathComponent("images", isDirectory: true)
        try fileManager.createDirectory(at: images, withIntermediateDirectories: true)
        let actual = images.appendingPathComponent("real.png")
        try Data("original pixels".utf8).write(to: actual)
        let link = images.appendingPathComponent("alias.png")
        try fileManager.createSymbolicLink(at: link, withDestinationURL: actual)
        var project = ProjectDocument.empty()
        project.images = [asset(id: "current", path: "images/alias.png")]

        let store = ProjectStore()
        let saved = try store.save(project, to: package)
        XCTAssertEqual(saved.images.first?.path, "images/real.png")
        if fileManager.fileExists(atPath: link.path) { try fileManager.removeItem(at: link) }
        let loaded = try store.load(from: package)
        XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: XCTUnwrap(loaded.images.first).path)),
                       Data("original pixels".utf8))
    }

    private func asset(id: String, path: String) -> ImageAsset {
        ImageAsset(id: id, role: .source, path: path, width: 8, height: 8,
                   scale: 1, alignmentOffset: nil)
    }
}

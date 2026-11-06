import XCTest
@testable import PatchLens

/// 直近の Export 先の記憶（ExportLocationStore, docs/spec/09 §出力先の記憶）。
final class ExportLocationStoreTests: XCTestCase {
    private var suiteName: String!
    private var defaults: UserDefaults!

    override func setUp() {
        super.setUp()
        suiteName = "patchlens-export-location-\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suiteName)
        super.tearDown()
    }

    private func temporaryDirectory(named name: String = "Exports") throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
            .appendingPathComponent(name, isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    func testEmptyStoreHasNoLocation() {
        let store = ExportLocationStore(defaults: defaults)
        XCTAssertNil(store.location())
        XCTAssertNil(store.lastDirectoryURL)
        XCTAssertNil(store.resolveBookmarkedDirectory(), "記憶が無ければ Export Again はパネルへ戻る")
    }

    func testRecordRemembersFolderForPanelAndExportAgain() throws {
        let directory = try temporaryDirectory(named: "Agent Handoffs")
        defer { try? FileManager.default.removeItem(at: directory.deletingLastPathComponent()) }
        let store = ExportLocationStore(defaults: defaults)

        store.record(directory)

        let location = try XCTUnwrap(store.location())
        XCTAssertEqual(location.path, directory.path)
        XCTAssertEqual(location.displayName, "Agent Handoffs")
        XCTAssertEqual(store.lastDirectoryURL?.standardizedFileURL.path, directory.standardizedFileURL.path)
        XCTAssertNotNil(location.bookmark, "サンドボックス外のテストでは bookmark を作れる")
        let resolved = try XCTUnwrap(store.resolveBookmarkedDirectory())
        XCTAssertEqual(resolved.standardizedFileURL.resolvingSymlinksInPath().path,
                       directory.standardizedFileURL.resolvingSymlinksInPath().path)
        // File メニューは @AppStorage の生データから同じ規則で読む。
        XCTAssertEqual(ExportLocationStore.decode(defaults.data(forKey: ExportLocationStore.defaultsKey)), location)
    }

    func testRecordingAnotherFolderReplacesThePreviousOne() throws {
        let first = try temporaryDirectory(named: "First")
        let second = try temporaryDirectory(named: "Second")
        defer {
            try? FileManager.default.removeItem(at: first.deletingLastPathComponent())
            try? FileManager.default.removeItem(at: second.deletingLastPathComponent())
        }
        let store = ExportLocationStore(defaults: defaults)
        store.record(first)
        store.record(second)
        XCTAssertEqual(store.location()?.displayName, "Second")
    }

    func testCorruptOrEmptyDataIsIgnored() throws {
        defaults.set(Data("not json".utf8), forKey: ExportLocationStore.defaultsKey)
        XCTAssertNil(ExportLocationStore(defaults: defaults).location())
        let empty = try JSONEncoder().encode(ExportLocationStore.Location(path: "", bookmark: nil))
        XCTAssertNil(ExportLocationStore.decode(empty))
        XCTAssertNil(ExportLocationStore.decode(nil))
    }

    func testLocationWithoutBookmarkOnlySeedsThePanel() throws {
        let data = try JSONEncoder().encode(ExportLocationStore.Location(path: "/tmp/patchlens-exports", bookmark: nil))
        defaults.set(data, forKey: ExportLocationStore.defaultsKey)
        let store = ExportLocationStore(defaults: defaults)
        XCTAssertEqual(store.lastDirectoryURL?.path, "/tmp/patchlens-exports")
        XCTAssertNil(store.resolveBookmarkedDirectory(), "bookmark が無ければパネルで選び直す")
    }

    func testClearForgetsTheLocation() throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory.deletingLastPathComponent()) }
        let store = ExportLocationStore(defaults: defaults)
        store.record(directory)
        store.clear()
        XCTAssertNil(store.location())
    }
}

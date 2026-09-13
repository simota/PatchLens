import Foundation
import XCTest
@testable import PatchLens

final class RecentProjectsStoreTests: XCTestCase {
    func testRefreshingMovedProjectReplacesOldPathWithoutDroppingOtherEntries() throws {
        let suite = "PatchLens.RecentProjectsStoreTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = RecentProjectsStore(defaults: defaults)
        let original = RecentProjectsStore.Entry(name: "Old.patchlens", path: "/projects/Old.patchlens",
                                                  bookmark: Data([1]))
        let moved = RecentProjectsStore.Entry(name: "New.patchlens", path: "/projects/New.patchlens",
                                               bookmark: Data([2]))
        let unrelated = RecentProjectsStore.Entry(name: "Other.patchlens", path: "/projects/Other.patchlens",
                                                   bookmark: Data([3]))
        store.add(original)
        store.add(unrelated)

        store.add(moved, replacing: original)

        XCTAssertEqual(store.entries(), [moved, unrelated])
        XCTAssertEqual(RecentProjectsStore(defaults: defaults).entries(), [moved, unrelated])
    }

    func testRefreshingMovedProjectAlsoDeduplicatesExistingDestinationEntry() throws {
        let suite = "PatchLens.RecentProjectsStoreTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = RecentProjectsStore(defaults: defaults)
        let original = RecentProjectsStore.Entry(name: "Old.patchlens", path: "/projects/Old.patchlens",
                                                  bookmark: Data([1]))
        let destination = RecentProjectsStore.Entry(name: "New.patchlens", path: "/projects/New.patchlens",
                                                     bookmark: Data([2]))
        var refreshed = destination
        refreshed.bookmark = Data([3])
        store.add(original)
        store.add(destination)

        store.add(refreshed, replacing: original)

        XCTAssertEqual(store.entries(), [refreshed])
    }
}

import AppKit
import XCTest
@testable import Tagivy

final class InspectorTagListTests: XCTestCase {
    func testClickingATagAddsItUnlessEveryVideoAlreadyHasIt() {
        XCTAssertEqual(InspectorTagList.toggledState(.off), .on)
        XCTAssertEqual(InspectorTagList.toggledState(.mixed), .on)
        XCTAssertEqual(InspectorTagList.toggledState(.on), .off)
    }

    func testCheckboxShowsTheSavedAssignmentState() {
        XCTAssertEqual(InspectorTagList.controlState(.off), .off)
        XCTAssertEqual(InspectorTagList.controlState(.mixed), .mixed)
        XCTAssertEqual(InspectorTagList.controlState(.on), .on)
    }

    func testTagsTheSelectionHasComeFirstInLibraryOrder() {
        let tags = ["a", "b", "c", "d"].map { makeTag(id: $0, name: $0) }
        let order = InspectorTagList.order(tags, states: ["c": .on, "b": .mixed, "d": .off])
        XCTAssertEqual(order.map(\.id), ["b", "c", "a", "d"])
    }

    func testVideoCountChangesDoNotRebuildTheTagList() {
        let before = [makeTag(id: "a", name: "Interview", videoCount: 1)]
        let after = [makeTag(id: "a", name: "Interview", videoCount: 2)]
        XCTAssertEqual(InspectorTagList.entries(before), InspectorTagList.entries(after))
    }

    func testRenamedAddedOrReorderedTagsRebuildTheTagList() {
        let tags = [makeTag(id: "a", name: "Interview"), makeTag(id: "b", name: "B-roll")]
        XCTAssertNotEqual(
            InspectorTagList.entries(tags),
            InspectorTagList.entries([makeTag(id: "a", name: "Interviews"), tags[1]])
        )
        XCTAssertNotEqual(InspectorTagList.entries(tags), InspectorTagList.entries(Array(tags.prefix(1))))
        XCTAssertNotEqual(InspectorTagList.entries(tags), InspectorTagList.entries(tags.reversed()))
    }

    // Tags and Details keep their positions everywhere; Unavailable Videos adds Resolve and opens on it.
    func testUnavailableVideosAddResolveWithoutReplacingTags() {
        XCTAssertEqual(InspectorViewController.sectionCount(in: .library), 2)
        XCTAssertEqual(InspectorViewController.sectionCount(in: .unavailable), 3)
        XCTAssertEqual(InspectorViewController.initialSegment(in: .library), 0)
        XCTAssertEqual(InspectorViewController.initialSegment(in: .unavailable), 2)
        XCTAssertEqual(InspectorViewController.mode(forSegment: 0, in: .unavailable), .tags)
        XCTAssertEqual(InspectorViewController.mode(forSegment: 1, in: .unavailable), .details)
        XCTAssertEqual(InspectorViewController.mode(forSegment: 2, in: .unavailable), .resolve)
        XCTAssertEqual(InspectorViewController.mode(forSegment: 0, in: .library), .tags)
        XCTAssertEqual(InspectorViewController.mode(forSegment: 2, in: .library), .tags)
    }

    private func makeTag(id: String, name: String, videoCount: Int = 0) -> TagRecord {
        TagRecord(
            id: id,
            libraryID: LibraryRecord.primaryID,
            name: name,
            parentID: nil,
            color: nil,
            sortOrder: 0,
            source: "user",
            videoCount: videoCount
        )
    }
}

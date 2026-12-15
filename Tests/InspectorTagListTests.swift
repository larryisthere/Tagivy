import AppKit
import MapKit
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

    func testRecentTagsComeFirstUnlessEveryVideoHasThem() {
        let tags = ["a", "b", "c", "d", "e", "f", "g", "h"].map { makeTag(id: $0, name: $0) }
        let order = InspectorTagList.order(
            tags,
            states: ["c": .on, "b": .mixed, "g": .on],
            recentTagIDs: ["g", "h", "b", "missing", "a", "e", "f", "d"]
        )
        // g is on every video, so the five recent ones are h, b, a, e, f.
        XCTAssertEqual(order.map(\.id), ["h", "b", "a", "e", "f", "c", "g", "d"])
        XCTAssertEqual(
            InspectorTagList.recentTags(tags, states: ["c": .on, "b": .mixed, "g": .on], recentTagIDs: ["g", "h", "b"]).map(\.id),
            ["h", "b"]
        )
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

    // The Resolve and Details panes lay out and hit-test for every kind of unavailable selection.
    @MainActor
    func testResolveAndDetailsPanesLayOutForUnavailableSelections() {
        let missing = makeVideo(id: "missing", availability: .unavailable)
        let offline = makeVideo(id: "offline", availability: .offline)
        let inspector = InspectorViewController(
            onApplyTagDraft: { _, _, _, completion in completion(true) },
            loadTagStates: { _, completion in completion([:]) },
            filePath: { _ in "/Volumes/Archive/Projects/2026/Interviews/Camera A/Card 3/CLIP0001.MXF" },
            offlineSourceName: { _ in "Archive" },
            onRelinkVideos: { _ in },
            onRemoveVideos: { _, completion in completion(false) }
        )
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 280, height: 700),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.contentViewController = inspector
        inspector.setBrowsingContext(.unavailable)
        for selection in [[missing], [offline], [missing, offline]] {
            inspector.setSelection(selection)
            window.contentView?.layoutSubtreeIfNeeded()
            _ = window.contentView?.hitTest(NSPoint(x: 140, y: 350))
        }
        // Details with a Last Known Location.
        inspector.setSelection([missing])
        inspector.sectionControl.selectedSegment = 1
        _ = inspector.sectionControl.sendAction(inspector.sectionControl.action, to: inspector.sectionControl.target)
        window.contentView?.layoutSubtreeIfNeeded()
        _ = window.contentView?.hitTest(NSPoint(x: 140, y: 350))
        window.close()
    }

    // Details for a video shot with a camera and a location lays out, with the map, and redraws.
    @MainActor
    func testDetailsLayOutForAVideoWithCameraAndLocation() async {
        let video = makeVideo(id: "located", availability: .available)
        let inspector = InspectorViewController(
            onApplyTagDraft: { _, _, _, completion in completion(true) },
            loadTagStates: { _, completion in completion([:]) },
            filePath: { _ in "/Movies/IMG_0001.MOV" },
            offlineSourceName: { _ in nil },
            onRelinkVideos: { _ in },
            onRemoveVideos: { _, completion in completion(false) }
        )
        var loaded = false
        inspector.loadCaptureInfo = { _ in
            loaded = true
            return VideoCaptureInfo(
                cameraMake: "Apple",
                cameraModel: "iPhone 16 Pro",
                coordinate: CaptureCoordinate(latitude: 25.9901, longitude: 119.3803)
            )
        }
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 280, height: 900),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        // Not ordered front: closing the app's only visible window would quit the test host.
        window.contentViewController = inspector
        inspector.setSelection([video])
        inspector.sectionControl.selectedSegment = 1
        _ = inspector.sectionControl.sendAction(inspector.sectionControl.action, to: inspector.sectionControl.target)
        // Wait for the read and the redraw it starts, without a fixed delay.
        func showsCamera() -> Bool {
            window.contentView?.layoutSubtreeIfNeeded()
            return (window.contentView.map(Self.allSubviews) ?? []).contains {
                ($0 as? NSTextField)?.stringValue == "Apple iPhone 16 Pro"
            }
        }
        let deadline = Date().addingTimeInterval(10)
        while !showsCamera(), Date() < deadline { try? await Task.sleep(for: .milliseconds(20)) }
        window.displayIfNeeded()
        XCTAssertTrue(loaded)
        let views = window.contentView.map(Self.allSubviews) ?? []
        XCTAssertTrue(views.contains { ($0 as? NSTextField)?.stringValue == "Apple iPhone 16 Pro" }, "Capture shows the camera")
        XCTAssertTrue(views.contains { $0 is MKMapView }, "Location shows the map")
        XCTAssertTrue(views.contains { ($0 as? NSTextField)?.stringValue == "25.9901° N, 119.3803° E" }, "Location shows the coordinates")
        window.close()
    }

    private static func allSubviews(of view: NSView) -> [NSView] {
        view.subviews + view.subviews.flatMap(allSubviews)
    }

    private func makeVideo(id: String, availability: VideoRecord.Availability) -> VideoRecord {
        VideoRecord(
            id: id,
            libraryID: LibraryRecord.primaryID,
            relativePath: "CLIP0001.MXF",
            filename: "CLIP0001.MXF",
            fileExtension: "mxf",
            fileSize: 11,
            creationDate: nil,
            modificationDate: nil,
            duration: nil,
            width: nil,
            height: nil,
            thumbnailID: nil,
            metadataStatus: .completed,
            thumbnailStatus: .completed,
            firstIndexedAt: Date(),
            availability: availability,
            unavailableReason: availability == .unavailable ? .missingFromKnownLocation : nil
        )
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

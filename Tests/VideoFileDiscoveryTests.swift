import UniformTypeIdentifiers
import XCTest
@testable import Tagivy

final class VideoFileDiscoveryTests: XCTestCase {
    func testFolderRelinkFindsEachVideoByNameSizeAndTheFoldersAroundIt() {
        func file(_ path: String, _ size: Int64) -> DiscoveredVideo {
            DiscoveredVideo(
                relativePath: path, filename: URL(fileURLWithPath: path).lastPathComponent,
                fileExtension: URL(fileURLWithPath: path).pathExtension.lowercased(), fileSize: size,
                creationDate: nil, modificationDate: nil, volumeIdentifier: nil, fileResourceIdentifier: nil,
                finderTags: []
            )
        }
        let plan = FolderRelinkPlan(
            targets: [
                FolderRelinkTarget(videoID: "day1", lastKnownPath: "/Volumes/A/Shoot/Day1/Clip.mp4", fileSize: 10),
                FolderRelinkTarget(videoID: "resized", lastKnownPath: "/Volumes/A/Other.mov", fileSize: 5),
                FolderRelinkTarget(videoID: "gone", lastKnownPath: "/Volumes/A/Gone.mp4", fileSize: 1),
                FolderRelinkTarget(videoID: "first-twin", lastKnownPath: "/Volumes/A/p/Same.mp4", fileSize: 3),
                FolderRelinkTarget(videoID: "second-twin", lastKnownPath: "/Volumes/A/q/Same.mp4", fileSize: 3),
                FolderRelinkTarget(videoID: "either", lastKnownPath: "/Volumes/Drive/Dup.mp4", fileSize: 2),
                FolderRelinkTarget(videoID: "case", lastKnownPath: "/Volumes/A/CLIP2.MP4", fileSize: 4),
            ],
            candidates: [
                file("Shoot/Day1/Clip.mp4", 10), file("Shoot/Day2/Clip.mp4", 10),
                file("Other.mov", 6),
                file("r/Same.mp4", 3),
                file("x/Dup.mp4", 2), file("y/Dup.mp4", 2),
                file("Cards/clip2.mp4", 4),
            ]
        )

        XCTAssertEqual(plan.matches.mapValues(\.relativePath), [
            "day1": "Shoot/Day1/Clip.mp4",
            "case": "Cards/clip2.mp4",
        ])
        XCTAssertEqual(plan.differentSizeVideoIDs, ["resized"])
        // Equally likely files are left for the person to relink one at a time.
        XCTAssertEqual(plan.notFoundVideoIDs, ["gone", "first-twin", "second-twin", "either"])
    }

    func testUnavailableVideosAreGroupedByTheFolderTheyWereAddedFrom() throws {
        let locations = [
            // Added with its folder, which is on a disconnected drive.
            VideoLocationRecord(videoID: "in-folder", sourceID: "shoot", relativePath: "Day1/A.mp4",
                                lastKnownPath: "/Volumes/Drive A/Shoot/Day1/A.mp4", isPrimary: true),
            VideoLocationRecord(videoID: "in-folder-too", sourceID: "shoot", relativePath: "B.mp4",
                                lastKnownPath: "/Volumes/Drive A/Shoot/B.mp4", isPrimary: true),
            // Recorded with another spelling of its folder: still the same added folder.
            VideoLocationRecord(videoID: "respelled", sourceID: "shoot", relativePath: "Day2/E.mp4",
                                lastKnownPath: "/Volumes/Drive A/Shoot/day2/E.mp4", isPrimary: true),
            // Added by itself: its own folder.
            VideoLocationRecord(videoID: "single", sourceID: "file", relativePath: "",
                                lastKnownPath: "/Volumes/Drive A/Loose/C.mp4", isPrimary: true),
            // The source is known now: its folder wins over the recorded path.
            VideoLocationRecord(videoID: "known", sourceID: "known", relativePath: "D.mp4",
                                lastKnownPath: "/old/D.mp4", isPrimary: true),
        ]
        let videos = ["in-folder", "in-folder-too", "respelled", "single", "known", "nowhere"].map { makeVideo(id: $0) }
        let folders = LibraryAccessCoordinator.addedFolders(
            for: videos, locations: locations, sourceURLs: ["known": URL(fileURLWithPath: "/Volumes/Backup/Clips")]
        )

        XCTAssertEqual(folders.mapValues(\.path), [
            "in-folder": "/Volumes/Drive A/Shoot",
            "in-folder-too": "/Volumes/Drive A/Shoot",
            "respelled": "/Volumes/Drive A/Shoot",
            "single": "/Volumes/Drive A/Loose",
            "known": "/Volumes/Backup/Clips",
        ])
        XCTAssertEqual(folders["in-folder"]?.title, "Drive A › Shoot")
        XCTAssertEqual(VideoAddedFolder(path: "/Library/Clips").title, "Library › Clips")
        XCTAssertEqual(VideoAddedFolder(path: "/Volumes/Drive A/.Trashes/501/Shoot").title, "Drive A › Trash › Shoot")
        XCTAssertEqual(VideoAddedFolder(path: "/Volumes/Drive A/.Trashes/501").title, "Drive A › Trash")
        let home = String(cString: try XCTUnwrap(getpwuid(getuid())).pointee.pw_dir)
        XCTAssertEqual(VideoAddedFolder(path: home + "/Movies/Shoot").title, "~ › Movies › Shoot")
        XCTAssertEqual(VideoAddedFolder(path: home + "/.Trash/Shoot").title, "Trash › Shoot")
        XCTAssertEqual(VideoAddedFolder(path: home + "/Library/Mobile Documents/.Trash/Shoot").title, "Trash › Shoot")
        XCTAssertEqual(
            VideoAddedFolder(path: home + "/Library/Mobile Documents/com~apple~CloudDocs/Clips/Day 1").title,
            "iCloud Drive › Clips › Day 1"
        )
    }

    @MainActor
    func testUnavailableFolderGroupsKeepTheVideosOrderAndPutUnknownFoldersLast() {
        let folders = ["a": "/Volumes/X/One", "b": "/Volumes/X/Two", "c": "/Volumes/X/One"]
        let groups = VideoGridViewController.addedFolderGroups(
            ["a", "nowhere", "b", "c"].map { makeVideo(id: $0) },
            folder: { video in folders[video.id].map(VideoAddedFolder.init(path:)) }
        )

        XCTAssertEqual(groups.map(\.title), ["X › One", "X › Two", "Unknown Folder"])
        XCTAssertEqual(groups.map { $0.videos.map(\.id) }, [["a", "c"], ["b"], ["nowhere"]])
    }

    private func makeVideo(id: String) -> VideoRecord {
        VideoRecord(
            id: id, libraryID: LibraryRecord.primaryID, relativePath: "Clip.mp4", filename: "Clip.mp4",
            fileExtension: "mp4", fileSize: 7, creationDate: nil, modificationDate: nil, duration: nil,
            width: nil, height: nil, thumbnailID: nil, metadataStatus: .completed, thumbnailStatus: .completed,
            firstIndexedAt: Date(), availability: .offline
        )
    }

    func testFolderRelinkLooksForAVideoWhereItsPrimaryCopyLastWas() {
        let video = VideoRecord(
            id: "video", libraryID: LibraryRecord.primaryID, relativePath: "Clip.mp4", filename: "Clip.mp4",
            fileExtension: "mp4", fileSize: 7, creationDate: nil, modificationDate: nil, duration: nil,
            width: nil, height: nil, thumbnailID: nil, metadataStatus: .completed, thumbnailStatus: .completed,
            firstIndexedAt: Date(), availability: .offline
        )
        let targets = LibraryAccessCoordinator.folderRelinkTargets(for: [video], locations: [
            VideoLocationRecord(videoID: "video", sourceID: "b", relativePath: "Clip.mp4", lastKnownPath: "/Volumes/B/Clip.mp4"),
            VideoLocationRecord(videoID: "video", sourceID: "a", relativePath: "Clip.mp4", lastKnownPath: "/Volumes/A/Shoot/Clip.mp4", isPrimary: true),
        ])

        XCTAssertEqual(targets, [FolderRelinkTarget(videoID: "video", lastKnownPath: "/Volumes/A/Shoot/Clip.mp4", fileSize: 7)])
    }

    func testMissingCopiesAreCountedOnlyForVideosWithSeveralCopiesAsDetailsShowsThem() throws {
        let fixture = try DiscoveryFixture()
        defer { fixture.remove() }
        try fixture.createFile(at: "A.mp4")
        try fixture.createFile(at: "B.mp4")
        try fixture.createFile(at: "C.mp4")
        // A folder moved to the Trash in the user's real home folder, which Tagivy can no longer open.
        let home = String(cString: try XCTUnwrap(getpwuid(getuid())).pointee.pw_dir)
        let trashedFolder = URL(fileURLWithPath: home + "/.Trash/Shoot-\(UUID().uuidString)", isDirectory: true)
        let sourceURLs = ["shoot": fixture.rootURL, "locked": fixture.rootURL, "trashed": trashedFolder]
        let locations = [
            VideoLocationRecord(videoID: "one-gone", sourceID: "shoot", relativePath: "A.mp4", isPrimary: true),
            VideoLocationRecord(videoID: "one-gone", sourceID: "shoot", relativePath: "Deleted.mp4"),
            VideoLocationRecord(videoID: "confirmed-gone", sourceID: "shoot", relativePath: "B.mp4", isPrimary: true),
            VideoLocationRecord(videoID: "confirmed-gone", sourceID: "shoot", relativePath: "Old.mp4", isAvailable: false),
            VideoLocationRecord(videoID: "intact", sourceID: "shoot", relativePath: "C.mp4", isPrimary: true),
            VideoLocationRecord(videoID: "intact", sourceID: "locked", relativePath: "Elsewhere.mp4"),
            VideoLocationRecord(videoID: "single", sourceID: "shoot", relativePath: "Gone.mp4", isPrimary: true),
            VideoLocationRecord(videoID: "trashed-folder", sourceID: "shoot", relativePath: "A.mp4", isPrimary: true),
            VideoLocationRecord(
                videoID: "trashed-folder", sourceID: "trashed", relativePath: "Clip.mp4",
                lastKnownPath: trashedFolder.appendingPathComponent("Clip.mp4").path
            ),
        ]

        let counts = LibraryAccessCoordinator.missingCopyCounts(
            locations: locations, sourceURLs: sourceURLs, activeSourceIDs: ["shoot"]
        )

        // A copy Tagivy has no access to isn't reported as gone unless it is in the Trash, and a
        // video's only file is Unavailable Videos' concern.
        XCTAssertEqual(counts, ["one-gone": 1, "confirmed-gone": 1, "trashed-folder": 1])
        for (videoID, count) in counts {
            let copies = LibraryAccessCoordinator.videoCopies(
                locations: locations.filter { $0.videoID == videoID }, sourceURLs: sourceURLs, activeSourceIDs: ["shoot"]
            )
            XCTAssertEqual(copies.filter { $0.status == .missing }.count, count)
        }
    }

    func testDiscoveryFindsSupportedVideosAndSkipsExcludedLocations() throws {
        let fixture = try DiscoveryFixture()
        defer { fixture.remove() }
        try fixture.createFile(at: "clip.MP4")
        try fixture.createFile(at: "Nested/movie.mov")
        try fixture.createFile(at: "notes.txt")
        try fixture.createFile(at: ".Hidden/secret.mp4")
        try fixture.createFile(at: "Example.app/inside.mp4")
        try fixture.createDirectory(at: "Linked")
        try FileManager.default.createSymbolicLink(
            at: fixture.rootURL.appendingPathComponent("LinkedAlias"),
            withDestinationURL: fixture.rootURL.appendingPathComponent("Linked")
        )
        try fixture.createFile(at: "Linked/visible.m4v")

        let videos = try VideoFileDiscovery().discoverVideos(at: fixture.rootURL)

        XCTAssertEqual(
            videos.map(\.relativePath),
            ["clip.MP4", "Linked/visible.m4v", "Nested/movie.mov"]
        )
        XCTAssertEqual(videos.first?.fileExtension, "mp4")
    }

    func testMXFIsDiscoveredAndAcceptedForImportInAnyCase() throws {
        let fixture = try DiscoveryFixture()
        defer { fixture.remove() }
        try fixture.createFile(at: "Card/CLIP0001.MXF")
        try fixture.createFile(at: "export.mxf")

        let videos = try VideoFileDiscovery().discoverVideos(at: fixture.rootURL)

        XCTAssertEqual(videos.map(\.relativePath), ["Card/CLIP0001.MXF", "export.mxf"])
        XCTAssertEqual(Set(videos.map(\.fileExtension)), ["mxf"])
        let droppedFile = fixture.rootURL.appendingPathComponent("Card/CLIP0001.MXF")
        XCTAssertEqual(VideoFileDiscovery.importRoot(for: droppedFile)?.kind, .videoFile)
        XCTAssertTrue(VideoFileDiscovery.isSupportedVideoURL(URL(fileURLWithPath: "/synthetic/a.Mxf")))
        // The open panel filters by the system's MXF type.
        XCTAssertEqual(UTType(filenameExtension: "mxf"), UTType("org.smpte.mxf"))
    }

    func testAVCHDClipsAreDiscoveredInsideACameraCard() throws {
        let fixture = try DiscoveryFixture()
        defer { fixture.remove() }
        try fixture.createFile(at: "PRIVATE/AVCHD/BDMV/STREAM/00000.MTS")
        try fixture.createFile(at: "export.m2ts")

        let videos = try VideoFileDiscovery().discoverVideos(at: fixture.rootURL)

        XCTAssertEqual(videos.map(\.relativePath), ["export.m2ts", "PRIVATE/AVCHD/BDMV/STREAM/00000.MTS"])
        let card = fixture.rootURL.appendingPathComponent("PRIVATE/AVCHD")
        XCTAssertEqual(VideoFileDiscovery.importRoot(for: card)?.kind, .directory)
        XCTAssertTrue(VideoFileDiscovery.isCameraCardPackage(card))
    }

    // The import notice names only counts that aren't zero, such as "Added 2 videos".
    @MainActor
    func testImportResultOmitsZeroCounts() {
        let addedOnly = VideoGridViewController.importResultParts(
            added: 2, existing: 0, createdFolderTags: 0, failedVideos: 0, failedInputs: 0
        )
        XCTAssertEqual(addedOnly.count, 1)
        XCTAssertEqual(addedOnly.first, String(localized: .importResultAdded(2)))
        let existingOnly = VideoGridViewController.importResultParts(
            added: 0, existing: 3, createdFolderTags: 0, failedVideos: 0, failedInputs: 0
        )
        XCTAssertEqual(existingOnly, [String(localized: .importResultExisting(3))])
    }

    func testLargeDirectoryDiscoveryCompletesWithoutDroppingVideos() throws {
        let fixture = try DiscoveryFixture()
        defer { fixture.remove() }
        for index in 0..<1_000 {
            try fixture.createFile(at: String(format: "Batch/%04d.mp4", index))
        }

        let started = Date()
        let videos = try VideoFileDiscovery().discoverVideos(at: fixture.rootURL)

        XCTAssertEqual(videos.count, 1_000)
        XCTAssertLessThan(Date().timeIntervalSince(started), 5)
    }

    func testUnreadableOrMissingRootFailsWithoutReturningPartialSuccess() throws {
        let missingRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("MissingVideoRoot-\(UUID().uuidString)")

        XCTAssertThrowsError(try VideoFileDiscovery().discoverVideos(at: missingRoot))
    }
}

private struct DiscoveryFixture {
    let rootURL: URL

    init() throws {
        rootURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("VideoDiscoveryTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: rootURL, withIntermediateDirectories: true)
    }

    func createDirectory(at relativePath: String) throws {
        try FileManager.default.createDirectory(
            at: rootURL.appendingPathComponent(relativePath, isDirectory: true),
            withIntermediateDirectories: true
        )
    }

    func createFile(at relativePath: String) throws {
        let url = rootURL.appendingPathComponent(relativePath)
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try Data([0x00]).write(to: url)
    }

    func remove() {
        try? FileManager.default.removeItem(at: rootURL)
    }
}

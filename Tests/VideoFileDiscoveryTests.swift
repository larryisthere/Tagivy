import UniformTypeIdentifiers
import XCTest
@testable import Tagivy

final class VideoFileDiscoveryTests: XCTestCase {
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

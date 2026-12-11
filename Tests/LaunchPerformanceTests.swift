import SQLite3
import XCTest
@testable import Tagivy

/// Launch with a large library: the grid shows the library as last seen before any of its files
/// are checked, and the checks it then runs stay cheap per file.
@MainActor
final class LaunchPerformanceTests: XCTestCase {
    func testLibraryShowsBeforeItsFilesAreChecked() async throws {
        let library = try await SyntheticLibrary(videoCount: 200, tagCount: 20)
        defer { library.remove() }
        let store = try DatabaseStore(databaseURL: library.databaseURL)
        let mediaService = try MediaProcessingService(cacheDirectory: library.cacheRoot)
        let coordinator = LibraryAccessCoordinator(database: store, mediaService: mediaService)
        var events: [String] = []
        coordinator.onRestorePhaseChanged = { events.append($0) }
        coordinator.onVideosChanged = { videos, _ in events.append("videos \(videos.count)") }

        coordinator.restoreLibrary()
        for _ in 0..<2_000 where events.last != "done" {
            try await Task.sleep(for: .milliseconds(10))
        }

        XCTAssertEqual(events.last, "done")
        let firstVideos = try XCTUnwrap(events.firstIndex(of: "videos 200"))
        let fileCheck = try XCTUnwrap(events.firstIndex(of: "locations"))
        XCTAssertLessThan(firstVideos, fileCheck, "\(events)")
        XCTAssertLessThan(try XCTUnwrap(events.firstIndex(of: "thumbnail-cache")), try XCTUnwrap(events.firstIndex(of: "media-queue")))
        XCTAssertLessThan(fileCheck, try XCTUnwrap(events.firstIndex(of: "thumbnail-cache")))
    }

    func testFoldersWhoseAccessOrDriveIsMissingArePresumedUnavailableWithoutReadingFiles() {
        func location(_ video: String, _ source: String, path: String?) -> VideoLocationRecord {
            VideoLocationRecord(videoID: video, sourceID: source, relativePath: "\(video).mov", lastKnownPath: path)
        }
        let missingDrive = URL(fileURLWithPath: "/Volumes/Tagivy Missing \(UUID().uuidString)", isDirectory: true)
        let presumed = LibraryAccessCoordinator.presumeVideoAccess(
            locations: [
                location("here", "open", path: "/Users/editor/Footage/here.mov"),
                location("unplugged", "drive", path: missingDrive.appendingPathComponent("unplugged.mov").path),
                location("locked", "denied", path: "/Users/editor/Locked/locked.mov"),
                location("both", "denied", path: "/Users/editor/Locked/both.mov"),
                location("both", "open", path: "/Users/editor/Footage/both.mov"),
            ],
            sourceURLs: [
                "open": URL(fileURLWithPath: "/Users/editor/Footage", isDirectory: true),
                "denied": URL(fileURLWithPath: "/Users/editor/Locked", isDirectory: true),
                "drive": missingDrive,
            ],
            activeSourceIDs: ["open"],
            authorizedSourceIDs: ["open", "denied", "drive"],
            sourceDisplayNames: ["open": "Footage", "denied": "Locked", "drive": "Drive"]
        )
        XCTAssertEqual(presumed.fileURLs, [
            "here": URL(fileURLWithPath: "/Users/editor/Footage/here.mov"),
            "both": URL(fileURLWithPath: "/Users/editor/Footage/both.mov"),
        ])
        XCTAssertEqual(presumed.offlineSourceNames, ["unplugged": "Drive"])
        XCTAssertEqual(presumed.accessLostSourceNames, ["locked": "Locked"])
    }

    func testTrashIsRecognizedByPathOnEveryVolume() {
        let trash = TrashDirectories()
        let home = FileManager.default.homeDirectoryForCurrentUser
        XCTAssertTrue(LibraryAccessCoordinator.isURLInTrash(home.appendingPathComponent(".Trash/clip.mov"), trash: trash))
        XCTAssertTrue(LibraryAccessCoordinator.isURLInTrash(URL(fileURLWithPath: "/Volumes/Drive/.Trashes/501/clip.mov"), trash: trash))
        XCTAssertTrue(LibraryAccessCoordinator.isURLInTrash(URL(fileURLWithPath: "/.Trashes/501/clip.mov"), trash: trash))
        XCTAssertFalse(LibraryAccessCoordinator.isURLInTrash(URL(fileURLWithPath: "/Volumes/Drive/Footage/clip.mov"), trash: trash))
        XCTAssertFalse(LibraryAccessCoordinator.isURLInTrash(home.appendingPathComponent("Movies/.Trash clip.mov"), trash: trash))
        XCTAssertFalse(LibraryAccessCoordinator.isURLInTrash(home.appendingPathComponent("Movies/clip.mov"), trash: trash))
    }

    func testLocalFilesAreNotCloudPlaceholdersAndAreCheckedWithoutStatusLookups() throws {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("TagivyProbe-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let files = try (0..<3).map { index -> URL in
            let file = folder.appendingPathComponent("clip-\(index).mov")
            try Data([1]).write(to: file)
            return file
        }
        let probe = CloudPlaceholderProbe()
        for file in files {
            XCTAssertEqual(probe.isPlaceholder(at: file), VideoCloudReadiness.isPlaceholder(at: file))
            XCTAssertFalse(probe.isPlaceholder(at: file))
        }
    }

    func testLaunchCacheSweepKeepsThumbnailsWrittenWhileItRuns() async throws {
        let cache = FileManager.default.temporaryDirectory
            .appendingPathComponent("TagivySweep-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: cache) }
        let service = try MediaProcessingService(cacheDirectory: cache)
        let stale = service.thumbnailURL(for: "stale")
        let fresh = service.thumbnailURL(for: "fresh")
        let kept = service.thumbnailURL(for: "kept")
        for url in [stale, fresh, kept] { try Data([0xFF]).write(to: url) }
        let sweepStart = Date()
        try FileManager.default.setAttributes([.modificationDate: sweepStart.addingTimeInterval(-60)], ofItemAtPath: stale.path)
        try FileManager.default.setAttributes([.modificationDate: sweepStart.addingTimeInterval(-60)], ofItemAtPath: kept.path)
        try FileManager.default.setAttributes([.modificationDate: sweepStart.addingTimeInterval(1)], ofItemAtPath: fresh.path)

        try await service.removeUnreferencedThumbnails(retaining: ["kept"], writtenBefore: sweepStart)

        XCTAssertFalse(FileManager.default.fileExists(atPath: stale.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: fresh.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: kept.path))
    }

    func testOnlyVideosThatNeedProcessingAreQueuedAtLaunch() async throws {
        let cache = FileManager.default.temporaryDirectory
            .appendingPathComponent("TagivyQueue-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: cache) }
        let service = try MediaProcessingService(cacheDirectory: cache)
        try Data([0xFF]).write(to: service.thumbnailURL(for: "cached"))
        func video(_ id: String, thumbnail: String?, status: VideoRecord.ProcessingStatus = .completed,
                   fingerprint: Data? = Data([1])) -> VideoRecord {
            VideoRecord(
                id: id, libraryID: LibraryRecord.primaryID, relativePath: "\(id).mov", filename: "\(id).mov",
                fileExtension: "mov", fileSize: 1, creationDate: nil, modificationDate: nil, duration: 1,
                width: 1920, height: 1080, thumbnailID: thumbnail, metadataStatus: .completed,
                thumbnailStatus: status, firstIndexedAt: Date(), availability: .available,
                contentFingerprint: fingerprint
            )
        }
        let videos = [
            video("done", thumbnail: "cached"),
            video("lost-thumbnail", thumbnail: "evicted"),
            video("pending", thumbnail: nil, status: .pending),
            video("unidentified", thumbnail: "cached", fingerprint: nil),
            video("failed", thumbnail: nil, status: .failed),
        ]

        let queued = await service.videosNeedingProcessing(videos).map(\.id)
        var expected: [String] = []
        for video in videos where await service.needsProcessing(video) { expected.append(video.id) }

        XCTAssertEqual(queued, ["lost-thumbnail", "pending", "unidentified"])
        XCTAssertEqual(queued, expected)
    }
}

/// A folder of placeholder clips, a library database that indexes them with tags and finished
/// media, and a thumbnail cache holding a thumbnail and a skimming strip for each clip.
struct SyntheticLibrary {
    let directoryURL: URL
    let databaseURL: URL
    let mediaRoot: URL
    let cacheRoot: URL

    init(videoCount: Int, tagCount: Int) async throws {
        let fileManager = FileManager.default
        directoryURL = fileManager.temporaryDirectory
            .appendingPathComponent("TagivyLaunch-\(UUID().uuidString)", isDirectory: true)
        databaseURL = directoryURL.appendingPathComponent("library.sqlite3")
        mediaRoot = directoryURL.appendingPathComponent("Footage", isDirectory: true)
        cacheRoot = directoryURL.appendingPathComponent("Caches", isDirectory: true)
        try fileManager.createDirectory(at: mediaRoot, withIntermediateDirectories: true)

        let clip = Data(repeating: 0x5A, count: 64)
        var paths: [String] = []
        for index in 0..<videoCount {
            let folder = String(format: "Shoot %03d", index / 100)
            let relativePath = "\(folder)/Clip \(String(format: "%05d", index)).mov"
            if index % 100 == 0 {
                try fileManager.createDirectory(
                    at: mediaRoot.appendingPathComponent(folder, isDirectory: true),
                    withIntermediateDirectories: true
                )
            }
            try clip.write(to: mediaRoot.appendingPathComponent(relativePath))
            paths.append(relativePath)
        }

        let bookmark: Data
        if let scoped = try? mediaRoot.bookmarkData(
            options: [.withSecurityScope, .securityScopeAllowOnlyReadAccess],
            includingResourceValuesForKeys: nil,
            relativeTo: nil
        ) {
            bookmark = scoped
        } else {
            bookmark = try mediaRoot.bookmarkData()
        }
        let store = try DatabaseStore(databaseURL: databaseURL)
        try await store.saveLibrary(LibraryRecord(
            id: LibraryRecord.primaryID, name: "Footage", rootBookmarkData: Data(),
            createdAt: Date(timeIntervalSince1970: 100), lastScanAt: nil
        ))
        try Self.populate(
            databaseURL: databaseURL, mediaRoot: mediaRoot, bookmark: bookmark,
            paths: paths, tagCount: tagCount
        )

        let thumbnails = cacheRoot
            .appendingPathComponent(AppConfiguration.bundleIdentifier, isDirectory: true)
            .appendingPathComponent("Thumbnails", isDirectory: true)
        try fileManager.createDirectory(at: thumbnails, withIntermediateDirectories: true)
        let jpeg = Data(repeating: 0xFF, count: 512)
        for index in 0..<videoCount {
            let id = "thumb-\(index)"
            try jpeg.write(to: thumbnails.appendingPathComponent(id).appendingPathExtension("jpg"))
            try jpeg.write(to: thumbnails
                .appendingPathComponent(SkimmingFrames.fileName(thumbnailID: id))
                .appendingPathExtension("jpg"))
        }
    }

    func remove() {
        try? FileManager.default.removeItem(at: directoryURL)
    }

    private static func populate(
        databaseURL: URL, mediaRoot: URL, bookmark: Data, paths: [String], tagCount: Int
    ) throws {
        var database: OpaquePointer?
        guard sqlite3_open(databaseURL.path, &database) == SQLITE_OK, let database else {
            throw CocoaError(.fileReadUnknown)
        }
        defer { sqlite3_close(database) }
        func exec(_ sql: String) throws {
            guard sqlite3_exec(database, sql, nil, nil, nil) == SQLITE_OK else {
                throw NSError(domain: "SyntheticLibrary", code: 1, userInfo: [
                    NSLocalizedDescriptionKey: String(cString: sqlite3_errmsg(database)),
                ])
            }
        }
        func run(_ sql: String, rows: Int, bind: (OpaquePointer, Int) -> Void) throws {
            var statement: OpaquePointer?
            guard sqlite3_prepare_v2(database, sql, -1, &statement, nil) == SQLITE_OK, let statement else {
                throw NSError(domain: "SyntheticLibrary", code: 2, userInfo: [
                    NSLocalizedDescriptionKey: String(cString: sqlite3_errmsg(database)),
                ])
            }
            defer { sqlite3_finalize(statement) }
            for row in 0..<rows {
                sqlite3_reset(statement)
                sqlite3_clear_bindings(statement)
                bind(statement, row)
                guard sqlite3_step(statement) == SQLITE_DONE else {
                    throw NSError(domain: "SyntheticLibrary", code: 3, userInfo: [
                        NSLocalizedDescriptionKey: String(cString: sqlite3_errmsg(database)),
                    ])
                }
            }
        }
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        func text(_ statement: OpaquePointer, _ index: Int32, _ value: String?) {
            if let value {
                sqlite3_bind_text(statement, index, value, -1, transient)
            } else {
                sqlite3_bind_null(statement, index)
            }
        }
        func blob(_ statement: OpaquePointer, _ index: Int32, _ value: Data) {
            _ = value.withUnsafeBytes {
                sqlite3_bind_blob(statement, index, $0.baseAddress, Int32(value.count), transient)
            }
        }

        let videoColumns = try columns(of: "videos", in: database)
        let locationColumns = try columns(of: "video_locations", in: database)
        let sourceColumns = try columns(of: "source_authorizations", in: database)
        let tagColumns = try columns(of: "tags", in: database)
        let now = Date().timeIntervalSince1970

        try exec("BEGIN")
        var sourceValues: [String: (OpaquePointer, Int32) -> Void] = [
            "id": { text($0, $1, "source-footage") },
            "library_id": { text($0, $1, LibraryRecord.primaryID) },
            "display_name": { text($0, $1, "Footage") },
            "root_bookmark_data": { blob($0, $1, bookmark) },
            "created_at": { sqlite3_bind_double($0, $1, 100) },
            "scans_descendants": { sqlite3_bind_int($0, $1, 1) },
            "scan_policy_explicit": { sqlite3_bind_int($0, $1, 1) },
        ]
        sourceValues = sourceValues.filter { sourceColumns.contains($0.key) }
        try insert(into: "source_authorizations", values: sourceValues, rows: 1, run: run)

        let roots = max(1, tagCount / 10)
        let tagIDs = (0..<tagCount).map { "tag-\($0)" }
        let tagName: (Int) -> String = { $0 < roots ? "Topic \($0)" : "Detail \($0)" }
        let tagValues: [String: (OpaquePointer, Int32, Int) -> Void] = [
            "id": { s, i, row in text(s, i, tagIDs[row]) },
            "library_id": { s, i, _ in text(s, i, LibraryRecord.primaryID) },
            "name": { s, i, row in text(s, i, tagName(row)) },
            "normalized_name": { s, i, row in text(s, i, tagName(row).lowercased()) },
            "parent_id": { s, i, row in text(s, i, row < roots ? nil : tagIDs[row % roots]) },
            "sort_order": { s, i, row in sqlite3_bind_int(s, i, Int32(row)) },
            "source": { s, i, _ in text(s, i, "user") },
            "created_at": { s, i, _ in sqlite3_bind_double(s, i, now) },
            "updated_at": { s, i, _ in sqlite3_bind_double(s, i, now) },
        ]
        try insertRows(into: "tags", values: tagValues.filter { tagColumns.contains($0.key) },
                       rows: tagCount, run: run)

        let videoValues: [String: (OpaquePointer, Int32, Int) -> Void] = [
            "id": { s, i, row in text(s, i, "video-\(row)") },
            "library_id": { s, i, _ in text(s, i, LibraryRecord.primaryID) },
            "relative_path": { s, i, row in text(s, i, paths[row]) },
            "filename": { s, i, row in text(s, i, URL(fileURLWithPath: paths[row]).lastPathComponent) },
            "file_extension": { s, i, _ in text(s, i, "mov") },
            "file_size": { s, i, _ in sqlite3_bind_int64(s, i, 64) },
            "creation_date": { s, i, row in sqlite3_bind_double(s, i, now - Double(row) * 600) },
            "modification_date": { s, i, row in sqlite3_bind_double(s, i, now - Double(row) * 600) },
            "duration": { s, i, row in sqlite3_bind_double(s, i, Double(5 + row % 120)) },
            "width": { s, i, row in sqlite3_bind_int(s, i, row % 7 == 0 ? 1080 : 3840) },
            "height": { s, i, row in sqlite3_bind_int(s, i, row % 7 == 0 ? 1920 : 2160) },
            "thumbnail_id": { s, i, row in text(s, i, "thumb-\(row)") },
            "metadata_status": { s, i, _ in text(s, i, "completed") },
            "thumbnail_status": { s, i, _ in text(s, i, "completed") },
            "first_indexed_at": { s, i, row in sqlite3_bind_double(s, i, now - 86_400 * 30 - Double(row)) },
            "availability_status": { s, i, _ in text(s, i, "available") },
            "content_fingerprint": { s, i, row in blob(s, i, Data("fingerprint-\(row)".utf8)) },
            "created_at": { s, i, _ in sqlite3_bind_double(s, i, now) },
            "updated_at": { s, i, _ in sqlite3_bind_double(s, i, now) },
            "file_resource_identifier": { s, i, row in blob(s, i, Data("file-\(row)".utf8)) },
            "volume_identifier": { s, i, _ in blob(s, i, Data("volume".utf8)) },
            "media_source_info": { s, i, _ in sqlite3_bind_null(s, i) },
        ]
        try insertRows(into: "videos", values: videoValues.filter { videoColumns.contains($0.key) },
                       rows: paths.count, run: run)

        let locationValues: [String: (OpaquePointer, Int32, Int) -> Void] = [
            "video_id": { s, i, row in text(s, i, "video-\(row)") },
            "source_id": { s, i, _ in text(s, i, "source-footage") },
            "relative_path": { s, i, row in text(s, i, paths[row]) },
            "is_available": { s, i, _ in sqlite3_bind_int(s, i, 1) },
            "fallback_path_key": { s, i, row in
                blob(s, i, fallbackPathKey(for: mediaRoot.appendingPathComponent(paths[row])))
            },
            "volume_identifier": { s, i, _ in blob(s, i, Data("volume".utf8)) },
            "file_resource_identifier": { s, i, row in blob(s, i, Data("file-\(row)".utf8)) },
            "last_known_path": { s, i, row in text(s, i, mediaRoot.appendingPathComponent(paths[row]).path) },
            "created_at": { s, i, _ in sqlite3_bind_double(s, i, now) },
            "updated_at": { s, i, _ in sqlite3_bind_double(s, i, now) },
            "last_seen_at": { s, i, _ in sqlite3_bind_double(s, i, now) },
            "last_verified_at": { s, i, _ in sqlite3_bind_double(s, i, now) },
            "first_seen_at": { s, i, _ in sqlite3_bind_double(s, i, now) },
        ]
        try insertRows(into: "video_locations", values: locationValues.filter { locationColumns.contains($0.key) },
                       rows: paths.count, run: run)

        let assignmentsPerVideo = 3
        try run(
            "INSERT OR IGNORE INTO video_tags (video_id, tag_id, created_at) VALUES (?, ?, ?)",
            rows: paths.count * assignmentsPerVideo
        ) { statement, row in
            let video = row / assignmentsPerVideo
            let tag = (video * 7 + row % assignmentsPerVideo * 31) % tagIDs.count
            text(statement, 1, "video-\(video)")
            text(statement, 2, tagIDs[tag])
            sqlite3_bind_double(statement, 3, now - Double(row))
        }
        try exec("COMMIT")
    }

    private static func columns(of table: String, in database: OpaquePointer) throws -> Set<String> {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(database, "PRAGMA table_info(\(table))", -1, &statement, nil) == SQLITE_OK,
              let statement else { throw CocoaError(.fileReadUnknown) }
        defer { sqlite3_finalize(statement) }
        var names = Set<String>()
        while sqlite3_step(statement) == SQLITE_ROW {
            names.insert(String(cString: sqlite3_column_text(statement, 1)))
        }
        return names
    }

    private static func insert(
        into table: String,
        values: [String: (OpaquePointer, Int32) -> Void],
        rows: Int,
        run: (String, Int, (OpaquePointer, Int) -> Void) throws -> Void
    ) throws {
        try insertRows(into: table, values: values.mapValues { bind in { s, i, _ in bind(s, i) } },
                       rows: rows, run: run)
    }

    private static func insertRows(
        into table: String,
        values: [String: (OpaquePointer, Int32, Int) -> Void],
        rows: Int,
        run: (String, Int, (OpaquePointer, Int) -> Void) throws -> Void
    ) throws {
        let names = values.keys.sorted()
        let sql = "INSERT INTO \(table) (\(names.joined(separator: ", "))) VALUES (\(names.map { _ in "?" }.joined(separator: ", ")))"
        try run(sql, rows) { statement, row in
            for (offset, name) in names.enumerated() {
                values[name]?(statement, Int32(offset + 1), row)
            }
        }
    }
}

import AppKit
import SQLite3
import XCTest
@testable import Tagivy

/// Launch with a library the size testers report (about 8,000 clips with thumbnails and skimming
/// frames cached), built from synthetic files only.
@MainActor
final class LaunchPerformanceTests: XCTestCase {
    static let videoCount = 8_000
    static let tagCount = 300

    func testBenchmarkLaunchWithLargeLibrary() async throws {
        let library = try await SyntheticLibrary(videoCount: Self.videoCount, tagCount: Self.tagCount)
        let clock = ContinuousClock()
        func report(_ name: String, _ duration: Duration) {
            let ms = Double(duration.components.seconds) * 1_000
                + Double(duration.components.attoseconds) / 1e15
            print("LAUNCH-BENCH \(name): \(String(format: "%.1f", ms)) ms")
        }

        var start = clock.now
        let mediaService = try MediaProcessingService(cacheDirectory: library.cacheRoot)
        report("media-service-init", clock.now - start)

        start = clock.now
        let store = try DatabaseStore(databaseURL: library.databaseURL)
        _ = try await store.schemaVersion()
        report("database-open", clock.now - start)

        var coordinator: LibraryAccessCoordinator! = LibraryAccessCoordinator(database: store, mediaService: mediaService)
        var phaseStart = clock.now
        var lastPhase = "start"
        coordinator.restoreTrace = { phase in
            report("phase \(lastPhase)", clock.now - phaseStart)
            lastPhase = phase
            phaseStart = clock.now
        }
        var publications: [(at: ContinuousClock.Instant, count: Int)] = []
        coordinator.onVideosChanged = { videos, _ in publications.append((clock.now, videos.count)) }
        var countsAt: ContinuousClock.Instant?
        coordinator.onSidebarFilterCountsChanged = { _ in countsAt = countsAt ?? clock.now }
        var tagsAt: ContinuousClock.Instant?
        coordinator.onTagsChanged = { _ in tagsAt = tagsAt ?? clock.now }
        var finished = false
        let previousTrace = coordinator.restoreTrace
        coordinator.restoreTrace = { phase in
            previousTrace?(phase)
            if phase == "done" { finished = true }
        }

        let restoreStart = clock.now
        coordinator.restoreLibrary()
        while finished == false, clock.now - restoreStart < .seconds(120) {
            try await Task.sleep(for: .milliseconds(5))
        }
        XCTAssertTrue(finished)
        report("restore-total", clock.now - restoreStart)
        if let tagsAt { report("restore-to-tags", tagsAt - restoreStart) }
        for (index, publication) in publications.enumerated() {
            report("restore-to-videos #\(index + 1) (\(publication.count) videos)", publication.at - restoreStart)
        }
        if let countsAt { report("restore-to-sidebar-counts", countsAt - restoreStart) }

        // Main-actor work that keeps running after restore (media queue, relocation watching).
        var probes: [Duration] = []
        for _ in 0..<120 {
            let before = clock.now
            await Task.yield()
            try await Task.sleep(for: .milliseconds(25))
            probes.append(clock.now - before - .milliseconds(25))
        }
        report("post-restore-main-actor-max-lag", probes.max() ?? .zero)
        report("post-restore-main-actor-total-lag (3 s)", probes.reduce(.zero, +))

        // Individual store reads used at launch.
        for (name, read) in [
            ("db fetchTags", { _ = try await store.fetchTags(libraryID: LibraryRecord.primaryID) }),
            ("db fetchVideos(query)", {
                _ = try await store.fetchVideos(
                    libraryID: LibraryRecord.primaryID,
                    query: LibraryQueryRequest(baseFilter: .all, temporaryFilenameSearch: "", rule: .standard)
                )
            }),
            ("db fetchVideos(all)", { _ = try await store.fetchVideos(libraryID: LibraryRecord.primaryID) }),
            ("db fetchVideoLocations", { _ = try await store.fetchVideoLocations() }),
            ("db fetchSidebarFilterCounts", {
                _ = try await store.fetchSidebarFilterCounts(libraryID: LibraryRecord.primaryID)
            }),
            ("db fetchReferencedThumbnailIDs", { _ = try await store.fetchReferencedThumbnailIDs() }),
        ] as [(String, () async throws -> Void)] {
            let before = clock.now
            try await read()
            report(name, clock.now - before)
        }
        start = clock.now
        let referenced = try await store.fetchReferencedThumbnailIDs()
        try await mediaService.removeUnreferencedThumbnails(retaining: referenced)
        report("cache removeUnreferencedThumbnails", clock.now - start)
        start = clock.now
        try await mediaService.pruneCache()
        report("cache prune", clock.now - start)

        // File-system primitives the location pass uses for each clip.
        let files = try await store.fetchVideoLocations().map { library.mediaRoot.appendingPathComponent($0.relativePath) }
        func timeEach(_ name: String, _ body: (URL) -> Void) {
            let before = clock.now
            for file in files { body(file) }
            report("each \(name)", clock.now - before)
        }
        timeEach("trashDirectory") { _ = try? FileManager.default.url(
            for: .trashDirectory, in: .userDomainMask, appropriateFor: $0, create: false) }
        timeEach("fileExists") { _ = FileManager.default.fileExists(atPath: $0.path) }
        timeEach("isPlaceholder") { _ = VideoCloudReadiness.isPlaceholder(at: $0) }
        timeEach("ubiquitousStatus") { _ = try? $0.resourceValues(forKeys: [.ubiquitousItemDownloadingStatusKey]) }
        timeEach("standardizedFileURL") { _ = $0.standardizedFileURL }
        timeEach("appendingPathComponent") { _ = library.mediaRoot.appendingPathComponent($0.lastPathComponent) }
        timeEach("appendingPathComponent isDirectory") {
            _ = library.mediaRoot.appendingPathComponent($0.lastPathComponent, isDirectory: false)
        }
        timeEach("fallbackPathKey") { _ = fallbackPathKey(for: $0) }
        timeEach("homeDirectory") { _ in _ = FileManager.default.homeDirectoryForCurrentUser }
        timeEach("pathComponents") { _ = $0.pathComponents }
        print("LAUNCH-BENCH isUbiquitousItem: \(String(describing: try? files[0].resourceValues(forKeys: [.isUbiquitousItemKey]).isUbiquitousItem))")
        let probe = CloudPlaceholderProbe()
        timeEach("CloudPlaceholderProbe") { _ = probe.isPlaceholder(at: $0) }
        let trash = TrashDirectories()
        timeEach("isURLInTrash shared") { _ = LibraryAccessCoordinator.isURLInTrash($0, trash: trash) }
        timeEach("appending 2 components") {
            _ = library.mediaRoot.appendingPathComponent("Shoot 001", isDirectory: true)
                .appendingPathComponent($0.lastPathComponent)
        }

        // First window contents.
        let tags = try await store.fetchTags(libraryID: LibraryRecord.primaryID)
        let videos = try await store.fetchVideos(libraryID: LibraryRecord.primaryID)
        let split = Self.makeLibraryViewController()
        let window = NSWindow(
            contentRect: CGRect(x: 0, y: 0, width: 1400, height: 900),
            styleMask: [.titled, .resizable], backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        window.contentViewController = split
        window.setContentSize(NSSize(width: 1400, height: 900))
        window.layoutIfNeeded()
        start = clock.now
        split.setTags(tags)
        window.layoutIfNeeded()
        report("ui setTags", clock.now - start)
        start = clock.now
        split.setTags(tags)
        window.layoutIfNeeded()
        report("ui setTags again", clock.now - start)
        func descendants(_ controller: NSViewController) -> [NSViewController] {
            [controller] + controller.children.flatMap(descendants)
        }
        for child in descendants(split) {
            if let sidebar = child as? SidebarViewController {
                start = clock.now
                sidebar.setTags(tags)
                window.layoutIfNeeded()
                report("ui sidebar.setTags", clock.now - start)
            }
            if let inspector = child as? InspectorViewController {
                start = clock.now
                inspector.setTags(tags)
                window.layoutIfNeeded()
                report("ui inspector.setTags", clock.now - start)
            }
        }
        start = clock.now
        split.setVideos(videos, queryGeneration: 0)
        window.layoutIfNeeded()
        window.displayIfNeeded()
        report("ui setVideos", clock.now - start)
        print("LAUNCH-BENCH closing window")
        window.contentViewController = nil
        window.close()
        print("LAUNCH-BENCH releasing coordinator")
        coordinator.restoreTrace = nil
        coordinator.onVideosChanged = nil
        coordinator = nil
        try await Task.sleep(for: .seconds(1))
        print("LAUNCH-BENCH done")
    }

    private static func makeLibraryViewController() -> LibrarySplitViewController {
        LibrarySplitViewController(
            onCancelImport: {},
            onImportDroppedItems: { _ in },
            onScanForNewVideos: {},
            onChooseAdditionalScanFolders: {},
            onImportScannedVideos: { _ in },
            onClearScanResults: {},
            onRemoveVideos: { _, completion in completion(false) },
            onRelinkVideo: { _ in },
            onRetryRelinkVideo: { _ in },
            onUndoLastMutation: {},
            onEndVideoRemovalUndo: {},
            onOpenVideo: { _ in },
            onRevealVideos: { _ in },
            onCopyPaths: { _ in },
            onPreviewVideos: { _ in },
            thumbnailURL: { _ in nil },
            resolveVideos: { _ in .empty },
            resolveVideosInScopes: { _ in .empty },
            filePath: { _ in nil },
            offlineSourceName: { _ in nil },
            onQueryChanged: { _, _, _ in },
            onCreateSmartCollection: { _, _, completion in completion(nil) },
            onUpdateSmartCollection: { _, _, _, completion in completion(nil) },
            onDeleteSmartCollection: { _, completion in completion(false) },
            onCreateTag: { _, _ in },
            onRenameTag: { _, _ in },
            onDeleteTags: { _ in },
            onMoveTags: { _, _, _ in },
            onSetTagColor: { _, _ in },
            onMergeTags: { _, _ in },
            onAssignVideos: { _, _ in },
            onAssignTagID: { _, _ in },
            onApplyTagDraft: { _, _, _, completion in completion(false) },
            loadTagStates: { _, completion in completion([:]) }
        )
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

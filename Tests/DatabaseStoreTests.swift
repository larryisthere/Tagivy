import XCTest
import SQLite3
@testable import Tagivy

final class DatabaseStoreTests: XCTestCase {
    func testMigrationCreatesCurrentSchema() async throws {
        let fixture = try DatabaseFixture()
        defer { fixture.remove() }

        let store = try DatabaseStore(databaseURL: fixture.databaseURL)

        let schemaVersion = try await store.schemaVersion()

        XCTAssertEqual(schemaVersion, DatabaseStore.currentSchemaVersion)
    }

    // Real libraries contain sources stored with a zero-length bookmark blob. SQLite returns a NULL
    // pointer for such blobs; reading them must not fail the whole source list (startup restore).
    func testZeroLengthBookmarksDecodeAsEmptyData() async throws {
        let fixture = try DatabaseFixture()
        defer { fixture.remove() }
        let store = try DatabaseStore(databaseURL: fixture.databaseURL)
        try await store.saveLibrary(makeLibraryRecord())
        try await store.saveSourceAuthorization(makeSource(id: "valid", name: "Valid"))
        try executeSQL(
            at: fixture.databaseURL,
            sql: """
            UPDATE libraries SET root_bookmark_data = X'';
            INSERT INTO source_authorizations (id, library_id, display_name, root_bookmark_data, created_at)
            VALUES ('empty', 'primary', 'Empty', X'', 50);
            """
        )

        let sources = try await store.fetchSourceAuthorizations()
        let library = try await store.fetchPrimaryLibrary()

        XCTAssertEqual(sources.map(\.id), ["empty", "valid"])
        XCTAssertEqual(sources.first?.rootBookmarkData, Data())
        XCTAssertEqual(sources.last?.rootBookmarkData, Data([0x02]))
        XCTAssertEqual(library?.rootBookmarkData, Data())
    }

    // Real libraries hold sources stored without access data whose videos are also reached through
    // a source that has it. Only those duplicates are removed; a video's only record is kept.
    func testRemovesSourcesWithoutAccessOnlyWhenAnotherSourceReachesTheirVideos() async throws {
        let fixture = try DatabaseFixture()
        defer { fixture.remove() }
        let store = try DatabaseStore(databaseURL: fixture.databaseURL)
        try await store.saveLibrary(makeLibraryRecord())
        for id in ["valid", "covered", "only", "stale-cover", "empty-unused"] {
            try await store.saveSourceAuthorization(makeSource(id: id, name: id))
        }
        let volume = Data("volume".utf8)
        func video(_ path: String, _ identity: String) -> DiscoveredVideo {
            makeDiscoveredVideo(path: path, size: 10, volumeIdentifier: volume,
                                fileResourceIdentifier: Data(identity.utf8))
        }
        _ = try await store.importVideos(sourceID: "valid", discoveredVideos: [video("Shared.mp4", "shared"), video("Gone.mp4", "gone")])
        _ = try await store.importVideos(sourceID: "covered", discoveredVideos: [video("Shared.mp4", "shared")])
        _ = try await store.importVideos(sourceID: "only", discoveredVideos: [video("Only.mp4", "only")])
        _ = try await store.importVideos(sourceID: "stale-cover", discoveredVideos: [video("Gone.mp4", "gone")])
        try executeSQL(
            at: fixture.databaseURL,
            sql: """
            UPDATE source_authorizations SET root_bookmark_data = X''
            WHERE id IN ('covered', 'only', 'stale-cover', 'empty-unused');
            UPDATE source_authorizations SET scans_descendants = 1 WHERE id = 'empty-unused';
            UPDATE video_locations SET is_available = 0
            WHERE source_id = 'valid' AND relative_path = 'Gone.mp4';
            """
        )

        let removed = try await store.removeRedundantSourcesWithoutAccess()
        let remaining = try await store.fetchSourceAuthorizations().map(\.id)
        let locations = try await store.fetchVideoLocations(includeUnavailable: true)
        let videos = try await store.fetchVideos(libraryID: LibraryRecord.primaryID)

        XCTAssertEqual(Set(removed), ["covered", "empty-unused"])
        XCTAssertEqual(Set(remaining), ["valid", "only", "stale-cover"])
        XCTAssertFalse(locations.contains { $0.sourceID == "covered" })
        XCTAssertEqual(videos.count, 3)
    }

    func testVersionTwoMigrationPreservesVideosAndTagRelations() async throws {
        let fixture = try DatabaseFixture()
        defer { fixture.remove() }
        try executeSQL(
            at: fixture.databaseURL,
            sql: """
            PRAGMA foreign_keys = ON;
            CREATE TABLE schema_migrations (version INTEGER PRIMARY KEY, applied_at REAL NOT NULL);
            INSERT INTO schema_migrations VALUES (1, 1), (2, 2);
            CREATE TABLE libraries (
                id TEXT PRIMARY KEY, name TEXT NOT NULL, root_bookmark_data BLOB NOT NULL,
                created_at REAL NOT NULL, last_scan_at REAL, last_fsevent_id INTEGER
            );
            CREATE TABLE scan_runs (
                id TEXT PRIMARY KEY, library_id TEXT NOT NULL REFERENCES libraries(id) ON DELETE CASCADE,
                started_at REAL NOT NULL, completed_at REAL, status TEXT NOT NULL
            );
            CREATE TABLE videos (
                id TEXT PRIMARY KEY, library_id TEXT NOT NULL REFERENCES libraries(id) ON DELETE CASCADE,
                relative_path TEXT NOT NULL, volume_identifier BLOB, file_resource_identifier BLOB,
                filename TEXT NOT NULL, file_extension TEXT NOT NULL, file_size INTEGER NOT NULL,
                creation_date REAL, modification_date REAL, duration REAL, width INTEGER, height INTEGER,
                thumbnail_id TEXT, metadata_status TEXT NOT NULL DEFAULT 'pending',
                thumbnail_status TEXT NOT NULL DEFAULT 'pending', availability_status TEXT NOT NULL DEFAULT 'available',
                first_indexed_at REAL NOT NULL, updated_at REAL NOT NULL,
                last_seen_scan_id TEXT REFERENCES scan_runs(id), UNIQUE(library_id, relative_path)
            );
            CREATE TABLE tags (
                id TEXT PRIMARY KEY, library_id TEXT NOT NULL REFERENCES libraries(id) ON DELETE CASCADE,
                name TEXT NOT NULL, normalized_name TEXT NOT NULL, parent_id TEXT REFERENCES tags(id) ON DELETE CASCADE,
                color TEXT, sort_order INTEGER NOT NULL, source TEXT NOT NULL,
                created_at REAL NOT NULL, updated_at REAL NOT NULL,
                UNIQUE(library_id, parent_id, normalized_name)
            );
            CREATE TABLE video_tags (
                video_id TEXT NOT NULL REFERENCES videos(id) ON DELETE CASCADE,
                tag_id TEXT NOT NULL REFERENCES tags(id) ON DELETE CASCADE,
                created_at REAL NOT NULL, PRIMARY KEY(video_id, tag_id)
            );
            CREATE TABLE finder_tag_import_mappings (
                library_id TEXT NOT NULL REFERENCES libraries(id) ON DELETE CASCADE,
                external_key TEXT NOT NULL, tag_id TEXT NOT NULL REFERENCES tags(id) ON DELETE CASCADE,
                first_imported_at REAL NOT NULL, last_seen_at REAL NOT NULL,
                PRIMARY KEY(library_id, external_key)
            );
            INSERT INTO libraries VALUES ('primary', 'Videos', X'01', 1, NULL, NULL);
            INSERT INTO videos (
                id, library_id, relative_path, filename, file_extension, file_size,
                metadata_status, thumbnail_status, availability_status, first_indexed_at, updated_at
            ) VALUES ('video-1', 'primary', 'A.mp4', 'A.mp4', 'mp4', 10, 'completed', 'completed', 'available', 1, 1);
            INSERT INTO tags VALUES ('tag-1', 'primary', '保留', '保留', NULL, NULL, 0, 'user', 1, 1);
            INSERT INTO video_tags VALUES ('video-1', 'tag-1', 1);
            """
        )

        let store = try DatabaseStore(databaseURL: fixture.databaseURL)
        let version = try await store.schemaVersion()
        let videos = try await store.fetchVideos(libraryID: LibraryRecord.primaryID)
        let sources = try await store.fetchSourceAuthorizations()
        let locations = try await store.fetchVideoLocations()
        let tags = try await store.fetchTags(libraryID: LibraryRecord.primaryID)
        let states = try await store.tagAssignmentStates(videoIDs: videos.map(\.id), tags: tags)

        XCTAssertEqual(version, DatabaseStore.currentSchemaVersion)
        XCTAssertEqual(videos.map(\.id), ["video-1"])
        XCTAssertEqual(sources.count, 1)
        XCTAssertEqual(locations.map(\.videoID), ["video-1"])
        XCTAssertEqual(states["tag-1"], .on)
    }

    func testPrimaryLibraryRoundTrip() async throws {
        let fixture = try DatabaseFixture()
        defer { fixture.remove() }
        let store = try DatabaseStore(databaseURL: fixture.databaseURL)
        let record = LibraryRecord(
            id: LibraryRecord.primaryID,
            name: "Videos",
            rootBookmarkData: Data([0x01, 0x02, 0x03]),
            createdAt: Date(timeIntervalSince1970: 100),
            lastScanAt: nil
        )

        try await store.saveLibrary(record)

        let savedRecord = try await store.fetchPrimaryLibrary()

        XCTAssertEqual(savedRecord, record)
    }

    func testRepeatedManualImportKeepsVideosOutsideCurrentSelection() async throws {
        let fixture = try DatabaseFixture()
        defer { fixture.remove() }
        let store = try DatabaseStore(databaseURL: fixture.databaseURL)
        try await store.saveLibrary(makeLibraryRecord())
        let firstImportDate = Date(timeIntervalSince1970: 200)

        let firstResult = try await store.importTestVideos(
            libraryID: LibraryRecord.primaryID,
            discoveredVideos: [
                makeDiscoveredVideo(path: "A.mp4", size: 10),
                makeDiscoveredVideo(path: "Folder/B.mov", size: 20),
            ],
            completedAt: firstImportDate
        )
        let firstA = try XCTUnwrap(firstResult.first { $0.relativePath == "A.mp4" })

        let secondResult = try await store.importTestVideos(
            libraryID: LibraryRecord.primaryID,
            discoveredVideos: [makeDiscoveredVideo(path: "A.mp4", size: 30)],
            completedAt: Date(timeIntervalSince1970: 300)
        )
        let secondA = try XCTUnwrap(secondResult.first { $0.relativePath == "A.mp4" })
        let allRecords = try await store.fetchVideos(
            libraryID: LibraryRecord.primaryID,
            includeMissing: true
        )
        let preservedB = try XCTUnwrap(allRecords.first { $0.relativePath == "Folder/B.mov" })

        XCTAssertEqual(secondResult.count, 2)
        XCTAssertEqual(secondA.id, firstA.id)
        XCTAssertEqual(secondA.firstIndexedAt, firstImportDate)
        XCTAssertEqual(secondA.fileSize, 30)
        XCTAssertEqual(preservedB.availability, .available)
    }

    func testMediaProcessingResultPersists() async throws {
        let fixture = try DatabaseFixture()
        defer { fixture.remove() }
        let store = try DatabaseStore(databaseURL: fixture.databaseURL)
        try await store.saveLibrary(makeLibraryRecord())
        let records = try await store.importTestVideos(
            libraryID: LibraryRecord.primaryID,
            discoveredVideos: [makeDiscoveredVideo(path: "A.mp4", size: 10)]
        )
        let video = try XCTUnwrap(records.first)

        let updated = try await store.updateMediaInfo(
            videoID: video.id,
            result: MediaProcessingResult(
                duration: 12.5,
                width: 1920,
                height: 1080,
                thumbnailID: video.id,
                metadataStatus: .completed,
                thumbnailStatus: .completed
            )
        )

        XCTAssertEqual(updated?.duration, 12.5)
        XCTAssertEqual(updated?.width, 1920)
        XCTAssertEqual(updated?.height, 1080)
        XCTAssertEqual(updated?.thumbnailID, video.id)
        XCTAssertEqual(updated?.metadataStatus, .completed)
        XCTAssertEqual(updated?.thumbnailStatus, .completed)
    }

    func testUnreadMXFStaysInLibraryAndIsFoundForRetry() async throws {
        let fixture = try DatabaseFixture()
        defer { fixture.remove() }
        let store = try DatabaseStore(databaseURL: fixture.databaseURL)
        try await store.saveLibrary(makeLibraryRecord())
        let records = try await store.importTestVideos(
            libraryID: LibraryRecord.primaryID,
            discoveredVideos: [
                makeDiscoveredVideo(path: "Card/CLIP0001.MXF", size: 10),
                makeDiscoveredVideo(path: "Card/CLIP0002.MXF", size: 11),
                makeDiscoveredVideo(path: "broken.mp4", size: 12),
            ]
        )
        let unread = MediaProcessingResult(
            duration: nil, width: nil, height: nil, thumbnailID: nil,
            metadataStatus: .failed, thumbnailStatus: .failed,
            mediaSourceInfo: MediaSourceInfo(containerFormat: "MXF")
        )
        for record in records where record.filename != "CLIP0002.MXF" {
            _ = try await store.updateMediaInfo(videoID: record.id, result: unread)
        }
        let readable = try XCTUnwrap(records.first { $0.filename == "CLIP0002.MXF" })
        _ = try await store.updateMediaInfo(videoID: readable.id, result: MediaProcessingResult(
            duration: 4, width: 1920, height: 1080, thumbnailID: "thumb",
            metadataStatus: .completed, thumbnailStatus: .completed
        ))

        let retry = try await store.fetchVideosWithUnreadMedia(libraryID: LibraryRecord.primaryID, fileExtensions: ["mxf"])

        XCTAssertEqual(retry.map(\.filename), ["CLIP0001.MXF"])
        XCTAssertEqual(retry.first?.availability, .available)
        XCTAssertEqual(retry.first?.mediaSourceInfo?.containerFormat, "MXF")
        let library = try await store.fetchVideos(libraryID: LibraryRecord.primaryID)
        XCTAssertEqual(library.count, 3)
    }

    func testHierarchicalTagsRejectDuplicatesAndCyclesAndCountDescendants() async throws {
        let fixture = try DatabaseFixture()
        defer { fixture.remove() }
        let store = try DatabaseStore(databaseURL: fixture.databaseURL)
        try await store.saveLibrary(makeLibraryRecord())
        let videos = try await store.importTestVideos(
            libraryID: LibraryRecord.primaryID,
            discoveredVideos: [makeDiscoveredVideo(path: "A.mp4", size: 10)]
        )
        let parentID = try await store.createTag(libraryID: LibraryRecord.primaryID, name: "工作", parentID: nil)
        let childID = try await store.createTag(libraryID: LibraryRecord.primaryID, name: "客户", parentID: parentID)
        try await store.setTagAssignment(tagID: childID, videoIDs: videos.map(\.id), enabled: true)

        do {
            _ = try await store.createTag(libraryID: LibraryRecord.primaryID, name: " 工作 ", parentID: nil)
            XCTFail("同层级规范化重名应被拒绝")
        } catch {}
        do {
            try await store.moveTag(id: parentID, parentID: childID, sortOrder: 0)
            XCTFail("将父标签移到后代下应被拒绝")
        } catch {}

        let tags = try await store.fetchTags(libraryID: LibraryRecord.primaryID)
        XCTAssertEqual(tags.first(where: { $0.id == parentID })?.videoCount, 1)
        XCTAssertEqual(tags.first(where: { $0.id == childID })?.videoCount, 1)
    }

    func testBatchAssignmentStatesAndMergePreserveRelationsAndChildren() async throws {
        let fixture = try DatabaseFixture()
        defer { fixture.remove() }
        let store = try DatabaseStore(databaseURL: fixture.databaseURL)
        try await store.saveLibrary(makeLibraryRecord())
        let videos = try await store.importTestVideos(
            libraryID: LibraryRecord.primaryID,
            discoveredVideos: [
                makeDiscoveredVideo(path: "A.mp4", size: 10),
                makeDiscoveredVideo(path: "B.mp4", size: 20),
            ]
        )
        let sourceID = try await store.createTag(libraryID: LibraryRecord.primaryID, name: "来源", parentID: nil)
        let targetID = try await store.createTag(libraryID: LibraryRecord.primaryID, name: "目标", parentID: nil)
        let childID = try await store.createTag(libraryID: LibraryRecord.primaryID, name: "子项", parentID: sourceID)
        try await store.setTagAssignment(tagID: sourceID, videoIDs: [videos[0].id], enabled: true)

        var tags = try await store.fetchTags(libraryID: LibraryRecord.primaryID)
        var states = try await store.tagAssignmentStates(videoIDs: videos.map(\.id), tags: tags)
        XCTAssertEqual(states[sourceID], .mixed)
        XCTAssertEqual(states[targetID], .off)

        try await store.setTagAssignment(tagID: sourceID, videoIDs: videos.map(\.id), enabled: true)
        tags = try await store.fetchTags(libraryID: LibraryRecord.primaryID)
        states = try await store.tagAssignmentStates(videoIDs: videos.map(\.id), tags: tags)
        XCTAssertEqual(states[sourceID], .on)

        try await store.mergeTag(sourceID: sourceID, targetID: targetID)
        tags = try await store.fetchTags(libraryID: LibraryRecord.primaryID)
        states = try await store.tagAssignmentStates(videoIDs: videos.map(\.id), tags: tags)
        XCTAssertNil(tags.first(where: { $0.id == sourceID }))
        XCTAssertEqual(tags.first(where: { $0.id == childID })?.parentID, targetID)
        XCTAssertEqual(states[targetID], .on)
    }

    func testColoringSeveralTagsIsOneStepThatUndoRestores() async throws {
        let fixture = try DatabaseFixture()
        defer { fixture.remove() }
        let store = try DatabaseStore(databaseURL: fixture.databaseURL)
        try await store.saveLibrary(makeLibraryRecord())
        let firstID = try await store.createTag(libraryID: LibraryRecord.primaryID, name: "一", parentID: nil)
        let secondID = try await store.createTag(libraryID: LibraryRecord.primaryID, name: "二", parentID: nil)
        let keptID = try await store.createTag(libraryID: LibraryRecord.primaryID, name: "留", parentID: nil)
        try await store.setTagColor(id: secondID, color: "blue")
        try await store.setTagColor(id: keptID, color: "green")
        let snapshot = try await store.captureTagState(libraryID: LibraryRecord.primaryID)

        try await store.setTagColor(ids: [firstID, secondID], color: "red")
        var colors = try await tagColors(in: store)
        XCTAssertEqual(colors[firstID], "red")
        XCTAssertEqual(colors[secondID], "red")
        XCTAssertEqual(colors[keptID], "green")

        try await store.restoreTagState(snapshot)
        colors = try await tagColors(in: store)
        XCTAssertEqual(colors[firstID], .some(nil))
        XCTAssertEqual(colors[secondID], "blue")
        XCTAssertEqual(colors[keptID], "green")
    }

    func testRecentlyAssignedTagsComeNewestFirstAndSurviveUndo() async throws {
        let fixture = try DatabaseFixture()
        defer { fixture.remove() }
        let store = try DatabaseStore(databaseURL: fixture.databaseURL)
        try await store.saveLibrary(makeLibraryRecord())
        let videos = try await store.importTestVideos(
            libraryID: LibraryRecord.primaryID,
            discoveredVideos: [
                makeDiscoveredVideo(path: "A.mp4", size: 10),
                makeDiscoveredVideo(path: "B.mp4", size: 20),
            ]
        )
        let oldID = try await store.createTag(libraryID: LibraryRecord.primaryID, name: "Old", parentID: nil)
        let newID = try await store.createTag(libraryID: LibraryRecord.primaryID, name: "New", parentID: nil)
        let reusedID = try await store.createTag(libraryID: LibraryRecord.primaryID, name: "Reused", parentID: nil)
        _ = try await store.createTag(libraryID: LibraryRecord.primaryID, name: "Unused", parentID: nil)
        let empty = try await store.captureTagState(libraryID: LibraryRecord.primaryID)
        func assigned(_ tagID: String, _ videoIndex: Int, at seconds: TimeInterval) -> VideoTagRelation {
            VideoTagRelation(videoID: videos[videoIndex].id, tagID: tagID, createdAt: Date(timeIntervalSince1970: seconds))
        }
        // Reused was first assigned long ago, then again to another video most recently.
        try await store.restoreTagState(TagStateSnapshot(
            libraryID: empty.libraryID,
            tags: empty.tags,
            relations: [
                assigned(reusedID, 0, at: 100),
                assigned(oldID, 0, at: 200),
                assigned(newID, 1, at: 300),
                assigned(reusedID, 1, at: 400),
            ],
            finderMappings: empty.finderMappings
        ))
        var recent = try await store.recentlyAssignedTagIDs(libraryID: LibraryRecord.primaryID)
        XCTAssertEqual(recent, [reusedID, newID, oldID])

        let snapshot = try await store.captureTagState(libraryID: LibraryRecord.primaryID)
        try await store.setTagAssignment(tagID: oldID, videoIDs: [videos[1].id], enabled: true)
        recent = try await store.recentlyAssignedTagIDs(libraryID: LibraryRecord.primaryID)
        XCTAssertEqual(recent.first, oldID)

        try await store.restoreTagState(snapshot)
        recent = try await store.recentlyAssignedTagIDs(libraryID: LibraryRecord.primaryID)
        XCTAssertEqual(recent, [reusedID, newID, oldID])
    }

    func testMergingSeveralTagsMovesTheirVideosAndChildrenAndUndoBringsThemBack() async throws {
        let fixture = try DatabaseFixture()
        defer { fixture.remove() }
        let store = try DatabaseStore(databaseURL: fixture.databaseURL)
        try await store.saveLibrary(makeLibraryRecord())
        let videos = try await store.importTestVideos(
            libraryID: LibraryRecord.primaryID,
            discoveredVideos: [
                makeDiscoveredVideo(path: "A.mp4", size: 10),
                makeDiscoveredVideo(path: "B.mp4", size: 20),
                makeDiscoveredVideo(path: "C.mp4", size: 30),
            ]
        )
        let firstID = try await store.createTag(libraryID: LibraryRecord.primaryID, name: "一", parentID: nil)
        let firstChildID = try await store.createTag(libraryID: LibraryRecord.primaryID, name: "一之子", parentID: firstID)
        let secondID = try await store.createTag(libraryID: LibraryRecord.primaryID, name: "二", parentID: nil)
        let targetID = try await store.createTag(libraryID: LibraryRecord.primaryID, name: "目标", parentID: nil)
        try await store.setTagAssignment(tagID: firstID, videoIDs: [videos[0].id], enabled: true)
        try await store.setTagAssignment(tagID: secondID, videoIDs: [videos[1].id], enabled: true)
        try await store.setTagAssignment(tagID: targetID, videoIDs: [videos[2].id], enabled: true)
        let snapshot = try await store.captureTagState(libraryID: LibraryRecord.primaryID)

        try await store.mergeTags(sourceIDs: [firstID, secondID], targetID: targetID)
        let merged = try await store.fetchTags(libraryID: LibraryRecord.primaryID)
        XCTAssertEqual(Set(merged.map(\.id)), [firstChildID, targetID])
        XCTAssertEqual(merged.first(where: { $0.id == firstChildID })?.parentID, targetID)
        let states = try await store.tagAssignmentStates(videoIDs: videos.map(\.id), tags: merged)
        XCTAssertEqual(states[targetID], .on)

        try await store.restoreTagState(snapshot)
        let restored = try await store.captureTagState(libraryID: LibraryRecord.primaryID)
        XCTAssertEqual(Set(restored.tags.map(\.id)), Set(snapshot.tags.map(\.id)))
        XCTAssertEqual(restored.tags.first(where: { $0.id == firstChildID })?.parentID, firstID)
        XCTAssertEqual(restored.relations, snapshot.relations)
    }

    func testMergingIntoATagInsideASourceChangesNothing() async throws {
        let fixture = try DatabaseFixture()
        defer { fixture.remove() }
        let store = try DatabaseStore(databaseURL: fixture.databaseURL)
        try await store.saveLibrary(makeLibraryRecord())
        let firstID = try await store.createTag(libraryID: LibraryRecord.primaryID, name: "一", parentID: nil)
        let secondID = try await store.createTag(libraryID: LibraryRecord.primaryID, name: "二", parentID: nil)
        let nestedID = try await store.createTag(libraryID: LibraryRecord.primaryID, name: "二之子", parentID: secondID)

        do {
            try await store.mergeTags(sourceIDs: [firstID, secondID], targetID: nestedID)
            XCTFail("Merging into a tag nested in a source should fail")
        } catch {}

        let tags = try await store.fetchTags(libraryID: LibraryRecord.primaryID)
        XCTAssertEqual(Set(tags.map(\.id)), [firstID, secondID, nestedID])
    }

    private func tagColors(in store: DatabaseStore) async throws -> [String: String?] {
        let tags = try await store.fetchTags(libraryID: LibraryRecord.primaryID)
        return Dictionary(uniqueKeysWithValues: tags.map { ($0.id, $0.color) })
    }

    func testMovingTagKeepsSiblingOrderContiguous() async throws {
        let fixture = try DatabaseFixture()
        defer { fixture.remove() }
        let store = try DatabaseStore(databaseURL: fixture.databaseURL)
        try await store.saveLibrary(makeLibraryRecord())
        let first = try await store.createTag(libraryID: LibraryRecord.primaryID, name: "一", parentID: nil)
        let second = try await store.createTag(libraryID: LibraryRecord.primaryID, name: "二", parentID: nil)
        let third = try await store.createTag(libraryID: LibraryRecord.primaryID, name: "三", parentID: nil)

        try await store.moveTag(id: third, parentID: nil, sortOrder: 0)

        let userTags = try await store.fetchTags(libraryID: LibraryRecord.primaryID).filter { $0.source == "user" }
        XCTAssertEqual(userTags.map(\.id), [third, first, second])
        XCTAssertEqual(userTags.map(\.sortOrder), [0, 1, 2])
    }

    func testDeletingSeveralTagsRemovesEachSubtreeAndKeepsTheRest() async throws {
        let fixture = try DatabaseFixture()
        defer { fixture.remove() }
        let store = try DatabaseStore(databaseURL: fixture.databaseURL)
        try await store.saveLibrary(makeLibraryRecord())
        let firstID = try await store.createTag(libraryID: LibraryRecord.primaryID, name: "一", parentID: nil)
        let childID = try await store.createTag(libraryID: LibraryRecord.primaryID, name: "一之子", parentID: firstID)
        let secondID = try await store.createTag(libraryID: LibraryRecord.primaryID, name: "二", parentID: nil)
        let keptID = try await store.createTag(libraryID: LibraryRecord.primaryID, name: "留", parentID: nil)

        try await store.deleteTags(ids: [firstID, childID, secondID])

        let remaining = try await store.fetchTags(libraryID: LibraryRecord.primaryID).map(\.id)
        XCTAssertEqual(remaining, [keptID])
    }

    func testDeletingParentRemovesSubtreeAndSnapshotRestoresTagState() async throws {
        let fixture = try DatabaseFixture()
        defer { fixture.remove() }
        let store = try DatabaseStore(databaseURL: fixture.databaseURL)
        try await store.saveLibrary(makeLibraryRecord())
        let videos = try await store.importTestVideos(
            libraryID: LibraryRecord.primaryID,
            discoveredVideos: [makeDiscoveredVideo(path: "A.mp4", size: 10)]
        )
        let parentID = try await store.createTag(libraryID: LibraryRecord.primaryID, name: "父级", parentID: nil)
        let childID = try await store.createTag(libraryID: LibraryRecord.primaryID, name: "子级", parentID: parentID)
        try await store.setTagAssignment(tagID: childID, videoIDs: videos.map(\.id), enabled: true)
        let snapshot = try await store.captureTagState(libraryID: LibraryRecord.primaryID)

        try await store.deleteTag(id: parentID)
        let afterDelete = try await store.fetchTags(libraryID: LibraryRecord.primaryID)
        XCTAssertNil(afterDelete.first(where: { $0.id == parentID || $0.id == childID }))

        try await store.restoreTagState(snapshot)
        let restored = try await store.captureTagState(libraryID: LibraryRecord.primaryID)
        XCTAssertEqual(Set(restored.tags.map(\.id)), Set(snapshot.tags.map(\.id)))
        XCTAssertEqual(restored.relations, snapshot.relations)
    }

    func testSearchWordsEachMatchTheFilenameAndCountsAgreeWithTheList() async throws {
        let fixture = try DatabaseFixture()
        defer { fixture.remove() }
        let store = try DatabaseStore(databaseURL: fixture.databaseURL)
        try await store.saveLibrary(makeLibraryRecord())
        let videos = try await store.importTestVideos(
            libraryID: LibraryRecord.primaryID,
            discoveredVideos: [
                makeDiscoveredVideo(path: "Drone Sunset Beach.mp4", size: 10),
                makeDiscoveredVideo(path: "Sunset City.mov", size: 20),
                makeDiscoveredVideo(path: "Drone Forest.mov", size: 30),
            ],
            completedAt: Date()
        )
        let city = try XCTUnwrap(videos.first { $0.filename == "Sunset City.mov" })
        let droneTag = try await store.createTag(libraryID: LibraryRecord.primaryID, name: "Drone", parentID: nil)
        try await store.setTagAssignment(tagID: droneTag, videoIDs: [city.id], enabled: true)

        func search(_ text: String, rule: LibraryQueryRule = .standard) async throws -> (names: [String], count: Int) {
            let query = LibraryQueryRequest(baseFilter: .all, temporaryFilenameSearch: text, rule: rule)
            let names = try await store.fetchVideos(libraryID: LibraryRecord.primaryID, query: query).map(\.filename)
            let count = try await store.countVideos(libraryID: LibraryRecord.primaryID, query: query)
            return (names, count)
        }

        let bothWords = try await search("sunset  drone")
        XCTAssertEqual(bothWords.names, ["Drone Sunset Beach.mp4"])
        XCTAssertEqual(bothWords.count, 1)
        let phrase = try await search("\"sunset city\"")
        XCTAssertEqual(phrase.names, ["Sunset City.mov"])
        // A minus word matches as typed until a tag is chosen for it.
        let minusWord = try await search("sunset -drone")
        XCTAssertEqual(minusWord.names, [])
        let excludedTag = try await search("sunset", rule: LibraryQueryRule().addingSearchTag(droneTag, isExcluded: true))
        XCTAssertEqual(excludedTag.names, ["Drone Sunset Beach.mp4"])
        XCTAssertEqual(excludedTag.count, 1)
        let everything = try await search("")
        XCTAssertEqual(everything.count, 3)
    }

    func testFilenameSearchIgnoresCaseAccentsWidthAndComposition() async throws {
        let fixture = try DatabaseFixture()
        defer { fixture.remove() }
        let store = try DatabaseStore(databaseURL: fixture.databaseURL)
        try await store.saveLibrary(makeLibraryRecord())
        let decomposedVideo = "\u{30D2}\u{3099}\u{30C6}\u{3099}\u{30AA}.mov"
        let decomposedCafe = "Cafe\u{301} Night.mov"
        _ = try await store.importTestVideos(
            libraryID: LibraryRecord.primaryID,
            discoveredVideos: [
                makeDiscoveredVideo(path: "CAFÉ Paris.mp4", size: 10),
                makeDiscoveredVideo(path: decomposedCafe, size: 20),
                makeDiscoveredVideo(path: "ＧＸ010045.MP4", size: 30),
                makeDiscoveredVideo(path: decomposedVideo, size: 40),
                makeDiscoveredVideo(path: "Comparison.mov", size: 50),
            ],
            completedAt: Date()
        )

        func search(_ text: String) async throws -> Set<String> {
            let query = LibraryQueryRequest(baseFilter: .all, temporaryFilenameSearch: text, rule: .standard)
            return Set(try await store.fetchVideos(libraryID: LibraryRecord.primaryID, query: query).map(\.filename))
        }
        func saved(_ word: String) async throws -> Set<String> {
            let query = LibraryQueryRequest(baseFilter: .all, temporaryFilenameSearch: "", rule: LibraryQueryRule(filenameContains: [word]))
            return Set(try await store.fetchVideos(libraryID: LibraryRecord.primaryID, query: query).map(\.filename))
        }

        let cafes: Set = ["CAFÉ Paris.mp4", decomposedCafe]
        let cafeSearch = try await search("cafe")
        XCTAssertEqual(cafeSearch, cafes)
        let accentedSearch = try await search("café")
        XCTAssertEqual(accentedSearch, cafes)
        let savedCafe = try await saved("CAFE")
        XCTAssertEqual(savedCafe, cafes)
        let halfWidth = try await search("gx01")
        XCTAssertEqual(halfWidth, ["ＧＸ010045.MP4"])
        let middleOfNumber = try await search("0045")
        XCTAssertEqual(middleOfNumber, ["ＧＸ010045.MP4"])
        let composedKana = try await search("\u{30D3}\u{30C7}\u{30AA}")
        XCTAssertEqual(composedKana, [decomposedVideo])
        // Any part of a word matches, as Finder's Name contains does.
        let insideWord = try await search("pari")
        XCTAssertEqual(insideWord, ["CAFÉ Paris.mp4", "Comparison.mov"])
    }

    func testVideoFiltersSupportSearchRecencyUntaggedAndTagIntersection() async throws {
        let fixture = try DatabaseFixture()
        defer { fixture.remove() }
        let store = try DatabaseStore(databaseURL: fixture.databaseURL)
        try await store.saveLibrary(makeLibraryRecord())
        let oldDate = Date(timeIntervalSince1970: 1_000)
        _ = try await store.importTestVideos(
            libraryID: LibraryRecord.primaryID,
            discoveredVideos: [
                makeDiscoveredVideo(path: "Alpha.mp4", size: 10),
                makeDiscoveredVideo(path: "Beta.mov", size: 20),
            ],
            completedAt: oldDate
        )
        let now = Date(timeIntervalSince1970: 4_000_000)
        let current = try await store.importTestVideos(
            libraryID: LibraryRecord.primaryID,
            discoveredVideos: [
                makeDiscoveredVideo(path: "Alpha.mp4", size: 10),
                makeDiscoveredVideo(path: "Gamma.mkv", size: 30),
            ],
            completedAt: now
        )
        let alpha = try XCTUnwrap(current.first(where: { $0.filename == "Alpha.mp4" }))
        let gamma = try XCTUnwrap(current.first(where: { $0.filename == "Gamma.mkv" }))
        let parentID = try await store.createTag(libraryID: LibraryRecord.primaryID, name: "父级筛选", parentID: nil)
        let childID = try await store.createTag(libraryID: LibraryRecord.primaryID, name: "子级筛选", parentID: parentID)
        let secondID = try await store.createTag(libraryID: LibraryRecord.primaryID, name: "第二条件", parentID: nil)
        try await store.setTagAssignment(tagID: childID, videoIDs: [alpha.id, gamma.id], enabled: true)
        try await store.setTagAssignment(tagID: secondID, videoIDs: [gamma.id], enabled: true)

        let searched = try await store.fetchVideos(
            libraryID: LibraryRecord.primaryID,
            query: LibraryQueryRequest(
                baseFilter: .all,
                temporaryFilenameSearch: "ALPHA",
                rule: .standard
            ),
            now: now
        )
        let recent = try await store.fetchVideos(
            libraryID: LibraryRecord.primaryID,
            query: LibraryQueryRequest(
                baseFilter: .recent,
                temporaryFilenameSearch: "",
                rule: .standard
            ),
            now: now
        )
        let untagged = try await store.fetchVideos(
            libraryID: LibraryRecord.primaryID,
            query: LibraryQueryRequest(
                baseFilter: .untagged,
                temporaryFilenameSearch: "",
                rule: .standard
            ),
            now: now
        )
        let inherited = try await store.fetchVideos(
            libraryID: LibraryRecord.primaryID,
            query: LibraryQueryRequest(
                baseFilter: .tag(parentID),
                temporaryFilenameSearch: "",
                rule: .standard
            ),
            now: now
        )
        let intersection = try await store.fetchVideos(
            libraryID: LibraryRecord.primaryID,
            query: LibraryQueryRequest(
                baseFilter: .tags([parentID, secondID]),
                temporaryFilenameSearch: "",
                rule: .standard
            ),
            now: now
        )

        XCTAssertEqual(searched.map(\.filename), ["Alpha.mp4"])
        XCTAssertEqual(recent.map(\.filename), ["Gamma.mkv"])
        XCTAssertEqual(untagged.map(\.filename), ["Beta.mov"])
        XCTAssertEqual(Set(inherited.map(\.filename)), Set(["Alpha.mp4", "Gamma.mkv"]))
        XCTAssertEqual(intersection.map(\.filename), ["Gamma.mkv"])
    }

    func testNumericRangesIncludeBothEdgesAndLeaveAMissingBoundOpen() async throws {
        let fixture = try DatabaseFixture()
        defer { fixture.remove() }
        let store = try DatabaseStore(databaseURL: fixture.databaseURL)
        try await store.saveLibrary(makeLibraryRecord())
        let samples: [(name: String, size: Int64, duration: Double, width: Int, height: Int)] = [
            ("Short.mp4", 100, 10, 1280, 720),
            ("Mid.mp4", 200, 60, 1920, 1080),
            ("Long.mp4", 300, 300, 3840, 2160),
            ("Epic.mp4", 400, 3600, 7680, 4320),
            ("PortraitHD.mp4", 500, 5000, 1080, 1920),
            ("Portrait4K.mp4", 600, 5000, 2160, 3840),
            ("Scope4K.mp4", 700, 5000, 3840, 1608),
            ("ScopeHD.mp4", 800, 5000, 1920, 800),
            ("DCI4K.mp4", 900, 5000, 4096, 1716),
        ]
        _ = try await store.importTestVideos(
            libraryID: LibraryRecord.primaryID,
            discoveredVideos: samples.map { makeDiscoveredVideo(path: $0.name, size: $0.size) }
        )
        for sample in samples {
            try executeSQL(
                at: fixture.databaseURL,
                sql: """
                UPDATE videos SET duration = \(sample.duration), width = \(sample.width), height = \(sample.height)
                WHERE filename = '\(sample.name)'
                """
            )
        }
        func matches(_ condition: LibraryFilterCondition) async throws -> Set<String> {
            let videos = try await store.fetchVideos(
                libraryID: LibraryRecord.primaryID,
                query: LibraryQueryRequest(
                    baseFilter: .all,
                    temporaryFilenameSearch: "",
                    rule: LibraryQueryRule(conditions: [condition])
                ),
                now: Date()
            )
            return Set(videos.map(\.filename))
        }

        let between = try await matches(.durationRange(min: 60, max: 300))
        let atMost = try await matches(.durationRange(min: nil, max: 60))
        let atLeast = try await matches(.durationRange(min: 300, max: nil))
        let sizeBetween = try await matches(.fileSizeRange(min: 200, max: 300))
        let sizeAtMost = try await matches(.fileSizeRange(min: nil, max: 100))
        let resolutionBetween = try await matches(.resolutionTierRange(min: 1080, max: 2160))
        let resolutionAtLeast = try await matches(.resolutionTierRange(min: 2160, max: nil))
        let fullHDOrMore = try await matches(.resolutionTierRange(min: 1080, max: nil))
        let belowFullHD = try await matches(.resolutionTierRange(min: nil, max: 1079))
        let exact = try await matches(.resolutionTierRange(min: 4320, max: 4320))
        let open = try await matches(.durationRange(min: nil, max: nil))

        XCTAssertEqual(between, ["Mid.mp4", "Long.mp4"])
        XCTAssertEqual(atMost, ["Short.mp4", "Mid.mp4"])
        XCTAssertEqual(atLeast, [
            "Long.mp4", "Epic.mp4", "PortraitHD.mp4", "Portrait4K.mp4", "Scope4K.mp4", "ScopeHD.mp4", "DCI4K.mp4",
        ])
        XCTAssertEqual(sizeBetween, ["Mid.mp4", "Long.mp4"])
        XCTAssertEqual(sizeAtMost, ["Short.mp4"])
        XCTAssertEqual(resolutionBetween, [
            "Mid.mp4", "Long.mp4", "PortraitHD.mp4", "Portrait4K.mp4", "Scope4K.mp4", "ScopeHD.mp4", "DCI4K.mp4",
        ])
        XCTAssertEqual(resolutionAtLeast, ["Long.mp4", "Epic.mp4", "Portrait4K.mp4", "Scope4K.mp4", "DCI4K.mp4"])
        XCTAssertEqual(fullHDOrMore, [
            "Mid.mp4", "Long.mp4", "Epic.mp4", "PortraitHD.mp4", "Portrait4K.mp4", "Scope4K.mp4", "ScopeHD.mp4", "DCI4K.mp4",
        ])
        XCTAssertEqual(belowFullHD, ["Short.mp4"])
        XCTAssertEqual(exact, ["Epic.mp4"])
        XCTAssertEqual(open, [
            "Short.mp4", "Mid.mp4", "Long.mp4", "Epic.mp4", "PortraitHD.mp4", "Portrait4K.mp4",
            "Scope4K.mp4", "ScopeHD.mp4", "DCI4K.mp4",
        ])
    }

    func testOrientationMatchesShownDimensionsAndSkipsUnknownOnes() async throws {
        let fixture = try DatabaseFixture()
        defer { fixture.remove() }
        let store = try DatabaseStore(databaseURL: fixture.databaseURL)
        try await store.saveLibrary(makeLibraryRecord())
        let samples: [(name: String, dimensions: String)] = [
            ("Wide.mp4", "width = 1920, height = 1080"),
            ("Phone.mp4", "width = 1080, height = 1920"),
            ("Square.mp4", "width = 1080, height = 1080"),
            ("Unknown.mp4", "width = NULL, height = NULL"),
        ]
        _ = try await store.importTestVideos(
            libraryID: LibraryRecord.primaryID,
            discoveredVideos: samples.map { makeDiscoveredVideo(path: $0.name, size: 100) }
        )
        for sample in samples {
            try executeSQL(
                at: fixture.databaseURL,
                sql: "UPDATE videos SET \(sample.dimensions) WHERE filename = '\(sample.name)'"
            )
        }
        func matches(_ orientation: VideoOrientation) async throws -> Set<String> {
            let videos = try await store.fetchVideos(
                libraryID: LibraryRecord.primaryID,
                query: LibraryQueryRequest(
                    baseFilter: .all,
                    temporaryFilenameSearch: "",
                    rule: LibraryQueryRule(conditions: [.orientation(orientation)])
                ),
                now: Date()
            )
            return Set(videos.map(\.filename))
        }

        let landscape = try await matches(.landscape)
        let portrait = try await matches(.portrait)
        let square = try await matches(.square)
        XCTAssertEqual(landscape, ["Wide.mp4"])
        XCTAssertEqual(portrait, ["Phone.mp4"])
        XCTAssertEqual(square, ["Square.mp4"])
    }

    func testCodecMatchesEveryTagOfTheCodecAndSkipsVideosWithoutOne() async throws {
        let fixture = try DatabaseFixture()
        defer { fixture.remove() }
        let store = try DatabaseStore(databaseURL: fixture.databaseURL)
        try await store.saveLibrary(makeLibraryRecord())
        let samples: [(name: String, mediaInfo: String)] = [
            ("Phone.mov", #"'{"videoCodecTag":"hvc1","frameRate":30}'"#),
            ("Drone.mp4", #"'{"videoCodecTag":"hev1"}'"#),
            ("Camera.mp4", #"'{"videoCodecTag":"avc1"}'"#),
            ("Edit.mov", #"'{"videoCodecTag":"apch"}'"#),
            ("Odd.mkv", #"'{"videoCodecTag":"xyz1"}'"#),
            ("Unread.mxf", "NULL"),
            ("NoVideoTrack.mp4", "'{}'"),
            ("Damaged.mp4", "'not json'"),
        ]
        _ = try await store.importTestVideos(
            libraryID: LibraryRecord.primaryID,
            discoveredVideos: samples.map { makeDiscoveredVideo(path: $0.name, size: 100) }
        )
        for sample in samples {
            try executeSQL(
                at: fixture.databaseURL,
                sql: "UPDATE videos SET media_source_info = \(sample.mediaInfo) WHERE filename = '\(sample.name)'"
            )
        }
        func matches(_ condition: LibraryFilterCondition) async throws -> Set<String> {
            let videos = try await store.fetchVideos(
                libraryID: LibraryRecord.primaryID,
                query: LibraryQueryRequest(
                    baseFilter: .all,
                    temporaryFilenameSearch: "",
                    rule: LibraryQueryRule(conditions: [condition])
                ),
                now: Date()
            )
            return Set(videos.map(\.filename))
        }

        let hevc = try await matches(.videoCodec("hvc1"))
        let hevcBySecondTag = try await matches(.videoCodec("hev1"))
        let h264 = try await matches(.videoCodec("avc1"))
        let proRes = try await matches(.videoCodec("apch"))
        let unnamed = try await matches(.videoCodec("xyz1"))
        let codecs = try await store.fetchVideoCodecTags(libraryID: LibraryRecord.primaryID)
        XCTAssertEqual(hevc, ["Phone.mov", "Drone.mp4"])
        XCTAssertEqual(hevcBySecondTag, ["Phone.mov", "Drone.mp4"])
        XCTAssertEqual(h264, ["Camera.mp4"])
        XCTAssertEqual(proRes, ["Edit.mov"])
        XCTAssertEqual(unnamed, ["Odd.mkv"])
        // One entry per codec, in the order of their names.
        XCTAssertEqual(codecs, ["apch", "avc1", "hvc1", "xyz1"])
    }

    func testFrameRateRangeCoversNTSCRatesAndSkipsUnknownOnes() async throws {
        let fixture = try DatabaseFixture()
        defer { fixture.remove() }
        let store = try DatabaseStore(databaseURL: fixture.databaseURL)
        try await store.saveLibrary(makeLibraryRecord())
        let samples: [(name: String, mediaInfo: String)] = [
            ("Film.mov", #"'{"frameRate":23.976}'"#),
            ("Cinema.mov", #"'{"frameRate":24}'"#),
            ("PAL.mov", #"'{"frameRate":25}'"#),
            ("NTSC.mov", #"'{"frameRate":29.97}'"#),
            ("PhoneVFR.mov", #"'{"frameRate":30.02}'"#),
            ("Sports.mov", #"'{"frameRate":59.94}'"#),
            ("SlowMo.mov", #"'{"frameRate":240}'"#),
            ("Unread.mxf", "NULL"),
            ("NoVideoTrack.mp4", "'{}'"),
        ]
        _ = try await store.importTestVideos(
            libraryID: LibraryRecord.primaryID,
            discoveredVideos: samples.map { makeDiscoveredVideo(path: $0.name, size: 100) }
        )
        for sample in samples {
            try executeSQL(
                at: fixture.databaseURL,
                sql: "UPDATE videos SET media_source_info = \(sample.mediaInfo) WHERE filename = '\(sample.name)'"
            )
        }
        func matches(_ condition: LibraryFilterCondition) async throws -> Set<String> {
            let videos = try await store.fetchVideos(
                libraryID: LibraryRecord.primaryID,
                query: LibraryQueryRequest(
                    baseFilter: .all,
                    temporaryFilenameSearch: "",
                    rule: LibraryQueryRule(conditions: [condition])
                ),
                now: Date()
            )
            return Set(videos.map(\.filename))
        }

        let exactly24 = try await matches(.frameRateRange(min: 24, max: 24))
        let exactly30 = try await matches(.frameRateRange(min: 30, max: 30))
        let atLeast60 = try await matches(.frameRateRange(min: 60, max: nil))
        let atMost25 = try await matches(.frameRateRange(min: nil, max: 25))
        let between25And30 = try await matches(.frameRateRange(min: 25, max: 30))
        let typedNTSC = try await matches(.frameRateRange(min: 29.97, max: 29.97))
        XCTAssertEqual(exactly24, ["Film.mov", "Cinema.mov"])
        XCTAssertEqual(exactly30, ["NTSC.mov", "PhoneVFR.mov"])
        XCTAssertEqual(atLeast60, ["Sports.mov", "SlowMo.mov"])
        XCTAssertEqual(atMost25, ["Film.mov", "Cinema.mov", "PAL.mov"])
        XCTAssertEqual(between25And30, ["PAL.mov", "NTSC.mov", "PhoneVFR.mov"])
        // Typing the NTSC rate finds the same videos as the rate it stands for.
        XCTAssertEqual(typedNTSC, exactly30)
    }

    func testDurationRangeMatchesDurationsAsTheyAreShownInWholeSeconds() async throws {
        let fixture = try DatabaseFixture()
        defer { fixture.remove() }
        let store = try DatabaseStore(databaseURL: fixture.databaseURL)
        try await store.saveLibrary(makeLibraryRecord())
        let samples: [(name: String, duration: Double)] = [
            ("Below.mp4", 59.4),
            ("RoundsUpToMin.mp4", 59.5),
            ("RoundsDownToMax.mp4", 300.4),
            ("RoundsUpPastMax.mp4", 300.5),
        ]
        _ = try await store.importTestVideos(
            libraryID: LibraryRecord.primaryID,
            discoveredVideos: samples.map { makeDiscoveredVideo(path: $0.name, size: 10) }
        )
        for sample in samples {
            try executeSQL(
                at: fixture.databaseURL,
                sql: "UPDATE videos SET duration = \(sample.duration) WHERE filename = '\(sample.name)'"
            )
        }
        func matches(_ condition: LibraryFilterCondition) async throws -> Set<String> {
            let videos = try await store.fetchVideos(
                libraryID: LibraryRecord.primaryID,
                query: LibraryQueryRequest(
                    baseFilter: .all,
                    temporaryFilenameSearch: "",
                    rule: LibraryQueryRule(conditions: [condition])
                ),
                now: Date()
            )
            return Set(videos.map(\.filename))
        }

        let between = try await matches(.durationRange(min: 60, max: 300))
        let atMost = try await matches(.durationRange(min: nil, max: 300))
        let atLeast = try await matches(.durationRange(min: 60, max: nil))

        XCTAssertEqual(between, ["RoundsUpToMin.mp4", "RoundsDownToMax.mp4"])
        XCTAssertEqual(atMost, ["Below.mp4", "RoundsUpToMin.mp4", "RoundsDownToMax.mp4"])
        XCTAssertEqual(atLeast, ["RoundsUpToMin.mp4", "RoundsDownToMax.mp4", "RoundsUpPastMax.mp4"])
    }

    func testResolutionUpperBoundCoversItsWholeTier() async throws {
        let fixture = try DatabaseFixture()
        defer { fixture.remove() }
        let store = try DatabaseStore(databaseURL: fixture.databaseURL)
        try await store.saveLibrary(makeLibraryRecord())
        let samples: [(name: String, width: Int, height: Int)] = [
            ("UHD.mp4", 3840, 2160),
            ("DCI4K.mp4", 4096, 2160),
            ("DCIScope.mp4", 4096, 1716),
            ("DCI2K.mp4", 2048, 1080),
            ("QHD.mp4", 2560, 1440),
            ("UHD8K.mp4", 7680, 4320),
            ("Huge.mp4", 15360, 8640),
        ]
        _ = try await store.importTestVideos(
            libraryID: LibraryRecord.primaryID,
            discoveredVideos: samples.map { makeDiscoveredVideo(path: $0.name, size: 10) }
        )
        for sample in samples {
            try executeSQL(
                at: fixture.databaseURL,
                sql: "UPDATE videos SET width = \(sample.width), height = \(sample.height) WHERE filename = '\(sample.name)'"
            )
        }
        func matches(_ condition: LibraryFilterCondition) async throws -> Set<String> {
            let videos = try await store.fetchVideos(
                libraryID: LibraryRecord.primaryID,
                query: LibraryQueryRequest(
                    baseFilter: .all,
                    temporaryFilenameSearch: "",
                    rule: LibraryQueryRule(conditions: [condition])
                ),
                now: Date()
            )
            return Set(videos.map(\.filename))
        }

        let upTo1080p = try await matches(.resolutionTierRange(min: nil, max: 1080))
        let upTo4K = try await matches(.resolutionTierRange(min: nil, max: 2160))
        let fullHDTo4K = try await matches(.resolutionTierRange(min: 1080, max: 2160))
        let atLeast4K = try await matches(.resolutionTierRange(min: 2160, max: nil))
        let upTo8K = try await matches(.resolutionTierRange(min: nil, max: 4320))
        let exactly4K = try await matches(.resolutionTierRange(min: 2160, max: 2160))

        XCTAssertEqual(upTo1080p, ["DCI2K.mp4"])
        XCTAssertEqual(upTo4K, ["UHD.mp4", "DCI4K.mp4", "DCIScope.mp4", "DCI2K.mp4", "QHD.mp4"])
        XCTAssertEqual(fullHDTo4K, ["UHD.mp4", "DCI4K.mp4", "DCIScope.mp4", "DCI2K.mp4", "QHD.mp4"])
        XCTAssertEqual(atLeast4K, ["UHD.mp4", "DCI4K.mp4", "DCIScope.mp4", "UHD8K.mp4", "Huge.mp4"])
        XCTAssertEqual(upTo8K, Set(samples.map(\.name)))
        XCTAssertEqual(exactly4K, ["UHD.mp4", "DCI4K.mp4", "DCIScope.mp4"])
    }

    func testFinderTagImportRunsOncePerVideoAndKeepsExistingAssignments() async throws {
        let fixture = try DatabaseFixture()
        defer { fixture.remove() }
        let store = try DatabaseStore(databaseURL: fixture.databaseURL)
        try await store.saveLibrary(makeLibraryRecord())
        var video = makeDiscoveredVideo(path: "A.mp4", size: 10, finderTags: ["红色"])
        let firstVideos = try await store.importTestVideos(
            libraryID: LibraryRecord.primaryID,
            discoveredVideos: [video]
        )
        _ = try await store.importTestVideos(libraryID: LibraryRecord.primaryID, discoveredVideos: [video])
        var tags = try await store.fetchTags(libraryID: LibraryRecord.primaryID)
        let imported = try XCTUnwrap(tags.first(where: { $0.source == "finder" }))
        XCTAssertNil(imported.parentID)
        XCTAssertFalse(tags.contains(where: { $0.source == "finder-root" }))
        XCTAssertEqual(tags.filter { $0.source == "finder" }.count, 1)
        var states = try await store.tagAssignmentStates(videoIDs: firstVideos.map(\.id), tags: tags)
        XCTAssertEqual(states[imported.id], .on)

        video = makeDiscoveredVideo(path: "A.mp4", size: 10, finderTags: [])
        _ = try await store.importTestVideos(libraryID: LibraryRecord.primaryID, discoveredVideos: [video])
        tags = try await store.fetchTags(libraryID: LibraryRecord.primaryID)
        states = try await store.tagAssignmentStates(videoIDs: firstVideos.map(\.id), tags: tags)
        XCTAssertEqual(states[imported.id], .on)
    }

    func testFolderTagImportExcludesRootAndPreservesExistingAssignments() async throws {
        let fixture = try DatabaseFixture()
        defer { fixture.remove() }
        let store = try DatabaseStore(databaseURL: fixture.databaseURL)
        try await store.saveLibrary(makeLibraryRecord())
        try await store.saveSourceAuthorization(makeSource(id: "source-a", name: "Travel"))
        let discovered = [
            makeDiscoveredVideo(path: "Root.mp4", size: 10),
            makeDiscoveredVideo(path: "Japan/Tokyo/Clip.mp4", size: 20, finderTags: ["Finder"]),
        ]
        let initial = try await store.importVideos(
            sourceID: "source-a",
            discoveredVideos: discovered
        )
        let nestedVideo = try XCTUnwrap(
            initial.importedVideos.first(where: { $0.filename == "Clip.mp4" })
        )
        let userTagID = try await store.createTag(
            libraryID: LibraryRecord.primaryID,
            name: "Existing",
            parentID: nil
        )
        try await store.setTagAssignment(
            tagID: userTagID,
            videoIDs: [nestedVideo.id],
            enabled: true
        )

        let folderImport = try await store.importVideos(
            sourceID: "source-a",
            discoveredVideos: discovered,
            folderTagOptions: FolderTagImportOptions(selectedRootName: nil)
        )
        let repeatedImport = try await store.importVideos(
            sourceID: "source-a",
            discoveredVideos: discovered,
            folderTagOptions: FolderTagImportOptions(selectedRootName: nil)
        )

        let videos = try await store.fetchVideos(libraryID: LibraryRecord.primaryID)
        let tags = try await store.fetchTags(libraryID: LibraryRecord.primaryID)
        let japan = try XCTUnwrap(tags.first(where: { $0.name == "Japan" }))
        let tokyo = try XCTUnwrap(tags.first(where: { $0.name == "Tokyo" }))
        let finder = try XCTUnwrap(tags.first(where: { $0.name == "Finder" }))
        let rootVideo = try XCTUnwrap(videos.first(where: { $0.filename == "Root.mp4" }))
        let nestedStates = try await store.tagAssignmentStates(
            videoIDs: [nestedVideo.id],
            tags: tags
        )
        let rootStates = try await store.tagAssignmentStates(
            videoIDs: [rootVideo.id],
            tags: tags
        )

        XCTAssertEqual(folderImport.existingCount, 2)
        XCTAssertEqual(folderImport.createdFolderTagIDs.count, 2)
        XCTAssertTrue(repeatedImport.createdFolderTagIDs.isEmpty)
        XCTAssertEqual(videos.count, 2)
        XCTAssertEqual(tokyo.parentID, japan.id)
        XCTAssertEqual(japan.videoCount, 1)
        XCTAssertEqual(tokyo.videoCount, 1)
        XCTAssertEqual(nestedStates[japan.id], .off)
        XCTAssertEqual(nestedStates[tokyo.id], .on)
        XCTAssertEqual(nestedStates[finder.id], .on)
        XCTAssertEqual(nestedStates[userTagID], .on)
        XCTAssertEqual(rootStates[japan.id], .off)
        XCTAssertEqual(rootStates[tokyo.id], .off)
    }

    func testFolderTagImportIncludesSelectedRootForDirectVideos() async throws {
        let fixture = try DatabaseFixture()
        defer { fixture.remove() }
        let store = try DatabaseStore(databaseURL: fixture.databaseURL)
        try await store.saveLibrary(makeLibraryRecord())
        try await store.saveSourceAuthorization(makeSource(id: "source-a", name: "Travel"))
        let result = try await store.importVideos(
            sourceID: "source-a",
            discoveredVideos: [
                makeDiscoveredVideo(path: "Root.mp4", size: 10),
                makeDiscoveredVideo(path: "Japan/Tokyo/Clip.mp4", size: 20),
            ],
            folderTagOptions: FolderTagImportOptions(selectedRootName: "Travel")
        )

        let tags = try await store.fetchTags(libraryID: LibraryRecord.primaryID)
        let travel = try XCTUnwrap(tags.first(where: { $0.name == "Travel" }))
        let japan = try XCTUnwrap(tags.first(where: { $0.name == "Japan" }))
        let tokyo = try XCTUnwrap(tags.first(where: { $0.name == "Tokyo" }))
        let rootVideo = try XCTUnwrap(
            result.importedVideos.first(where: { $0.filename == "Root.mp4" })
        )
        let nestedVideo = try XCTUnwrap(
            result.importedVideos.first(where: { $0.filename == "Clip.mp4" })
        )
        let rootStates = try await store.tagAssignmentStates(
            videoIDs: [rootVideo.id],
            tags: tags
        )
        let nestedStates = try await store.tagAssignmentStates(
            videoIDs: [nestedVideo.id],
            tags: tags
        )

        XCTAssertEqual(result.createdFolderTagIDs.count, 3)
        XCTAssertNil(travel.parentID)
        XCTAssertEqual(japan.parentID, travel.id)
        XCTAssertEqual(tokyo.parentID, japan.id)
        XCTAssertEqual(travel.videoCount, 2)
        XCTAssertEqual(rootStates[travel.id], .on)
        XCTAssertEqual(rootStates[tokyo.id], .off)
        XCTAssertEqual(nestedStates[travel.id], .off)
        XCTAssertEqual(nestedStates[tokyo.id], .on)
    }

    func testImportIntoTagNestsFolderTagsUnderIt() async throws {
        let fixture = try DatabaseFixture()
        defer { fixture.remove() }
        let store = try DatabaseStore(databaseURL: fixture.databaseURL)
        try await store.saveLibrary(makeLibraryRecord())
        try await store.saveSourceAuthorization(makeSource(id: "source-a", name: "Travel"))
        let destinationID = try await store.createTag(libraryID: LibraryRecord.primaryID, name: "Trips", parentID: nil)
        let existingJapanID = try await store.createTag(
            libraryID: LibraryRecord.primaryID, name: "Japan", parentID: destinationID
        )
        let discovered = [
            makeDiscoveredVideo(path: "Root.mp4", size: 10),
            makeDiscoveredVideo(path: "Japan/Tokyo/Clip.mp4", size: 20),
        ]

        let withoutRoot = try await store.importVideos(
            sourceID: "source-a",
            discoveredVideos: discovered,
            folderTagOptions: FolderTagImportOptions(selectedRootName: nil),
            destinationTagID: destinationID
        )
        var tags = try await store.fetchTags(libraryID: LibraryRecord.primaryID)
        let tokyo = try XCTUnwrap(tags.first(where: { $0.name == "Tokyo" }))
        let rootVideo = try XCTUnwrap(withoutRoot.importedVideos.first(where: { $0.filename == "Root.mp4" }))
        let nestedVideo = try XCTUnwrap(withoutRoot.importedVideos.first(where: { $0.filename == "Clip.mp4" }))
        XCTAssertEqual(withoutRoot.createdFolderTagIDs, [tokyo.id])
        XCTAssertEqual(tokyo.parentID, existingJapanID)
        XCTAssertEqual(tags.filter { $0.parentID == nil }.map(\.id), [destinationID])
        var rootStates = try await store.tagAssignmentStates(videoIDs: [rootVideo.id], tags: tags)
        let nestedStates = try await store.tagAssignmentStates(videoIDs: [nestedVideo.id], tags: tags)
        XCTAssertEqual(rootStates[destinationID], .on)
        XCTAssertEqual(nestedStates[tokyo.id], .on)
        XCTAssertEqual(nestedStates[destinationID], .off)

        _ = try await store.importVideos(
            sourceID: "source-a",
            discoveredVideos: discovered,
            folderTagOptions: FolderTagImportOptions(selectedRootName: "Travel"),
            destinationTagID: destinationID
        )
        tags = try await store.fetchTags(libraryID: LibraryRecord.primaryID)
        let travel = try XCTUnwrap(tags.first(where: { $0.name == "Travel" }))
        XCTAssertEqual(travel.parentID, destinationID)
        rootStates = try await store.tagAssignmentStates(videoIDs: [rootVideo.id], tags: tags)
        XCTAssertEqual(rootStates[travel.id], .on)
    }

    func testImportIntoTagTagsVideosAlreadyInTheLibraryToo() async throws {
        let fixture = try DatabaseFixture()
        defer { fixture.remove() }
        let store = try DatabaseStore(databaseURL: fixture.databaseURL)
        try await store.saveLibrary(makeLibraryRecord())
        try await store.saveSourceAuthorization(makeSource(id: "source-a", name: "Clips"))
        let discovered = [makeDiscoveredVideo(path: "A.mp4", size: 10)]
        let first = try await store.importVideos(sourceID: "source-a", discoveredVideos: discovered)
        let destinationID = try await store.createTag(libraryID: LibraryRecord.primaryID, name: "Picks", parentID: nil)

        let again = try await store.importVideos(
            sourceID: "source-a",
            discoveredVideos: discovered + [makeDiscoveredVideo(path: "B.mp4", size: 20)],
            destinationTagID: destinationID
        )

        let tags = try await store.fetchTags(libraryID: LibraryRecord.primaryID)
        let states = try await store.tagAssignmentStates(
            videoIDs: again.addedVideoIDs + again.existingVideoIDs, tags: tags
        )
        XCTAssertEqual(again.existingVideoIDs, first.addedVideoIDs)
        XCTAssertEqual(again.addedVideoIDs.count, 1)
        XCTAssertEqual(states[destinationID], .on)
    }

    func testImportIntoRemovedTagImportsWithoutTagging() async throws {
        let fixture = try DatabaseFixture()
        defer { fixture.remove() }
        let store = try DatabaseStore(databaseURL: fixture.databaseURL)
        try await store.saveLibrary(makeLibraryRecord())
        try await store.saveSourceAuthorization(makeSource(id: "source-a", name: "Clips"))

        let result = try await store.importVideos(
            sourceID: "source-a",
            discoveredVideos: [makeDiscoveredVideo(path: "A.mp4", size: 10)],
            destinationTagID: "removed-tag"
        )

        XCTAssertEqual(result.addedCount, 1)
        let tags = try await store.fetchTags(libraryID: LibraryRecord.primaryID)
        XCTAssertTrue(tags.isEmpty)
    }

    func testFolderTagImportReusesNormalizedSiblingsAcrossPaths() async throws {
        let fixture = try DatabaseFixture()
        defer { fixture.remove() }
        let store = try DatabaseStore(databaseURL: fixture.databaseURL)
        try await store.saveLibrary(makeLibraryRecord())
        try await store.saveSourceAuthorization(makeSource(id: "source-a", name: "Source"))

        _ = try await store.importVideos(
            sourceID: "source-a",
            discoveredVideos: [
                makeDiscoveredVideo(path: "Japan/Tokyo/A.mp4", size: 10),
                makeDiscoveredVideo(path: "JAPAN/Tokyó/B.mp4", size: 20),
                makeDiscoveredVideo(path: "Work/Tokyo/C.mp4", size: 30),
            ],
            folderTagOptions: FolderTagImportOptions(selectedRootName: nil)
        )

        let tags = try await store.fetchTags(libraryID: LibraryRecord.primaryID)
        let japan = try XCTUnwrap(
            tags.first { $0.name.localizedCaseInsensitiveCompare("Japan") == .orderedSame }
        )
        let work = try XCTUnwrap(tags.first(where: { $0.name == "Work" }))
        let tokyoTags = tags.filter {
            $0.name.compare(
                "Tokyo",
                options: [.caseInsensitive, .diacriticInsensitive]
            ) == .orderedSame
        }

        XCTAssertEqual(tags.count, 4)
        XCTAssertEqual(tokyoTags.count, 2)
        XCTAssertEqual(Set(tokyoTags.compactMap(\.parentID)), Set([japan.id, work.id]))
        XCTAssertEqual(japan.videoCount, 2)
        XCTAssertEqual(work.videoCount, 1)
    }

    func testFolderTagImportHandlesDeepHierarchyIteratively() async throws {
        let fixture = try DatabaseFixture()
        defer { fixture.remove() }
        let store = try DatabaseStore(databaseURL: fixture.databaseURL)
        try await store.saveLibrary(makeLibraryRecord())
        try await store.saveSourceAuthorization(makeSource(id: "source-a", name: "Source"))
        let components = (0..<128).map { String(format: "Level-%03d", $0) }

        let result = try await store.importVideos(
            sourceID: "source-a",
            discoveredVideos: [
                makeDiscoveredVideo(
                    path: components.joined(separator: "/") + "/Deep.mp4",
                    size: 10
                ),
            ],
            folderTagOptions: FolderTagImportOptions(selectedRootName: nil)
        )

        let video = try XCTUnwrap(result.importedVideos.first)
        let tags = try await store.fetchTags(libraryID: LibraryRecord.primaryID)
        let first = try XCTUnwrap(tags.first(where: { $0.name == components[0] }))
        let leaf = try XCTUnwrap(tags.first(where: { $0.name == components[components.count - 1] }))
        let states = try await store.tagAssignmentStates(videoIDs: [video.id], tags: tags)

        XCTAssertEqual(result.createdFolderTagIDs.count, components.count)
        XCTAssertEqual(tags.count, components.count)
        XCTAssertEqual(first.videoCount, 1)
        XCTAssertEqual(leaf.videoCount, 1)
        XCTAssertEqual(states[first.id], .off)
        XCTAssertEqual(states[leaf.id], .on)
    }

    func testRestoredTagSnapshotKeepsFinderMappingForNewVideos() async throws {
        let fixture = try DatabaseFixture()
        defer { fixture.remove() }
        let store = try DatabaseStore(databaseURL: fixture.databaseURL)
        try await store.saveLibrary(makeLibraryRecord())
        _ = try await store.importTestVideos(
            libraryID: LibraryRecord.primaryID,
            discoveredVideos: [makeDiscoveredVideo(path: "A.mp4", size: 10, finderTags: ["红色"])]
        )
        let snapshot = try await store.captureTagState(libraryID: LibraryRecord.primaryID)
        let finderTag = try XCTUnwrap(snapshot.tags.first(where: { $0.source == "finder" }))
        try await store.deleteTag(id: finderTag.id)

        try await store.restoreTagState(snapshot)
        let videos = try await store.importTestVideos(
            libraryID: LibraryRecord.primaryID,
            discoveredVideos: [
                makeDiscoveredVideo(path: "A.mp4", size: 10),
                makeDiscoveredVideo(path: "B.mp4", size: 20, finderTags: ["红色"]),
            ]
        )

        let tags = try await store.fetchTags(libraryID: LibraryRecord.primaryID)
        let importedTags = tags.filter { $0.source == "finder" }
        let newVideo = try XCTUnwrap(videos.first(where: { $0.filename == "B.mp4" }))
        let states = try await store.tagAssignmentStates(videoIDs: [newVideo.id], tags: tags)
        XCTAssertEqual(importedTags.count, 1)
        XCTAssertEqual(states[importedTags[0].id], .on)
    }

    func testSamePathWithDifferentFileIdentityCreatesNewVideo() async throws {
        let fixture = try DatabaseFixture()
        defer { fixture.remove() }
        let store = try DatabaseStore(databaseURL: fixture.databaseURL)
        try await store.saveLibrary(makeLibraryRecord())
        let volume = Data("volume".utf8)
        let original = try await store.importTestVideos(
            libraryID: LibraryRecord.primaryID,
            discoveredVideos: [makeDiscoveredVideo(
                path: "A.mp4",
                size: 10,
                volumeIdentifier: volume,
                fileResourceIdentifier: Data("old".utf8)
            )]
        )
        let originalVideo = try XCTUnwrap(original.first)
        let tagID = try await store.createTag(libraryID: LibraryRecord.primaryID, name: "旧视频标签", parentID: nil)
        try await store.setTagAssignment(tagID: tagID, videoIDs: [originalVideo.id], enabled: true)

        let replacement = try await store.importTestVideos(
            libraryID: LibraryRecord.primaryID,
            discoveredVideos: [makeDiscoveredVideo(
                path: "A.mp4",
                size: 20,
                volumeIdentifier: volume,
                fileResourceIdentifier: Data("new".utf8)
            )]
        )

        // The previous record keeps its tags and becomes unavailable so the user can relink or remove it.
        let replacementVideo = try XCTUnwrap(replacement.first)
        let allVideos = try await store.fetchVideos(libraryID: LibraryRecord.primaryID, includeMissing: true)
        let tags = try await store.fetchTags(libraryID: LibraryRecord.primaryID)
        let replacementStates = try await store.tagAssignmentStates(videoIDs: [replacementVideo.id], tags: tags)
        let originalStates = try await store.tagAssignmentStates(videoIDs: [originalVideo.id], tags: tags)
        XCTAssertEqual(replacement.map(\.id), [replacementVideo.id])
        XCTAssertNotEqual(replacementVideo.id, originalVideo.id)
        XCTAssertEqual(allVideos.first(where: { $0.id == originalVideo.id })?.availability, .unavailable)
        XCTAssertEqual(replacementStates[tagID], .off)
        XCTAssertEqual(originalStates[tagID], .on)
    }

    func testModifiedVideoResetsMediaInformationForRegeneration() async throws {
        let fixture = try DatabaseFixture()
        defer { fixture.remove() }
        let store = try DatabaseStore(databaseURL: fixture.databaseURL)
        try await store.saveLibrary(makeLibraryRecord())
        let identity = Data("identity".utf8)
        let volume = Data("volume".utf8)
        let original = try await store.importTestVideos(
            libraryID: LibraryRecord.primaryID,
            discoveredVideos: [makeDiscoveredVideo(
                path: "A.mp4",
                size: 10,
                modificationDate: Date(timeIntervalSince1970: 100),
                volumeIdentifier: volume,
                fileResourceIdentifier: identity
            )]
        )
        let video = try XCTUnwrap(original.first)
        _ = try await store.updateMediaInfo(
            videoID: video.id,
            result: MediaProcessingResult(
                duration: 12,
                width: 1920,
                height: 1080,
                thumbnailID: video.id,
                metadataStatus: .completed,
                thumbnailStatus: .completed
            )
        )

        let reimported = try await store.importTestVideos(
            libraryID: LibraryRecord.primaryID,
            discoveredVideos: [makeDiscoveredVideo(
                path: "A.mp4",
                size: 11,
                modificationDate: Date(timeIntervalSince1970: 200),
                volumeIdentifier: volume,
                fileResourceIdentifier: identity
            )]
        )

        let updated = try XCTUnwrap(reimported.first)
        XCTAssertEqual(updated.id, video.id)
        XCTAssertNil(updated.duration)
        XCTAssertNil(updated.thumbnailID)
        XCTAssertEqual(updated.metadataStatus, .pending)
        XCTAssertEqual(updated.thumbnailStatus, .pending)
    }

    func testRenameByFileIdentityPreservesVideoIDAndTags() async throws {
        let fixture = try DatabaseFixture()
        defer { fixture.remove() }
        let store = try DatabaseStore(databaseURL: fixture.databaseURL)
        try await store.saveLibrary(makeLibraryRecord())
        let identity = Data("file-id".utf8)
        let volume = Data("volume-id".utf8)
        let original = try await store.importTestVideos(
            libraryID: LibraryRecord.primaryID,
            discoveredVideos: [makeDiscoveredVideo(path: "Old.mp4", size: 10, volumeIdentifier: volume, fileResourceIdentifier: identity)]
        )
        let tagID = try await store.createTag(libraryID: LibraryRecord.primaryID, name: "保留", parentID: nil)
        try await store.setTagAssignment(tagID: tagID, videoIDs: original.map(\.id), enabled: true)

        let moved = try await store.importTestVideos(
            libraryID: LibraryRecord.primaryID,
            discoveredVideos: [makeDiscoveredVideo(path: "Folder/New.mp4", size: 11, volumeIdentifier: volume, fileResourceIdentifier: identity)]
        )
        let tags = try await store.fetchTags(libraryID: LibraryRecord.primaryID)
        let states = try await store.tagAssignmentStates(videoIDs: moved.map(\.id), tags: tags)

        XCTAssertEqual(moved.first?.id, original.first?.id)
        XCTAssertEqual(moved.first?.relativePath, "Folder/New.mp4")
        XCTAssertEqual(states[tagID], .on)
    }

    func testManualImportsAcrossSourcesAreGloballyIdempotent() async throws {
        let fixture = try DatabaseFixture()
        defer { fixture.remove() }
        let store = try DatabaseStore(databaseURL: fixture.databaseURL)
        try await store.saveLibrary(makeLibraryRecord())
        try await store.saveSourceAuthorization(makeSource(id: "source-a", name: "A"))
        try await store.saveSourceAuthorization(makeSource(id: "source-b", name: "B"))
        let volume = Data("volume".utf8)
        let identity = Data("same-file".utf8)

        let first = try await store.importVideos(
            sourceID: "source-a",
            discoveredVideos: [makeDiscoveredVideo(
                path: "Original.mp4",
                size: 10,
                finderTags: ["旅行"],
                volumeIdentifier: volume,
                fileResourceIdentifier: identity
            )]
        )
        let second = try await store.importVideos(
            sourceID: "source-b",
            discoveredVideos: [makeDiscoveredVideo(
                path: "Nested/Original.mp4",
                size: 10,
                finderTags: ["工作"],
                volumeIdentifier: volume,
                fileResourceIdentifier: identity
            )]
        )

        let videos = try await store.fetchVideos(libraryID: LibraryRecord.primaryID)
        let locations = try await store.fetchVideoLocations()
        let tags = try await store.fetchTags(libraryID: LibraryRecord.primaryID)
        XCTAssertEqual(first.addedCount, 1)
        XCTAssertEqual(second.existingCount, 1)
        XCTAssertEqual(videos.count, 1)
        XCTAssertEqual(locations.count, 2)
        XCTAssertEqual(tags.filter { $0.source == "finder" }.map(\.name), ["旅行"])
    }

    func testSilentMaintenanceUpdatesMovedVideoAndRetainsConfirmedMissingRecord() async throws {
        let fixture = try DatabaseFixture()
        defer { fixture.remove() }
        let store = try DatabaseStore(databaseURL: fixture.databaseURL)
        try await store.saveLibrary(makeLibraryRecord())
        try await store.saveSourceAuthorization(makeSource(id: "source-a", name: "A"))
        let volume = Data("volume".utf8)
        let identity = Data("moving-file".utf8)
        let imported = try await store.importVideos(
            sourceID: "source-a",
            discoveredVideos: [makeDiscoveredVideo(
                path: "Old.mp4",
                size: 10,
                volumeIdentifier: volume,
                fileResourceIdentifier: identity
            )],
            importedAt: Date(timeIntervalSince1970: 100)
        )
        let video = try XCTUnwrap(imported.importedVideos.first)
        let tagID = try await store.createTag(libraryID: LibraryRecord.primaryID, name: "保留", parentID: nil)
        try await store.setTagAssignment(tagID: tagID, videoIDs: [video.id], enabled: true)

        _ = try await store.reconcileSource(
            sourceID: "source-a",
            discoveredVideos: [makeDiscoveredVideo(
                path: "Moved/New.mp4",
                size: 10,
                volumeIdentifier: volume,
                fileResourceIdentifier: identity
            )]
        )
        let movedVideos = try await store.fetchVideos(libraryID: LibraryRecord.primaryID)
        let moved = try XCTUnwrap(movedVideos.first)
        let tags = try await store.fetchTags(libraryID: LibraryRecord.primaryID)
        let states = try await store.tagAssignmentStates(videoIDs: [moved.id], tags: tags)
        XCTAssertEqual(moved.id, video.id)
        XCTAssertEqual(moved.relativePath, "Moved/New.mp4")
        XCTAssertEqual(states[tagID], .on)

        let missingDate = Date(timeIntervalSince1970: 500)
        _ = try await store.reconcileSource(
            sourceID: "source-a",
            discoveredVideos: [],
            verifiedAt: missingDate
        )
        let afterDeletion = try await store.fetchVideos(libraryID: LibraryRecord.primaryID)
        let retained = try await store.fetchVideos(
            libraryID: LibraryRecord.primaryID,
            includeMissing: true
        )
        let retainedVideo = try XCTUnwrap(retained.first)
        let retainedStates = try await store.tagAssignmentStates(
            videoIDs: [retainedVideo.id],
            tags: tags
        )
        XCTAssertTrue(afterDeletion.isEmpty)
        XCTAssertEqual(retainedVideo.id, video.id)
        XCTAssertEqual(retainedVideo.availability, .unavailable)
        XCTAssertEqual(retainedVideo.invalidatedAt, missingDate)
        XCTAssertEqual(retainedStates[tagID], .on)
    }

    func testExactFingerprintRelinkRestoresMissingRecordAndPreservesTags() async throws {
        let fixture = try DatabaseFixture()
        defer { fixture.remove() }
        let store = try DatabaseStore(databaseURL: fixture.databaseURL)
        try await store.saveLibrary(makeLibraryRecord())
        try await store.saveSourceAuthorization(makeSource(id: "source-a", name: "A"))
        try await store.saveSourceAuthorization(makeSource(id: "source-b", name: "B"))
        let fingerprint = Data("content-fingerprint".utf8)
        let original = makeDiscoveredVideo(
            path: "Original.mp4",
            size: 10,
            volumeIdentifier: Data("old-volume".utf8),
            fileResourceIdentifier: Data("old-file".utf8),
            contentFingerprint: fingerprint
        )
        let imported = try await store.importVideos(
            sourceID: "source-a",
            discoveredVideos: [original],
            importedAt: Date(timeIntervalSince1970: 100)
        )
        let video = try XCTUnwrap(imported.importedVideos.first)
        let tagID = try await store.createTag(
            libraryID: LibraryRecord.primaryID,
            name: "保留",
            parentID: nil
        )
        try await store.setTagAssignment(tagID: tagID, videoIDs: [video.id], enabled: true)
        _ = try await store.reconcileSource(sourceID: "source-a", discoveredVideos: [])

        let candidate = makeDiscoveredVideo(
            path: "Relocated.mp4",
            size: 10,
            volumeIdentifier: Data("new-volume".utf8),
            fileResourceIdentifier: Data("new-file".utf8),
            contentFingerprint: fingerprint
        )
        let assessment = try await store.assessRelinkVideo(
            id: video.id,
            sourceID: "source-b",
            discoveredVideo: candidate
        )
        let restored = try await store.relinkVideo(
            id: video.id,
            sourceID: "source-b",
            discoveredVideo: candidate
        )
        let tags = try await store.fetchTags(libraryID: LibraryRecord.primaryID)
        let states = try await store.tagAssignmentStates(videoIDs: [restored.id], tags: tags)

        XCTAssertEqual(assessment, .exactMatch)
        XCTAssertEqual(restored.id, video.id)
        XCTAssertEqual(restored.availability, .available)
        XCTAssertEqual(restored.relativePath, "Relocated.mp4")
        XCTAssertEqual(states[tagID], .on)
    }

    func testTenThousandVideoIndexAndTagFilterMeetMVPBudgets() async throws {
        let fixture = try DatabaseFixture()
        defer { fixture.remove() }
        let store = try DatabaseStore(databaseURL: fixture.databaseURL)
        try await store.saveLibrary(makeLibraryRecord())
        let discovered = (0..<10_000).map {
            makeDiscoveredVideo(path: String(format: "Folder/Video-%05d.mp4", $0), size: Int64($0 + 1))
        }
        let importStarted = Date()
        let videos = try await store.importTestVideos(
            libraryID: LibraryRecord.primaryID,
            discoveredVideos: discovered
        )
        let importDuration = Date().timeIntervalSince(importStarted)
        let tagID = try await store.createTag(libraryID: LibraryRecord.primaryID, name: "性能", parentID: nil)
        try await store.setTagAssignment(tagID: tagID, videoIDs: videos.enumerated().compactMap { $0.offset.isMultiple(of: 2) ? $0.element.id : nil }, enabled: true)

        let filterStarted = Date()
        let filtered = try await store.fetchVideos(
            libraryID: LibraryRecord.primaryID,
            query: LibraryQueryRequest(
                baseFilter: .tag(tagID),
                temporaryFilenameSearch: "",
                rule: .standard
            )
        )
        let filterDuration = Date().timeIntervalSince(filterStarted)

        XCTAssertEqual(videos.count, 10_000)
        XCTAssertEqual(filtered.count, 5_000)
        XCTAssertLessThan(importDuration, 10, "10,000 条首次导入应在测试机上于 10 秒内完成")
        XCTAssertLessThan(filterDuration, 0.2, "10,000 条标签筛选目标为 200 毫秒")
    }

    @MainActor
    func testUndoAfterSmartCollectionChangeRevertsThatChangeOnly() async throws {
        let fixture = try DatabaseFixture()
        defer { fixture.remove() }
        let store = try DatabaseStore(databaseURL: fixture.databaseURL)
        try await store.saveLibrary(makeLibraryRecord())
        let coordinator = LibraryAccessCoordinator(database: store)
        func settle(_ condition: () async throws -> Bool) async throws {
            var attempts = 0
            while try await condition() == false, attempts < 500 {
                attempts += 1
                try await Task.sleep(nanoseconds: 10_000_000)
            }
            let satisfied = try await condition()
            XCTAssertTrue(satisfied)
        }
        func collections() async throws -> [CollectionRecord] {
            try await store.fetchCollections(libraryID: LibraryRecord.primaryID)
        }
        func created(_ name: String) async throws -> CollectionRecord {
            var record: CollectionRecord?
            coordinator.createSmartCollection(name: name, rule: .standard) { record = $0 }
            try await settle { record != nil }
            try await settle { coordinator.canUndoLastMutation }
            return try XCTUnwrap(record)
        }

        coordinator.createTag(name: "Earlier", parentID: nil)
        try await settle { coordinator.canUndoLastMutation }

        // Creating, renaming and deleting a smart filter each undo themselves, never the earlier tag change.
        let first = try await created("First")
        coordinator.undoLastMutation()
        try await settle { try await collections().isEmpty && coordinator.canUndoLastMutation == false }

        let second = try await created("Second")
        coordinator.updateCollection(id: second.id, name: "Renamed") { _ in }
        try await settle { try await collections().map(\.name) == ["Renamed"] && coordinator.canUndoLastMutation }
        coordinator.undoLastMutation()
        try await settle { try await collections().map(\.name) == ["Second"] }

        coordinator.deleteCollection(id: second.id) { _ in }
        try await settle { try await collections().isEmpty && coordinator.canUndoLastMutation }
        coordinator.undoLastMutation()
        try await settle { try await collections().map(\.id) == [second.id] }

        XCTAssertNotEqual(first.id, second.id)
        let tags = try await store.fetchTags(libraryID: LibraryRecord.primaryID)
        XCTAssertEqual(tags.map(\.name), ["Earlier"])
    }

    func testCancelledImportLeavesExistingVideosAvailable() async throws {
        let fixture = try DatabaseFixture()
        defer { fixture.remove() }
        let store = try DatabaseStore(databaseURL: fixture.databaseURL)
        try await store.saveLibrary(makeLibraryRecord())
        _ = try await store.importTestVideos(
            libraryID: LibraryRecord.primaryID,
            discoveredVideos: [makeDiscoveredVideo(path: "Keep.mp4", size: 10)]
        )

        let importTask = Task {
            try await Task.sleep(nanoseconds: 100_000_000)
            return try await store.importTestVideos(libraryID: LibraryRecord.primaryID, discoveredVideos: [])
        }
        importTask.cancel()
        do { _ = try await importTask.value } catch {}

        let records = try await store.fetchVideos(libraryID: LibraryRecord.primaryID, includeMissing: true)
        XCTAssertEqual(records.first?.availability, .available)
    }

    // MARK: Duplicates

    /// Imports one video per path, each in its own import so the first is added first. Returns their IDs.
    private func importSeparately(_ paths: [String], into store: DatabaseStore) async throws -> [String] {
        try await store.saveLibrary(makeLibraryRecord())
        try await store.saveSourceAuthorization(makeSource(id: "source-a", name: "A"))
        var ids: [String] = []
        for (index, path) in paths.enumerated() {
            let result = try await store.importVideos(
                sourceID: "source-a",
                discoveredVideos: [makeDiscoveredVideo(
                    path: path, size: 10, volumeIdentifier: Data("volume".utf8),
                    fileResourceIdentifier: Data(path.utf8)
                )],
                importedAt: Date(timeIntervalSince1970: TimeInterval(100 + index))
            )
            ids.append(try XCTUnwrap(result.addedVideoIDs.first))
        }
        return ids
    }

    private func setFingerprint(_ hex: String?, of id: String, at databaseURL: URL) throws {
        try executeSQL(at: databaseURL, sql: """
            UPDATE videos SET content_fingerprint = \(hex.map { "X'\($0)'" } ?? "NULL") WHERE id = '\(id)';
            """)
    }

    private func videoIDs(tagged tagID: String, in store: DatabaseStore) async throws -> Set<String> {
        let videos = try await store.fetchVideos(
            libraryID: LibraryRecord.primaryID,
            query: LibraryQueryRequest(baseFilter: .tag(tagID), temporaryFilenameSearch: "", rule: .standard)
        )
        return Set(videos.map(\.id))
    }

    func testDuplicatesAreFoundByContentAndNeverByFileName() async throws {
        let fixture = try DatabaseFixture()
        defer { fixture.remove() }
        let store = try DatabaseStore(databaseURL: fixture.databaseURL)
        let ids = try await importSeparately(
            ["A/Clip.mp4", "B/Renamed.mov", "C/Clip.mp4", "D/Clip.mp4"], into: store
        )
        try setFingerprint("AA", of: ids[0], at: fixture.databaseURL)
        try setFingerprint("AA", of: ids[1], at: fixture.databaseURL)
        try setFingerprint("BB", of: ids[2], at: fixture.databaseURL)
        try setFingerprint(nil, of: ids[3], at: fixture.databaseURL)
        let tagID = try await store.createTag(libraryID: LibraryRecord.primaryID, name: "Kept", parentID: nil)
        try await store.setTagAssignment(tagID: tagID, videoIDs: [ids[1]], enabled: true)

        let summary = try await store.fetchDuplicateVideos(libraryID: LibraryRecord.primaryID)
        let shown = try await store.fetchVideos(
            libraryID: LibraryRecord.primaryID,
            query: LibraryQueryRequest(baseFilter: .duplicates, temporaryFilenameSearch: "", rule: .standard)
        )

        XCTAssertEqual(summary.groups, [[ids[1], ids[0]]], "The one with more tags comes first")
        XCTAssertEqual(summary.uncheckedCount, 1)
        let count = try await store.fetchDuplicateVideoCount(libraryID: LibraryRecord.primaryID)
        XCTAssertEqual(count, 2)
        XCTAssertEqual(Set(shown.map(\.id)), [ids[0], ids[1]])
    }

    func testMergingKeepsOneVideoWithEveryTagAndTheOthersFilesAsCopies() async throws {
        let fixture = try DatabaseFixture()
        defer { fixture.remove() }
        let store = try DatabaseStore(databaseURL: fixture.databaseURL)
        let ids = try await importSeparately(["A/Clip.mp4", "B/Clip.mp4", "C/Clip.mp4"], into: store)
        for id in ids { try setFingerprint("AA", of: id, at: fixture.databaseURL) }
        let shared = try await store.createTag(libraryID: LibraryRecord.primaryID, name: "Shared", parentID: nil)
        let only = try await store.createTag(libraryID: LibraryRecord.primaryID, name: "Only", parentID: nil)
        try await store.setTagAssignment(tagID: shared, videoIDs: ids, enabled: true)
        try await store.setTagAssignment(tagID: only, videoIDs: [ids[2]], enabled: true)

        let snapshots = try await store.mergeDuplicateVideos(groups: [ids])
        let videos = try await store.fetchVideos(libraryID: LibraryRecord.primaryID, includeMissing: true)
        let locations = try await store.fetchVideoLocations(includeUnavailable: true, videoID: ids[2])

        XCTAssertEqual(snapshots.count, 1)
        XCTAssertEqual(videos.map(\.id), [ids[2]], "Most tags wins")
        XCTAssertEqual(videos.first?.copyCount, 3)
        XCTAssertEqual(locations.filter(\.isPrimary).map(\.relativePath), ["C/Clip.mp4"])
        let sharedIDs = try await videoIDs(tagged: shared, in: store)
        let onlyIDs = try await videoIDs(tagged: only, in: store)
        XCTAssertEqual(sharedIDs, [ids[2]])
        XCTAssertEqual(onlyIDs, [ids[2]])
        let remaining = try await store.fetchDuplicateVideos(libraryID: LibraryRecord.primaryID)
        XCTAssertEqual(remaining.groups, [])
    }

    func testUndoingAMergeBringsBackEachVideoAsItWas() async throws {
        let fixture = try DatabaseFixture()
        defer { fixture.remove() }
        let store = try DatabaseStore(databaseURL: fixture.databaseURL)
        let ids = try await importSeparately(["A/Clip.mp4", "B/Clip.mp4"], into: store)
        for id in ids { try setFingerprint("AA", of: id, at: fixture.databaseURL) }
        let tagID = try await store.createTag(libraryID: LibraryRecord.primaryID, name: "Tag", parentID: nil)
        try await store.setTagAssignment(tagID: tagID, videoIDs: [ids[1]], enabled: true)
        let before = try await store.fetchVideos(libraryID: LibraryRecord.primaryID, includeMissing: true)
        let locationsBefore = try await store.fetchVideoLocations(includeUnavailable: true)

        let snapshots = try await store.mergeDuplicateVideos(groups: [ids])
        let restored = try await store.undoDuplicateMerges(snapshots)
        let after = try await store.fetchVideos(libraryID: LibraryRecord.primaryID, includeMissing: true)
        let locationsAfter = try await store.fetchVideoLocations(includeUnavailable: true)

        XCTAssertEqual(Set(restored), Set(ids))
        XCTAssertEqual(after.sorted { $0.id < $1.id }, before.sorted { $0.id < $1.id })
        XCTAssertEqual(
            locationsAfter.map { "\($0.videoID)|\($0.relativePath)|\($0.isPrimary)" }.sorted(),
            locationsBefore.map { "\($0.videoID)|\($0.relativePath)|\($0.isPrimary)" }.sorted()
        )
        let taggedIDs = try await videoIDs(tagged: tagID, in: store)
        XCTAssertEqual(taggedIDs, [ids[1]])
    }

    func testRecordsWithDifferentContentAreNeverMerged() async throws {
        let fixture = try DatabaseFixture()
        defer { fixture.remove() }
        let store = try DatabaseStore(databaseURL: fixture.databaseURL)
        let ids = try await importSeparately(["A/Clip.mp4", "B/Clip.mp4", "C/Clip.mp4"], into: store)
        try setFingerprint("AA", of: ids[0], at: fixture.databaseURL)
        try setFingerprint("BB", of: ids[1], at: fixture.databaseURL)
        try setFingerprint(nil, of: ids[2], at: fixture.databaseURL)

        let snapshots = try await store.mergeDuplicateVideos(groups: [[ids[0], ids[1]], [ids[0], ids[2]]])
        let videos = try await store.fetchVideos(libraryID: LibraryRecord.primaryID, includeMissing: true)

        XCTAssertEqual(snapshots, [])
        XCTAssertEqual(Set(videos.map(\.id)), Set(ids))
    }

    func testAMergedVideoTakesMissingMediaAndAPresentCopyFromTheOthers() async throws {
        let fixture = try DatabaseFixture()
        defer { fixture.remove() }
        let store = try DatabaseStore(databaseURL: fixture.databaseURL)
        let ids = try await importSeparately(["A/Clip.mp4", "B/Clip.mp4"], into: store)
        _ = try await store.updateMediaInfo(videoID: ids[1], result: MediaProcessingResult(
            duration: 4, width: 1920, height: 1080, thumbnailID: "thumb-b",
            metadataStatus: .completed, thumbnailStatus: .completed, contentFingerprint: Data([0xAA])
        ))
        try setFingerprint("AA", of: ids[0], at: fixture.databaseURL)
        // The first was added first, so it stays; its file is confirmed gone.
        try executeSQL(at: fixture.databaseURL, sql: """
            UPDATE video_locations SET is_available = 0, requires_recovery_verification = 0
            WHERE video_id = '\(ids[0])';
            UPDATE videos SET availability_status = 'missing' WHERE id = '\(ids[0])';
            """)

        _ = try await store.mergeDuplicateVideos(groups: [ids])
        let merged = try await store.fetchVideo(id: ids[0])
        let video = try XCTUnwrap(merged)
        let primary = try await store.fetchVideoLocations(includeUnavailable: true, videoID: ids[0])
            .filter(\.isPrimary)

        XCTAssertEqual(video.duration, 4)
        XCTAssertEqual(video.thumbnailID, "thumb-b")
        XCTAssertEqual(video.availability, .available)
        XCTAssertEqual(video.relativePath, "B/Clip.mp4")
        XCTAssertEqual(primary.map(\.relativePath), ["B/Clip.mp4"])
    }

    // MARK: Copies

    /// Imports two files as separate records, then makes the second a copy of the first, as merging
    /// duplicates does. Returns the video's ID.
    private func makeVideoWithTwoCopies(
        in store: DatabaseStore,
        at databaseURL: URL,
        secondPath: String = "Backup/Clip.mp4",
        secondSource: String = "source-a"
    ) async throws -> String {
        try await store.saveLibrary(makeLibraryRecord())
        for id in Set(["source-a", secondSource]) {
            try await store.saveSourceAuthorization(makeSource(id: id, name: id))
        }
        let volume = Data("volume".utf8)
        let first = try await store.importVideos(
            sourceID: "source-a",
            discoveredVideos: [makeDiscoveredVideo(
                path: "Clip.mp4", size: 10, modificationDate: Date(timeIntervalSince1970: 10),
                volumeIdentifier: volume, fileResourceIdentifier: Data("first".utf8)
            )]
        )
        let second = try await store.importVideos(
            sourceID: secondSource,
            discoveredVideos: [makeDiscoveredVideo(
                path: secondPath, size: 10, modificationDate: Date(timeIntervalSince1970: 20),
                volumeIdentifier: volume, fileResourceIdentifier: Data("second".utf8)
            )]
        )
        let videoID = try XCTUnwrap(first.addedVideoIDs.first)
        let copyID = try XCTUnwrap(second.addedVideoIDs.first)
        try executeSQL(at: databaseURL, sql: """
            UPDATE video_locations SET video_id = '\(videoID)', is_primary = 0 WHERE video_id = '\(copyID)';
            DELETE FROM videos WHERE id = '\(copyID)';
            """)
        _ = try await store.updateMediaInfo(videoID: videoID, result: MediaProcessingResult(
            duration: 4, width: 1920, height: 1080, thumbnailID: "thumb",
            metadataStatus: .completed, thumbnailStatus: .completed, contentFingerprint: Data("same".utf8)
        ))
        return videoID
    }

    func testAPrimaryCopyFoundGoneGivesWayToACopyThatIsThere() async throws {
        let fixture = try DatabaseFixture()
        defer { fixture.remove() }
        let store = try DatabaseStore(databaseURL: fixture.databaseURL)
        let videoID = try await makeVideoWithTwoCopies(
            in: store, at: fixture.databaseURL, secondPath: "Backup/Other.mp4"
        )

        _ = try await store.reconcileSources(discoveredVideosBySource: ["source-a": [makeDiscoveredVideo(
            path: "Backup/Other.mp4", size: 10, modificationDate: Date(timeIntervalSince1970: 20),
            volumeIdentifier: Data("volume".utf8), fileResourceIdentifier: Data("second".utf8)
        )]])
        let fetched = try await store.fetchVideo(id: videoID)
        let video = try XCTUnwrap(fetched)
        let primary = try await store.fetchVideoLocations(includeUnavailable: true, videoID: videoID).filter(\.isPrimary)

        XCTAssertEqual(primary.map(\.relativePath), ["Backup/Other.mp4"])
        XCTAssertEqual(video.filename, "Other.mp4")
        XCTAssertEqual(video.availability, .available)
        XCTAssertEqual(video.thumbnailID, "thumb")
    }

    func testCopiesInOneSourceWithoutFileIdentityStayCopiesWhenScanned() async throws {
        let fixture = try DatabaseFixture()
        defer { fixture.remove() }
        let store = try DatabaseStore(databaseURL: fixture.databaseURL)
        let videoID = try await makeVideoWithTwoCopies(in: store, at: fixture.databaseURL)
        try executeSQL(at: fixture.databaseURL, sql: """
            UPDATE video_locations SET volume_identifier = NULL, file_resource_identifier = NULL;
            UPDATE videos SET volume_identifier = NULL, file_resource_identifier = NULL;
            """)

        _ = try await store.reconcileSources(discoveredVideosBySource: ["source-a": [
            makeDiscoveredVideo(path: "Clip.mp4", size: 10, modificationDate: Date(timeIntervalSince1970: 10)),
            makeDiscoveredVideo(path: "Backup/Clip.mp4", size: 10, modificationDate: Date(timeIntervalSince1970: 20)),
        ]])
        let locations = try await store.fetchVideoLocations(includeUnavailable: true, videoID: videoID)

        XCTAssertEqual(Set(locations.map(\.relativePath)), ["Clip.mp4", "Backup/Clip.mp4"])
        XCTAssertEqual(locations.filter(\.isPrimary).map(\.relativePath), ["Clip.mp4"])
    }

    func testAVideoThatLostItsPrimaryCopyGetsAnotherOne() async throws {
        let fixture = try DatabaseFixture()
        defer { fixture.remove() }
        let store = try DatabaseStore(databaseURL: fixture.databaseURL)
        let videoID = try await makeVideoWithTwoCopies(
            in: store, at: fixture.databaseURL, secondPath: "Other.mp4", secondSource: "source-b"
        )
        try executeSQL(at: fixture.databaseURL, sql: "DELETE FROM video_locations WHERE source_id = 'source-a';")

        _ = try await store.reconcileSources(discoveredVideosBySource: ["source-b": [makeDiscoveredVideo(
            path: "Other.mp4", size: 10, modificationDate: Date(timeIntervalSince1970: 20),
            volumeIdentifier: Data("volume".utf8), fileResourceIdentifier: Data("second".utf8)
        )]])
        let fetched = try await store.fetchVideo(id: videoID)
        let video = try XCTUnwrap(fetched)
        let primary = try await store.fetchVideoLocations(includeUnavailable: true, videoID: videoID).filter(\.isPrimary)

        XCTAssertEqual(primary.map(\.sourceID), ["source-b"])
        XCTAssertEqual(video.filename, "Other.mp4")
        XCTAssertEqual(video.thumbnailID, "thumb")
    }

    func testMigrationGivesEachLocationItsVideosFileIdentityAndOnePrimary() async throws {
        let fixture = try DatabaseFixture()
        defer { fixture.remove() }
        let store = try DatabaseStore(databaseURL: fixture.databaseURL)
        try await store.saveLibrary(makeLibraryRecord())
        try await store.saveSourceAuthorization(makeSource(id: "source-a", name: "A"))
        try await store.saveSourceAuthorization(makeSource(id: "source-b", name: "B"))
        let identity = makeDiscoveredVideo(
            path: "Clip.mp4", size: 10, volumeIdentifier: Data("volume".utf8),
            fileResourceIdentifier: Data("file".utf8)
        )
        _ = try await store.importVideos(sourceID: "source-a", discoveredVideos: [identity],
                                         importedAt: Date(timeIntervalSince1970: 100))
        _ = try await store.importVideos(sourceID: "source-b", discoveredVideos: [identity],
                                         importedAt: Date(timeIntervalSince1970: 200))
        // Back to a version 14 library: no per-location identity, no primary.
        try executeSQL(at: fixture.databaseURL, sql: """
            DROP INDEX video_locations_file_identity_idx;
            DROP INDEX videos_content_fingerprint_idx;
            ALTER TABLE video_locations DROP COLUMN volume_identifier;
            ALTER TABLE video_locations DROP COLUMN file_resource_identifier;
            ALTER TABLE video_locations DROP COLUMN file_size;
            ALTER TABLE video_locations DROP COLUMN modification_date;
            ALTER TABLE video_locations DROP COLUMN is_primary;
            DROP TABLE collection_videos;
            ALTER TABLE smart_collections DROP COLUMN kind;
            DELETE FROM schema_migrations WHERE version >= 15;
            """)

        let migrated = try DatabaseStore(databaseURL: fixture.databaseURL)
        let version = try await migrated.schemaVersion()
        let locations = try await migrated.fetchVideoLocations(includeUnavailable: true)
        let videos = try await migrated.fetchVideos(libraryID: LibraryRecord.primaryID)

        XCTAssertEqual(version, DatabaseStore.currentSchemaVersion)
        XCTAssertEqual(locations.count, 2)
        XCTAssertEqual(locations.filter(\.isPrimary).map(\.sourceID), ["source-b"])
        XCTAssertEqual(Set(locations.map(\.volumeIdentifier)), [Data("volume".utf8)])
        // One file reached through two sources is one copy.
        XCTAssertEqual(videos.map(\.copyCount), [1])
    }

    func testCopiesCountOncePerFileAndKeepOnesConfirmedGoneUntilRemoved() async throws {
        let fixture = try DatabaseFixture()
        defer { fixture.remove() }
        let store = try DatabaseStore(databaseURL: fixture.databaseURL)
        let videoID = try await makeVideoWithTwoCopies(in: store, at: fixture.databaseURL)

        let video = try await store.fetchVideo(id: videoID)
        XCTAssertEqual(video?.copyCount, 2)

        try executeSQL(at: fixture.databaseURL, sql: """
            UPDATE video_locations SET is_available = 0 WHERE relative_path = 'Backup/Clip.mp4';
            """)
        let afterLoss = try await store.fetchVideo(id: videoID)
        XCTAssertEqual(afterLoss?.copyCount, 2)

        _ = try await store.removeLocation(videoID: videoID, sourceID: "source-a", relativePath: "Backup/Clip.mp4")
        let afterRemoval = try await store.fetchVideo(id: videoID)
        XCTAssertEqual(afterRemoval?.copyCount, 1)
    }

    func testScanningAnotherCopyKeepsTheVideosMediaAndFileFacts() async throws {
        let fixture = try DatabaseFixture()
        defer { fixture.remove() }
        let store = try DatabaseStore(databaseURL: fixture.databaseURL)
        let videoID = try await makeVideoWithTwoCopies(in: store, at: fixture.databaseURL)
        let volume = Data("volume".utf8)

        // The copy was written later than the original, so its dates differ.
        let result = try await store.reconcileSource(sourceID: "source-a", discoveredVideos: [
            makeDiscoveredVideo(path: "Clip.mp4", size: 10, modificationDate: Date(timeIntervalSince1970: 10),
                                volumeIdentifier: volume, fileResourceIdentifier: Data("first".utf8)),
            makeDiscoveredVideo(path: "Backup/Clip.mp4", size: 10, modificationDate: Date(timeIntervalSince1970: 20),
                                volumeIdentifier: volume, fileResourceIdentifier: Data("second".utf8)),
        ])
        let fetched = try await store.fetchVideo(id: videoID)
        let video = try XCTUnwrap(fetched)
        let locations = try await store.fetchVideoLocations(includeUnavailable: true, videoID: videoID)

        XCTAssertTrue(result.updatedVideoIDs.isEmpty)
        XCTAssertEqual(video.relativePath, "Clip.mp4")
        XCTAssertEqual(video.modificationDate, Date(timeIntervalSince1970: 10))
        XCTAssertEqual(video.thumbnailID, "thumb")
        XCTAssertEqual(video.metadataStatus, .completed)
        XCTAssertEqual(video.contentFingerprint, Data("same".utf8))
        XCTAssertEqual(video.copyCount, 2)
        XCTAssertEqual(Set(locations.map(\.relativePath)), ["Clip.mp4", "Backup/Clip.mp4"])
        XCTAssertTrue(locations.allSatisfy(\.isAvailable))
        XCTAssertEqual(locations.first?.relativePath, "Clip.mp4")
        XCTAssertEqual(locations.first?.isPrimary, true)
    }

    func testRescanningAnotherCopyFindsTheSameVideo() async throws {
        let fixture = try DatabaseFixture()
        defer { fixture.remove() }
        let store = try DatabaseStore(databaseURL: fixture.databaseURL)
        let videoID = try await makeVideoWithTwoCopies(
            in: store, at: fixture.databaseURL, secondPath: "Clip.mp4", secondSource: "source-b"
        )

        let result = try await store.importVideos(sourceID: "source-b", discoveredVideos: [
            makeDiscoveredVideo(path: "Clip.mp4", size: 10, modificationDate: Date(timeIntervalSince1970: 20),
                                volumeIdentifier: Data("volume".utf8), fileResourceIdentifier: Data("second".utf8)),
        ])
        let videos = try await store.fetchVideos(libraryID: LibraryRecord.primaryID)

        XCTAssertEqual(result.addedCount, 0)
        XCTAssertEqual(result.existingVideoIDs, [videoID])
        XCTAssertEqual(videos.map(\.id), [videoID])
        XCTAssertEqual(videos.first?.thumbnailID, "thumb")
    }

    func testAVideoWithAnotherCopyStaysAvailableWhenOneIsGone() async throws {
        let fixture = try DatabaseFixture()
        defer { fixture.remove() }
        let store = try DatabaseStore(databaseURL: fixture.databaseURL)
        let videoID = try await makeVideoWithTwoCopies(
            in: store, at: fixture.databaseURL, secondPath: "Clip.mp4", secondSource: "source-b"
        )

        _ = try await store.reconcileSource(sourceID: "source-a", discoveredVideos: [])
        let video = try await store.fetchVideo(id: videoID)
        let locations = try await store.fetchVideoLocations(includeUnavailable: true, videoID: videoID)

        XCTAssertEqual(video?.availability, .available)
        XCTAssertEqual(video?.copyCount, 2)
        XCTAssertEqual(locations.first { $0.sourceID == "source-a" }?.isAvailable, false)
    }

    func testUsingAnotherCopyAsPrimaryTakesItsFileFactsAndKeepsMedia() async throws {
        let fixture = try DatabaseFixture()
        defer { fixture.remove() }
        let store = try DatabaseStore(databaseURL: fixture.databaseURL)
        let videoID = try await makeVideoWithTwoCopies(in: store, at: fixture.databaseURL)

        try await store.setPrimaryLocation(videoID: videoID, sourceID: "source-a", relativePath: "Backup/Clip.mp4")
        let fetched = try await store.fetchVideo(id: videoID)
        let video = try XCTUnwrap(fetched)
        let locations = try await store.fetchVideoLocations(includeUnavailable: true, videoID: videoID)

        XCTAssertEqual(locations.filter(\.isPrimary).map(\.relativePath), ["Backup/Clip.mp4"])
        XCTAssertEqual(locations.first?.relativePath, "Backup/Clip.mp4")
        XCTAssertEqual(video.relativePath, "Backup/Clip.mp4")
        XCTAssertEqual(video.modificationDate, Date(timeIntervalSince1970: 20))
        XCTAssertEqual(video.thumbnailID, "thumb")

        // Scanning the new primary copy finds nothing changed.
        let result = try await store.reconcileSources(discoveredVideosBySource: ["source-a": [
            makeDiscoveredVideo(path: "Backup/Clip.mp4", size: 10, modificationDate: Date(timeIntervalSince1970: 20),
                                volumeIdentifier: Data("volume".utf8), fileResourceIdentifier: Data("second".utf8)),
        ]], confirmDeletions: false)
        XCTAssertTrue(result.updatedVideoIDs.isEmpty)
        let rescanned = try await store.fetchVideo(id: videoID)
        XCTAssertEqual(rescanned?.thumbnailID, "thumb")
    }

    func testRemovingACopyKeepsTheVideoAndNeverItsLastCopy() async throws {
        let fixture = try DatabaseFixture()
        defer { fixture.remove() }
        let store = try DatabaseStore(databaseURL: fixture.databaseURL)
        let videoID = try await makeVideoWithTwoCopies(in: store, at: fixture.databaseURL)

        let removedPrimary = try await store.removeLocation(videoID: videoID, sourceID: "source-a", relativePath: "Clip.mp4")
        let fetched = try await store.fetchVideo(id: videoID)
        let video = try XCTUnwrap(fetched)
        let locations = try await store.fetchVideoLocations(includeUnavailable: true, videoID: videoID)

        XCTAssertTrue(removedPrimary)
        XCTAssertEqual(locations.map(\.relativePath), ["Backup/Clip.mp4"])
        XCTAssertEqual(locations.first?.isPrimary, true)
        XCTAssertEqual(video.relativePath, "Backup/Clip.mp4")
        XCTAssertEqual(video.thumbnailID, "thumb")

        let removedLast = try await store.removeLocation(videoID: videoID, sourceID: "source-a", relativePath: "Backup/Clip.mp4")
        let remaining = try await store.fetchVideoLocations(includeUnavailable: true, videoID: videoID)
        XCTAssertFalse(removedLast)
        XCTAssertEqual(remaining.count, 1)
    }

    private func makeTaggedVideo(
        in store: DatabaseStore, path: String = "Shoot/Clip.mp4", fingerprint: Data? = Data("same".utf8)
    ) async throws -> (videoID: String, tagID: String) {
        try await store.saveLibrary(makeLibraryRecord())
        try await store.saveSourceAuthorization(makeSource(id: "source-a", name: "A"))
        let imported = try await store.importVideos(
            sourceID: "source-a",
            discoveredVideos: [makeDiscoveredVideo(
                path: path, size: 10, volumeIdentifier: Data("drive-a".utf8),
                fileResourceIdentifier: Data("file-a".utf8), contentFingerprint: fingerprint
            )]
        )
        let videoID = try XCTUnwrap(imported.addedVideoIDs.first)
        let tagID = try await store.createTag(libraryID: LibraryRecord.primaryID, name: "Keep", parentID: nil)
        try await store.setTagAssignment(tagID: tagID, videoIDs: [videoID], enabled: true)
        return (videoID, tagID)
    }

    private func backupCopy(path: String = "Day1/Shoot/Clip.mp4") -> DiscoveredVideo {
        makeDiscoveredVideo(
            path: path, size: 10, volumeIdentifier: Data("drive-b".utf8), fileResourceIdentifier: Data("file-b".utf8)
        )
    }

    func testFolderRelinkOfADisconnectedDriveUsesTheBackupAndKeepsTheOriginalAsACopy() async throws {
        let fixture = try DatabaseFixture()
        defer { fixture.remove() }
        let store = try DatabaseStore(databaseURL: fixture.databaseURL)
        let (videoID, tagID) = try await makeTaggedVideo(in: store)

        let relinked = try await store.relinkVideos([videoID: backupCopy()], sourceAuthorization: makeSource(id: "source-b", name: "B"))
        let settlement = try await store.settleRelinkedCopy(
            videoID: videoID, sourceID: "source-b", relativePath: "Day1/Shoot/Clip.mp4", fingerprint: Data("same".utf8)
        )
        let fetched = try await store.fetchVideo(id: videoID)
        let video = try XCTUnwrap(fetched)
        let locations = try await store.fetchVideoLocations(includeUnavailable: true, videoID: videoID)
        let tags = try await store.fetchTags(libraryID: LibraryRecord.primaryID)
        let states = try await store.tagAssignmentStates(videoIDs: [videoID], tags: tags)

        XCTAssertEqual(relinked, [videoID])
        XCTAssertEqual(settlement, .kept)
        XCTAssertEqual(video.relativePath, "Day1/Shoot/Clip.mp4")
        XCTAssertEqual(video.contentFingerprint, Data("same".utf8))
        XCTAssertEqual(locations.filter(\.isPrimary).map(\.sourceID), ["source-b"])
        // When the original drive returns, the video simply has two copies.
        XCTAssertEqual(Set(locations.map(\.sourceID)), ["source-a", "source-b"])
        XCTAssertEqual(states[tagID], .on)
    }

    func testFolderRelinkOfAMissingVideoDropsTheGoneCopyOnceTheContentIsConfirmed() async throws {
        let fixture = try DatabaseFixture()
        defer { fixture.remove() }
        let store = try DatabaseStore(databaseURL: fixture.databaseURL)
        let (videoID, _) = try await makeTaggedVideo(in: store)
        _ = try await store.reconcileSource(sourceID: "source-a", discoveredVideos: [])

        _ = try await store.relinkVideos([videoID: backupCopy()], sourceAuthorization: makeSource(id: "source-b", name: "B"))
        let beforeCheck = try await store.fetchVideoLocations(includeUnavailable: true, videoID: videoID)
        let relinkedVideo = try await store.fetchVideo(id: videoID)
        _ = try await store.settleRelinkedCopy(
            videoID: videoID, sourceID: "source-b", relativePath: "Day1/Shoot/Clip.mp4", fingerprint: Data("same".utf8)
        )
        let afterCheck = try await store.fetchVideoLocations(includeUnavailable: true, videoID: videoID)

        XCTAssertEqual(relinkedVideo?.availability, .available)
        XCTAssertEqual(beforeCheck.count, 2)
        XCTAssertEqual(afterCheck.map(\.sourceID), ["source-b"])
    }

    func testFolderRelinkUnlinksAFileWhoseContentIsAnotherVideo() async throws {
        let fixture = try DatabaseFixture()
        defer { fixture.remove() }
        let store = try DatabaseStore(databaseURL: fixture.databaseURL)
        let (videoID, _) = try await makeTaggedVideo(in: store)
        _ = try await store.reconcileSource(sourceID: "source-a", discoveredVideos: [])

        _ = try await store.relinkVideos([videoID: backupCopy()], sourceAuthorization: makeSource(id: "source-b", name: "B"))
        let settlement = try await store.settleRelinkedCopy(
            videoID: videoID, sourceID: "source-b", relativePath: "Day1/Shoot/Clip.mp4", fingerprint: Data("other".utf8)
        )
        let video = try await store.fetchVideo(id: videoID)
        let locations = try await store.fetchVideoLocations(includeUnavailable: true, videoID: videoID)

        XCTAssertEqual(settlement, .unlinked)
        XCTAssertEqual(video?.availability, .unavailable)
        XCTAssertEqual(video?.relativePath, "Shoot/Clip.mp4")
        XCTAssertEqual(locations.map(\.sourceID), ["source-a"])
        XCTAssertEqual(locations.first?.isPrimary, true)
    }

    func testFolderRelinkCheckReportsACopyRemovedMeanwhileAsGone() async throws {
        let fixture = try DatabaseFixture()
        defer { fixture.remove() }
        let store = try DatabaseStore(databaseURL: fixture.databaseURL)
        let (videoID, _) = try await makeTaggedVideo(in: store)
        _ = try await store.relinkVideos([videoID: backupCopy()], sourceAuthorization: makeSource(id: "source-b", name: "B"))
        try await store.removeLocation(videoID: videoID, sourceID: "source-b", relativePath: "Day1/Shoot/Clip.mp4")

        let settlement = try await store.settleRelinkedCopy(
            videoID: videoID, sourceID: "source-b", relativePath: "Day1/Shoot/Clip.mp4", fingerprint: Data("other".utf8)
        )

        XCTAssertEqual(settlement, .gone)
    }

    func testFolderRelinkGivesAnUnreadVideoTheFilesFingerprintButKeepsItsGoneCopy() async throws {
        let fixture = try DatabaseFixture()
        defer { fixture.remove() }
        let store = try DatabaseStore(databaseURL: fixture.databaseURL)
        let (videoID, _) = try await makeTaggedVideo(in: store, fingerprint: nil)
        _ = try await store.reconcileSource(sourceID: "source-a", discoveredVideos: [])

        _ = try await store.relinkVideos([videoID: backupCopy()], sourceAuthorization: makeSource(id: "source-b", name: "B"))
        let settlement = try await store.settleRelinkedCopy(
            videoID: videoID, sourceID: "source-b", relativePath: "Day1/Shoot/Clip.mp4", fingerprint: Data("read".utf8)
        )
        let video = try await store.fetchVideo(id: videoID)
        let locations = try await store.fetchVideoLocations(includeUnavailable: true, videoID: videoID)

        XCTAssertEqual(settlement, .kept)
        XCTAssertEqual(video?.contentFingerprint, Data("read".utf8))
        // Nothing confirmed it is the same video, so the gone copy stays as a record of where it was.
        XCTAssertEqual(Set(locations.map(\.sourceID)), ["source-a", "source-b"])
    }

    func testFolderRelinkLeavesAFileTheLibraryHasAsAnotherVideo() async throws {
        let fixture = try DatabaseFixture()
        defer { fixture.remove() }
        let store = try DatabaseStore(databaseURL: fixture.databaseURL)
        let (videoID, _) = try await makeTaggedVideo(in: store)
        try await store.saveSourceAuthorization(makeSource(id: "source-c", name: "C"))
        let other = try await store.importVideos(sourceID: "source-c", discoveredVideos: [backupCopy(path: "Clip.mp4")])

        let found = try await store.indexedVideoIDs(for: [backupCopy()], sourceID: "source-b")
        let relinked = try await store.relinkVideos([videoID: backupCopy()], sourceAuthorization: makeSource(id: "source-b", name: "B"))

        XCTAssertEqual(found, ["Day1/Shoot/Clip.mp4": try XCTUnwrap(other.addedVideoIDs.first)])
        XCTAssertEqual(relinked, [])
    }

    func testRelinkingAVideoOnADisconnectedDriveKeepsThatDrivesCopy() async throws {
        let fixture = try DatabaseFixture()
        defer { fixture.remove() }
        let store = try DatabaseStore(databaseURL: fixture.databaseURL)
        let (videoID, _) = try await makeTaggedVideo(in: store)
        try await store.saveSourceAuthorization(makeSource(id: "source-b", name: "B"))
        let candidate = backupCopy().withContentFingerprint(Data("same".utf8))

        let assessment = try await store.assessRelinkVideo(
            id: videoID, sourceID: "source-b", discoveredVideo: candidate, allowAvailableRecord: true
        )
        let restored = try await store.relinkVideo(
            id: videoID, sourceID: "source-b", discoveredVideo: candidate, allowAvailableRecord: true
        )
        let locations = try await store.fetchVideoLocations(includeUnavailable: true, videoID: videoID)

        XCTAssertEqual(assessment, .exactMatch)
        XCTAssertEqual(restored.relativePath, "Day1/Shoot/Clip.mp4")
        XCTAssertEqual(locations.filter(\.isPrimary).map(\.sourceID), ["source-b"])
        XCTAssertEqual(Set(locations.map(\.sourceID)), ["source-a", "source-b"])
    }

    func testRemovedVideoComesBackWithItsCopiesAndPrimary() async throws {
        let fixture = try DatabaseFixture()
        defer { fixture.remove() }
        let store = try DatabaseStore(databaseURL: fixture.databaseURL)
        let videoID = try await makeVideoWithTwoCopies(in: store, at: fixture.databaseURL)
        try await store.setPrimaryLocation(videoID: videoID, sourceID: "source-a", relativePath: "Backup/Clip.mp4")

        let snapshot = try await store.removeVideos(ids: [videoID])
        _ = try await store.restoreVideos(snapshot)
        let locations = try await store.fetchVideoLocations(includeUnavailable: true, videoID: videoID)
        let video = try await store.fetchVideo(id: videoID)

        XCTAssertEqual(video?.copyCount, 2)
        XCTAssertEqual(locations.filter(\.isPrimary).map(\.relativePath), ["Backup/Clip.mp4"])
    }

    // MARK: Manual collections

    func testSavedSmartCollectionsStaySmartAfterUpgradingToCollections() async throws {
        let fixture = try DatabaseFixture()
        defer { fixture.remove() }
        let store = try DatabaseStore(databaseURL: fixture.databaseURL)
        try await store.saveLibrary(makeLibraryRecord())
        var smart = makeManualCollection("Interviews", id: "smart")
        smart.kind = .smart
        try await store.saveCollection(smart, memberships: [])
        // Back to a version 15 library: smart collections only.
        try executeSQL(at: fixture.databaseURL, sql: """
            DROP TABLE collection_videos;
            ALTER TABLE smart_collections DROP COLUMN kind;
            DELETE FROM schema_migrations WHERE version >= 16;
            """)

        let migrated = try DatabaseStore(databaseURL: fixture.databaseURL)
        let collections = try await migrated.fetchCollections(libraryID: LibraryRecord.primaryID)

        XCTAssertEqual(collections.map(\.name), ["Interviews"])
        XCTAssertEqual(collections.map(\.kind), [.smart])
    }

    func testSmartCollectionsTheReleasedAppAddsToAnUpgradedLibraryReadAsSmart() async throws {
        let fixture = try DatabaseFixture()
        defer { fixture.remove() }
        let store = try DatabaseStore(databaseURL: fixture.databaseURL)
        try await store.saveLibrary(makeLibraryRecord())
        try await store.saveCollection(makeManualCollection("Selects", id: "manual"), memberships: [])

        // The statements 1.0.19 runs: it knows only smart_collections and its columns then.
        try executeSQL(at: fixture.databaseURL, sql: """
            INSERT INTO smart_collections (id, library_id, name, normalized_name, rule_json, sort_order, created_at, updated_at)
            SELECT 'older', library_id, 'Older', 'older', rule_json, 5, 0, 0 FROM smart_collections WHERE id = 'manual';
            """)
        let collections = try await store.fetchCollections(libraryID: LibraryRecord.primaryID)

        XCTAssertEqual(Dictionary(uniqueKeysWithValues: collections.map { ($0.id, $0.kind) }),
                       ["manual": .manual, "older": .smart])
    }

    func testTestBuildsThatRenamedTheCollectionsTableGetItsNameBack() async throws {
        let fixture = try DatabaseFixture()
        defer { fixture.remove() }
        let store = try DatabaseStore(databaseURL: fixture.databaseURL)
        try await store.saveLibrary(makeLibraryRecord())
        let ids = try await importSeparately(["A/1.mp4"], into: store)
        let collection = makeManualCollection("Selects")
        try await store.saveCollection(collection, memberships: [])
        _ = try await store.addVideos(ids, toCollection: collection.id)
        try executeSQL(at: fixture.databaseURL, sql: """
            DROP INDEX smart_collections_sort_idx;
            ALTER TABLE smart_collections RENAME TO collections;
            CREATE INDEX collections_sort_idx ON collections(library_id, sort_order);
            DELETE FROM schema_migrations WHERE version = 17;
            """)

        let migrated = try DatabaseStore(databaseURL: fixture.databaseURL)
        let collections = try await migrated.fetchCollections(libraryID: LibraryRecord.primaryID)
        let members = try await videoIDs(inCollection: collection.id, in: migrated)
        try await migrated.deleteCollection(id: collection.id)
        let afterDelete = try await migrated.fetchCollectionMemberships(collectionID: collection.id)

        XCTAssertEqual(collections.map(\.name), ["Selects"])
        XCTAssertEqual(members, ids)
        XCTAssertEqual(afterDelete, [], "Memberships still follow their collection")
    }

    private func makeManualCollection(_ name: String, id: String = UUID().uuidString) -> CollectionRecord {
        CollectionRecord(
            id: id,
            libraryID: LibraryRecord.primaryID,
            name: name,
            kind: .manual,
            rule: .standard,
            sortOrder: 0,
            createdAt: Date(timeIntervalSince1970: 1),
            updatedAt: Date(timeIntervalSince1970: 1)
        )
    }

    private func videoIDs(inCollection collectionID: String, sort: LibraryVideoSort = .collectionOrder, in store: DatabaseStore) async throws -> [String] {
        try await store.fetchVideos(
            libraryID: LibraryRecord.primaryID,
            query: LibraryQueryRequest(
                baseFilter: .collection(collectionID),
                temporaryFilenameSearch: "",
                rule: LibraryQueryRule(sort: sort)
            )
        ).map(\.id)
    }

    func testManualCollectionKeepsTheOrderVideosWereAddedInUntilAnotherSortIsChosen() async throws {
        let fixture = try DatabaseFixture()
        defer { fixture.remove() }
        let store = try DatabaseStore(databaseURL: fixture.databaseURL)
        let ids = try await importSeparately(["A/c.mp4", "A/a.mp4", "A/b.mp4", "A/d.mp4"], into: store)
        let collection = makeManualCollection("Selects")
        try await store.saveCollection(collection, memberships: [])

        let first = try await store.addVideos([ids[2], ids[0]], toCollection: collection.id)
        let second = try await store.addVideos([ids[0], ids[1], ids[1]], toCollection: collection.id)

        XCTAssertEqual(first, [ids[2], ids[0]])
        XCTAssertEqual(second, [ids[1]], "Videos already in it, and repeats, are left out")
        let ordered = try await videoIDs(inCollection: collection.id, in: store)
        XCTAssertEqual(ordered, [ids[2], ids[0], ids[1]])
        let byName = try await videoIDs(
            inCollection: collection.id,
            sort: LibraryVideoSort(key: .filename, direction: .descending),
            in: store
        )
        XCTAssertEqual(byName, [ids[0], ids[2], ids[1]])
        let byNameAscending = try await videoIDs(inCollection: collection.id, sort: .standard, in: store)
        XCTAssertEqual(byNameAscending, [ids[1], ids[2], ids[0]])
        try executeSQL(at: fixture.databaseURL, sql: "UPDATE videos SET availability_status = 'missing' WHERE id = '\(ids[0])';")
        let withMissing = try await videoIDs(inCollection: collection.id, in: store)
        XCTAssertEqual(withMissing, [ids[2], ids[0], ids[1]], "A missing file stays in its place")
        let stored = try await store.fetchCollections(libraryID: LibraryRecord.primaryID)
        XCTAssertEqual(stored.map(\.kind), [.manual])
    }

    func testTakingVideosOutOfACollectionCanPutThemBackInTheirPlaces() async throws {
        let fixture = try DatabaseFixture()
        defer { fixture.remove() }
        let store = try DatabaseStore(databaseURL: fixture.databaseURL)
        let ids = try await importSeparately(["A/1.mp4", "A/2.mp4", "A/3.mp4"], into: store)
        let collection = makeManualCollection("Selects")
        try await store.saveCollection(collection, memberships: [])
        _ = try await store.addVideos(ids, toCollection: collection.id)

        let removed = try await store.removeVideos([ids[1]], fromCollection: collection.id)
        let remaining = try await videoIDs(inCollection: collection.id, in: store)
        try await store.restoreCollectionMemberships(removed)
        let restored = try await videoIDs(inCollection: collection.id, in: store)
        let library = try await store.fetchVideos(libraryID: LibraryRecord.primaryID)

        XCTAssertEqual(remaining, [ids[0], ids[2]])
        XCTAssertEqual(restored, ids)
        XCTAssertEqual(library.count, 3, "Taking a video out of a collection keeps it in the library")
    }

    func testCollectionsShareOneSetOfNames() async throws {
        let fixture = try DatabaseFixture()
        defer { fixture.remove() }
        let store = try DatabaseStore(databaseURL: fixture.databaseURL)
        try await store.saveLibrary(makeLibraryRecord())
        let smart = CollectionRecord(
            id: "smart",
            libraryID: LibraryRecord.primaryID,
            name: "Selects",
            rule: .standard,
            sortOrder: 0,
            createdAt: Date(),
            updatedAt: Date()
        )
        try await store.saveCollection(smart)

        do {
            try await store.saveCollection(makeManualCollection("selects"), memberships: [])
            XCTFail("A manual collection took a smart collection's name")
        } catch {}
        XCTAssertEqual(CollectionNaming.uniqueName("Selects", existing: ["Selects", "Selects 2"]), "Selects 3")
        XCTAssertEqual(CollectionNaming.uniqueName("Untitled Collection", existing: ["Selects"]), "Untitled Collection")
    }

    func testRemovedVideoComesBackToItsPlaceInEachCollection() async throws {
        let fixture = try DatabaseFixture()
        defer { fixture.remove() }
        let store = try DatabaseStore(databaseURL: fixture.databaseURL)
        let ids = try await importSeparately(["A/1.mp4", "A/2.mp4", "A/3.mp4"], into: store)
        let collection = makeManualCollection("Selects")
        try await store.saveCollection(collection, memberships: [])
        _ = try await store.addVideos(ids, toCollection: collection.id)

        let snapshot = try await store.removeVideos(ids: [ids[1]])
        let whileRemoved = try await videoIDs(inCollection: collection.id, in: store)
        _ = try await store.restoreVideos(snapshot)
        let afterUndo = try await videoIDs(inCollection: collection.id, in: store)

        XCTAssertEqual(whileRemoved, [ids[0], ids[2]])
        XCTAssertEqual(afterUndo, ids)
    }

    func testMergedVideoTakesTheEarliestPlaceInACollectionAndUndoPutsEachBack() async throws {
        let fixture = try DatabaseFixture()
        defer { fixture.remove() }
        let store = try DatabaseStore(databaseURL: fixture.databaseURL)
        let ids = try await importSeparately(["A/Clip.mp4", "B/Other.mp4", "C/Clip.mp4"], into: store)
        try setFingerprint("AA", of: ids[0], at: fixture.databaseURL)
        try setFingerprint("AA", of: ids[2], at: fixture.databaseURL)
        // The record with a tag stays; the other copy sits earlier in the collection.
        let tagID = try await store.createTag(libraryID: LibraryRecord.primaryID, name: "Kept", parentID: nil)
        try await store.setTagAssignment(tagID: tagID, videoIDs: [ids[2]], enabled: true)
        let selects = makeManualCollection("Selects")
        let other = makeManualCollection("Other")
        try await store.saveCollection(selects, memberships: [])
        try await store.saveCollection(other, memberships: [])
        _ = try await store.addVideos([ids[0], ids[1], ids[2]], toCollection: selects.id)
        _ = try await store.addVideos([ids[0]], toCollection: other.id)

        let snapshots = try await store.mergeDuplicateVideos(groups: [[ids[0], ids[2]]])
        let mergedSelects = try await videoIDs(inCollection: selects.id, in: store)
        let mergedOther = try await videoIDs(inCollection: other.id, in: store)
        _ = try await store.undoDuplicateMerges(snapshots)
        let restoredSelects = try await videoIDs(inCollection: selects.id, in: store)
        let restoredOther = try await videoIDs(inCollection: other.id, in: store)

        XCTAssertEqual(mergedSelects, [ids[2], ids[1]])
        XCTAssertEqual(mergedOther, [ids[2]])
        XCTAssertEqual(restoredSelects, ids)
        XCTAssertEqual(restoredOther, [ids[0]])
    }

    @MainActor
    func testCollectionChangesEachUndoThemselves() async throws {
        let fixture = try DatabaseFixture()
        defer { fixture.remove() }
        let store = try DatabaseStore(databaseURL: fixture.databaseURL)
        // Built inline: this test runs on the main actor, and the shared async helpers would send `self` off it.
        try await store.saveLibrary(makeLibraryRecord())
        try await store.saveSourceAuthorization(makeSource(id: "source-a", name: "A"))
        var ids: [String] = []
        for (index, path) in ["A/1.mp4", "A/2.mp4", "A/3.mp4"].enumerated() {
            let result = try await store.importVideos(
                sourceID: "source-a",
                discoveredVideos: [makeDiscoveredVideo(
                    path: path, size: 10, volumeIdentifier: Data("volume".utf8),
                    fileResourceIdentifier: Data(path.utf8)
                )],
                importedAt: Date(timeIntervalSince1970: TimeInterval(100 + index))
            )
            ids.append(try XCTUnwrap(result.addedVideoIDs.first))
        }
        let coordinator = LibraryAccessCoordinator(database: store)
        func settle(_ condition: () async throws -> Bool) async throws {
            var attempts = 0
            while try await condition() == false, attempts < 500 {
                attempts += 1
                try await Task.sleep(nanoseconds: 10_000_000)
            }
            let satisfied = try await condition()
            XCTAssertTrue(satisfied)
        }
        func members(_ id: String) async throws -> [String] {
            try await store.fetchVideos(
                libraryID: LibraryRecord.primaryID,
                query: LibraryQueryRequest(
                    baseFilter: .collection(id),
                    temporaryFilenameSearch: "",
                    rule: LibraryQueryRule(sort: .collectionOrder)
                )
            ).map(\.id)
        }

        var created: CollectionRecord?
        coordinator.createManualCollection(name: "Selects", videoIDs: [ids[1], ids[0]]) { created = $0 }
        try await settle { created != nil && coordinator.canUndoLastMutation }
        let collection = try XCTUnwrap(created)
        XCTAssertEqual(collection.kind, .manual)
        XCTAssertEqual(collection.videoCount, 2)
        let initial = try await members(collection.id)
        XCTAssertEqual(initial, [ids[1], ids[0]])

        var added: CollectionAddition?
        coordinator.addVideos([ids[2]], toCollection: collection.id) { added = $0 }
        try await settle { added == .added([ids[2]]) }
        var addedAgain: CollectionAddition?
        coordinator.addVideos([ids[2], ids[0]], toCollection: collection.id) { addedAgain = $0 }
        try await settle { addedAgain != nil }
        XCTAssertEqual(addedAgain, .alreadyIn, "Videos already in it change nothing, so the earlier add stays undoable")
        coordinator.undoLastMutation()
        try await settle { try await members(collection.id) == [ids[1], ids[0]] }

        var removed = false
        coordinator.removeVideos([ids[1]], fromCollection: collection.id) { removed = $0 }
        try await settle { removed }
        coordinator.undoLastMutation()
        try await settle { try await members(collection.id) == [ids[1], ids[0]] }

        var deleted = false
        coordinator.deleteCollection(id: collection.id) { deleted = $0 }
        try await settle { deleted }
        coordinator.undoLastMutation()
        try await settle { try await members(collection.id) == [ids[1], ids[0]] }
        let names = try await store.fetchCollections(libraryID: LibraryRecord.primaryID).map(\.name)
        XCTAssertEqual(names, ["Selects"])

        var first: CollectionRecord?
        var second: CollectionRecord?
        coordinator.createManualCollection(name: "Selects", videoIDs: []) { first = $0 }
        coordinator.createManualCollection(name: "Selects", videoIDs: []) { second = $0 }
        try await settle { first != nil && second != nil }
        XCTAssertEqual([first?.name, second?.name], ["Selects 2", "Selects 3"])
    }

    func testImportIntoCollectionAddsNewAndExistingVideosOnce() async throws {
        let fixture = try DatabaseFixture()
        defer { fixture.remove() }
        let store = try DatabaseStore(databaseURL: fixture.databaseURL)
        try await store.saveLibrary(makeLibraryRecord())
        try await store.saveSourceAuthorization(makeSource(id: "source-a", name: "Clips"))
        let existing = makeDiscoveredVideo(path: "A.mp4", size: 10)
        let first = try await store.importVideos(sourceID: "source-a", discoveredVideos: [existing])
        let collection = makeManualCollection("Selects")
        try await store.saveCollection(collection, memberships: [])
        let collectionID = collection.id
        let discovered = [existing, makeDiscoveredVideo(path: "B.mp4", size: 20)]

        for _ in 0..<2 {
            _ = try await store.importVideos(
                sourceID: "source-a", discoveredVideos: discovered, destinationCollectionID: collectionID
            )
        }
        let elsewhere = try await store.importVideos(
            sourceID: "source-a", discoveredVideos: discovered, destinationCollectionID: "removed-collection"
        )

        let members = try await store.fetchVideos(
            libraryID: LibraryRecord.primaryID,
            query: LibraryQueryRequest(
                baseFilter: .collection(collectionID), temporaryFilenameSearch: "", rule: LibraryQueryRule()
            )
        )
        XCTAssertEqual(members.map(\.filename).sorted(), ["A.mp4", "B.mp4"])
        XCTAssertTrue(members.map(\.id).contains(try XCTUnwrap(first.addedVideoIDs.first)))
        XCTAssertEqual(elsewhere.existingCount, 2)
    }

    @MainActor
    func testImportStartedDuringAnotherWaitsForIt() async throws {
        let fixture = try DatabaseFixture()
        defer { fixture.remove() }
        let store = try DatabaseStore(databaseURL: fixture.databaseURL)
        let folders = try ["First", "Second"].map { try fixture.makeVideoFolder(named: $0) }
        let discovery = HeldVideoDiscovery(holding: "First")
        let coordinator = LibraryAccessCoordinator(database: store, discovery: discovery, mediaService: nil)
        var completions: [LibraryImportSummary] = []
        coordinator.onImportStateChanged = { if case let .completed(summary) = $0 { completions.append(summary) } }

        coordinator.importDroppedItems([folders[0]])
        try await waitUntil { discovery.startedFolders == ["First"] }
        coordinator.importDroppedItems([folders[1]])
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(discovery.startedFolders, ["First"])
        discovery.release()
        try await waitUntil { completions.count == 2 }

        XCTAssertEqual(discovery.startedFolders, ["First", "Second"])
        XCTAssertEqual(completions.map(\.addedCount), [1, 1])
        let filenames = try await store.fetchVideos(libraryID: LibraryRecord.primaryID).map(\.filename)
        XCTAssertEqual(filenames.sorted(), ["First.mp4", "Second.mp4"])
    }

    @MainActor
    func testCancellingAnImportKeepsWhatItAddedInTheCollectionAndRunsTheNextOne() async throws {
        let fixture = try DatabaseFixture()
        defer { fixture.remove() }
        let store = try DatabaseStore(databaseURL: fixture.databaseURL)
        try await store.saveLibrary(makeLibraryRecord())
        let collection = makeManualCollection("Selects")
        try await store.saveCollection(collection, memberships: [])
        let folders = try ["Done", "Held", "Next"].map { try fixture.makeVideoFolder(named: $0) }
        let discovery = HeldVideoDiscovery(holding: "Held")
        let coordinator = LibraryAccessCoordinator(database: store, discovery: discovery, mediaService: nil)
        var cancelled = false
        var completed = false
        coordinator.onImportStateChanged = {
            if case .cancelled = $0 { cancelled = true }
            if case .completed = $0 { completed = true }
        }

        coordinator.importDroppedItems([folders[0], folders[1]], into: .collection(collection))
        try await waitUntil { discovery.startedFolders.contains("Held") }
        coordinator.importDroppedItems([folders[2]])
        try await Task.sleep(for: .milliseconds(200))
        coordinator.cancelImport()
        try await waitUntil { cancelled && completed }

        let members = try await store.fetchVideos(
            libraryID: LibraryRecord.primaryID,
            query: LibraryQueryRequest(
                baseFilter: .collection(collection.id), temporaryFilenameSearch: "", rule: LibraryQueryRule()
            )
        )
        XCTAssertEqual(members.map(\.filename), ["Done.mp4"])
        let filenames = try await store.fetchVideos(libraryID: LibraryRecord.primaryID).map(\.filename)
        XCTAssertEqual(filenames.sorted(), ["Done.mp4", "Next.mp4"])
    }

    @MainActor
    func testFailedImportSaysWhetherAnotherIsStillRunning() async throws {
        let fixture = try DatabaseFixture()
        defer { fixture.remove() }
        let store = try DatabaseStore(databaseURL: fixture.databaseURL)
        let folder = try fixture.makeVideoFolder(named: "Held")
        let discovery = HeldVideoDiscovery(holding: "Held")
        let coordinator = LibraryAccessCoordinator(database: store, discovery: discovery, mediaService: nil)
        var othersRemained: [Bool] = []
        var completed = false
        coordinator.onImportStateChanged = {
            if case let .failed(_, othersRemain) = $0 { othersRemained.append(othersRemain) }
            if case .completed = $0 { completed = true }
        }

        coordinator.importDroppedItems([folder])
        try await waitUntil { discovery.startedFolders == ["Held"] }
        coordinator.importDroppedItems([])
        try await waitUntil { othersRemained.count == 1 }
        discovery.release()
        try await waitUntil { completed }
        coordinator.importDroppedItems([])
        try await waitUntil { othersRemained.count == 2 }

        XCTAssertEqual(othersRemained, [true, false])
    }

    @MainActor
    private func waitUntil(_ condition: () -> Bool) async throws {
        var attempts = 0
        while condition() == false, attempts < 500 {
            attempts += 1
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertTrue(condition())
    }

    private func makeLibraryRecord(name: String = "Videos") -> LibraryRecord {
        LibraryRecord(
            id: LibraryRecord.primaryID,
            name: name,
            rootBookmarkData: Data([0x01]),
            createdAt: Date(timeIntervalSince1970: 100),
            lastScanAt: nil
        )
    }

    private func makeSource(id: String, name: String) -> SourceAuthorizationRecord {
        SourceAuthorizationRecord(
            id: id,
            libraryID: LibraryRecord.primaryID,
            displayName: name,
            rootBookmarkData: Data([0x02]),
            createdAt: Date(timeIntervalSince1970: 100)
        )
    }

    func testMediaCommitSurvivesUnchangedDiscoveryButRejectsChangedFile() async throws {
        let fixture = try DatabaseFixture()
        defer { fixture.remove() }
        let store = try DatabaseStore(databaseURL: fixture.databaseURL)
        try await store.saveLibrary(makeLibraryRecord())
        try await store.saveSourceAuthorization(makeSource(id: "test-media", name: "Synthetic"))
        let fileURL = fixture.directoryURL.appendingPathComponent("Synthetic.mp4")
        let key = fallbackPathKey(for: fileURL)
        func discovery(_ size: Int64) -> DiscoveredVideo {
            DiscoveredVideo(relativePath: "Synthetic.mp4", filename: "Synthetic.mp4", fileExtension: "mp4",
                            fileSize: size, creationDate: nil, modificationDate: nil,
                            volumeIdentifier: Data([1]), fileResourceIdentifier: Data([2]),
                            finderTags: [], fallbackPathKey: key, lastKnownPath: fileURL.path)
        }
        let first = try await store.importVideos(sourceID: "test-media", discoveredVideos: [discovery(10)],
                                                 importedAt: Date(timeIntervalSince1970: 100))
        let video = try XCTUnwrap(first.importedVideos.first)
        let original = try await store.mediaProcessingSnapshot(videoID: video.id, pathKey: key)
        let expected = try XCTUnwrap(original)
        let result = MediaProcessingResult(duration: 2, width: 64, height: 64, thumbnailID: "synthetic",
                                           metadataStatus: .completed, thumbnailStatus: .completed)
        _ = try await store.reconcileSources(discoveredVideosBySource: ["test-media": [discovery(10)]],
                                             verifiedAt: Date(timeIntervalSince1970: 200))
        let committed = try await store.commitMediaProcessing(result, expected: expected)
        XCTAssertEqual(committed?.thumbnailID, "synthetic")

        let fresh = try await store.mediaProcessingSnapshot(videoID: video.id, pathKey: key)
        let freshExpected = try XCTUnwrap(fresh)
        _ = try await store.reconcileSources(discoveredVideosBySource: ["test-media": [discovery(11)]],
                                             verifiedAt: Date(timeIntervalSince1970: 300))
        let stale = try await store.commitMediaProcessing(result, expected: freshExpected)
        XCTAssertNil(stale)
        let updated = try await store.fetchVideo(id: video.id)
        XCTAssertEqual(updated?.fileSize, 11)
        XCTAssertEqual(updated?.thumbnailStatus, .pending)
    }

    func testMediaCommitIgnoresLocationOrderingButRejectsSelectedLocationRemoval() async throws {
        let fixture = try DatabaseFixture()
        defer { fixture.remove() }
        let store = try DatabaseStore(databaseURL: fixture.databaseURL)
        try await store.saveLibrary(makeLibraryRecord())
        try await store.saveSourceAuthorization(makeSource(id: "location-a", name: "A"))
        try await store.saveSourceAuthorization(makeSource(id: "location-b", name: "B"))
        let firstKey = Data([3])
        for (sourceID, key, time) in [("location-a", firstKey, 100.0), ("location-b", Data([4]), 200.0)] {
            let record = DiscoveredVideo(relativePath: "Same.mp4", filename: "Same.mp4", fileExtension: "mp4",
                                         fileSize: 10, creationDate: nil, modificationDate: nil,
                                         volumeIdentifier: Data([1]), fileResourceIdentifier: Data([2]),
                                         finderTags: [], fallbackPathKey: key)
            _ = try await store.importVideos(sourceID: sourceID, discoveredVideos: [record],
                                             importedAt: Date(timeIntervalSince1970: time))
        }
        let rows = try await store.fetchVideos(libraryID: LibraryRecord.primaryID)
        XCTAssertEqual(rows.count, 1)
        let record = try XCTUnwrap(rows.first)
        let before = try await store.mediaProcessingSnapshot(videoID: record.id, pathKey: firstKey)
        let expected = try XCTUnwrap(before)
        XCTAssertEqual(expected.locations.count, 2)
        try executeSQL(at: fixture.databaseURL,
                       sql: "UPDATE video_locations SET last_verified_at = 300 WHERE source_id = 'location-a'")
        let result = MediaProcessingResult(duration: 2, width: 64, height: 64, thumbnailID: "synthetic",
                                           metadataStatus: .completed, thumbnailStatus: .completed)
        let committed = try await store.commitMediaProcessing(result, expected: expected)
        XCTAssertEqual(committed?.thumbnailID, "synthetic")

        let beforeRemoval = try await store.mediaProcessingSnapshot(videoID: record.id, pathKey: firstKey)
        let expectedBeforeRemoval = try XCTUnwrap(beforeRemoval)
        try executeSQL(at: fixture.databaseURL,
                       sql: "UPDATE video_locations SET is_available = 0 WHERE source_id = 'location-a'")
        let rejected = try await store.commitMediaProcessing(result, expected: expectedBeforeRemoval)
        XCTAssertNil(rejected)
    }

    func testProtectedLocationCanRecoverOnceInNewAuthenticatedScope() async throws {
        let first = UUID(), next = UUID()
        let timestamp = Date(timeIntervalSince1970: 100)
        let fingerprint = Data([1, 2, 3])
        let old = RecoveryFileObservation(sourceID: "synthetic", scopeGeneration: first, path: "/synthetic/test.m4v",
                                          size: 10, modified: timestamp, originalFingerprint: fingerprint)
        let retry = RecoveryFileObservation(sourceID: old.sourceID, scopeGeneration: next, path: old.path,
                                            size: old.size, modified: old.modified, originalFingerprint: fingerprint)
        XCTAssertFalse(old.needsVerification(previous: old, authenticatedScope: first))
        XCTAssertTrue(retry.needsVerification(previous: old, authenticatedScope: next))
        XCTAssertFalse(retry.needsVerification(previous: retry, authenticatedScope: next))
        XCTAssertFalse(retry.needsVerification(previous: old, authenticatedScope: nil))
        XCTAssertFalse(retry.needsVerification(previous: old, authenticatedScope: first))
        XCTAssertTrue(VideoCloudReadiness.isPlaceholder(status: .notDownloaded, dataless: false))

        let fixture = try DatabaseFixture()
        defer { fixture.remove() }
        let store = try DatabaseStore(databaseURL: fixture.databaseURL)
        try await store.saveLibrary(makeLibraryRecord())
        try await store.saveSourceAuthorization(makeSource(id: "synthetic", name: "Synthetic"))
        let exact = makeDiscoveredVideo(path: "test.m4v", size: 10, contentFingerprint: fingerprint)
        let mismatched = makeDiscoveredVideo(path: "test.m4v", size: 10, contentFingerprint: Data([4]))
        let imported = try await store.importVideos(sourceID: "synthetic", discoveredVideos: [exact])
        let record = try XCTUnwrap(imported.importedVideos.first)
        try await store.protectLostLocations(try await store.fetchVideoLocations(videoID: record.id))
        let locked = record.withAvailability(.unavailable, unavailableReason: .accessLost)
        XCTAssertEqual(locked.accessPresentation, .accessNeedsVerification)
        XCTAssertEqual(locked.accessPresentation.symbol, "exclamationmark.circle")
        XCTAssertEqual(record.withAvailability(.unavailable, unavailableReason: .missingFromKnownLocation).accessPresentation, .unavailable)
        XCTAssertEqual(record.withAvailability(.offline).accessPresentation, .offline)
        XCTAssertEqual(record.withAvailability(.available, isCloudPlaceholder: true).accessPresentation, .cloud)
        let mismatch = try await store.assessRelinkVideo(id: record.id, sourceID: "synthetic",
            discoveredVideo: mismatched, allowAvailableRecord: true)
        XCTAssertNotEqual(mismatch, .exactMatch)
        let protected = try await store.fetchVideoLocations(videoID: record.id)
        XCTAssertEqual(protected.first?.requiresRecoveryVerification, true)
        let restored = try await store.relinkVideo(id: record.id, sourceID: "synthetic",
            discoveredVideo: exact, allowAvailableRecord: true)
        let resolved = try await store.fetchVideoLocations(videoID: record.id)
        XCTAssertEqual(resolved.first?.requiresRecoveryVerification, false)
        XCTAssertEqual(restored.id, record.id)
        XCTAssertEqual(restored.accessPresentation, .none)
        XCTAssertNil(restored.accessPresentation.symbol)
    }

    func testOriginalPathAccessPreservesFingerprintAndMakesNoDuplicate() async throws {
        let fixture = try DatabaseFixture()
        defer { fixture.remove() }
        let store = try DatabaseStore(databaseURL: fixture.databaseURL)
        try await store.saveLibrary(makeLibraryRecord())
        try await store.saveSourceAuthorization(makeSource(id: "old", name: "Old"))
        let path = "/synthetic/root/nested/test.m4v"
        let fingerprint = Data(repeating: 7, count: 32)
        let input = DiscoveredVideo(relativePath: "test.m4v", filename: "test.m4v", fileExtension: "m4v",
            fileSize: 100, creationDate: nil, modificationDate: nil, volumeIdentifier: nil,
            fileResourceIdentifier: nil, contentFingerprint: fingerprint, finderTags: [], lastKnownPath: path)
        let imported = try await store.importVideos(sourceID: "old", discoveredVideos: [input])
        let record = try XCTUnwrap(imported.importedVideos.first)
        _ = try await store.updateMediaInfo(videoID: record.id, result: MediaProcessingResult(
            duration: nil, width: 64, height: 64, thumbnailID: "retained",
            metadataStatus: .completed, thumbnailStatus: .completed, contentFingerprint: fingerprint))
        try await store.protectLostLocations(try await store.fetchVideoLocations(videoID: record.id))
        try await store.saveSourceAuthorization(makeSource(id: "new", name: "Ancestor"))
        let wrongPath = try await store.restoreOriginalPathAccess(videoID: record.id, recordedPath: "/other/test.m4v",
            relativePath: "test.m4v", toSourceID: "new")
        XCTAssertFalse(wrongPath)
        for _ in 0...1 {
            let restored = try await store.restoreOriginalPathAccess(videoID: record.id, recordedPath: path,
                relativePath: "nested/test.m4v", toSourceID: "new")
            XCTAssertTrue(restored)
        }
        let observed = try await store.fetchVideo(id: record.id)
        XCTAssertEqual(observed?.contentFingerprint, fingerprint)
        XCTAssertEqual(observed?.thumbnailID, "retained")
        let locations = try await store.fetchVideoLocations(videoID: record.id)
        XCTAssertEqual(locations.filter({ !$0.requiresRecoveryVerification }).count, 1)
        let sources = try await store.fetchSourceAuthorizations()
        XCTAssertEqual(Set(sources.map(\.id)), ["old", "new"])
    }

    func testOriginalPathAccessForExactFileScopeRequiresExplicitRoot() async throws {
        let fixture = try DatabaseFixture()
        defer { fixture.remove() }
        let store = try DatabaseStore(databaseURL: fixture.databaseURL)
        try await store.saveLibrary(makeLibraryRecord())
        try await store.saveSourceAuthorization(makeSource(id: "file", name: "Single file"))
        let path = "/synthetic/selected.m4v"
        let input = DiscoveredVideo(relativePath: "", filename: "selected.m4v", fileExtension: "m4v",
            fileSize: 0, creationDate: nil, modificationDate: nil, volumeIdentifier: nil,
            fileResourceIdentifier: nil, finderTags: [], lastKnownPath: path)
        let imported = try await store.importVideos(sourceID: "file", discoveredVideos: [input])
        let video = try XCTUnwrap(imported.importedVideos.first)
        try await store.protectLostLocations(try await store.fetchVideoLocations(videoID: video.id))
        let unspecified = try await store.restoreOriginalPathAccess(videoID: video.id, recordedPath: path,
            relativePath: "", toSourceID: "file")
        XCTAssertFalse(unspecified)
        let wrong = try await store.restoreOriginalPathAccess(videoID: video.id, recordedPath: path,
            relativePath: "", toSourceID: "file", authorizedFilePath: "/other/selected.m4v")
        XCTAssertFalse(wrong)
        let exact = try await store.restoreOriginalPathAccess(videoID: video.id, recordedPath: path,
            relativePath: "", toSourceID: "file", authorizedFilePath: path)
        XCTAssertTrue(exact)
        let result = try await store.fetchVideoLocations(videoID: video.id)
        XCTAssertEqual(result.count, 1)
        XCTAssertEqual(result.first?.relativePath, "")
        XCTAssertEqual(result.first?.requiresRecoveryVerification, false)
    }

    func testIndexedLiveMoveKeepsExistingRecordAndRefusesDestinationCollision() async throws {
        let fixture = try DatabaseFixture()
        defer { fixture.remove() }
        let store = try DatabaseStore(databaseURL: fixture.databaseURL)
        try await store.saveLibrary(makeLibraryRecord())
        try await store.saveSourceAuthorization(makeSource(id: "granted", name: "Ancestor"))
        let identity = IndexedFileIdentity(device: 1, inode: 42, volume: Data([8]), resource: Data([9]))
        let fingerprint = Data(repeating: 7, count: 32)
        let original = DiscoveredVideo(relativePath: "one/old.mov", filename: "old.mov", fileExtension: "mov",
            fileSize: 0, creationDate: nil, modificationDate: nil, volumeIdentifier: identity.volume,
            fileResourceIdentifier: identity.resource, contentFingerprint: fingerprint, finderTags: ["Synthetic"],
            lastKnownPath: "/synthetic/one/old.mov")
        let other = DiscoveredVideo(relativePath: "two/occupied.mov", filename: "occupied.mov", fileExtension: "mov",
            fileSize: 0, creationDate: nil, modificationDate: nil, volumeIdentifier: identity.volume,
            fileResourceIdentifier: Data([10]), finderTags: [], lastKnownPath: "/synthetic/two/occupied.mov")
        let result = try await store.importVideos(sourceID: "granted", discoveredVideos: [original, other])
        let video = try XCTUnwrap(result.importedVideos.first(where: { $0.filename == "old.mov" }))
        let tag = try await store.createTag(libraryID: LibraryRecord.primaryID, name: "Synthetic relocation", parentID: nil)
        try await store.setTagAssignment(tagID: tag, videoIDs: [video.id], enabled: true)
        let locations = try await store.fetchVideoLocations(videoID: video.id)
        let old = try XCTUnwrap(locations.first)
        let collided = try await store.moveIndexedVideoLocation(old, to: "/synthetic/two/occupied.mov",
            relativePath: "two/occupied.mov", identity: identity)
        XCTAssertFalse(collided)
        try await store.saveSourceAuthorization(makeSource(id: "overlapping", name: "Nested scope"))
        let overlap = DiscoveredVideo(relativePath: "foreign.mov", filename: "foreign.mov", fileExtension: "mov",
            fileSize: 0, creationDate: nil, modificationDate: nil, volumeIdentifier: identity.volume,
            fileResourceIdentifier: Data([11]), finderTags: [], lastKnownPath: "/synthetic/two/foreign.mov")
        _ = try await store.importVideos(sourceID: "overlapping", discoveredVideos: [overlap])
        let crossScope = try await store.moveIndexedVideoLocation(old, to: "/synthetic/two/foreign.mov",
            relativePath: "two/foreign.mov", identity: identity)
        XCTAssertFalse(crossScope)
        let moved = try await store.moveIndexedVideoLocation(old, to: "/synthetic/two/new.mov",
            relativePath: "two/new.mov", identity: identity)
        XCTAssertTrue(moved)
        let updated = try await store.fetchVideo(id: video.id)
        XCTAssertEqual(updated?.id, video.id)
        XCTAssertEqual(updated?.contentFingerprint, fingerprint)
        XCTAssertEqual(updated?.filename, "new.mov")
        let newLocations = try await store.fetchVideoLocations(videoID: video.id)
        XCTAssertEqual(newLocations.map(\.lastKnownPath), ["/synthetic/two/new.mov"])
        let tags = try await store.fetchTags(libraryID: LibraryRecord.primaryID)
        let states = try await store.tagAssignmentStates(videoIDs: [video.id], tags: tags)
        XCTAssertEqual(states[tag], .on)
    }

    private func makeDiscoveredVideo(
        path: String,
        size: Int64,
        finderTags: [String] = [],
        modificationDate: Date? = nil,
        volumeIdentifier: Data? = nil,
        fileResourceIdentifier: Data? = nil,
        contentFingerprint: Data? = nil
    ) -> DiscoveredVideo {
        DiscoveredVideo(
            relativePath: path,
            filename: URL(fileURLWithPath: path).lastPathComponent,
            fileExtension: URL(fileURLWithPath: path).pathExtension.lowercased(),
            fileSize: size,
            creationDate: nil,
            modificationDate: modificationDate,
            volumeIdentifier: volumeIdentifier,
            fileResourceIdentifier: fileResourceIdentifier,
            contentFingerprint: contentFingerprint,
            finderTags: finderTags
        )
    }
}

private extension DatabaseStore {
    func importTestVideos(
        libraryID: String,
        discoveredVideos: [DiscoveredVideo],
        completedAt: Date = Date()
    ) async throws -> [VideoRecord] {
        let sourceID = "test-source-\(libraryID)"
        try saveSourceAuthorization(SourceAuthorizationRecord(
            id: sourceID,
            libraryID: libraryID,
            displayName: "Test Source",
            rootBookmarkData: Data([0x02]),
            createdAt: Date(timeIntervalSince1970: 100)
        ))
        _ = try await importVideos(
            sourceID: sourceID,
            discoveredVideos: discoveredVideos,
            importedAt: completedAt
        )
        return try fetchVideos(libraryID: libraryID)
    }
}

private func executeSQL(at databaseURL: URL, sql: String) throws {
    var database: OpaquePointer?
    guard sqlite3_open(databaseURL.path, &database) == SQLITE_OK, let database else {
        throw CocoaError(.fileWriteUnknown)
    }
    defer { sqlite3_close(database) }
    guard sqlite3_exec(database, sql, nil, nil, nil) == SQLITE_OK else {
        throw CocoaError(.fileWriteUnknown)
    }
}

private struct DatabaseFixture {
    let directoryURL: URL
    let databaseURL: URL

    init() throws {
        directoryURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("VideoTagManagerTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directoryURL, withIntermediateDirectories: true)
        databaseURL = directoryURL.appendingPathComponent("test.sqlite3")
    }

    /// A folder with one video named after it.
    func makeVideoFolder(named name: String) throws -> URL {
        let folder = directoryURL.appendingPathComponent(name, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data(name.utf8).write(to: folder.appendingPathComponent("\(name).mp4"))
        return folder
    }

    func remove() {
        try? FileManager.default.removeItem(at: directoryURL)
    }
}

/// Finds videos as the app does, but holds one folder's search until it is released or cancelled.
private final class HeldVideoDiscovery: VideoFileDiscovering, @unchecked Sendable {
    private let lock = NSLock()
    private let heldFolder: String
    private var isReleased = false
    private var started: [String] = []

    init(holding folder: String) {
        heldFolder = folder
    }

    var startedFolders: [String] {
        lock.withLock { started }
    }

    func release() {
        lock.withLock { isReleased = true }
    }

    func discoverVideoResult(at rootURL: URL) throws -> VideoDiscoveryResult {
        let folder = rootURL.lastPathComponent
        lock.withLock { started.append(folder) }
        while folder == heldFolder, lock.withLock({ isReleased }) == false {
            try Task.checkCancellation()
            Thread.sleep(forTimeInterval: 0.01)
        }
        return try VideoFileDiscovery().discoverVideoResult(at: rootURL)
    }
}

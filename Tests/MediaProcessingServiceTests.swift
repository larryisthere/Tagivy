import XCTest
@testable import Tagivy

final class MediaProcessingServiceTests: XCTestCase {
    func testInvalidMediaReturnsFailureWithoutLosingVideoIdentity() async throws {
        let fixture = try MediaFixture()
        defer { fixture.remove() }
        let fileURL = fixture.rootURL.appendingPathComponent("broken.mp4")
        try Data("not-a-video".utf8).write(to: fileURL)
        let service = try MediaProcessingService(cacheDirectory: fixture.rootURL)
        let video = makeVideo(id: "broken-video")

        let result = await service.process(video: video, fileURL: fileURL)

        XCTAssertEqual(result.metadataStatus, .failed)
        XCTAssertEqual(result.thumbnailStatus, .failed)
        XCTAssertNil(result.thumbnailID)
        XCTAssertEqual(video.id, "broken-video")
    }

    // Without an installed format extension AVFoundation can't open MXF; the video keeps its record
    // and shows its container, with media information and thumbnail marked as not read.
    func testUnreadableMXFKeepsVideoWithContainerAndUnreadMedia() async throws {
        let fixture = try MediaFixture()
        defer { fixture.remove() }
        let fileURL = fixture.rootURL.appendingPathComponent("CLIP0001.MXF")
        let headerPartitionKey: [UInt8] = [0x06, 0x0e, 0x2b, 0x34, 0x02, 0x05, 0x01, 0x01, 0x0d, 0x01, 0x02, 0x01, 0x01, 0x02, 0x04, 0x00]
        try Data(headerPartitionKey + Array(repeating: 0, count: 512)).write(to: fileURL)
        let service = try MediaProcessingService(cacheDirectory: fixture.rootURL)

        let result = await service.process(video: makeVideo(id: "mxf-video"), fileURL: fileURL)

        XCTAssertEqual(result.metadataStatus, .failed)
        XCTAssertEqual(result.thumbnailStatus, .failed)
        XCTAssertNil(result.thumbnailID)
        XCTAssertNil(result.duration)
        XCTAssertEqual(result.mediaSourceInfo?.containerFormat, "MXF")
        XCTAssertNotNil(result.contentFingerprint)
    }

    // A format's unread videos are read again once, when the format becomes readable: at launch,
    // or when a media extension starts working.
    func testUnreadMediaIsRetriedOnlyForFormatsThatBecomeReadable() {
        XCTAssertEqual(FormatExtensionMonitor.newlyReadable(previous: nil, current: ["mxf"]), ["mxf"])
        XCTAssertEqual(FormatExtensionMonitor.newlyReadable(previous: [], current: ["mxf", "mkv"]), ["mxf", "mkv"])
        XCTAssertEqual(FormatExtensionMonitor.newlyReadable(previous: ["mxf"], current: ["mxf", "mkv"]), ["mkv"])
        XCTAssertEqual(FormatExtensionMonitor.newlyReadable(previous: ["mxf"], current: ["mxf"]), [])
        XCTAssertEqual(FormatExtensionMonitor.newlyReadable(previous: ["mxf"], current: []), [])
    }

    // Which formats were readable is kept across launches, so a launch retries only formats that
    // became readable since the previous run.
    func testReadableFormatsAreRememberedAcrossLaunches() throws {
        let suite = "FormatExtensionMonitorTests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        XCTAssertEqual(FormatExtensionMonitor.recordReadable(["mxf"], in: defaults), ["mxf"])
        // Next launch, nothing changed: nothing to retry.
        XCTAssertEqual(FormatExtensionMonitor.recordReadable(["mxf"], in: defaults), [])
        // QuickLook Video turned on later: only MKV and WebM are new.
        XCTAssertEqual(FormatExtensionMonitor.recordReadable(["mxf", "mkv", "webm"], in: defaults), ["mkv", "webm"])
        // Turned off and on again: retried again.
        XCTAssertEqual(FormatExtensionMonitor.recordReadable(["mxf"], in: defaults), [])
        XCTAssertEqual(FormatExtensionMonitor.recordReadable(["mxf", "mkv"], in: defaults), ["mkv"])
    }

    // Details names the extensions that add the video's format, while no installed one reads it.
    func testUnreadableFormatNamesTheExtensionsThatAddIt() {
        let none = FormatExtensionState(readableFileExtensions: [], installedExtensions: [])
        XCTAssertEqual(none.missingProviders(forFileExtension: "MXF"), [.proVideoFormats, .quickLookVideo])
        XCTAssertEqual(none.missingProviders(forFileExtension: "mkv"), [.quickLookVideo])
        XCTAssertEqual(none.missingProviders(forFileExtension: "mp4"), [])
        let mxfReadable = FormatExtensionState(readableFileExtensions: ["mxf"], installedExtensions: [.proVideoFormats])
        XCTAssertEqual(mxfReadable.missingProviders(forFileExtension: "mxf"), [])
    }

    // Pro Video Formats counts as installed when MXF is readable without QuickLook Video, even if its
    // plug-in folder isn't visible.
    func testExtensionStateInfersProVideoFormatsWhenMXFIsReadableWithoutQuickLookVideo() {
        let inferred = FormatExtensionState(readableFileExtensions: ["mxf"], detectedExtensions: [])
        XCTAssertEqual(inferred.installedExtensions, [.proVideoFormats])
        let viaQuickLook = FormatExtensionState(readableFileExtensions: ["mxf", "mkv", "webm"], detectedExtensions: [.quickLookVideo])
        XCTAssertEqual(viaQuickLook.installedExtensions, [.quickLookVideo])
        let nothing = FormatExtensionState(readableFileExtensions: [], detectedExtensions: [])
        XCTAssertEqual(nothing.installedExtensions, [])
    }

    // QuickLook Video installed but none of the formats only it adds readable: it is turned off.
    func testInstalledMediaExtensionIsOffUntilItsFormatsAreReadable() {
        let off = FormatExtensionState(readableFileExtensions: ["mxf"], installedExtensions: [.proVideoFormats, .quickLookVideo])
        XCTAssertTrue(off.isTurnedOff(.quickLookVideo))
        XCTAssertFalse(off.isTurnedOff(.proVideoFormats))
        let on = FormatExtensionState(readableFileExtensions: ["mxf", "mkv", "webm"], installedExtensions: [.quickLookVideo])
        XCTAssertFalse(on.isTurnedOff(.quickLookVideo))
        let notInstalled = FormatExtensionState(readableFileExtensions: [], installedExtensions: [])
        XCTAssertFalse(notInstalled.isTurnedOff(.quickLookVideo))
        // Pro Video Formats installed while Tagivy runs is used after Tagivy reopens.
        let justInstalled = FormatExtensionState(readableFileExtensions: [], installedExtensions: [.proVideoFormats])
        XCTAssertTrue(justInstalled.needsReopen(.proVideoFormats))
        XCTAssertFalse(off.needsReopen(.proVideoFormats))
    }

    // Tagivy downloads Pro Video Formats only over HTTPS from apple.com or cdn-apple.com.
    func testProVideoFormatsDownloadAcceptsOnlyAppleHTTPSURLs() {
        let allowed = [
            "https://updates.cdn-apple.com/2026/macos/x/ProVideoFormats.dmg",
            "https://support.apple.com/106396",
            "https://apple.com/a.dmg",
        ]
        for string in allowed { XCTAssertTrue(ProVideoFormatsDownload.isAppleURL(URL(string: string)!), string) }
        let refused = [
            "http://updates.cdn-apple.com/ProVideoFormats.dmg",
            "https://apple.com.example.net/ProVideoFormats.dmg",
            "https://notapple.com/ProVideoFormats.dmg",
            "https://example.com/apple.com/ProVideoFormats.dmg",
        ]
        for string in refused { XCTAssertFalse(ProVideoFormatsDownload.isAppleURL(URL(string: string)!), string) }
        XCTAssertTrue(ProVideoFormatsDownload.isAppleURL(ProVideoFormatsDownload.knownInstallerURL))
    }

    // After the download, Open Installer opens the same disk image again, for example after Installer
    // was quit; when the file is gone, Install is offered again.
    @MainActor
    func testOpenInstallerReopensTheDownloadOrOffersInstallAgain() throws {
        let fixture = try MediaFixture()
        defer { fixture.remove() }
        let diskImage = fixture.rootURL.appendingPathComponent("ProVideoFormats.dmg")
        try Data([0]).write(to: diskImage)
        let suite = "ProVideoFormatsInstallerTests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let installer = ProVideoFormatsInstaller(defaults: defaults)
        XCTAssertEqual(installer.phase, .idle)
        installer.noteDownloaded(diskImage)
        XCTAssertEqual(installer.phase, .openedInstaller)

        var opened: [URL] = []
        installer.openInstaller { opened.append($0) }
        installer.openInstaller { opened.append($0) }
        XCTAssertEqual(opened, [diskImage, diskImage])
        XCTAssertEqual(installer.phase, .openedInstaller)

        // Quitting Tagivy without installing: the next launch offers the same download.
        let relaunched = ProVideoFormatsInstaller(defaults: defaults)
        XCTAssertEqual(relaunched.phase, .openedInstaller)
        relaunched.openInstaller { opened.append($0) }
        XCTAssertEqual(opened.last, diskImage)

        try FileManager.default.removeItem(at: diskImage)
        installer.openInstaller { opened.append($0) }
        XCTAssertEqual(opened.count, 3)
        XCTAssertEqual(installer.phase, .idle)
        // The download is gone, so the next launch offers Install again.
        XCTAssertEqual(ProVideoFormatsInstaller(defaults: defaults).phase, .idle)
    }

    // The installer link comes from Apple's support page; links elsewhere are ignored, and a page
    // without one leaves the known installer.
    func testProVideoFormatsInstallerIsFoundOnTheSupportPage() {
        let page = """
        <a href="https://evil.example.com/ProVideoFormats.dmg">Mirror</a>
        <a class="button" href="https://updates.cdn-apple.com/2027/macos/001-new/ProVideoFormats.dmg">Download</a>
        """
        XCTAssertEqual(
            ProVideoFormatsDownload.installerURL(inSupportPage: page),
            URL(string: "https://updates.cdn-apple.com/2027/macos/001-new/ProVideoFormats.dmg")
        )
        XCTAssertNil(ProVideoFormatsDownload.installerURL(inSupportPage: "<p>Pro Video Formats 3.2</p>"))
    }

    func testThumbnailCachePrunesOldestFilesToConfiguredLimit() async throws {
        let fixture = try MediaFixture()
        defer { fixture.remove() }
        let service = try MediaProcessingService(cacheDirectory: fixture.rootURL, maximumCacheBytes: 12)
        let oldURL = service.thumbnailURL(for: "old")
        let middleURL = service.thumbnailURL(for: "middle")
        let newURL = service.thumbnailURL(for: "new")
        try Data(repeating: 1, count: 6).write(to: oldURL)
        try Data(repeating: 2, count: 6).write(to: middleURL)
        try Data(repeating: 3, count: 6).write(to: newURL)
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1)], ofItemAtPath: oldURL.path)
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 2)], ofItemAtPath: middleURL.path)
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 3)], ofItemAtPath: newURL.path)

        try await service.pruneCache()

        XCTAssertFalse(FileManager.default.fileExists(atPath: oldURL.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: middleURL.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: newURL.path))
    }

    func testClearingThumbnailCacheRemovesAllButRetainedThumbnails() async throws {
        let fixture = try MediaFixture()
        defer { fixture.remove() }
        let service = try MediaProcessingService(cacheDirectory: fixture.rootURL)
        try Data(repeating: 1, count: 6_000).write(to: service.thumbnailURL(for: "one"))
        try Data(repeating: 2, count: 6_000).write(to: service.thumbnailURL(for: "two"))

        let sizeBefore = try await service.cacheSize()
        XCTAssertGreaterThanOrEqual(sizeBefore, 12_000)

        try await service.removeUnreferencedThumbnails(retaining: ["two"])

        let sizeAfter = try await service.cacheSize()
        XCTAssertLessThan(sizeAfter, sizeBefore)
        XCTAssertFalse(FileManager.default.fileExists(atPath: service.thumbnailURL(for: "one").path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: service.thumbnailURL(for: "two").path))

        try await service.removeUnreferencedThumbnails(retaining: [])

        let sizeAfterClearingAll = try await service.cacheSize()
        XCTAssertEqual(sizeAfterClearingAll, 0)
        XCTAssertTrue(FileManager.default.fileExists(atPath: service.thumbnailDirectory.path))
    }

    func testThumbnailIdentifiersAlwaysResolveToDistinctStableFiles() throws {
        let fixture = try MediaFixture()
        defer { fixture.remove() }
        let service = try MediaProcessingService(cacheDirectory: fixture.rootURL)

        XCTAssertEqual(service.thumbnailURL(for: "one"), service.thumbnailURL(for: "one"))
        XCTAssertNotEqual(service.thumbnailURL(for: "one"), service.thumbnailURL(for: "two"))
    }

    // A format that became readable is retried even if the retry couldn't run then: while the
    // library restored, during access recovery, or after a failed read of the library.
    func testUnreadMediaRetryIsKeptUntilItCanRun() {
        var queue = UnreadMediaRetryQueue()
        XCTAssertNil(queue.request(["mxf"], canRunNow: false))
        XCTAssertEqual(queue.request(["mkv"], canRunNow: true), ["mkv"])
        queue.hold(["mkv"]) // the read failed
        XCTAssertEqual(queue.takePending(), ["mxf", "mkv"])
        XCTAssertEqual(queue.takePending(), [])
        XCTAssertNil(queue.request([], canRunNow: true))
    }

    func testDeferredMediaWaitsForMatchingResolvedURLAndRetriesOnlyOnce() {
        let video = makeVideo(id: "pending")
        let sourceURL = URL(fileURLWithPath: "/synthetic/fixture.mp4")
        var deferred = DeferredMediaVideos()
        deferred.hold(video)
        deferred.hold(video)

        XCTAssertTrue(deferred.takeReady(resolvedURLs: [:]).isEmpty)
        XCTAssertTrue(deferred.takeReady(resolvedURLs: ["unrelated": sourceURL]).isEmpty)
        XCTAssertEqual(deferred.takeReady(resolvedURLs: [video.id: sourceURL]), [video])
        XCTAssertTrue(deferred.takeReady(resolvedURLs: [video.id: sourceURL]).isEmpty)

        deferred.hold(video)
        deferred.remove(id: video.id)
        XCTAssertTrue(deferred.takeReady(resolvedURLs: [video.id: sourceURL]).isEmpty)
    }

    func testRecoveryReplayDrainsUnrelatedDeferredWorkWithoutEnqueuingRecoveredIDs() {
        let recovered = makeVideo(id: "recovered")
        let unrelated = makeVideo(id: "unrelated")
        let url = URL(fileURLWithPath: "/synthetic/fixture.mp4")
        let resolved = [recovered.id: url, unrelated.id: url]
        var deferred = DeferredMediaVideos()
        var exclusions = RecoveryMediaExclusions()
        deferred.hold(recovered)
        deferred.hold(unrelated)
        exclusions.beginRecovery([recovered.id])
        XCTAssertEqual(deferred.takeReady(resolvedURLs: resolved, excluding: exclusions.blockedIDs), [unrelated])
        exclusions.beginAutomaticRecovery(recovered.id)
        exclusions.recordRestored(recovered.id)
        exclusions.finishAutomaticRecovery(recovered.id)
        exclusions.finishRecovery()
        for _ in 0..<2 {
            XCTAssertTrue(deferred.takeReady(resolvedURLs: resolved, excluding: exclusions.blockedIDs).isEmpty)
        }
        XCTAssertTrue(exclusions.admit(recovered.id, explicitIntent: true))
        XCTAssertEqual(deferred.takeReady(resolvedURLs: resolved, excluding: exclusions.blockedIDs), [recovered])
    }

    func testFreshAndMissingCachedThumbnailGenerateWithoutPlayback() async throws {
        let fixture = try MediaFixture()
        defer { fixture.remove() }
        let source = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "SyntheticThumbnailFixture", withExtension: "m4v"))
        let file = fixture.rootURL.appendingPathComponent("synthetic.m4v")
        try FileManager.default.copyItem(at: source, to: file)
        let service = try MediaProcessingService(cacheDirectory: fixture.rootURL)
        let pending = makeVideo(id: "fresh")
        let freshNeeded = await service.needsProcessing(pending)
        XCTAssertTrue(freshNeeded)
        let result = await service.process(video: pending, fileURL: file)
        XCTAssertEqual(result.metadataStatus, .completed)
        XCTAssertEqual(result.thumbnailStatus, .completed)
        XCTAssertEqual(result.duration, 2)
        let firstID = try XCTUnwrap(result.thumbnailID)
        let firstJPEG = service.thumbnailURL(for: firstID)
        XCTAssertEqual(try Data(contentsOf: firstJPEG).prefix(3), Data([0xff, 0xd8, 0xff]))

        try FileManager.default.removeItem(at: firstJPEG)
        let old = VideoRecord(id: "old", libraryID: LibraryRecord.primaryID, relativePath: "synthetic.m4v",
                              filename: "synthetic.m4v", fileExtension: "m4v", fileSize: 13741,
                              creationDate: nil, modificationDate: nil, duration: result.duration,
                              width: result.width, height: result.height, thumbnailID: firstID,
                              metadataStatus: .completed, thumbnailStatus: .completed,
                              firstIndexedAt: Date(), availability: .available,
                              contentFingerprint: result.contentFingerprint)
        let repairNeeded = await service.needsProcessing(old)
        XCTAssertTrue(repairNeeded)
        let rebuilt = await service.process(video: old, fileURL: file)
        XCTAssertEqual(rebuilt.duration, old.duration)
        XCTAssertEqual(rebuilt.thumbnailStatus, .completed)
        let secondID = try XCTUnwrap(rebuilt.thumbnailID)
        XCTAssertNotEqual(firstID, secondID)
        XCTAssertEqual(try Data(contentsOf: service.thumbnailURL(for: secondID)).prefix(3), Data([0xff, 0xd8, 0xff]))
    }

    func testSharpFrameFitsTheRequestedSizeAndWritesNothingToTheCache() async throws {
        let fixture = try MediaFixture()
        defer { fixture.remove() }
        let source = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "SyntheticThumbnailFixture", withExtension: "m4v"))
        let file = fixture.rootURL.appendingPathComponent("synthetic.m4v")
        try FileManager.default.copyItem(at: source, to: file)
        let service = try MediaProcessingService(cacheDirectory: fixture.rootURL)
        let thumbnails = service.thumbnailURL(for: "x").deletingLastPathComponent()
        let before = try FileManager.default.contentsOfDirectory(atPath: thumbnails.path)

        let image = try await service.sharpFrame(fileURL: file, duration: 2, maximumPixelSize: 960)

        XCTAssertGreaterThan(image.width, 0)
        XCTAssertLessThanOrEqual(max(image.width, image.height), 960)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: thumbnails.path), before)
    }

    @MainActor
    func testThumbnailReadinessKeepsCloudAndUnavailableDistinct() {
        XCTAssertTrue(VideoCloudReadiness.isPlaceholder(status: .notDownloaded, dataless: false))
        XCTAssertTrue(VideoCloudReadiness.isPlaceholder(status: nil, dataless: true))
        XCTAssertFalse(VideoCloudReadiness.isPlaceholder(status: .downloaded, dataless: false))
        XCTAssertFalse(VideoCloudReadiness.isPlaceholder(status: .current, dataless: false))
        XCTAssertFalse(VideoCloudReadiness.isPlaceholder(status: nil, dataless: false))
        XCTAssertEqual(VideoThumbnailStatus(availability: .available, isCloudPlaceholder: true).symbol, "icloud.and.arrow.down")
        XCTAssertEqual(VideoThumbnailStatus(availability: .unavailable, isCloudPlaceholder: true,
                                            unavailableReason: .missingFromKnownLocation).symbol, "icloud.and.arrow.down")
        XCTAssertEqual(VideoThumbnailStatus(availability: .unavailable, isCloudPlaceholder: true,
                                            unavailableReason: .accessLost).symbol, "exclamationmark.circle")
        XCTAssertEqual(VideoThumbnailStatus(availability: .unavailable, isCloudPlaceholder: false).symbol, "exclamationmark.circle")
        XCTAssertEqual(VideoThumbnailStatus(availability: .offline, isCloudPlaceholder: false).symbol, "externaldrive.badge.exclamationmark")
        XCTAssertNil(VideoThumbnailStatus(availability: .available, isCloudPlaceholder: false).symbol)
    }

    private func makeVideo(id: String) -> VideoRecord {
        VideoRecord(
            id: id,
            libraryID: LibraryRecord.primaryID,
            relativePath: "broken.mp4",
            filename: "broken.mp4",
            fileExtension: "mp4",
            fileSize: 11,
            creationDate: nil,
            modificationDate: nil,
            duration: nil,
            width: nil,
            height: nil,
            thumbnailID: nil,
            metadataStatus: .pending,
            thumbnailStatus: .pending,
            firstIndexedAt: Date(),
            availability: .available
        )
    }
}

private struct MediaFixture {
    let rootURL: URL

    init() throws {
        rootURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("VideoMediaTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: rootURL, withIntermediateDirectories: true)
    }

    func remove() { try? FileManager.default.removeItem(at: rootURL) }
}

final class SharpThumbnailSizeTests: XCTestCase {
    func testCachedThumbnailIsEnoughUpToItsWidth() {
        XCTAssertNil(SharpThumbnailSize.tier(forDisplayedPixelWidth: 360))
        XCTAssertNil(SharpThumbnailSize.tier(forDisplayedPixelWidth: 640))
    }

    func testWiderThumbnailsRoundUpToAFewSizes() {
        XCTAssertEqual(SharpThumbnailSize.tier(forDisplayedPixelWidth: 641), 960)
        XCTAssertEqual(SharpThumbnailSize.tier(forDisplayedPixelWidth: 960), 960)
        XCTAssertEqual(SharpThumbnailSize.tier(forDisplayedPixelWidth: 1100), 1280)
        XCTAssertEqual(SharpThumbnailSize.tier(forDisplayedPixelWidth: 1800), 1920)
        XCTAssertEqual(SharpThumbnailSize.tier(forDisplayedPixelWidth: 2400), 2560)
    }

    func testVeryWideThumbnailsStopAtTheLargestSize() {
        XCTAssertEqual(SharpThumbnailSize.tier(forDisplayedPixelWidth: 5000), 2560)
    }

    func testCroppedPortraitThumbnailGetsAFrameLongEnoughToFillItsSquare() {
        // A portrait thumbnail is cached 360 pixels tall; filling a 360-pixel square needs 640.
        XCTAssertEqual(SharpThumbnailSize.tier(forLongEdge: 640, shownLongEdge: 360), 640)
        XCTAssertEqual(SharpThumbnailSize.tier(forLongEdge: 700, shownLongEdge: 640), 960)
        XCTAssertNil(SharpThumbnailSize.tier(forLongEdge: 360, shownLongEdge: 360))
    }

    func testResizingWithinASizeKeepsTheSameFrame() {
        let tiers = Set(stride(from: 1300.0, through: 1920.0, by: 7).compactMap(SharpThumbnailSize.tier(forDisplayedPixelWidth:)))
        XCTAssertEqual(tiers, [1920])
    }
}

final class SkimmingFramesTests: XCTestCase {
    func testPointerPositionPicksOneOfTenFramesFromLeftToRight() {
        XCTAssertEqual(SkimmingFrames.index(forX: 0, width: 200), 0)
        XCTAssertEqual(SkimmingFrames.index(forX: 19.9, width: 200), 0)
        XCTAssertEqual(SkimmingFrames.index(forX: 20, width: 200), 1)
        XCTAssertEqual(SkimmingFrames.index(forX: 100, width: 200), 5)
        XCTAssertEqual(SkimmingFrames.index(forX: 199.9, width: 200), 9)
        // The right edge, and a pointer just past either edge, stay on the last and first frames.
        XCTAssertEqual(SkimmingFrames.index(forX: 200, width: 200), 9)
        XCTAssertEqual(SkimmingFrames.index(forX: 205, width: 200), 9)
        XCTAssertEqual(SkimmingFrames.index(forX: -3, width: 200), 0)
        XCTAssertEqual(SkimmingFrames.index(forX: 10, width: 0), 0)
    }

    func testSkimmingShowsTheNearestReadyFrameWhileOthersAreStillBeingMade() {
        let ready = [true, false, false, true, false, false, false, false, false, true]
        XCTAssertEqual(SkimmingFrames.nearestReady(to: 0, ready: ready), 0)
        XCTAssertEqual(SkimmingFrames.nearestReady(to: 2, ready: ready), 3)
        XCTAssertEqual(SkimmingFrames.nearestReady(to: 5, ready: ready), 3)
        XCTAssertEqual(SkimmingFrames.nearestReady(to: 7, ready: ready), 9)
        // At equal distance, the earlier frame.
        XCTAssertEqual(SkimmingFrames.nearestReady(to: 6, ready: ready), 3)
        XCTAssertNil(SkimmingFrames.nearestReady(to: 4, ready: Array(repeating: false, count: 10)))
        XCTAssertNil(SkimmingFrames.nearestReady(to: 4, ready: []))
    }

    func testFramesAreTakenFromTheMiddleOfEachTenthOfTheVideo() throws {
        let times = try XCTUnwrap(SkimmingFrames.times(duration: 20))
        XCTAssertEqual(times.map(\.seconds), [1, 3, 5, 7, 9, 11, 13, 15, 17, 19])
        XCTAssertNil(SkimmingFrames.times(duration: nil))
        XCTAssertNil(SkimmingFrames.times(duration: 0))
        XCTAssertNil(SkimmingFrames.times(duration: .infinity))
    }

    func testFrameSizeFollowsThePictureInAFewSteps() {
        XCTAssertEqual(SkimmingFrames.pixelSize(forLongEdge: 200), 320)
        XCTAssertEqual(SkimmingFrames.pixelSize(forLongEdge: 360), 480)
        XCTAssertEqual(SkimmingFrames.pixelSize(forLongEdge: 640), 640)
        XCTAssertEqual(SkimmingFrames.pixelSize(forLongEdge: 900), 960)
        XCTAssertEqual(SkimmingFrames.pixelSize(forLongEdge: 3000), 960)
    }

    func testSmallerFramesAreRemadeUnlessTheVideoIsNoLarger() {
        XCTAssertTrue(SkimmingFrames.isSharpEnough(framesLongEdge: 640, pixelSize: 480, videoLongEdge: 1920))
        XCTAssertFalse(SkimmingFrames.isSharpEnough(framesLongEdge: 480, pixelSize: 640, videoLongEdge: 1920))
        XCTAssertFalse(SkimmingFrames.isSharpEnough(framesLongEdge: 480, pixelSize: 640, videoLongEdge: nil))
        XCTAssertTrue(SkimmingFrames.isSharpEnough(framesLongEdge: 426, pixelSize: 640, videoLongEdge: 426))
    }

    func testStripSplitsBackIntoItsFrames() throws {
        let frames = try (0..<SkimmingFrames.count).map { _ in try XCTUnwrap(Self.image(width: 32, height: 18)) }
        let strip = try XCTUnwrap(SkimmingFrames.strip(from: frames))
        XCTAssertEqual(strip.width, 320)
        XCTAssertEqual(strip.height, 18)
        let split = try XCTUnwrap(SkimmingFrames.frames(fromStrip: strip))
        XCTAssertEqual(split.count, SkimmingFrames.count)
        XCTAssertTrue(split.allSatisfy { $0.width == 32 && $0.height == 18 })
    }

    func testSkimmingFramesBelongToTheirThumbnailInTheCache() async throws {
        let fixture = try MediaFixture()
        defer { fixture.remove() }
        let service = try MediaProcessingService(cacheDirectory: fixture.rootURL)
        XCTAssertEqual(service.skimmingFramesURL(for: "one").deletingLastPathComponent(), service.thumbnailDirectory)
        XCTAssertEqual(SkimmingFrames.thumbnailID(ofCacheFile: service.skimmingFramesURL(for: "one")), "one")
        XCTAssertEqual(SkimmingFrames.thumbnailID(ofCacheFile: service.thumbnailURL(for: "one")), "one")
        for id in ["one", "two"] {
            try Data(repeating: 1, count: 6_000).write(to: service.thumbnailURL(for: id))
            try Data(repeating: 2, count: 6_000).write(to: service.skimmingFramesURL(for: id))
        }
        let size = try await service.cacheSize()
        XCTAssertGreaterThanOrEqual(size, 24_000)

        // Startup cleanup keeps the frames of thumbnails still in use; Clear removes them with their thumbnail.
        try await service.removeUnreferencedThumbnails(retaining: ["two"])
        XCTAssertFalse(FileManager.default.fileExists(atPath: service.skimmingFramesURL(for: "one").path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: service.skimmingFramesURL(for: "two").path))

        // Removing a video's thumbnail removes its frames.
        try await service.removeThumbnails(identifiers: ["two"])
        XCTAssertFalse(FileManager.default.fileExists(atPath: service.skimmingFramesURL(for: "two").path))
        let sizeAfter = try await service.cacheSize()
        XCTAssertEqual(sizeAfter, 0)
    }

    func testSkimmingFramesCountTowardTheCacheSizeLimit() async throws {
        let fixture = try MediaFixture()
        defer { fixture.remove() }
        let service = try MediaProcessingService(cacheDirectory: fixture.rootURL, maximumCacheBytes: 12)
        let old = service.skimmingFramesURL(for: "old")
        let new = service.thumbnailURL(for: "new")
        try Data(repeating: 1, count: 8).write(to: old)
        try Data(repeating: 2, count: 8).write(to: new)
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1)], ofItemAtPath: old.path)

        try await service.pruneCache()

        XCTAssertFalse(FileManager.default.fileExists(atPath: old.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: new.path))
    }

    func testFramesAreMadeOnceThenReadFromTheCache() async throws {
        let fixture = try MediaFixture()
        defer { fixture.remove() }
        let source = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "SyntheticThumbnailFixture", withExtension: "m4v"))
        let file = fixture.rootURL.appendingPathComponent("synthetic.m4v")
        try FileManager.default.copyItem(at: source, to: file)
        let service = try MediaProcessingService(cacheDirectory: fixture.rootURL)
        try Data([0xff, 0xd8, 0xff]).write(to: service.thumbnailURL(for: "thumb"))

        func frames(videoLongEdge: Int?) async -> [SkimmingFrame] {
            var result: [SkimmingFrame] = []
            for await frame in service.skimmingFrames(
                fileURL: file, thumbnailID: "thumb", duration: 2, pixelSize: 320, videoLongEdge: videoLongEdge
            ) { result.append(frame) }
            return result
        }

        let made = await frames(videoLongEdge: nil)
        XCTAssertEqual(Set(made.map(\.index)), Set(0..<SkimmingFrames.count))
        XCTAssertTrue(made.allSatisfy { max($0.image.width, $0.image.height) <= 320 })
        XCTAssertTrue(FileManager.default.fileExists(atPath: service.skimmingFramesURL(for: "thumb").path))

        // The fixture is smaller than the frame size asked for, so its frames are as sharp as it gets.
        let first = try XCTUnwrap(made.first?.image)
        try FileManager.default.removeItem(at: file)
        let cached = await frames(videoLongEdge: max(first.width, first.height))
        XCTAssertEqual(cached.map(\.index), Array(0..<SkimmingFrames.count))
    }

    func testNothingIsMadeOrSavedForAnUnreadableVideo() async throws {
        let fixture = try MediaFixture()
        defer { fixture.remove() }
        let file = fixture.rootURL.appendingPathComponent("broken.mp4")
        try Data("not-a-video".utf8).write(to: file)
        let service = try MediaProcessingService(cacheDirectory: fixture.rootURL)
        try Data([0xff, 0xd8, 0xff]).write(to: service.thumbnailURL(for: "thumb"))

        var count = 0
        for await _ in service.skimmingFrames(
            fileURL: file, thumbnailID: "thumb", duration: 2, pixelSize: 320, videoLongEdge: nil
        ) { count += 1 }

        XCTAssertEqual(count, 0)
        XCTAssertFalse(FileManager.default.fileExists(atPath: service.skimmingFramesURL(for: "thumb").path))
    }

    // A video whose frames couldn't be read, such as on a drive being ejected, is tried again later.
    @MainActor
    func testUnreadableVideoIsTriedAgainAfterAWhile() {
        let key = "video-\(UUID().uuidString)|thumb" as NSString
        let failed = Date(timeIntervalSince1970: 1_000)
        XCTAssertFalse(SkimmingFrameCache.isUnavailable(key, now: failed))
        SkimmingFrameCache.markUnavailable(key, now: failed)
        XCTAssertTrue(SkimmingFrameCache.isUnavailable(key, now: failed.addingTimeInterval(60)))
        XCTAssertFalse(SkimmingFrameCache.isUnavailable(key, now: failed.addingTimeInterval(301)))
    }

    private static func image(width: Int, height: Int) -> CGImage? {
        let context = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        )
        context?.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: 1))
        context?.fill(CGRect(x: 0, y: 0, width: width, height: height))
        return context?.makeImage()
    }
}

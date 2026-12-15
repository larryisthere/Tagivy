import AppKit
import Foundation

enum FolderImportMethod: Equatable, Sendable {
    case direct
    case folderTags(includeSelectedRoot: Bool)
}

enum LibraryImportState: Equatable, Sendable {
    case idle
    case importing(title: String, detail: String, progress: Double?)
    case completed(LibraryImportSummary)
    case cancelled
    case failed(message: String)
}

enum LibraryOperationStatus: Equatable, Sendable {
    case relinkSucceeded(filename: String)
    case relinkExisting(existingVideoID: String, isUnavailable: Bool)
    case relinkFailed(videoID: String, message: String)
    /// Videos relinked at once to the files found for them in a folder.
    case folderRelinkSucceeded(count: Int)
    /// Files a folder relink chose by name whose content turned out not to be the video's.
    case folderRelinkUnlinked(count: Int)

    var isFolderRelinkCheckResult: Bool {
        if case .folderRelinkUnlinked = self { true } else { false }
    }
}

struct LibraryImportSummary: Equatable, Sendable {
    let title: String
    let addedCount: Int
    let existingCount: Int
    let failedVideoCount: Int
    let failedInputCount: Int
    let addedVideoIDs: [String]
    let existingVideoIDs: [String]
    let checkedInputCount: Int
    let checkedFolderCount: Int
    let createdFolderTagCount: Int
}

/// Which videos a drag out of Tagivy or an export to an editing app is about.
enum VideoScope: Equatable, Sendable {
    /// Tags chosen together; an export makes each its own bin.
    case tags([TagRecord])
    case collection(CollectionRecord)
    case videos([VideoRecord])
}

struct ResolvedVideo: Equatable, Sendable {
    let record: VideoRecord
    let url: URL
}

/// The videos in one or more scopes that other apps can be told about, and how many could not be reached.
/// Videos not yet downloaded from iCloud are included: downloading them is up to the app that receives them.
struct ResolvedVideos: Equatable, Sendable {
    let ready: [ResolvedVideo]
    /// Videos in scope whose files cannot be reached, such as videos on a disconnected drive
    /// or videos the library no longer finds.
    let skippedCount: Int

    static let empty = ResolvedVideos(ready: [], skippedCount: 0)

    /// Each video once, in scope order. `url` gives the file of a reachable video, nil otherwise.
    @MainActor
    static func resolve(
        _ scopes: [VideoScope],
        fetch: (LibraryQueryRequest) async throws -> [VideoRecord],
        url: (VideoRecord) -> URL?
    ) async throws -> ResolvedVideos {
        var candidates: [VideoRecord] = []
        for scope in scopes {
            switch scope {
            case let .tags(tags):
                for tag in tags {
                    candidates += try await fetch(request(LibraryQueryRule(requiredTagIDs: [tag.id])))
                }
            case let .collection(collection) where collection.kind == .manual:
                candidates += try await fetch(LibraryQueryRequest(
                    baseFilter: .collection(collection.id),
                    temporaryFilenameSearch: "",
                    rule: LibraryQueryRule(sort: .collectionOrder)
                ))
            case let .collection(collection):
                candidates += try await fetch(request(collection.rule))
            case let .videos(videos):
                candidates += videos
            }
        }
        return resolve(candidates, url: url)
    }

    /// Videos the library no longer finds are listed only under Unavailable, and that query is the one that
    /// also returns them; they belong to the scope, so they are counted as skipped instead of vanishing.
    private static func request(_ rule: LibraryQueryRule) -> LibraryQueryRequest {
        LibraryQueryRequest(baseFilter: .unavailable, temporaryFilenameSearch: "", rule: rule)
    }

    static func resolve(_ candidates: [VideoRecord], url: (VideoRecord) -> URL?) -> ResolvedVideos {
        var seen = Set<String>()
        var ready: [ResolvedVideo] = []
        var skippedCount = 0
        for video in candidates where seen.insert(video.id).inserted {
            if let url = url(video) {
                ready.append(ResolvedVideo(record: video, url: url))
            } else {
                skippedCount += 1
            }
        }
        return ResolvedVideos(ready: ready, skippedCount: skippedCount)
    }

    /// A video's file can be handed out when it is on this Mac or in iCloud; offline and missing videos are not.
    static func canHandOut(_ presented: VideoRecord) -> Bool {
        switch presented.accessPresentation {
        case .none, .cloud: true
        case .offline, .accessNeedsVerification, .unavailable: false
        }
    }

    static func handoutURL(for presented: VideoRecord, knownURL: URL?) -> URL? {
        canHandOut(presented) ? knownURL : nil
    }
}

struct LibraryScanNotice: Equatable, Sendable {
    let title: String
    let detail: String
}

struct LibraryScanResults: Equatable, Sendable {
    let candidates: [ScannedVideoCandidate]
    let checkedFolderCount: Int
    let uncheckedFolderCount: Int
    let failedFolderCount: Int
    let notice: LibraryScanNotice?
}

struct LibraryScanCompletion: Equatable, Sendable {
    let addedVideoIDs: [String]
    let existingVideoIDs: [String]
}

enum LibraryScanState: Equatable, Sendable {
    case idle
    case scanning(title: String, detail: String)
    case results(LibraryScanResults)
    case importing(title: String, detail: String, results: LibraryScanResults)
    case completed(LibraryScanCompletion)
    case failed(message: String)
}

private struct LibraryImportRequest {
    let roots: [VideoImportRoot]
    let title: String
    let completionTitle: String
    let initialDetail: String
    let inputCount: Int
    let folderCount: Int
    let method: FolderImportMethod
}

private enum LibraryImportEntryPoint: Equatable {
    case picker
    case drop

    var emptyMessage: String {
        switch self {
        case .picker: String(localized: .importNoContentPicker)
        case .drop: String(localized: .importNoContentDrop)
        }
    }

    var completionTitle: String {
        switch self {
        case .picker: String(localized: .importCompletedPicker)
        case .drop: String(localized: .importCompletedDrop)
        }
    }

    func title(for plan: VideoImportPlan) -> String {
        if plan.roots.count == 1, let root = plan.roots.first {
            return String(localized: .importProgressNamedItem(root.url.lastPathComponent))
        }
        if plan.fileCount > 0, plan.folderCount > 0 {
            return self == .picker
                ? String(localized: .importProgressPickerItems(plan.acceptedInputCount))
                : String(localized: .importProgressDropItems(plan.acceptedInputCount))
        }
        if plan.folderCount > 0 {
            return self == .picker
                ? String(localized: .importProgressPickerFolders(plan.folderCount))
                : String(localized: .importProgressDropFolders(plan.folderCount))
        }
        return self == .picker
            ? String(localized: .importProgressPickerVideos(plan.fileCount))
            : String(localized: .importProgressDropVideos(plan.fileCount))
    }
}

private struct PendingImportSource {
    let id: String
    let url: URL
    let bookmark: Data
    let isNew: Bool
    let kind: VideoImportRootKind
    let requestIndex: Int
}

private struct VideoAccessResolution: Sendable {
    let resolvedURLs: [String: URL]
    let cloudPlaceholderURLs: [String: URL]
    let offlineSourceNames: [String: String]
    let accessLostSourceNames: [String: String]
    let reachableSourceIDs: Set<String>
    let fallbackUpdates: [VideoLocationFallbackUpdate]
    let confirmedMissingLocations: [VideoLocationRecord]
}

struct TagMutationUndoID: Equatable {
    private let value = UUID()
}

private enum LastUndoMutation {
    case tag(TagMutationUndoID)
    case videoRemoval(VideoRemovalSnapshot)
    case duplicateMerge([VideoMergeSnapshot])
    case collection
}

/// What undoing a collection change writes back.
enum CollectionAddition: Equatable {
    case added([String])
    case alreadyIn
    case failed
}

private enum CollectionChange {
    case changed(CollectionRestore)
    case unchanged
    case failed

    var didChange: Bool {
        if case .changed = self { true } else { false }
    }
}

private enum CollectionRestore: Sendable {
    case remove(id: String)
    /// A collection as it was; a deleted manual collection comes back with its videos.
    case save(CollectionRecord, memberships: [CollectionMembership])
    /// Videos just added to a manual collection.
    case removeVideos(collectionID: String, videoIDs: [String])
    /// Videos just taken out of a manual collection, with their places.
    case restoreMemberships([CollectionMembership])
}

extension CollectionRecord {
    /// The library query that lists the collection's videos as its own row shows them.
    var videoQuery: LibraryQueryRequest {
        switch kind {
        case .smart:
            LibraryQueryRequest(baseFilter: .all, temporaryFilenameSearch: "", rule: rule)
        case .manual:
            LibraryQueryRequest(
                baseFilter: .collection(id), temporaryFilenameSearch: "",
                rule: LibraryQueryRule(sort: .collectionOrder)
            )
        }
    }
}

private enum RelinkConfirmationChoice {
    case reselect
    case connect
    case cancel
}

enum OriginalRecoveryExistence {
    // Only vnode metadata: this does not open the file, read its contents,
    // inspect duration, or request that a File Provider materialize it.
    static func isRecordedFilePresent(_ file: URL, recordedPath: String, inside root: URL,
                                      allowExactFileScope: Bool = false) throws -> Bool {
        guard !recordedPath.isEmpty, file.path == recordedPath,
              RecoveryScope.recordedRelativePath(file: file, inside: root,
                  allowExactFileScope: allowExactFileScope) != nil else { return false }
        var info = stat()
        guard lstat(file.path, &info) == 0 else {
            if errno == ENOENT || errno == ENOTDIR { return false }
            throw RecoveryReadDeferral.metadataUnavailable
        }
        return (info.st_mode & mode_t(S_IFMT)) == mode_t(S_IFREG)
    }
}

struct RecoveryMaintenanceReplay {
    private var pending = false

    mutating func shouldSchedule(recovering: Bool) -> Bool {
        if recovering { pending = true }
        return !recovering
    }

    mutating func takePending() -> Bool {
        defer { pending = false }
        return pending
    }
}

enum RecoveryReadDeferral: Error, Equatable {
    case metadataUnavailable
    case deadlineExceeded
    case workersOccupied
}

// A timed-out read still owns its slot and security scopes until it actually leaves
// the OS. No structured child join and no ability for a late worker to commit.
@MainActor
final class RecoveryReadBudget {
    @MainActor
    private final class Waiter<Value: Sendable> {
        var continuation: CheckedContinuation<Value, Error>?
        var worker: Task<Void, Never>?
        var timer: Task<Void, Never>?
    }

    private var active = 0
    private let capacity: Int
    private let timeout: Duration

    init(capacity: Int = 2, timeout: Duration = .seconds(8)) {
        precondition(capacity > 0 && timeout > .zero)
        self.capacity = capacity
        self.timeout = timeout
    }

    func run<Value: Sendable>(
        retaining scopes: [SecurityScopedResource] = [],
        _ operation: @escaping @Sendable () async throws -> Value
    ) async throws -> Value {
        try Task.checkCancellation()
        guard active < capacity else { throw RecoveryReadDeferral.workersOccupied }
        let waiter = Waiter<Value>()
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: timeout)
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { c in
                waiter.continuation = c
                active += 1
                waiter.worker = Task.detached(priority: .utility) {
                    let result: Result<Value, Error>
                    do { result = .success(try await operation()) }
                    catch { result = .failure(error) }
                    // The outer task holds all authorization handles until operation really exits.
                    withExtendedLifetime(scopes) {}
                    await self.workerFinished(waiter, result: result, clock: clock, deadline: deadline)
                }
                waiter.timer = Task { @MainActor in
                    do { try await clock.sleep(until: deadline) } catch { return }
                    self.resume(waiter, .failure(RecoveryReadDeferral.deadlineExceeded), cancelWorker: true)
                }
            }
        } onCancel: {
            Task { @MainActor in
                self.resume(waiter, .failure(CancellationError()), cancelWorker: true)
            }
        }
    }

    private func workerFinished<Value: Sendable>(_ waiter: Waiter<Value>, result: Result<Value, Error>,
                                                  clock: ContinuousClock, deadline: ContinuousClock.Instant) {
        active -= 1
        resume(waiter, clock.now < deadline ? result : .failure(RecoveryReadDeferral.deadlineExceeded),
               cancelWorker: false)
    }

    private func resume<Value: Sendable>(_ waiter: Waiter<Value>, _ result: Result<Value, Error>,
                                         cancelWorker: Bool) {
        guard let c = waiter.continuation else { return }
        waiter.continuation = nil
        waiter.timer?.cancel()
        waiter.timer = nil
        if cancelWorker { waiter.worker?.cancel() }
        waiter.worker = nil
        c.resume(with: result)
    }
}

/// A folder videos were added from, named as Finder's path bar would: the drive, then its folders.
struct VideoAddedFolder: Equatable, Sendable {
    let path: String

    var title: String {
        let components = path.split(separator: "/").map(String.init)
        if components.first == "Volumes", components.count >= 2 {
            return components.dropFirst().joined(separator: " › ")
        }
        if let home = Self.homeComponents, components.starts(with: home) {
            let rest = components.dropFirst(home.count)
            if rest.first == ".Trash" {
                return ([String(localized: "unavailable.group.trash", defaultValue: "Trash")] + rest.dropFirst())
                    .joined(separator: " › ")
            }
            return (["~"] + rest).joined(separator: " › ")
        }
        return components.isEmpty ? "/" : components.joined(separator: " › ")
    }

    /// The user's real home folder; inside the sandbox NSHomeDirectory() is the app's container.
    private static let homeComponents: [String]? = getpwuid(getuid()).flatMap { entry in
        entry.pointee.pw_dir.map { String(cString: $0).split(separator: "/").map(String.init) }
    }
}

/// A file a folder relink chose by name, waiting to have its content confirmed.
private struct RelinkedCopy: Sendable {
    let videoID: String
    let sourceID: String
    let relativePath: String
    let fileURL: URL
}

private enum RelinkFlowError: Error {
    case invalidVideo
    case fileChangedDuringReview
}

struct RecoveryFileObservation: Equatable, Sendable {
    let sourceID: String
    let scopeGeneration: UUID
    let path: String
    let size: Int?
    let modified: Date?
    let originalFingerprint: Data

    func needsVerification(previous: Self?, authenticatedScope: UUID?) -> Bool {
        authenticatedScope == scopeGeneration && previous != self
    }
}


@MainActor
final class LibraryAccessCoordinator {
    private let database: DatabaseStore
    private let picker: LibraryPicker
    private let discovery: any VideoFileDiscovering
    private let resolveFolderImportMethod: @MainActor () async -> FolderImportMethod?
    private let mediaService: MediaProcessingService?
    private var resources: [String: SecurityScopedResource] = [:]
    private var sourceURLs: [String: URL] = [:]
    private var knownSourceURLs: [String: URL] = [:]
    private var sourceBookmarks: [String: Data] = [:]
    private var sourceDisplayNames: [String: String] = [:]
    private var sourceScansDescendants: [String: Bool] = [:]
    private var sourceScanPolicyExplicit: [String: Bool] = [:]
    private var watchersByPath: [String: FSEventsWatcher] = [:]
    private var sourceWatchPaths: [String: String] = [:]
    private var resolvedVideoURLs: [String: URL] = [:]
    private var lastKnownVideoPaths: [String: String] = [:]
    private var offlineSourceNameByVideoID: [String: String] = [:]
    private var accessLostSourceNameByVideoID: [String: String] = [:]
    private var reachableSourceIDs = Set<String>()
    private var recoveryTask: Task<Void, Never>?
    private let recoveryReadBudget = RecoveryReadBudget()
    private var recoveryCandidates: [VideoRecord] = []
    private var recoveryStatus = RecoveryStatus()
    var onRecoveryChanged: ((RecoveryStatus) -> Void)?
    private var importTask: Task<Void, Never>? { didSet { publishRecoveryStatus() } }
    private var scanTask: Task<Void, Never>? { didSet { publishRecoveryStatus() } }
    private var scanRevision = 0
    private var scanResults: LibraryScanResults?
    private var scanSessionAddedVideoIDs: [String] = []
    private var scanSessionExistingVideoIDs: [String] = []
    private var relinkTask: Task<Void, Never>? { didSet { publishRecoveryStatus() } }
    private var relinkingVideoIDs = Set<String>() {
        didSet { if relinkingVideoIDs != oldValue { onRelinkingVideosChanged?(relinkingVideoIDs) } }
    }
    private var relinkVerificationTask: Task<Void, Never>?
    private var addedFolderByVideoID: [String: VideoAddedFolder] = [:]
    private var pendingRelinkVerifications: [RelinkedCopy] = []
    private var relinkVerificationUnlinkedCount = 0
    private var relinkVerificationUnlinkedSourceIDs = Set<String>()
    private var importRevision = 0
    private var isRestoringLibrary = false
    private var sourceScopeGenerations: [String: UUID] = [:]
    private struct WatchedRelocation: Sendable {
        let location: VideoLocationRecord
        let generation: UUID
        let identity: IndexedFileIdentity
    }
    private var watchedRelocations: [String: WatchedRelocation] = [:]
    private var relocationEvents: [String: IndexedRelocationHints] = [:]
    private var watcherGenerations: [String: UUID] = [:]
    private var relocationConflictPaths: Set<String> = []
    private var relocationConflictVideoIDs: Set<String> = []

    private let relocationReadBudget = RecoveryReadBudget()
    private var relocationCaptureTask: Task<Void, Never>?
    private var maintenanceReplay = RecoveryMaintenanceReplay()
    private var recoveredMediaExclusions = RecoveryMediaExclusions()
    private var clearsThumbnailCacheAfterRecovery = false
    private var maintenanceGeneration: UUID?
    private var maintenanceTask: Task<Void, Never>?
    private var maintenanceDebounceTask: Task<Void, Never>?
    private var volumeAvailabilityTask: Task<Void, Never>?
    private var mediaTask: Task<Void, Never>?
    private var mediaFactsRefreshTask: Task<Void, Never>?
    private var mediaFactsRefreshRevision = 0
    private var artifactCleanupTask: Task<Void, Never>?
    var mediaPriorityVideoIDs: (() -> [String])?
    private var pendingMediaVideos: [String: VideoRecord] = [:]
    /// Videos read again although they were already processed, because a format extension may now read them.
    private var mediaRetryVideoIDs = Set<String>()
    private var unreadMediaRetries = UnreadMediaRetryQueue()
    private var deferredMediaVideos = DeferredMediaVideos()
    private var cloudPlaceholderURLs: [String: URL] = [:]
    private var queryTask: Task<Void, Never>?
    private var collectionTask: Task<Void, Never>?
    private var tagMutationTask: Task<Void, Never>?
    private var pendingTagMutationCount = 0
    private var pendingCollectionMutationCount = 0
    private var tagStateRevision = 0
    private var tags: [TagRecord] = []
    private var collections: [CollectionRecord] = []
    private var currentFilter: LibraryFilter = .all
    private var currentSearch = ""
    private var currentRule = LibraryQueryRule.standard
    private var currentQueryGeneration = 0

    /// The videos for the current query, and the generation of the query they were fetched under.
    var onVideosChanged: (([VideoRecord], Int) -> Void)?
    var onSidebarFilterCountsChanged: ((SidebarFilterCounts) -> Void)?
    var onFilterChangedBySystem: ((LibraryFilter) -> Void)?
    var onVideoChanged: ((VideoRecord) -> Void)?
    var onImportStateChanged: ((LibraryImportState) -> Void)?
    var onScanStateChanged: ((LibraryScanState) -> Void)?
    var onTagsChanged: (([TagRecord]) -> Void)?
    var onCollectionsChanged: (([CollectionRecord]) -> Void)?
    var onTagAssignmentsChanged: (() -> Void)?
    var onError: ((String) -> Void)?
    /// Last startup-restore step reached; logged when restore fails so the failing statement can be identified.
    private var restorePhase = "idle" {
        didSet { onRestorePhaseChanged?(restorePhase) }
    }
    var onRestorePhaseChanged: ((String) -> Void)?
    var onOperationError: ((String) -> Void)?
    var onOperationStatusChanged: ((LibraryOperationStatus?) -> Void)?
    var onRelinkingVideosChanged: ((Set<String>) -> Void)?
    var onVideoRemovalUndoDiscarded: (() -> Void)?
    private let undoManager = UndoManager()
    private var lastUndoMutation: LastUndoMutation? {
        didSet { onUndoHistoryChanged?() }
    }
    var onUndoHistoryChanged: (() -> Void)?

    var canUndoLastMutation: Bool {
        pendingTagMutationCount == 0 && pendingCollectionMutationCount == 0 && undoManager.canUndo
    }

    var onVideoRemovalRestored: (([String]) -> Void)?
    /// Duplicates are looked for only when asked; until then the sidebar has no entry for them.
    private var looksForDuplicates = false
    var onDuplicatesFound: ((DuplicateVideoSummary) -> Void)?
    /// Called with the number of groups merged, each now one video.
    var onDuplicatesMerged: ((Int) -> Void)?

    init(
        database: DatabaseStore,
        picker: LibraryPicker = LibraryPicker(),
        discovery: any VideoFileDiscovering = VideoFileDiscovery(),
        resolveFolderImportMethod: @escaping @MainActor () async -> FolderImportMethod? = {
            .direct
        },
        mediaService: MediaProcessingService? = try? MediaProcessingService()
    ) {
        self.database = database
        self.picker = picker
        self.discovery = discovery
        self.resolveFolderImportMethod = resolveFolderImportMethod
        self.mediaService = mediaService
    }

    private func publishRecoveryStatus() {
        recoveryStatus.canStart = recoveryTask == nil && importTask == nil && scanTask == nil && relinkTask == nil
        onRecoveryChanged?(recoveryStatus)
    }

    func dismissRecoveryResult() {
        guard recoveryTask == nil else { return }
        recoveryStatus.message = nil
        publishRecoveryStatus()
    }

    func stopAccessRecovery() { recoveryTask?.cancel() }

    func recoverVideoAccess() {
        guard !isRestoringLibrary, recoveryTask == nil, importTask == nil, relinkTask == nil, scanTask == nil,
              pendingTagMutationCount == 0, !recoveryCandidates.isEmpty else { return }
        let candidates = recoveryCandidates
        recoveredMediaExclusions.beginRecovery(candidates.map(\.id))
        discardVideoRemovalUndo()
        recoveryStatus = RecoveryStatus(candidateCount: candidates.count, running: true, total: candidates.count)
        publishRecoveryStatus()
        recoveryTask = Task { [weak self] in
            guard let self else { return }
            let maintenance = maintenanceTask
            relocationCaptureTask?.cancel()
            relocationCaptureTask = nil
            for key in Array(relocationEvents.keys) {
                relocationEvents[key]?.holdForRecovery(at: ContinuousClock().now)
            }
            if maintenanceDebounceTask != nil || maintenanceGeneration != nil {
                _ = maintenanceReplay.shouldSchedule(recovering: true)
            }
            maintenanceDebounceTask?.cancel()
            maintenanceDebounceTask = nil
            maintenance?.cancel()
            await maintenance?.value
            // Access-only recovery owns no media work. Existing unrelated queued
            // processing continues, without enqueueing recovered originals.
            var succeeded = 0
            var checked = 0
            var failures = 0
            var deferred = 0
            var needsReview = 0
            var stopped = false
            var localSources: [URL: SourceAuthorizationRecord] = [:]
            var localResources: [URL: SecurityScopedResource] = [:]
            do {
                try Task.checkCancellation()
                try await database.protectRecoveryLocations(videoIDs: candidates.map(\.id))
                try await refreshResolvedVideoURLs()
                let locations = try await database.fetchVideoLocations(includeUnavailable: true)
                for video in candidates {
                    try Task.checkCancellation()
                    var restored = false
                    var requiresReview = false
                    var deferredRead = false
                    let paths = Set(locations.filter { $0.videoID == video.id }.compactMap(\.lastKnownPath))
                        .filter { $0.hasPrefix("/") }
                    for path in paths.sorted() {
                        try Task.checkCancellation()
                        let file = URL(fileURLWithPath: path).standardizedFileURL
                        guard !Self.isURLInTrash(file), !Self.isOnUnmountedExternalVolume(file) else { continue }
                            do {
                            let source: SourceAuthorizationRecord
                            let root: URL
                            let cachedRoot = localSources.keys.filter {
                                RecoveryScope.recordedRelativePath(file: file, inside: $0, checkResolvedPaths: false) != nil
                            }.max { $0.pathComponents.count < $1.pathComponents.count }
                            if let cachedRoot, let cached = localSources[cachedRoot] {
                                root = cachedRoot
                                source = cached
                            } else {
                                let current = sourceURLs.filter { id, folder in
                                    resources[id] != nil && RecoveryScope.recordedRelativePath(file: file, inside: folder, checkResolvedPaths: false, allowExactFileScope: true) != nil
                                }.max { $0.value.pathComponents.count < $1.value.pathComponents.count }
                                if let current {
                                    root = current.value.standardizedFileURL
                                } else {
                                    guard let selected = picker.authorizeRecoveryDirectory(for: file) else {
                                        throw CancellationError()
                                    }
                                    root = selected
                                    guard let resource = SecurityScopedResource(url: root) else {
                                        throw CocoaError(.fileReadNoPermission)
                                    }
                                    localResources[root] = resource
                                }
                                let bookmark = try makeBookmark(for: root)
                                let priorDirectoryID = locations.first { location in
                                    guard !location.relativePath.isEmpty, let previousPath = location.lastKnownPath else { return false }
                                    let components = location.relativePath.split(separator: "/")
                                    guard !components.contains("..") else { return false }
                                    let previousRoot = components.reduce(URL(fileURLWithPath: previousPath)) { url, _ in url.deletingLastPathComponent() }
                                    return previousRoot.standardizedFileURL == root
                                }?.sourceID
                                let id = current?.key ?? knownSourceURLs.first { $0.value.standardizedFileURL == root }?.key
                                    ?? priorDirectoryID ?? UUID().uuidString
                                source = SourceAuthorizationRecord(id: id, libraryID: LibraryRecord.primaryID,
                                    displayName: root.lastPathComponent, rootBookmarkData: bookmark,
                                    createdAt: Date(), scansDescendants: sourceScansDescendants[id] ?? false)
                                localSources[root] = source
                            }
                            guard let relativePath = RecoveryScope.recordedRelativePath(file: file, inside: root, checkResolvedPaths: false, allowExactFileScope: true) else {
                                throw RelinkFlowError.invalidVideo
                            }
                            let scopes = [localResources[root], resources[source.id]].compactMap { $0 }
                            guard try await verifyOriginalRecoveryPath(file: file, recordedPath: path,
                                root: root, retaining: scopes, allowExactFileScope: relativePath.isEmpty) else { requiresReview = true; continue }
                            try Task.checkCancellation()
                            guard try await database.restoreOriginalPathAccess(videoID: video.id,
                                recordedPath: path, relativePath: relativePath,
                                toSourceID: source.id, authorizedFilePath: relativePath.isEmpty ? root.path : nil,
                                authorization: source) else { requiresReview = true; continue }
                            excludeRecoveredMedia(id: video.id)
                            // Count the committed result before any cancellable refresh.
                            succeeded += 1
                            restored = true
                            let captureKey = source.id + "|" + path
                            relocationConflictPaths.remove(captureKey)
                            watchedRelocations.removeValue(forKey: captureKey)
                            sourceBookmarks[source.id] = source.rootBookmarkData
                            sourceDisplayNames[source.id] = source.displayName
                            sourceScansDescendants[source.id] = source.scansDescendants
                            sourceScanPolicyExplicit[source.id] = true
                            try connect(sourceID: source.id, url: root)
                            break
                        } catch is CancellationError { throw CancellationError() }
                        catch is RecoveryReadDeferral { deferredRead = true; continue }
                        catch {
                            if restored { break }
                            // Keep the recorded location; a permission or metadata error
                            // does not prove the original was moved or deleted.
                        }
                    }
                    checked += 1
                    if !restored {
                        if deferredRead { deferred += 1 } else { failures += 1 }
                        if requiresReview { needsReview += 1 }
                    }
                    recoveryStatus.completed = checked
                    recoveryStatus.deferred = deferred
                    publishRecoveryStatus()
                }
            } catch is CancellationError { stopped = true }
            catch { failures += 1 }
            // Task cancellation must not suppress the final state refresh.
            let finalSucceeded = succeeded
            let finalChecked = checked
            let finalStopped = stopped
            let finalFailures = failures
            let finalDeferred = deferred
            recoveryStatus.running = false
            recoveryStatus.message = String(localized: "recovery.result", defaultValue: "Restored \(finalSucceeded); not restored \(max(0, finalChecked - finalSucceeded - finalDeferred)); unchecked \(max(0, candidates.count - finalChecked)).")
            if finalStopped {
                recoveryStatus.message = String(localized: "recovery.stopped", defaultValue: "Recovery stopped.") + " " + (recoveryStatus.message ?? "")
            }
            if deferred > 0 {
                recoveryStatus.message = (recoveryStatus.message ?? "") + " " +
                    String(localized: "recovery.deferred.result", defaultValue: "\(deferred) videos could not be checked because their file locations did not respond. You can retry later.")
            }
            if needsReview > 0 {
                recoveryStatus.message = (recoveryStatus.message ?? "") + " " + String(localized: "recovery.reviewCount", defaultValue: "\(needsReview) videos require individual relinking to confirm their original files.")
            } else if finalFailures > 0 {
                recoveryStatus.message = (recoveryStatus.message ?? "") + " " + String(localized: "recovery.remaining", defaultValue: "Remaining videos can be relinked individually or retried.")
            }
            publishRecoveryStatus()
            _ = localResources
            Task { [weak self] in
                guard let self else { return }
                try? await refreshResolvedVideoURLs()
                recoveredMediaExclusions.finishRecovery()
                recoveryTask = nil
                drainReadyDeferredMedia()
                retryUnreadMedia(fileExtensions: unreadMediaRetries.takePending())
                for key in Array(relocationEvents.keys) {
                    relocationEvents[key]?.resumeAfterRecovery(at: ContinuousClock().now)
                }
                if maintenanceReplay.takePending() { scheduleMaintenance() }
                if clearsThumbnailCacheAfterRecovery {
                    clearsThumbnailCacheAfterRecovery = false
                    await clearThumbnailCache()
                }
                publishRecoveryStatus()
                if let locations = try? await database.fetchVideoLocations() {
                    scheduleIndexedRelocationCapture(locations: locations, resolved: resolvedVideoURLs, cloud: Set(cloudPlaceholderURLs.keys))
                }
                try? await refreshVisibleVideosNow()
                // Recovery associates existing locations; it does not enqueue content reads.
            }
        }
    }

    func restoreLibrary() {
        isRestoringLibrary = true
        restorePhase = "start"
        Task { [self] in
            defer {
                isRestoringLibrary = false
                restorePhase = "done"
                scheduleMaintenance()
                retryUnreadMedia(fileExtensions: unreadMediaRetries.takePending())
            }
            do {
                let previousCleanupTask = artifactCleanupTask
                let cleanupTask = Task { [weak self] in
                    _ = await previousCleanupTask?.value
                    guard let self else { return }
                    do {
                        let redundantSourceIDs = try await database.removeRedundantSourcesWithoutAccess()
                        for sourceID in redundantSourceIDs { disconnectSource(sourceID) }
                        if redundantSourceIDs.isEmpty == false {
                            AppLogger.library.info(
                                "Removed sources without access data covered by other sources: \(redundantSourceIDs.count, privacy: .public)"
                            )
                        }
                        let removedSourceIDs = try await database.removeUnreferencedSourceAuthorizations()
                        for sourceID in removedSourceIDs { disconnectSource(sourceID) }
                    } catch {
                        AppLogger.library.error(
                            "Startup artifact cleanup failed with category: \(String(describing: type(of: error)), privacy: .public)"
                        )
                    }
                }
                artifactCleanupTask = cleanupTask
                restorePhase = "cleanup"
                await cleanupTask.value
                restorePhase = "sources"
                let sources = try await database.fetchSourceAuthorizations()
                for source in sources {
                    sourceBookmarks[source.id] = source.rootBookmarkData
                    sourceDisplayNames[source.id] = source.displayName
                    sourceScansDescendants[source.id] = source.scansDescendants
                    sourceScanPolicyExplicit[source.id] = source.scanPolicyExplicit
                    // Without access data the folder cannot be opened; its videos stay listed for recovery.
                    guard source.rootBookmarkData.isEmpty == false else { continue }
                    do {
                        var isStale = false
                        let url = try URL(
                            resolvingBookmarkData: source.rootBookmarkData,
                            options: [.withSecurityScope, .withoutUI, .withoutMounting],
                            relativeTo: nil,
                            bookmarkDataIsStale: &isStale
                        )
                        knownSourceURLs[source.id] = url
                        try connect(sourceID: source.id, url: url)
                        let isDirectory = Self.isDirectoryURL(url)
                        let scansDescendants = source.scansDescendants || (!source.scanPolicyExplicit && isDirectory)
                        sourceScansDescendants[source.id] = scansDescendants
                        if isStale || scansDescendants != source.scansDescendants {
                            let refreshedBookmark = isStale
                                ? try makeBookmark(for: url)
                                : source.rootBookmarkData
                            sourceBookmarks[source.id] = refreshedBookmark
                            sourceDisplayNames[source.id] = url.lastPathComponent
                            try await database.saveSourceAuthorization(SourceAuthorizationRecord(
                                id: source.id,
                                libraryID: source.libraryID,
                                displayName: url.lastPathComponent,
                                rootBookmarkData: refreshedBookmark,
                                createdAt: source.createdAt,
                                scansDescendants: scansDescendants
                            ))
                            sourceScanPolicyExplicit[source.id] = true
                        }
                    } catch {
                        AppLogger.library.error("Source restore failed with category: \(String(describing: type(of: error)), privacy: .public)")
                    }
                }
                restorePhase = "tags"
                try await refreshTags(libraryID: LibraryRecord.primaryID)
                // Checking every file takes seconds in a large library, longer on an external drive.
                // Show the library as it was last seen first; the check then corrects it.
                restorePhase = "presumed-videos"
                try await presumeVideoAccessFromSources()
                try await publishVisibleVideosNow()
                try? await refreshSidebarFilterCounts()
                restorePhase = "locations"
                do {
                    try await refreshResolvedVideoURLs()
                } catch {
                    // Unchecked addresses must not outlive a check that didn't finish.
                    resolvedVideoURLs = [:]
                    throw error
                }
                restorePhase = "visible-videos"
                try await publishVisibleVideosNow()

                // These independent reads can fail after the video index is already usable.
                var didFailSupplementalRead = false
                if await restoreSupplementalData("sidebar-counts", operation: refreshSidebarFilterCounts) == false {
                    didFailSupplementalRead = true
                }
                if await restoreSupplementalData("smart-collections", operation: {
                    try await refreshCollections(libraryID: LibraryRecord.primaryID)
                }) == false { didFailSupplementalRead = true }
                if await restoreSupplementalData("recovery-candidates", operation: refreshRecoveryCandidates) == false {
                    didFailSupplementalRead = true
                }
                restorePhase = "thumbnail-cache"
                await sweepThumbnailCache()
                if await restoreSupplementalData("media-queue", operation: {
                    let existingVideos = try await database.fetchVideos(libraryID: LibraryRecord.primaryID)
                    let unprocessed = await mediaService?.videosNeedingProcessing(existingVideos) ?? existingVideos
                    startMediaProcessing(videos: unprocessed)
                }) == false { didFailSupplementalRead = true }
                if didFailSupplementalRead {
                    onOperationError?(String(localized: .errorLibrarySupplementalRead))
                }
                if sourceURLs.isEmpty == false { scheduleMaintenance() }
            } catch {
                await trimThumbnailCache()
                let sqliteCode = await database.lastSQLiteResultCode()
                AppLogger.library.error(
                    "Library restore failed: phase=\(self.restorePhase, privacy: .public), error=\(String(describing: type(of: error)), privacy: .public), code=\((error as NSError).code, privacy: .public), sqlite=\(sqliteCode, privacy: .public)"
                )
                onError?(String(localized: .importVideoIndexRead))
            }
        }
    }

    func importVideos() {
        guard recoveryTask == nil else { return }
        guard let urls = picker.chooseImportItems() else { return }
        Task { [weak self] in
            await self?.importItems(urls, entryPoint: .picker)
        }
    }

    func importDroppedItems(_ urls: [URL]) {
        guard recoveryTask == nil else { return }
        Task { [weak self] in
            await self?.importItems(urls, entryPoint: .drop)
        }
    }

    func scanForNewVideos() {
        guard recoveryTask == nil, importTask == nil else { return }
        beginScanForNewVideos(resetImportedHistory: true)
    }

    func clearScanResults() {
        guard recoveryTask == nil, importTask == nil else { return }
        scanTask?.cancel()
        scanTask = nil
        scanRevision += 1
        scanResults = nil
        scanSessionAddedVideoIDs = []
        scanSessionExistingVideoIDs = []
        onScanStateChanged?(.idle)
    }

    func chooseAdditionalScanFolders() {
        guard recoveryTask == nil, importTask == nil,
              let urls = picker.chooseScanFolders() else { return }
        let roots = VideoFileDiscovery.importPlan(for: urls).roots.filter {
            $0.kind == .directory
        }
        guard roots.isEmpty == false else { return }
        scanTask?.cancel()
        scanRevision += 1
        let revision = scanRevision
        onScanStateChanged?(.scanning(
            title: String(
                localized: "scan.progress.addingFolders",
                defaultValue: "Adding folders to scan"
            ),
            detail: String(
                localized: "scan.progress.preparingFolders",
                defaultValue: "Preparing the selected folders…"
            )
        ))
        scanTask = Task { [weak self] in
            guard let self else { return }
            defer {
                if scanRevision == revision { scanTask = nil }
            }
            var addedFolderCount = 0
            for (index, root) in roots.enumerated() {
                var preparedSource: PendingImportSource?
                do {
                    try Task.checkCancellation()
                    let source = try prepareImportSource(for: root, requestIndex: index)
                    preparedSource = source
                    try await database.saveSourceAuthorization(SourceAuthorizationRecord(
                        id: source.id,
                        libraryID: LibraryRecord.primaryID,
                        displayName: source.url.lastPathComponent,
                        rootBookmarkData: source.bookmark,
                        createdAt: Date(),
                        scansDescendants: true
                    ))
                    sourceDisplayNames[source.id] = source.url.lastPathComponent
                    sourceScansDescendants[source.id] = true
                    sourceScanPolicyExplicit[source.id] = true
                    addedFolderCount += 1
                } catch is CancellationError {
                    if let preparedSource, preparedSource.isNew {
                        disconnectSource(preparedSource.id)
                    }
                    return
                } catch {
                    if let preparedSource, preparedSource.isNew {
                        disconnectSource(preparedSource.id)
                    }
                    AppLogger.library.error(
                        "Scan folder setup failed with category: \(String(describing: type(of: error)), privacy: .public)"
                    )
                }
            }
            guard scanRevision == revision, importTask == nil else { return }
            guard addedFolderCount > 0 else {
                if let scanResults {
                    let restoredResults = LibraryScanResults(
                        candidates: scanResults.candidates,
                        checkedFolderCount: scanResults.checkedFolderCount,
                        uncheckedFolderCount: scanResults.uncheckedFolderCount,
                        failedFolderCount: scanResults.failedFolderCount,
                        notice: LibraryScanNotice(
                            title: String(
                                localized: "scan.folderSetup.failed.title",
                                defaultValue: "Could Not Add Selected Folders"
                            ),
                            detail: String(
                                localized: "scan.folderSetup.failed.detail",
                                defaultValue: "The previous scan results are unchanged."
                            )
                        )
                    )
                    self.scanResults = restoredResults
                    onScanStateChanged?(.results(restoredResults))
                } else {
                    onScanStateChanged?(.failed(message: String(
                        localized: "scan.error.noFolderAccess",
                        defaultValue: "The selected folders could not be checked."
                    )))
                }
                return
            }
            scanTask = nil
            beginScanForNewVideos(resetImportedHistory: false)
        }
    }

    func importScannedVideos(ids: [String]) {
        guard recoveryTask == nil, importTask == nil,
              let scanResults else { return }
        let requestedIDs = Set(ids)
        let candidates = scanResults.candidates.filter { requestedIDs.contains($0.id) }
        guard candidates.isEmpty == false else { return }
        let expectedRevision = scanRevision
        Task { [weak self] in
            guard let self,
                  let method = await resolveFolderImportMethod(),
                  scanRevision == expectedRevision else { return }
            runScannedVideoImport(candidates: candidates, method: method)
        }
    }

    private func beginScanForNewVideos(resetImportedHistory: Bool) {
        scanTask?.cancel()
        scanRevision += 1
        let revision = scanRevision
        scanResults = nil
        if resetImportedHistory {
            scanSessionAddedVideoIDs = []
            scanSessionExistingVideoIDs = []
        }
        discardVideoRemovalUndo()
        onScanStateChanged?(.scanning(
            title: String(localized: "scan.progress.title", defaultValue: "Scanning for New Videos"),
            detail: String(
                localized: "scan.progress.detail",
                defaultValue: "Checking folders that contain imported videos…"
            )
        ))
        let discovery = self.discovery
        let database = self.database
        scanTask = Task(priority: .utility) { [weak self] in
            guard let self else { return }
            defer {
                if scanRevision == revision { scanTask = nil }
            }
            do {
                await refreshSourceURLsFromBookmarks()
                try await refreshResolvedVideoURLs()
                try Task.checkCancellation()
                let accessibleDirectorySources = sourceURLs.filter {
                    sourceScansDescendants[$0.key] == true
                        && Self.isDirectoryURL($0.value)
                        && FileManager.default.fileExists(atPath: $0.value.path)
                }
                let directorySources = Self.collapsedDirectorySources(
                    accessibleDirectorySources
                )
                let configuredDirectoryCount = sourceScansDescendants.values.filter { $0 }.count
                let uncheckedFolderCount = Self.uncoveredFileParentCount(
                    sourceURLs: knownSourceURLs,
                    scansDescendants: sourceScansDescendants
                )
                var failedFolderCount = max(
                    0,
                    configuredDirectoryCount - accessibleDirectorySources.count
                )
                var checkedFolderCount = 0
                var candidatesByID: [String: ScannedVideoCandidate] = [:]

                for (sourceID, sourceURL) in directorySources {
                    try Task.checkCancellation()
                    do {
                        let discoveryTask = Task.detached(priority: .utility) {
                            try discovery.discoverVideoResult(at: sourceURL)
                        }
                        let result = try await withTaskCancellationHandler {
                            try await discoveryTask.value
                        } onCancel: {
                            discoveryTask.cancel()
                        }
                        let unimported = try await database.unimportedVideos(
                            sourceID: sourceID,
                            discoveredVideos: result.videos
                        )
                        checkedFolderCount += 1
                        if result.failedCount > 0 { failedFolderCount += 1 }
                        for video in unimported {
                            guard let fileURL = Self.fileURL(
                                sourceURL: sourceURL,
                                relativePath: video.relativePath
                            ) else { continue }
                            let candidate = ScannedVideoCandidate(
                                sourceID: sourceID,
                                sourceName: sourceDisplayNames[sourceID]
                                    ?? sourceURL.lastPathComponent,
                                video: video,
                                fileURL: fileURL
                            )
                            if candidatesByID[candidate.id] == nil {
                                candidatesByID[candidate.id] = candidate
                            }
                        }
                    } catch is CancellationError {
                        throw CancellationError()
                    } catch {
                        failedFolderCount += 1
                        AppLogger.library.error(
                            "Scan folder discovery failed with category: \(String(describing: type(of: error)), privacy: .public)"
                        )
                    }
                }

                try Task.checkCancellation()
                guard scanRevision == revision else { return }
                if configuredDirectoryCount > 0,
                   checkedFolderCount == 0,
                   uncheckedFolderCount == 0 {
                    onScanStateChanged?(.failed(message: String(
                        localized: "scan.error.failed",
                        defaultValue: "The folders could not be scanned."
                    )))
                    return
                }
                let candidates = candidatesByID.values.sorted {
                    let filenameOrder = $0.video.filename.localizedStandardCompare($1.video.filename)
                    if filenameOrder != .orderedSame { return filenameOrder == .orderedAscending }
                    return $0.fileURL.path.localizedStandardCompare($1.fileURL.path) == .orderedAscending
                }
                let results = LibraryScanResults(
                    candidates: candidates,
                    checkedFolderCount: checkedFolderCount,
                    uncheckedFolderCount: uncheckedFolderCount,
                    failedFolderCount: failedFolderCount,
                    notice: nil
                )
                scanResults = results
                onScanStateChanged?(.results(results))
                AppLogger.library.notice(
                    "New video scan completed with \(candidates.count, privacy: .public) candidates"
                )
            } catch is CancellationError {
                return
            } catch {
                guard scanRevision == revision else { return }
                AppLogger.library.error(
                    "New video scan failed with category: \(String(describing: type(of: error)), privacy: .public)"
                )
                onScanStateChanged?(.failed(message: String(
                    localized: "scan.error.failed",
                    defaultValue: "The folders could not be scanned."
                )))
            }
        }
    }

    private func importItems(_ urls: [URL], entryPoint: LibraryImportEntryPoint) async {
        guard recoveryTask == nil else { return }
        let plan = VideoFileDiscovery.importPlan(for: urls)
        guard plan.roots.isEmpty == false else {
            discardVideoRemovalUndo()
            onImportStateChanged?(.failed(message: entryPoint.emptyMessage))
            return
        }
        let method: FolderImportMethod
        if plan.folderCount > 0 {
            guard let resolvedMethod = await resolveFolderImportMethod() else { return }
            method = resolvedMethod
        } else {
            method = .direct
        }
        endScanSessionForManualImport()
        let initialDetail: String
        if plan.collapsedInputCount > 0 {
            initialDetail = plan.collapsedInputCount == 1
                ? String(localized: .importProgressMergedOne(plan.roots.count))
                : String(
                    localized: .importProgressMergedMultiple(
                        plan.collapsedInputCount,
                        plan.roots.count
                    )
                )
        } else if plan.roots.count == 1, let root = plan.roots.first {
            initialDetail = root.kind == .directory
                ? String(localized: .importProgressScanningFolder)
                : String(localized: .importProgressCheckingVideo)
        } else {
            initialDetail = String(localized: .importProgressProcessing(plan.roots.count))
        }
        discardVideoRemovalUndo()
        runImport(LibraryImportRequest(
            roots: plan.roots,
            title: entryPoint.title(for: plan),
            completionTitle: entryPoint.completionTitle,
            initialDetail: initialDetail,
            inputCount: plan.roots.count,
            folderCount: plan.roots.filter { $0.kind == .directory }.count,
            method: method
        ))
    }

    private func endScanSessionForManualImport() {
        scanTask?.cancel()
        scanTask = nil
        scanRevision += 1
        scanResults = nil
        scanSessionAddedVideoIDs = []
        scanSessionExistingVideoIDs = []
        onScanStateChanged?(.idle)
    }

    private func runScannedVideoImport(
        candidates: [ScannedVideoCandidate],
        method: FolderImportMethod
    ) {
        guard let currentResults = scanResults else { return }
        scanTask?.cancel()
        scanRevision += 1
        let revision = scanRevision
        let previousMutationTask = tagMutationTask
        let previousCleanupTask = artifactCleanupTask
        discardVideoRemovalUndo()
        let title = String(
            localized: "scan.import.progress.title",
            defaultValue: "Importing Selected Videos"
        )
        let detail = String(
            localized: "scan.import.progress.detail",
            defaultValue: "Saving the selected videos to Tagivy…"
        )
        onScanStateChanged?(.importing(title: title, detail: detail, results: currentResults))
        onImportStateChanged?(.importing(title: title, detail: detail, progress: nil))
        let database = self.database
        let grouped = Dictionary(grouping: candidates, by: \.sourceID)
        importTask = Task { [weak self] in
            _ = await previousMutationTask?.value
            _ = await previousCleanupTask?.value
            guard let self else { return }
            discardVideoRemovalUndo()
            defer {
                if scanRevision == revision { importTask = nil }
            }
            var addedCount = 0
            var existingCount = 0
            var failedInputCount = 0
            var importedVideos: [VideoRecord] = []
            var addedVideoIDs: [String] = []
            var existingVideoIDs: [String] = []
            var completedCandidateIDs = Set<String>()
            var createdFolderTagIDs = Set<String>()

            for sourceID in grouped.keys.sorted() {
                guard let sourceCandidates = grouped[sourceID] else { continue }
                do {
                    try Task.checkCancellation()
                    let folderTagOptions: FolderTagImportOptions?
                    if case let .folderTags(includeSelectedRoot) = method {
                        folderTagOptions = FolderTagImportOptions(
                            selectedRootName: includeSelectedRoot
                                ? sourceDisplayNames[sourceID]
                                : nil
                        )
                    } else {
                        folderTagOptions = nil
                    }
                    let result = try await database.importVideos(
                        sourceID: sourceID,
                        discoveredVideos: sourceCandidates.map(\.video),
                        folderTagOptions: folderTagOptions
                    )
                    addedCount += result.addedCount
                    existingCount += result.existingCount
                    addedVideoIDs.append(contentsOf: result.addedVideoIDs)
                    existingVideoIDs.append(contentsOf: result.existingVideoIDs)
                    importedVideos.append(contentsOf: result.importedVideos)
                    createdFolderTagIDs.formUnion(result.createdFolderTagIDs)
                    completedCandidateIDs.formUnion(sourceCandidates.map(\.id))
                } catch is CancellationError {
                    await refreshAfterInterruptedImportInFreshTask()
                    guard scanRevision == revision else { return }
                    onImportStateChanged?(.cancelled)
                    return
                } catch {
                    failedInputCount += 1
                    AppLogger.library.error(
                        "Scanned video import failed with category: \(String(describing: type(of: error)), privacy: .public)"
                    )
                }
            }

            do {
                try await refreshTags(libraryID: LibraryRecord.primaryID)
                try await refreshResolvedVideoURLs()
                try await refreshVisibleVideosNow()
                onTagAssignmentsChanged?()
                tagStateRevision += 1
                invalidateUndoHistoryUnlessVideoRemoval()
                startMediaProcessing(videos: importedVideos, explicitIntent: true)
            } catch {
                AppLogger.database.error(
                    "Scanned video import refresh failed with category: \(String(describing: type(of: error)), privacy: .public)"
                )
            }
            guard scanRevision == revision else { return }
            let remaining = currentResults.candidates.filter {
                completedCandidateIDs.contains($0.id) == false
            }
            if completedCandidateIDs.isEmpty, failedInputCount > 0 {
                let failedNotice = LibraryScanNotice(
                    title: String(
                        localized: "scan.import.failed.title",
                        defaultValue: "Could Not Import Selected Videos"
                    ),
                    detail: String(
                        localized: "scan.import.failed.detail",
                        defaultValue: "The selected videos remain in the scan results."
                    )
                )
                let failedResults = LibraryScanResults(
                    candidates: currentResults.candidates,
                    checkedFolderCount: currentResults.checkedFolderCount,
                    uncheckedFolderCount: currentResults.uncheckedFolderCount,
                    failedFolderCount: currentResults.failedFolderCount,
                    notice: failedNotice
                )
                scanResults = failedResults
                onScanStateChanged?(.results(failedResults))
                onImportStateChanged?(.failed(message: failedNotice.detail))
                return
            }
            let uniqueAddedIDs = stableUniqueVideoIDs(addedVideoIDs)
            let addedIDSet = Set(uniqueAddedIDs)
            let uniqueExistingIDs = stableUniqueVideoIDs(existingVideoIDs).filter {
                addedIDSet.contains($0) == false
            }
            scanSessionAddedVideoIDs = stableUniqueVideoIDs(
                scanSessionAddedVideoIDs + uniqueAddedIDs
            )
            let sessionAddedIDSet = Set(scanSessionAddedVideoIDs)
            scanSessionExistingVideoIDs = stableUniqueVideoIDs(
                scanSessionExistingVideoIDs + uniqueExistingIDs
            ).filter {
                sessionAddedIDSet.contains($0) == false
            }
            let scanScopeIsComplete = currentResults.uncheckedFolderCount == 0
                && currentResults.failedFolderCount == 0
            if remaining.isEmpty, failedInputCount == 0, scanScopeIsComplete {
                let completion = LibraryScanCompletion(
                    addedVideoIDs: scanSessionAddedVideoIDs,
                    existingVideoIDs: scanSessionExistingVideoIDs
                )
                scanResults = nil
                scanSessionAddedVideoIDs = []
                scanSessionExistingVideoIDs = []
                onImportStateChanged?(.idle)
                onScanStateChanged?(.completed(completion))
                return
            }
            let completedCount = completedCandidateIDs.count
            let notice = LibraryScanNotice(
                title: existingCount == 0
                    ? addedCount == 1
                        ? String(
                            localized: "scan.import.completed.title.one",
                            defaultValue: "Imported 1 Video"
                        )
                        : String(
                            localized: "scan.import.completed.title.many",
                            defaultValue: "Imported \(addedCount) Videos"
                        )
                    : completedCount == 1
                        ? String(
                            localized: "scan.import.completed.processed.one",
                            defaultValue: "Processed 1 Video"
                        )
                        : String(
                            localized: "scan.import.completed.processed.many",
                            defaultValue: "Processed \(completedCount) Videos"
                        ),
                detail: remaining.isEmpty
                    ? String(
                        localized: "scan.import.completed.scopeIncomplete",
                        defaultValue: "All discovered videos were processed."
                    )
                    : remaining.count == 1
                        ? String(
                            localized: "scan.import.completed.remaining.one",
                            defaultValue: "1 video remains to be imported."
                        )
                        : String(
                            localized: "scan.import.completed.remaining.many",
                            defaultValue: "\(remaining.count) videos remain to be imported."
                        )
            )
            let updatedResults = LibraryScanResults(
                candidates: remaining,
                checkedFolderCount: currentResults.checkedFolderCount,
                uncheckedFolderCount: currentResults.uncheckedFolderCount,
                failedFolderCount: currentResults.failedFolderCount,
                notice: notice
            )
            scanResults = updatedResults
            onScanStateChanged?(.results(updatedResults))
            onImportStateChanged?(.completed(LibraryImportSummary(
                title: notice.title,
                addedCount: addedCount,
                existingCount: existingCount,
                failedVideoCount: 0,
                failedInputCount: failedInputCount,
                addedVideoIDs: uniqueAddedIDs,
                existingVideoIDs: uniqueExistingIDs,
                checkedInputCount: candidates.count,
                checkedFolderCount: grouped.count,
                createdFolderTagCount: createdFolderTagIDs.count
            )))
        }
    }

    private func runImport(_ request: LibraryImportRequest) {
        var preparationFailedCount = 0
        var sources: [PendingImportSource] = []
        for (index, root) in request.roots.enumerated() {
            do {
                sources.append(try prepareImportSource(for: root, requestIndex: index))
            } catch {
                preparationFailedCount += 1
            }
        }
        guard let initialSource = sources.first else {
            onImportStateChanged?(.failed(message: String(localized: .importPermission)))
            return
        }
        importTask?.cancel()
        importRevision += 1
        let revision = importRevision
        let previousMutationTask = tagMutationTask
        let previousCleanupTask = artifactCleanupTask
        onImportStateChanged?(.importing(title: request.title, detail: request.initialDetail, progress: nil))
        let discovery = self.discovery
        let database = self.database
        importTask = Task { [weak self] in
            _ = await previousMutationTask?.value
            _ = await previousCleanupTask?.value
            guard let self else { return }
            discardVideoRemovalUndo()
            var persistedSourceIDs = Set<String>()
            defer {
                if importRevision == revision { importTask = nil }
            }
            do {
                if try await database.fetchPrimaryLibrary() == nil {
                    try await database.saveLibrary(LibraryRecord(
                        id: LibraryRecord.primaryID,
                        name: AppConfiguration.internalName,
                        rootBookmarkData: initialSource.bookmark,
                        createdAt: Date(),
                        lastScanAt: nil
                    ))
                }
                var addedCount = 0
                var existingCount = 0
                var failedVideoCount = 0
                var failedInputCount = preparationFailedCount
                var importedVideos: [VideoRecord] = []
                var addedVideoIDs: [String] = []
                var existingVideoIDs: [String] = []
                var createdFolderTagIDs = Set<String>()
                for (sourceIndex, source) in sources.enumerated() {
                    try Task.checkCancellation()
                    let sourceProgress = Double(sourceIndex) / Double(sources.count)
                    onImportStateChanged?(.importing(
                        title: request.title,
                        detail: request.inputCount == 1
                            ? (
                                source.kind == .directory
                                    ? String(localized: .importProgressScanningFolder)
                                    : String(localized: .importProgressCheckingVideo)
                            )
                            : String(
                                localized: .importProgressScanningPosition(
                                    source.requestIndex + 1,
                                    request.inputCount
                                )
                            ),
                        progress: sources.count == 1 ? nil : sourceProgress
                    ))
                    do {
                        try connect(sourceID: source.id, url: source.url)
                        sourceBookmarks[source.id] = source.bookmark
                        let sourceURL = source.url
                        let discoveryTask = Task.detached(priority: .utility) {
                            try discovery.discoverVideoResult(at: sourceURL)
                        }
                        let discoveryResult = try await withTaskCancellationHandler {
                            try await discoveryTask.value
                        } onCancel: {
                            discoveryTask.cancel()
                        }
                        try Task.checkCancellation()
                        onImportStateChanged?(.importing(
                            title: request.title,
                            detail: request.inputCount == 1
                                ? String(localized: .importProgressSaving)
                                : String(
                                    localized: .importProgressSavingPosition(
                                        source.requestIndex + 1,
                                        request.inputCount
                                    )
                                ),
                            progress: (Double(sourceIndex) + 0.5) / Double(sources.count)
                        ))
                        try await database.saveSourceAuthorization(SourceAuthorizationRecord(
                            id: source.id,
                            libraryID: LibraryRecord.primaryID,
                            displayName: source.url.lastPathComponent,
                            rootBookmarkData: source.bookmark,
                            createdAt: Date(),
                            scansDescendants: source.kind == .directory
                        ))
                        sourceScansDescendants[source.id] = source.kind == .directory
                        sourceDisplayNames[source.id] = source.url.lastPathComponent
                        persistedSourceIDs.insert(source.id)
                        let folderTagOptions: FolderTagImportOptions?
                        if source.kind == .directory,
                           case let .folderTags(includeSelectedRoot) = request.method {
                            folderTagOptions = FolderTagImportOptions(
                                selectedRootName: includeSelectedRoot
                                    ? source.url.lastPathComponent
                                    : nil
                            )
                        } else {
                            folderTagOptions = nil
                        }
                        let result = try await database.importVideos(
                            sourceID: source.id,
                            discoveredVideos: discoveryResult.videos,
                            discoveryFailedCount: discoveryResult.failedCount,
                            folderTagOptions: folderTagOptions
                        )
                        addedCount += result.addedCount
                        existingCount += result.existingCount
                        failedVideoCount += result.failedCount
                        addedVideoIDs.append(contentsOf: result.addedVideoIDs)
                        existingVideoIDs.append(contentsOf: result.existingVideoIDs)
                        importedVideos.append(contentsOf: result.importedVideos)
                        createdFolderTagIDs.formUnion(result.createdFolderTagIDs)
                    } catch is CancellationError {
                        throw CancellationError()
                    } catch {
                        failedInputCount += 1
                        if source.isNew, persistedSourceIDs.contains(source.id) == false {
                            disconnectSource(source.id)
                        }
                        AppLogger.library.error(
                            "Import item failed with category: \(String(describing: type(of: error)), privacy: .public)"
                        )
                    }
                }
                onImportStateChanged?(.importing(
                    title: request.title,
                    detail: String(localized: .importProgressUpdating),
                    progress: 0.98
                ))
                try await refreshTags(libraryID: LibraryRecord.primaryID)
                try await refreshResolvedVideoURLs()
                try await refreshVisibleVideosNow()
                onTagAssignmentsChanged?()
                tagStateRevision += 1
                invalidateUndoHistoryUnlessVideoRemoval()
                startMediaProcessing(videos: importedVideos, explicitIntent: true)
                guard importRevision == revision else { return }
                let uniqueAddedVideoIDs = stableUniqueVideoIDs(addedVideoIDs)
                let addedVideoIDSet = Set(uniqueAddedVideoIDs)
                let uniqueExistingVideoIDs = stableUniqueVideoIDs(existingVideoIDs)
                    .filter { addedVideoIDSet.contains($0) == false }
                onImportStateChanged?(.completed(LibraryImportSummary(
                    title: request.completionTitle,
                    addedCount: addedCount,
                    existingCount: existingCount,
                    failedVideoCount: failedVideoCount,
                    failedInputCount: failedInputCount,
                    addedVideoIDs: uniqueAddedVideoIDs,
                    existingVideoIDs: uniqueExistingVideoIDs,
                    checkedInputCount: request.inputCount,
                    checkedFolderCount: request.folderCount,
                    createdFolderTagCount: createdFolderTagIDs.count
                )))
                AppLogger.library.notice("Manual import completed with \(addedCount, privacy: .public) new videos")
            } catch is CancellationError {
                disconnectUnpersistedNewSources(sources, persistedSourceIDs: persistedSourceIDs)
                await refreshAfterInterruptedImportInFreshTask()
                guard importRevision == revision else { return }
                onImportStateChanged?(.cancelled)
            } catch {
                disconnectUnpersistedNewSources(sources, persistedSourceIDs: persistedSourceIDs)
                AppLogger.library.error("Manual import failed with category: \(String(describing: type(of: error)), privacy: .public)")
                await refreshAfterInterruptedImportInFreshTask()
                guard importRevision == revision else { return }
                onImportStateChanged?(.failed(message: String(localized: .importFailedDetail)))
            }
        }
    }

    private func stableUniqueVideoIDs(_ videoIDs: [String]) -> [String] {
        var seen = Set<String>()
        return videoIDs.filter { seen.insert($0).inserted }
    }

    private func disconnectUnpersistedNewSources(
        _ sources: [PendingImportSource],
        persistedSourceIDs: Set<String>
    ) {
        for source in sources where source.isNew && persistedSourceIDs.contains(source.id) == false {
            disconnectSource(source.id)
        }
    }

    func cancelImport() {
        importTask?.cancel()
    }

    private func refreshAfterInterruptedImportInFreshTask() async {
        let refreshTask = Task { @MainActor [weak self] in
            await self?.refreshAfterInterruptedImport()
        }
        await refreshTask.value
    }

    private func refreshAfterInterruptedImport() async {
        do {
            try await refreshTags(libraryID: LibraryRecord.primaryID)
            try await refreshResolvedVideoURLs()
            try await refreshVisibleVideosNow()
            onTagAssignmentsChanged?()
            tagStateRevision += 1
            invalidateUndoHistoryUnlessVideoRemoval()
            let videos = try await database.fetchVideos(libraryID: LibraryRecord.primaryID)
            startMediaProcessing(videos: videos)
        } catch {
            AppLogger.library.error(
                "Interrupted import refresh failed with category: \(String(describing: type(of: error)), privacy: .public)"
            )
        }
    }

    func applyQuery(_ query: LibraryQueryRequest, debounceSearch: Bool = false, generation: Int) {
        currentQueryGeneration = generation
        if currentFilter != query.baseFilter && recoveryTask == nil { recoveryStatus.message = nil }
        currentFilter = query.baseFilter
        publishRecoveryStatus()
        currentSearch = query.temporaryFilenameSearch
        currentRule = query.rule.normalized()
        refreshVisibleVideos(
            debounceNanoseconds: debounceSearch ? 150_000_000 : 0
        )
    }

    func createSmartCollection(
        name: String,
        rule: LibraryQueryRule,
        completion: @escaping (CollectionRecord?) -> Void
    ) {
        let now = Date()
        let nextOrder = (collections.map(\.sortOrder).max() ?? -1) + 1
        let record = CollectionRecord(
            id: UUID().uuidString,
            libraryID: LibraryRecord.primaryID,
            name: name,
            rule: rule.normalized(),
            sortOrder: nextOrder,
            createdAt: now,
            updatedAt: now
        )
        mutateCollection { database in
            try await database.saveCollection(record)
            return .remove(id: record.id)
        } completion: { [weak self] outcome in
            completion(outcome.didChange ? self?.collections.first(where: { $0.id == record.id }) : nil)
        }
    }

    /// A new manual collection holding these videos, in this order.
    func createManualCollection(
        name: String,
        videoIDs: [String],
        completion: @escaping (CollectionRecord?) -> Void
    ) {
        let now = Date()
        let nextOrder = (collections.map(\.sortOrder).max() ?? -1) + 1
        let record = CollectionRecord(
            id: UUID().uuidString,
            libraryID: LibraryRecord.primaryID,
            name: name,
            kind: .manual,
            rule: .standard,
            sortOrder: nextOrder,
            createdAt: now,
            updatedAt: now
        )
        var seen = Set<String>()
        let memberships = videoIDs.filter { seen.insert($0).inserted }.enumerated().map { index, videoID in
            CollectionMembership(collectionID: record.id, videoID: videoID, position: Double(index), addedAt: now)
        }
        mutateCollection { database in
            // Named here, after earlier changes are written, so two quick creates never pick the same name.
            var named = record
            let existing = try await database.fetchCollections(libraryID: record.libraryID).map(\.name)
            named.name = CollectionNaming.uniqueName(name, existing: existing)
            try await database.saveCollection(named, memberships: memberships)
            return .remove(id: record.id)
        } completion: { [weak self] outcome in
            completion(outcome.didChange ? self?.collections.first(where: { $0.id == record.id }) : nil)
        }
    }

    /// Adds videos at the end of a manual collection; videos already in it stay where they are.
    func addVideos(_ videoIDs: [String], toCollection collectionID: String, completion: @escaping (CollectionAddition) -> Void = { _ in }) {
        guard collections.contains(where: { $0.id == collectionID && $0.kind == .manual }), videoIDs.isEmpty == false else {
            completion(.failed)
            return
        }
        mutateCollection { database in
            let added = try await database.addVideos(videoIDs, toCollection: collectionID)
            return added.isEmpty ? nil : .removeVideos(collectionID: collectionID, videoIDs: added)
        } completion: { outcome in
            switch outcome {
            case let .changed(.removeVideos(_, added)): completion(.added(added))
            case .unchanged: completion(.alreadyIn)
            case .changed, .failed: completion(.failed)
            }
        }
    }

    /// Takes videos out of a manual collection; the videos stay in the library.
    func removeVideos(_ videoIDs: [String], fromCollection collectionID: String, completion: @escaping (Bool) -> Void = { _ in }) {
        guard videoIDs.isEmpty == false else {
            completion(false)
            return
        }
        mutateCollection { database in
            let removed = try await database.removeVideos(videoIDs, fromCollection: collectionID)
            return removed.isEmpty ? nil : .restoreMemberships(removed)
        } completion: { outcome in
            completion(outcome.didChange)
        }
    }

    func updateCollection(
        id: String,
        name: String? = nil,
        rule: LibraryQueryRule? = nil,
        completion: @escaping (CollectionRecord?) -> Void
    ) {
        guard let previous = collections.first(where: { $0.id == id }) else {
            completion(nil)
            return
        }
        var record = previous
        if let name { record.name = name }
        if let rule { record.rule = rule.normalized() }
        record.updatedAt = Date()
        let updated = record
        mutateCollection { database in
            try await database.saveCollection(updated)
            return .save(previous, memberships: [])
        } completion: { [weak self] outcome in
            completion(outcome.didChange ? self?.collections.first(where: { $0.id == id }) : nil)
        }
    }

    func deleteCollection(id: String, completion: @escaping (Bool) -> Void) {
        guard let previous = collections.first(where: { $0.id == id }) else {
            completion(false)
            return
        }
        mutateCollection { database in
            let memberships = try await database.fetchCollectionMemberships(collectionID: id)
            try await database.deleteCollection(id: id)
            return .save(previous, memberships: memberships)
        } completion: { outcome in
            completion(outcome.didChange)
        }
    }

    /// Collection changes are undoable like tag changes: each replaces the previous undo, so ⌘Z after
    /// one reverts it and never reaches an earlier, unrelated change. The operation returns what its undo
    /// writes back, or nil when it changed nothing.
    private func mutateCollection(
        operation: @escaping @Sendable (DatabaseStore) async throws -> CollectionRestore?,
        completion: @escaping (CollectionChange) -> Void
    ) {
        let database = self.database
        let previousTask = collectionTask
        pendingCollectionMutationCount += 1
        collectionTask = Task { [weak self] in
            _ = await previousTask?.value
            guard let self else {
                completion(.failed)
                return
            }
            defer { pendingCollectionMutationCount -= 1 }
            let restore: CollectionRestore?
            do {
                restore = try await operation(database)
            } catch {
                AppLogger.database.error(
                    "Collection change failed with category: \(String(describing: type(of: error)), privacy: .public)"
                )
                onOperationError?(String(localized: .errorDatabaseOperation))
                completion(.failed)
                return
            }
            // Nothing changed, so an earlier change keeps its undo.
            guard let restore else {
                completion(.unchanged)
                return
            }
            invalidateUndoHistory()
            undoManager.registerUndo(withTarget: self) { target in
                target.restoreCollection(restore)
            }
            lastUndoMutation = .collection
            do {
                try await refreshCollections(libraryID: LibraryRecord.primaryID)
                if case .collection = currentFilter { try await publishVisibleVideosNow() }
            } catch {
                AppLogger.database.error(
                    "Collection refresh failed with category: \(String(describing: type(of: error)), privacy: .public)"
                )
                onOperationError?(String(localized: .errorDatabaseOperation))
            }
            completion(.changed(restore))
        }
    }

    private func restoreCollection(_ restore: CollectionRestore) {
        let database = self.database
        let previousTask = collectionTask
        pendingCollectionMutationCount += 1
        collectionTask = Task { [weak self] in
            _ = await previousTask?.value
            guard let self else { return }
            defer { pendingCollectionMutationCount -= 1 }
            do {
                switch restore {
                case let .remove(id):
                    try await database.deleteCollection(id: id)
                case let .save(record, memberships):
                    try await database.saveCollection(record, memberships: memberships)
                case let .removeVideos(collectionID, videoIDs):
                    _ = try await database.removeVideos(videoIDs, fromCollection: collectionID)
                case let .restoreMemberships(memberships):
                    try await database.restoreCollectionMemberships(memberships)
                }
                invalidateUndoHistory()
                try await refreshCollections(libraryID: LibraryRecord.primaryID)
                if case .collection = currentFilter { try await publishVisibleVideosNow() }
            } catch {
                AppLogger.database.error(
                    "Collection undo failed with category: \(String(describing: type(of: error)), privacy: .public)"
                )
                onOperationError?(String(localized: .errorUndo))
            }
        }
    }

    func refreshVolumeAvailability(interruptMediaProcessing: Bool) {
        volumeAvailabilityTask?.cancel()
        let interruptedMediaTask = interruptMediaProcessing ? mediaTask : nil
        if interruptMediaProcessing {
            interruptedMediaTask?.cancel()
            mediaTask = nil
            pendingMediaVideos.removeAll()
            deferredMediaVideos.removeAll()
        }
        volumeAvailabilityTask = Task { [weak self] in
            guard let self else { return }
            _ = await interruptedMediaTask?.value
            resetRuntimeSourceConnections()
            await refreshSourceURLsFromBookmarks()
            do {
                try Task.checkCancellation()
                try await refreshResolvedVideoURLs()
                try await refreshVisibleVideosNow()
                let videos = try await database.fetchVideos(libraryID: LibraryRecord.primaryID)
                startMediaProcessing(videos: videos)
                if reachableSourceIDs.isEmpty == false {
                    scheduleMaintenance()
                }
            } catch is CancellationError {
                return
            } catch {
                AppLogger.library.error(
                    "Volume availability refresh failed with category: \(String(describing: type(of: error)), privacy: .public)"
                )
            }
        }
    }

    func fileURL(for video: VideoRecord) -> URL? {
        resolvedVideoURLs[video.id]
    }

    /// A sharper thumbnail frame, only for videos whose file is on this Mac: never for offline or
    /// unavailable videos, and never one that would download from iCloud.
    func sharpThumbnail(for video: VideoRecord, maximumPixelSize: Int) async -> CGImage? {
        guard video.availability == .available,
              recoveredMediaExclusions.permitsAutomaticWork(video.id),
              let mediaService,
              let fileURL = resolvedVideoURLs[video.id],
              await mediaService.hasLocalMedia(at: fileURL) else { return nil }
        return try? await mediaService.sharpFrame(
            fileURL: fileURL,
            duration: video.duration,
            maximumPixelSize: maximumPixelSize
        )
    }

    /// Skimming frames, only for videos whose file is on this Mac and that have a thumbnail: never
    /// for offline or unavailable videos, and never ones that would download from iCloud.
    func skimmingFrames(for video: VideoRecord, pixelSize: Int) async -> AsyncStream<SkimmingFrame>? {
        guard video.availability == .available,
              SkimmingFrames.times(duration: video.duration) != nil,
              let thumbnailID = video.thumbnailID,
              recoveredMediaExclusions.permitsAutomaticWork(video.id),
              let mediaService,
              let fileURL = resolvedVideoURLs[video.id],
              await mediaService.hasLocalMedia(at: fileURL) else { return nil }
        let videoLongEdge = video.width.flatMap { width in video.height.map { max(width, $0) } }
        return mediaService.skimmingFrames(
            fileURL: fileURL,
            thumbnailID: thumbnailID,
            duration: video.duration,
            pixelSize: pixelSize,
            videoLongEdge: videoLongEdge
        )
    }

    /// The camera and location the video was shot with, read from the file when Details shows it.
    func captureInfo(for video: VideoRecord) async -> VideoCaptureInfo? {
        guard video.availability == .available,
              recoveredMediaExclusions.permitsAutomaticWork(video.id),
              let mediaService,
              let fileURL = resolvedVideoURLs[video.id],
              await mediaService.hasLocalMedia(at: fileURL) else { return nil }
        return await VideoCaptureInfo.load(fileURL: fileURL)
    }

    /// The codecs a filter can offer: those of the library's available videos.
    func videoCodecTags() async -> [String] {
        (try? await database.fetchVideoCodecTags(libraryID: LibraryRecord.primaryID)) ?? []
    }

    /// The videos in the scopes, as a drag out of Tagivy or an export to an editing app hands them over.
    func resolveVideos(in scopes: [VideoScope]) async throws -> ResolvedVideos {
        let database = database
        return try await ResolvedVideos.resolve(
            scopes,
            fetch: { try await database.fetchVideos(libraryID: LibraryRecord.primaryID, query: $0) },
            url: handoutURL(for:)
        )
    }

    /// Resolves videos already loaded, such as the grid selection, without reading the library.
    func resolveVideos(_ videos: [VideoRecord]) -> ResolvedVideos {
        ResolvedVideos.resolve(videos, url: handoutURL(for:))
    }

    private func handoutURL(for video: VideoRecord) -> URL? {
        ResolvedVideos.handoutURL(
            for: presentedVideo(video),
            knownURL: resolvedVideoURLs[video.id] ?? cloudPlaceholderURLs[video.id]
        )
    }

    /// What an editing app will receive when the scope is exported, read from the library at this moment.
    func nleExportPlan(for scope: VideoScope, name: String, completion: @escaping (NLEExportPlan?) -> Void) {
        Task {
            do {
                let grouping: NLEExportGrouping
                switch scope {
                case let .tags(tags):
                    grouping = .chosenTags(tags.map(\.id))
                case let .collection(collection) where collection.kind == .manual:
                    grouping = .inOrder
                case .collection, .videos:
                    grouping = .videoTags(untaggedName: String(localized: .libraryUntagged))
                }
                let videos = try await resolveVideos(in: [scope])
                let tagState = try await database.captureTagState(libraryID: LibraryRecord.primaryID)
                completion(NLEExportPlanBuilder.plan(
                    name: name,
                    grouping: grouping,
                    tags: tagState.tags,
                    relations: tagState.relations,
                    videos: videos.ready,
                    skippedCount: videos.skippedCount
                ))
            } catch {
                AppLogger.library.error(
                    "Export plan failed with category: \(String(describing: type(of: error)), privacy: .public)"
                )
                completion(nil)
            }
        }
    }

    func displayPath(for video: VideoRecord) -> String? {
        resolvedVideoURLs[video.id]?.path ?? lastKnownVideoPaths[video.id]
    }

    func offlineSourceName(for video: VideoRecord) -> String? {
        offlineSourceNameByVideoID[video.id]
    }

    /// The folder of cached thumbnails, shown in Settings.
    var thumbnailCacheDirectory: URL? { mediaService?.thumbnailDirectory }

    func thumbnailCacheSize() async -> Int64? {
        try? await mediaService?.cacheSize()
    }

    /// Removes the cached thumbnails and creates them again for the videos that can be read now.
    /// The rest get theirs back when they become available, as with any missing thumbnail.
    /// Access recovery holds media work, so a clear during recovery runs when recovery ends, and
    /// videos that recovery restored keep their thumbnails, since they stay out of background reads.
    func clearThumbnailCache() async {
        guard recoveryTask == nil else {
            clearsThumbnailCacheAfterRecovery = true
            return
        }
        guard let mediaService,
              let videos = try? await database.fetchVideos(libraryID: LibraryRecord.primaryID, includeMissing: true)
        else { return }
        let heldIDs = recoveredMediaExclusions.blockedIDs
        var keptThumbnailIDs = Set(videos.filter { heldIDs.contains($0.id) }.compactMap(\.thumbnailID))
        // A held video removed with Undo still available comes back with the thumbnail it had.
        if case let .videoRemoval(snapshot) = lastUndoMutation {
            keptThumbnailIDs.formUnion(snapshot.videos.filter { heldIDs.contains($0.id) }.compactMap(\.thumbnailID))
        }
        do {
            try await mediaService.removeUnreferencedThumbnails(retaining: keptThumbnailIDs)
        } catch {
            AppLogger.library.error(
                "Clearing the thumbnail cache failed with category: \(String(describing: type(of: error)), privacy: .public)"
            )
        }
        // Recovery may have started while the files were removed; queue the videos once it ends.
        guard recoveryTask == nil else {
            clearsThumbnailCacheAfterRecovery = true
            return
        }
        startMediaProcessing(videos: videos)
    }

    func thumbnailURL(for video: VideoRecord) -> URL? {
        guard let thumbnailID = video.thumbnailID else { return nil }
        return mediaService?.thumbnailURL(for: thumbnailID)
    }

    func createTag(name: String, parentID: String?) {
        mutateTags(actionName: String(localized: .tagActionCreate)) { database in
            _ = try await database.createTag(libraryID: LibraryRecord.primaryID, name: name, parentID: parentID)
        }
    }

    func renameTag(_ tag: TagRecord, name: String) {
        mutateTags(actionName: String(localized: .tagActionRename)) { database in
            try await database.renameTag(id: tag.id, name: name)
        }
    }

    /// `onUndoable` runs once the deletion is done and can be undone with the given ID.
    func deleteTags(_ tags: [TagRecord], onUndoable: ((TagMutationUndoID) -> Void)? = nil) {
        let tagIDs = tags.map(\.id)
        guard tagIDs.isEmpty == false else { return }
        mutateTags(
            actionName: String(localized: .tagActionDelete),
            operation: { database in try await database.deleteTags(ids: tagIDs) },
            onUndoable: onUndoable
        )
    }

    func moveTags(_ tags: [TagRecord], parentID: String?, sortOrder: Int) {
        let tagIDs = tags.map(\.id)
        let actionName = tags.count > 1
            ? String(localized: .tagActionMoveMultiple)
            : String(localized: .tagActionMove)
        mutateTags(actionName: actionName) { database in
            try await database.moveTags(ids: tagIDs, parentID: parentID, sortOrder: sortOrder)
        }
    }

    /// One undo step restores every tag's previous color.
    func setTagColor(_ tags: [TagRecord], color: String?) {
        let tagIDs = tags.map(\.id)
        guard tagIDs.isEmpty == false else { return }
        mutateTags(actionName: String(localized: .tagActionSetColor)) { database in
            try await database.setTagColor(ids: tagIDs, color: color)
        }
    }

    /// One undo step brings back every merged tag.
    func mergeTags(_ sources: [TagRecord], into target: TagRecord) {
        let sourceIDs = sources.map(\.id)
        guard sourceIDs.isEmpty == false else { return }
        mutateTags(actionName: String(localized: .tagActionMerge)) { database in
            try await database.mergeTags(sourceIDs: sourceIDs, targetID: target.id)
        }
    }

    func setTagAssignment(
        _ tag: TagRecord,
        videoIDs: [String],
        enabled: Bool,
        completion: ((Bool) -> Void)? = nil
    ) {
        let actionName = enabled
            ? String(localized: .tagActionAdd)
            : String(localized: .tagActionRemove)
        mutateTags(actionName: actionName) { database in
            try await database.setTagAssignment(tagID: tag.id, videoIDs: videoIDs, enabled: enabled)
        } completion: { succeeded in
            completion?(succeeded)
        }
    }

    func applyTagAssignments(
        _ assignments: [String: Bool],
        videoIDs: [String],
        completion: ((Bool) -> Void)? = nil
    ) {
        mutateTags(actionName: String(localized: .tagActionApply)) { database in
            try await database.setTagAssignments(assignments, videoIDs: videoIDs)
        } completion: { succeeded in
            completion?(succeeded)
        }
    }

    func applyTagDraft(
        creations: [TagCreationDraft],
        assignments: [String: Bool],
        videoIDs: [String],
        completion: ((Bool) -> Void)? = nil
    ) {
        let actionName: String
        if creations.isEmpty == false {
            actionName = String(localized: .tagActionCreate)
        } else if assignments.values.allSatisfy({ $0 }) {
            actionName = String(localized: .tagActionAdd)
        } else if assignments.values.allSatisfy({ $0 == false }) {
            actionName = String(localized: .tagActionRemove)
        } else {
            actionName = String(localized: .tagActionApply)
        }
        mutateTags(actionName: actionName) { database in
            try await database.applyTagDraft(
                libraryID: LibraryRecord.primaryID,
                creations: creations,
                assignments: assignments,
                videoIDs: videoIDs
            )
        } completion: { succeeded in
            completion?(succeeded)
        }
    }

    func setTagAssignment(tagID: String, videoIDs: [String], enabled: Bool) {
        guard let tag = tags.first(where: { $0.id == tagID }) else { return }
        setTagAssignment(tag, videoIDs: videoIDs, enabled: enabled)
    }

    func removeVideos(ids: [String], completion: ((Bool) -> Void)? = nil) {
        let videoIDs = Array(Set(ids))
        guard recoveryTask == nil, videoIDs.isEmpty == false else {
            completion?(false)
            return
        }
        let previousTask = tagMutationTask
        let previousImportTask = importTask
        pendingTagMutationCount += 1
        tagMutationTask = Task { [weak self] in
            _ = await previousTask?.value
            _ = await previousImportTask?.value
            guard let self else { return }
            defer { pendingTagMutationCount -= 1 }
            do {
                let snapshot = try await database.removeVideos(ids: videoIDs)
                guard snapshot.videos.isEmpty == false else {
                    completion?(false)
                    return
                }
                for videoID in videoIDs {
                    pendingMediaVideos.removeValue(forKey: videoID)
                    deferredMediaVideos.remove(id: videoID)
                }
                registerVideoRemovalUndo(snapshot)
                // Removing records changes nothing about the other videos' files, so their access is
                // not checked again: that walks every file in the library and took seconds. The grid
                // updates first; counts and smart collections follow.
                forgetResolvedAccess(videoIDs: Set(videoIDs))
                var reportedCompletion = false
                do {
                    try await publishVisibleVideosNow()
                    completion?(true)
                    reportedCompletion = true
                    try await refreshTags(libraryID: LibraryRecord.primaryID)
                    try await refreshSidebarFilterCounts()
                    try await refreshCollections(libraryID: LibraryRecord.primaryID)
                    onTagAssignmentsChanged?()
                } catch {
                    AppLogger.database.error(
                        "Video removal refresh failed with category: \(String(describing: type(of: error)), privacy: .public)"
                    )
                    onOperationError?(String(localized: .errorRemoveRefresh))
                }
                if reportedCompletion == false { completion?(true) }
            } catch {
                completion?(false)
                AppLogger.database.error("Video removal failed with category: \(String(describing: type(of: error)), privacy: .public)")
                onOperationError?(String(localized: .errorRemove))
            }
        }
    }

    /// One video is relinked to a file the person picks; several, to the files found for them in a
    /// folder the person picks.
    func relinkVideos(_ videos: [VideoRecord]) {
        let relinkable = videos.filter { $0.availability != .available }
        guard relinkable.count == videos.count else { return }
        if relinkable.count == 1, let video = relinkable.first {
            relinkVideo(video)
            return
        }
        guard relinkable.isEmpty == false, recoveryTask == nil, relinkTask == nil else { return }
        relinkingVideoIDs = Set(relinkable.map(\.id))
        let previousImportTask = importTask
        relinkTask = Task { [weak self] in
            _ = await previousImportTask?.value
            guard let self else { return }
            await performFolderRelink(relinkable)
            relinkingVideoIDs = []
            relinkTask = nil
        }
    }

    func relinkVideo(_ video: VideoRecord, completion: ((Bool) -> Void)? = nil) {
        guard recoveryTask == nil, video.availability != .available,
              relinkTask == nil else {
            completion?(false)
            return
        }

        relinkingVideoIDs = [video.id]
        let previousImportTask = importTask
        relinkTask = Task { [weak self] in
            _ = await previousImportTask?.value
            guard let self else { return }
            let succeeded = await performRelink(video)
            relinkingVideoIDs = []
            relinkTask = nil
            completion?(succeeded)
        }
    }

    func retryRelinkVideo(id videoID: String) {
        guard relinkTask == nil else { return }
        Task { [weak self] in
            guard let self, let video = try? await database.fetchVideo(id: videoID) else { return }
            relinkVideo(presentedVideo(video))
        }
    }

    private func performRelink(_ video: VideoRecord) async -> Bool {
        while true {
            guard let url = picker.chooseVideoForRelinking(filename: video.filename),
                  let root = VideoFileDiscovery.importRoot(for: url),
                  root.kind == .videoFile else {
                onOperationStatusChanged?(nil)
                return false
            }

            onOperationStatusChanged?(nil)
            var preparedSource: PendingImportSource?
            var sourceWasPersisted = false
            do {
                let source = try prepareImportSource(
                    for: root,
                    requestIndex: 0,
                    forceNewSource: true
                )
                preparedSource = source
                let discovery = self.discovery
                let candidate: DiscoveredVideo
                do {
                    let discoveryResult = try await Task.detached(priority: .utility) {
                        try discovery.discoverVideoResult(at: source.url)
                    }.value
                    guard discoveryResult.failedCount == 0,
                          discoveryResult.videos.count == 1,
                          let discoveredCandidate = discoveryResult.videos.first else {
                        throw RelinkFlowError.invalidVideo
                    }
                    candidate = discoveredCandidate
                } catch is CancellationError {
                    throw CancellationError()
                } catch {
                    throw RelinkFlowError.invalidVideo
                }

                let allowAvailableRecord = allowsRelinkingAvailableRecord(video)
                if let existingVideoID = try await database.existingRelinkVideoID(
                    id: video.id,
                    sourceID: source.id,
                    discoveredVideo: candidate,
                    allowAvailableRecord: allowAvailableRecord
                ) {
                    disconnectSource(source.id)
                    await showExistingRelinkResult(existingVideoID: existingVideoID)
                    return false
                }

                let discoveredVideo: DiscoveredVideo
                do {
                    let fingerprint = try await Task.detached(priority: .utility) {
                        try contentFingerprint(for: source.url)
                    }.value
                    discoveredVideo = candidate.withContentFingerprint(fingerprint)
                } catch is CancellationError {
                    throw CancellationError()
                } catch {
                    throw RelinkFlowError.invalidVideo
                }

                let assessment = try await database.assessRelinkVideo(
                    id: video.id,
                    sourceID: source.id,
                    discoveredVideo: discoveredVideo,
                    allowAvailableRecord: allowAvailableRecord
                )
                if case let .existingRecord(existingVideoID) = assessment {
                    disconnectSource(source.id)
                    await showExistingRelinkResult(existingVideoID: existingVideoID)
                    return false
                }

                let inspection: VideoMediaInspection
                do {
                    guard let mediaService else {
                        throw RelinkFlowError.invalidVideo
                    }
                    inspection = try await mediaService.inspectVideo(fileURL: source.url)
                } catch is CancellationError {
                    throw CancellationError()
                } catch {
                    throw RelinkFlowError.invalidVideo
                }

                var allowContentMismatch = false
                if assessment == .needsConfirmation {
                    let choice = await presentRelinkConfirmation(
                        original: video,
                        candidate: discoveredVideo,
                        inspection: inspection
                    )
                    switch choice {
                    case .cancel:
                        disconnectSource(source.id)
                        onOperationStatusChanged?(nil)
                        return false
                    case .reselect:
                        disconnectSource(source.id)
                        onOperationStatusChanged?(nil)
                        continue
                    case .connect:
                        allowContentMismatch = true
                    }
                }

                let confirmedFingerprint: Data
                do {
                    confirmedFingerprint = try await Task.detached(priority: .utility) {
                        try contentFingerprint(for: source.url)
                    }.value
                } catch is CancellationError {
                    throw CancellationError()
                } catch {
                    throw RelinkFlowError.fileChangedDuringReview
                }
                guard let assessedFingerprint = discoveredVideo.contentFingerprint,
                      confirmedFingerprint == assessedFingerprint else {
                    throw RelinkFlowError.fileChangedDuringReview
                }

                try await database.saveSourceAuthorization(SourceAuthorizationRecord(
                    id: source.id,
                    libraryID: LibraryRecord.primaryID,
                    displayName: source.url.lastPathComponent,
                    rootBookmarkData: source.bookmark,
                    createdAt: Date(),
                    scansDescendants: false
                ))
                sourceWasPersisted = true
                sourceDisplayNames[source.id] = source.url.lastPathComponent
                sourceScansDescendants[source.id] = false
                let restored = try await database.relinkVideo(
                    id: video.id,
                    sourceID: source.id,
                    discoveredVideo: discoveredVideo,
                    allowAvailableRecord: allowAvailableRecord && allowsRelinkingAvailableRecord(video),
                    allowContentMismatch: allowContentMismatch
                )
                resolvedVideoURLs[restored.id] = source.url
                lastKnownVideoPaths[restored.id] = source.url.standardizedFileURL.path
                do {
                    try await refreshResolvedVideoURLs()
                    try await refreshTags(libraryID: LibraryRecord.primaryID)
                    try await refreshVisibleVideosNow()
                    onTagAssignmentsChanged?()
                } catch {
                    AppLogger.database.error(
                        "Video relink refresh failed with category: \(String(describing: type(of: error)), privacy: .public)"
                    )
                    onVideoChanged?(presentedVideo(restored))
                }
                startMediaProcessing(videos: [restored], explicitIntent: true)
                onOperationStatusChanged?(.relinkSucceeded(filename: restored.filename))
                return true
            } catch is CancellationError {
                await cleanupRelinkSource(preparedSource, wasPersisted: sourceWasPersisted)
                onOperationStatusChanged?(nil)
                return false
            } catch let DatabaseError.relinkExistingRecord(existingVideoID) {
                await cleanupRelinkSource(preparedSource, wasPersisted: sourceWasPersisted)
                await showExistingRelinkResult(existingVideoID: existingVideoID)
                return false
            } catch {
                await cleanupRelinkSource(preparedSource, wasPersisted: sourceWasPersisted)
                let nsError = error as NSError
                AppLogger.library.error(
                    "Video relink failed with domain: \(nsError.domain, privacy: .public), code: \(nsError.code, privacy: .public), category: \(String(describing: type(of: error)), privacy: .public)"
                )
                let message: String
                switch error {
                case RelinkFlowError.invalidVideo:
                    message = String(
                        localized: "unavailable.relink.invalidFile",
                        defaultValue: "The selected file could not be read completely or parsed as a valid video."
                    )
                case RelinkFlowError.fileChangedDuringReview:
                    message = String(
                        localized: "unavailable.relink.fileChanged",
                        defaultValue: "The selected file changed while it was being reviewed. Choose it again and retry."
                    )
                default:
                    message = String(
                        localized: "error.relinkVideo",
                        defaultValue: "The video could not be relinked. Choose the matching video and try again."
                    )
                }
                onOperationStatusChanged?(.relinkFailed(videoID: video.id, message: message))
                return false
            }
        }
    }

    /// A video on a drive that isn't connected is still available in the library; so is one whose
    /// access was lost, or whose file was replaced at its path.
    private func allowsRelinkingAvailableRecord(_ video: VideoRecord) -> Bool {
        let hasUsableLocation = resolvedVideoURLs[video.id] != nil || cloudPlaceholderURLs[video.id] != nil
        if video.availability == .offline { return hasUsableLocation == false }
        return RelocationRelinkEligibility.allowsAvailableRecord(
            reason: video.unavailableReason,
            hasRuntimeConflict: relocationConflictVideoIDs.contains(video.id),
            hasUsableLocation: hasUsableLocation
        )
    }

    private func performFolderRelink(_ videos: [VideoRecord]) async {
        while true {
            let folders = Set(videos.compactMap { addedFolderByVideoID[$0.id]?.path })
            guard let url = picker.chooseFolderForRelinking(
                videoCount: videos.count,
                startingAt: folders.count == 1 ? folders.first.map { URL(fileURLWithPath: $0, isDirectory: true) } : nil
            ),
                  let root = VideoFileDiscovery.importRoot(for: url),
                  root.kind == .directory else { return }
            var preparedSource: PendingImportSource?
            var sourceWasPersisted = false
            do {
                let source = try prepareImportSource(for: root, requestIndex: 0, forceNewSource: true)
                preparedSource = source
                let discovery = self.discovery
                let found = try await Task.detached(priority: .userInitiated) {
                    try discovery.discoverVideoResult(at: source.url).videos
                }.value
                let locations = try await database.fetchVideoLocations(includeUnavailable: true)
                let targets = Self.folderRelinkTargets(for: videos, locations: locations)
                let plan = await Task.detached(priority: .userInitiated) {
                    FolderRelinkPlan(targets: targets, candidates: found)
                }.value
                let indexed = try await database.indexedVideoIDs(
                    for: Array(plan.matches.values), sourceID: source.id
                )
                let matches = plan.matches.filter { videoID, file in
                    indexed[file.relativePath].map { $0 == videoID } ?? true
                }
                let choice = await presentFolderRelinkPreview(
                    folderName: FileManager.default.displayName(atPath: source.url.path),
                    total: videos.count,
                    found: matches.count,
                    differentSize: plan.differentSizeVideoIDs.count,
                    alreadyInLibrary: plan.matches.count - matches.count,
                    notFound: plan.notFoundVideoIDs.count
                )
                guard choice == .connect else {
                    disconnectSource(source.id)
                    if choice == .reselect { continue }
                    return
                }
                let relinked = try await database.relinkVideos(
                    matches,
                    sourceAuthorization: SourceAuthorizationRecord(
                        id: source.id,
                        libraryID: LibraryRecord.primaryID,
                        displayName: source.url.lastPathComponent,
                        rootBookmarkData: source.bookmark,
                        createdAt: Date(),
                        scansDescendants: false
                    )
                )
                sourceWasPersisted = true
                guard relinked.isEmpty == false else {
                    await cleanupRelinkSource(source, wasPersisted: true)
                    return
                }
                sourceDisplayNames[source.id] = source.url.lastPathComponent
                sourceScansDescendants[source.id] = false
                sourceScanPolicyExplicit[source.id] = true
                do {
                    try await refreshResolvedVideoURLs()
                    try await refreshTags(libraryID: LibraryRecord.primaryID)
                    try await refreshVisibleVideosNow()
                } catch {
                    AppLogger.database.error(
                        "Folder relink refresh failed with category: \(String(describing: type(of: error)), privacy: .public)"
                    )
                }
                onOperationStatusChanged?(.folderRelinkSucceeded(count: relinked.count))
                verifyRelinkedCopies(relinked.compactMap { videoID in
                    matches[videoID].map {
                        RelinkedCopy(videoID: videoID, sourceID: source.id, relativePath: $0.relativePath,
                                     fileURL: source.url.appendingPathComponent($0.relativePath))
                    }
                })
                return
            } catch is CancellationError {
                await cleanupRelinkSource(preparedSource, wasPersisted: sourceWasPersisted)
                return
            } catch {
                await cleanupRelinkSource(preparedSource, wasPersisted: sourceWasPersisted)
                let nsError = error as NSError
                AppLogger.library.error(
                    "Folder relink failed with domain: \(nsError.domain, privacy: .public), code: \(nsError.code, privacy: .public), category: \(String(describing: type(of: error)), privacy: .public)"
                )
                onOperationError?(String(
                    localized: "error.relinkFolder",
                    defaultValue: "The videos could not be relinked. Choose the folder again and retry."
                ))
                return
            }
        }
    }

    /// The folder each video was added from: the folder of its primary copy's source, or the
    /// file's own folder when the file was added by itself.
    nonisolated static func addedFolders(
        for videos: [VideoRecord], locations: [VideoLocationRecord], sourceURLs: [String: URL]
    ) -> [String: VideoAddedFolder] {
        let wanted = Set(videos.map(\.id))
        var chosen: [String: VideoLocationRecord] = [:]
        for location in locations where wanted.contains(location.videoID) {
            if location.isPrimary || chosen[location.videoID] == nil { chosen[location.videoID] = location }
        }
        var folders: [String: VideoAddedFolder] = [:]
        for (videoID, location) in chosen {
            let path: String?
            if let source = sourceURLs[location.sourceID] {
                let sourcePath = source.standardizedFileURL.path
                path = location.relativePath.isEmpty ? (sourcePath as NSString).deletingLastPathComponent : sourcePath
            } else if let lastKnownPath = location.lastKnownPath, lastKnownPath.hasPrefix("/") {
                if location.relativePath.isEmpty {
                    path = (lastKnownPath as NSString).deletingLastPathComponent
                } else {
                    // As many folders up as the relative path is deep, even where the recorded
                    // path spells them differently.
                    let depth = location.relativePath.split(separator: "/").count
                    let components = lastKnownPath.split(separator: "/")
                    path = components.count > depth ? "/" + components.dropLast(depth).joined(separator: "/") : nil
                }
            } else {
                path = nil
            }
            if let path, path.isEmpty == false {
                folders[videoID] = VideoAddedFolder(path: path)
            }
        }
        return folders
    }

    /// Where each video's file last was: its primary copy's path when Tagivy knows it.
    nonisolated static func folderRelinkTargets(
        for videos: [VideoRecord], locations: [VideoLocationRecord]
    ) -> [FolderRelinkTarget] {
        var lastKnownPaths: [String: String] = [:]
        for location in locations {
            guard let path = location.lastKnownPath, path.isEmpty == false else { continue }
            if location.isPrimary || lastKnownPaths[location.videoID] == nil {
                lastKnownPaths[location.videoID] = path
            }
        }
        return videos.map { video in
            FolderRelinkTarget(
                videoID: video.id,
                lastKnownPath: lastKnownPaths[video.id]
                    ?? (video.relativePath.isEmpty ? video.filename : video.relativePath),
                fileSize: video.fileSize
            )
        }
    }

    private func presentFolderRelinkPreview(
        folderName: String, total: Int, found: Int, differentSize: Int, alreadyInLibrary: Int, notFound: Int
    ) async -> RelinkConfirmationChoice {
        let alert = NSAlert()
        alert.alertStyle = .informational
        if found > 0 {
            alert.messageText = String(
                format: String(localized: "unavailable.relinkFolder.preview.title",
                               defaultValue: "Relink %lld of %lld Videos?"),
                found, total
            )
            alert.informativeText = String(
                format: String(localized: "unavailable.relinkFolder.preview.detail",
                               defaultValue: "Found in “%@” by name, size and folder. Tags stay with each video."),
                folderName
            )
        } else {
            alert.messageText = String(
                format: String(localized: "unavailable.relinkFolder.none.title",
                               defaultValue: "No Matching Videos in “%@”"),
                folderName
            )
            alert.informativeText = String(
                localized: "unavailable.relinkFolder.none.detail",
                defaultValue: "Choose the folder or drive that holds these videos now."
            )
        }
        let rows: [(String, Int)] = [
            (String(localized: "unavailable.relinkFolder.found", defaultValue: "Found"), found),
            (String(localized: "unavailable.relinkFolder.differentSize", defaultValue: "Different size"), differentSize),
            (String(localized: "unavailable.relinkFolder.alreadyInLibrary", defaultValue: "Already in Tagivy"), alreadyInLibrary),
            (String(localized: "unavailable.relinkFolder.notFound", defaultValue: "Not found"), notFound),
        ].filter { $0.1 > 0 }
        if rows.count > 1 || found == 0 {
            let grid = NSGridView(views: rows.map { row in
                [relinkDifferenceLabel(row.0, emphasized: true), relinkDifferenceLabel(row.1.formatted(), emphasized: false)]
            })
            grid.rowSpacing = 5
            grid.columnSpacing = 18
            grid.column(at: 1).xPlacement = .trailing
            alert.accessoryView = grid
        }
        if found > 0 {
            alert.addButton(withTitle: String(localized: "unavailable.relink.confirm", defaultValue: "Relink"))
        }
        alert.addButton(withTitle: String(
            localized: "unavailable.relinkFolder.chooseAnother",
            defaultValue: "Choose Another Folder…"
        ))
        alert.addButton(withTitle: String(localized: .actionCancel))
        alert.buttons.last?.keyEquivalent = "\u{1b}"
        let mapResponse: (NSApplication.ModalResponse) -> RelinkConfirmationChoice = { response in
            switch (found > 0, response) {
            case (true, .alertFirstButtonReturn): .connect
            case (true, .alertSecondButtonReturn), (false, .alertFirstButtonReturn): .reselect
            default: .cancel
            }
        }
        guard let window = NSApp.keyWindow ?? NSApp.mainWindow else {
            return mapResponse(alert.runModal())
        }
        return await withCheckedContinuation { continuation in
            alert.beginSheetModal(for: window) { response in
                continuation.resume(returning: mapResponse(response))
            }
        }
    }

    /// Reads each relinked file whole, one at a time in the background, to confirm it is the
    /// video's content; a file that isn't is unlinked again.
    private func verifyRelinkedCopies(_ copies: [RelinkedCopy]) {
        pendingRelinkVerifications += copies
        guard relinkVerificationTask == nil, pendingRelinkVerifications.isEmpty == false else { return }
        relinkVerificationTask = Task(priority: .utility) { [weak self] in
            await self?.runRelinkVerifications()
        }
    }

    private func runRelinkVerifications() async {
        while pendingRelinkVerifications.isEmpty == false, Task.isCancelled == false {
            let copy = pendingRelinkVerifications.removeFirst()
            let fingerprint = try? await Task.detached(priority: .utility) {
                try contentFingerprint(for: copy.fileURL)
            }.value
            // A file that can't be read now is left as it is, like any copy.
            guard let fingerprint else { continue }
            do {
                let settlement = try await database.settleRelinkedCopy(
                    videoID: copy.videoID, sourceID: copy.sourceID,
                    relativePath: copy.relativePath, fingerprint: fingerprint
                )
                if settlement == .unlinked {
                    relinkVerificationUnlinkedCount += 1
                    relinkVerificationUnlinkedSourceIDs.insert(copy.sourceID)
                }
            } catch {
                AppLogger.database.error(
                    "Relinked copy check failed with category: \(String(describing: type(of: error)), privacy: .public)"
                )
            }
        }
        let unlinked = relinkVerificationUnlinkedCount
        let unlinkedSourceIDs = relinkVerificationUnlinkedSourceIDs
        relinkVerificationUnlinkedCount = 0
        relinkVerificationUnlinkedSourceIDs = []
        relinkVerificationTask = nil
        guard unlinked > 0 else { return }
        do {
            // A folder left with none of its files relinked keeps no access.
            let removedSourceIDs = try await database.removeUnreferencedSourceAuthorizations(
                candidateIDs: Array(unlinkedSourceIDs)
            )
            removedSourceIDs.forEach(disconnectSource)
            try await refreshResolvedVideoURLs()
            try await refreshVisibleVideosNow()
        } catch {
            AppLogger.database.error(
                "Relinked copy refresh failed with category: \(String(describing: type(of: error)), privacy: .public)"
            )
        }
        onOperationStatusChanged?(.folderRelinkUnlinked(count: unlinked))
    }

    private func showExistingRelinkResult(existingVideoID: String) async {
        let existingVideo = try? await database.fetchVideo(id: existingVideoID)
        let isUnavailable = existingVideo.map {
            presentedVideo($0).availability != .available
        } ?? false
        onOperationStatusChanged?(.relinkExisting(
            existingVideoID: existingVideoID,
            isUnavailable: isUnavailable
        ))
    }

    private func cleanupRelinkSource(
        _ source: PendingImportSource?,
        wasPersisted: Bool
    ) async {
        guard let source else { return }
        if wasPersisted {
            _ = try? await database.removeUnreferencedSourceAuthorizations(candidateIDs: [source.id])
        }
        disconnectSource(source.id)
    }

    private func presentRelinkConfirmation(
        original: VideoRecord,
        candidate: DiscoveredVideo,
        inspection: VideoMediaInspection
    ) async -> RelinkConfirmationChoice {
        let alert = NSAlert()
        alert.alertStyle = .informational
        alert.messageText = String(
            localized: "unavailable.relink.confirmation.title",
            defaultValue: "The selected file does not completely match the original record"
        )
        alert.informativeText = String(
            localized: "unavailable.relink.confirmation.detail",
            defaultValue: "Tagivy cannot confirm that these are the same video. Review the differences below."
        )

        let fieldTitle = String(
            localized: "unavailable.relink.confirmation.field",
            defaultValue: "Field"
        )
        let originalTitle = String(
            localized: "unavailable.relink.confirmation.original",
            defaultValue: "Original Record"
        )
        let selectedTitle = String(
            localized: "unavailable.relink.confirmation.selected",
            defaultValue: "Selected File"
        )
        var rows: [[NSView]] = [[
            relinkDifferenceLabel(fieldTitle, emphasized: true),
            relinkDifferenceLabel(originalTitle, emphasized: true),
            relinkDifferenceLabel(selectedTitle, emphasized: true),
        ]]

        let comparisons: [(String, String, String)] = [
            (
                String(localized: "unavailable.relink.confirmation.filename", defaultValue: "Filename"),
                original.filename,
                candidate.filename
            ),
            (
                String(localized: "unavailable.relink.confirmation.duration", defaultValue: "Duration"),
                relinkDuration(original.duration),
                relinkDuration(inspection.duration)
            ),
            (
                String(localized: "unavailable.relink.confirmation.resolution", defaultValue: "Resolution"),
                relinkResolution(width: original.width, height: original.height),
                relinkResolution(width: inspection.width, height: inspection.height)
            ),
            (
                String(localized: "unavailable.relink.confirmation.size", defaultValue: "Size"),
                relinkFileSize(original.fileSize),
                relinkFileSize(candidate.fileSize)
            ),
        ]
        for comparison in comparisons where comparison.1 != comparison.2 {
            rows.append([
                relinkDifferenceLabel(comparison.0, emphasized: false),
                relinkDifferenceLabel(comparison.1, emphasized: false),
                relinkDifferenceLabel(comparison.2, emphasized: false),
            ])
        }

        let accessoryStack = NSStackView()
        accessoryStack.orientation = .vertical
        accessoryStack.alignment = .leading
        accessoryStack.spacing = 12
        if rows.count > 1 {
            let grid = NSGridView(views: rows)
            grid.rowSpacing = 7
            grid.columnSpacing = 18
            for columnIndex in 0..<3 {
                grid.column(at: columnIndex).xPlacement = .leading
            }
            accessoryStack.addArrangedSubview(grid)
        } else {
            let message = NSTextField(wrappingLabelWithString: String(
                localized: "unavailable.relink.confirmation.noVisibleDifference",
                defaultValue: "The available information shows no obvious difference, but the video content still cannot be confirmed."
            ))
            message.textColor = .secondaryLabelColor
            accessoryStack.addArrangedSubview(message)
            message.widthAnchor.constraint(equalToConstant: 500).isActive = true
        }
        let promise = NSTextField(wrappingLabelWithString: String(
            localized: "unavailable.relink.confirmation.promise",
            defaultValue: "If you continue, original tags and the first-added date are preserved. Media information, thumbnail, file identity, and location are updated from the selected file."
        ))
        promise.textColor = .secondaryLabelColor
        accessoryStack.addArrangedSubview(promise)
        promise.widthAnchor.constraint(equalToConstant: 500).isActive = true
        alert.accessoryView = accessoryStack

        alert.addButton(withTitle: String(
            localized: "unavailable.relink.confirmation.reselect",
            defaultValue: "Choose Again"
        ))
        alert.addButton(withTitle: String(
            localized: "unavailable.relink.confirmation.connect",
            defaultValue: "Connect Anyway"
        ))
        alert.addButton(withTitle: String(localized: .actionCancel))
        alert.buttons[0].keyEquivalent = "\r"
        alert.buttons[2].keyEquivalent = "\u{1b}"

        let mapResponse: (NSApplication.ModalResponse) -> RelinkConfirmationChoice = { response in
            switch response {
            case .alertFirstButtonReturn: .reselect
            case .alertSecondButtonReturn: .connect
            default: .cancel
            }
        }
        guard let window = NSApp.keyWindow ?? NSApp.mainWindow else {
            return mapResponse(alert.runModal())
        }
        return await withCheckedContinuation { continuation in
            alert.beginSheetModal(for: window) { response in
                continuation.resume(returning: mapResponse(response))
            }
        }
    }

    private func relinkDifferenceLabel(_ value: String, emphasized: Bool) -> NSTextField {
        let label = NSTextField(wrappingLabelWithString: value)
        label.font = emphasized ? .systemFont(ofSize: 11, weight: .semibold) : .systemFont(ofSize: 11)
        label.textColor = emphasized ? .secondaryLabelColor : .labelColor
        label.lineBreakMode = .byTruncatingMiddle
        label.maximumNumberOfLines = 2
        return label
    }

    private func relinkDuration(_ duration: Double?) -> String {
        guard let duration else {
            return String(localized: "unavailable.relink.confirmation.unknown", defaultValue: "Unknown")
        }
        let seconds = max(0, Int(duration.rounded()))
        return String(format: "%d:%02d", seconds / 60, seconds % 60)
    }

    private func relinkResolution(width: Int?, height: Int?) -> String {
        guard let width, let height else {
            return String(localized: "unavailable.relink.confirmation.unknown", defaultValue: "Unknown")
        }
        return "\(width) × \(height)"
    }

    private func relinkFileSize(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }

    /// Adds the tag to the videos, or removes it when every one already has it. The choice is made when
    /// the change runs, after the tag changes queued before it, so it sees their result. The completion
    /// gets whether the tag was added, or nil when the change failed.
    func toggleTagAssignment(_ tag: TagRecord, videoIDs: [String], completion: @escaping (Bool?) -> Void) {
        final class Decision: @unchecked Sendable { var adds = true }
        let decision = Decision()
        let tags = self.tags
        mutateTags(
            actionName: String(localized: .tagActionAdd),
            resolvedActionName: { decision.adds ? String(localized: .tagActionAdd) : String(localized: .tagActionRemove) }
        ) { database in
            let states = try await database.tagAssignmentStates(videoIDs: videoIDs, tags: tags)
            decision.adds = states[tag.id] != .on
            try await database.setTagAssignment(tagID: tag.id, videoIDs: videoIDs, enabled: decision.adds)
        } completion: { succeeded in
            completion(succeeded ? decision.adds : nil)
        }
    }

    func tagAssignmentStates(videoIDs: [String], completion: @escaping ([String: TagAssignmentState]) -> Void) {
        let tags = self.tags
        Task {
            let states = (try? await database.tagAssignmentStates(videoIDs: videoIDs, tags: tags)) ?? [:]
            completion(states)
        }
    }

    func recentlyAssignedTagIDs() async -> [String] {
        (try? await database.recentlyAssignedTagIDs(libraryID: LibraryRecord.primaryID)) ?? []
    }

    func undoLastMutation() {
        guard canUndoLastMutation else { return }
        let undoneTagMutation: Bool
        if case .tag = lastUndoMutation { undoneTagMutation = true } else { undoneTagMutation = false }
        undoManager.undo()
        if undoneTagMutation { lastUndoMutation = nil }
    }

    /// Whether this tag change is still the one the next undo would revert, possibly once queued work finishes.
    func isLatestUndoableTagMutation(_ id: TagMutationUndoID) -> Bool {
        guard case .tag(let lastID) = lastUndoMutation else { return false }
        return lastID == id && undoManager.canUndo
    }

    /// Undoes this tag change, after any tag work queued behind it, unless that work replaced it.
    func undoTagMutation(_ id: TagMutationUndoID) {
        guard isLatestUndoableTagMutation(id) else { return }
        guard pendingTagMutationCount == 0 else {
            Task { [weak self] in
                while let self, self.pendingTagMutationCount > 0, let task = self.tagMutationTask {
                    await task.value
                }
                self?.undoTagMutation(id)
            }
            return
        }
        undoLastMutation()
    }

    func discardVideoRemovalUndo() {
        guard case .videoRemoval = lastUndoMutation else { return }
        invalidateUndoHistory()
    }

    private func restoreRemovedVideos(_ snapshot: VideoRemovalSnapshot) {
        let previousTask = tagMutationTask
        pendingTagMutationCount += 1
        tagMutationTask = Task { [weak self] in
            _ = await previousTask?.value
            guard let self else { return }
            defer { pendingTagMutationCount -= 1 }
            do {
                let restoredVideoIDs = try await database.restoreVideos(snapshot)
                do {
                    try await refreshResolvedVideoURLs(onlyVideoIDs: Set(restoredVideoIDs))
                    try await refreshTags(libraryID: LibraryRecord.primaryID)
                    try await refreshVisibleVideosNow()
                    onTagAssignmentsChanged?()
                } catch {
                    AppLogger.database.error(
                        "Video removal undo refresh failed with category: \(String(describing: type(of: error)), privacy: .public)"
                    )
                    onOperationError?(String(localized: .errorRestoreRefresh))
                }
                undoManager.removeAllActions()
                lastUndoMutation = nil
                onVideoRemovalRestored?(restoredVideoIDs)
                // A thumbnail may have been cleared or pruned while the videos were removed;
                // processing recreates only the missing ones.
                var restoredVideos: [VideoRecord] = []
                for id in restoredVideoIDs {
                    if let video = try? await database.fetchVideo(id: id) { restoredVideos.append(video) }
                }
                startMediaProcessing(videos: restoredVideos)
            } catch {
                undoManager.removeAllActions()
                installVideoRemovalUndo(snapshot)
                AppLogger.database.error("Video removal undo failed with category: \(String(describing: type(of: error)), privacy: .public)")
                onOperationError?(String(localized: .errorRestore))
            }
        }
    }

    /// Drops what is known about removed videos' files without checking any file again.
    private func forgetResolvedAccess(videoIDs: Set<String>) {
        guard videoIDs.isEmpty == false else { return }
        for id in videoIDs {
            resolvedVideoURLs.removeValue(forKey: id)
            cloudPlaceholderURLs.removeValue(forKey: id)
            lastKnownVideoPaths.removeValue(forKey: id)
            offlineSourceNameByVideoID.removeValue(forKey: id)
            accessLostSourceNameByVideoID.removeValue(forKey: id)
        }
        relocationConflictVideoIDs.subtract(videoIDs)
        // A file added back later gets a new record; a watch or conflict mark left for the old one
        // would hide it.
        let droppedWatchKeys = watchedRelocations.filter { videoIDs.contains($0.value.location.videoID) }.keys
        for key in droppedWatchKeys {
            watchedRelocations.removeValue(forKey: key)
            relocationConflictPaths.remove(key)
        }
        let candidateCount = recoveryCandidates.count
        recoveryCandidates.removeAll { videoIDs.contains($0.id) }
        if recoveryCandidates.count != candidateCount, recoveryTask == nil {
            recoveryStatus.candidateCount = recoveryCandidates.count
            publishRecoveryStatus()
        }
    }

    private func registerVideoRemovalUndo(_ snapshot: VideoRemovalSnapshot) {
        invalidateUndoHistory()
        installVideoRemovalUndo(snapshot)
    }

    private func installVideoRemovalUndo(_ snapshot: VideoRemovalSnapshot) {
        lastUndoMutation = .videoRemoval(snapshot)
        undoManager.registerUndo(withTarget: self) { target in
            target.restoreRemovedVideos(snapshot)
        }
        undoManager.setActionName(
            snapshot.videos.count > 1
                ? String(localized: .videoUndoActionMultiple)
                : String(localized: .videoUndoActionSingle)
        )
    }

    private func invalidateUndoHistoryUnlessVideoRemoval() {
        if case .videoRemoval = lastUndoMutation { return }
        invalidateUndoHistory()
    }

    private func invalidateUndoHistory() {
        let discardedRemoval: VideoRemovalSnapshot?
        if case let .videoRemoval(snapshot) = lastUndoMutation {
            discardedRemoval = snapshot
        } else {
            discardedRemoval = nil
        }
        let discardedMerges: [VideoMergeSnapshot]
        if case let .duplicateMerge(snapshots) = lastUndoMutation {
            discardedMerges = snapshots
        } else {
            discardedMerges = []
        }
        undoManager.removeAllActions()
        lastUndoMutation = nil
        if discardedMerges.isEmpty == false {
            cleanupDiscardedMerges(discardedMerges)
        }
        if let discardedRemoval {
            onVideoRemovalUndoDiscarded?()
            cleanupDiscardedRemoval(discardedRemoval)
        }
    }

    private func cleanupDiscardedRemoval(_ snapshot: VideoRemovalSnapshot) {
        let database = self.database
        let mediaService = self.mediaService
        let previousCleanupTask = artifactCleanupTask
        artifactCleanupTask = Task { [weak self] in
            _ = await previousCleanupTask?.value
            do {
                var removableThumbnailIDs: [String] = []
                for video in snapshot.videos {
                    if try await database.fetchVideo(id: video.id) == nil,
                       let thumbnailID = video.thumbnailID {
                        removableThumbnailIDs.append(thumbnailID)
                    }
                }
                try await mediaService?.removeThumbnails(identifiers: removableThumbnailIDs)
                let sourceIDs = snapshot.locations.map(\.sourceID)
                let removedSourceIDs = try await database.removeUnreferencedSourceAuthorizations(
                    candidateIDs: sourceIDs
                )
                for sourceID in removedSourceIDs { self?.disconnectSource(sourceID) }
            } catch {
                AppLogger.library.error(
                    "Removed video cleanup failed with category: \(String(describing: type(of: error)), privacy: .public)"
                )
            }
        }
    }

    private func connect(sourceID: String, url: URL) throws {
        if sourceURLs[sourceID]?.standardizedFileURL == url.standardizedFileURL,
           resources[sourceID] != nil { return }
        resources.removeValue(forKey: sourceID)
        sourceScopeGenerations.removeValue(forKey: sourceID)
        sourceURLs.removeValue(forKey: sourceID)
        guard let resource = SecurityScopedResource(url: url) else {
            throw CocoaError(.fileReadNoPermission)
        }
        resources[sourceID] = resource
        sourceScopeGenerations[sourceID] = UUID()
        sourceURLs[sourceID] = url
        knownSourceURLs[sourceID] = url
        updateWatcher(sourceID: sourceID, url: url)
    }

    private func updateWatcher(sourceID: String, url: URL) {
        let watchURL = url.hasDirectoryPath ? url : url.deletingLastPathComponent()
        let watchPath = watchURL.standardizedFileURL.path
        let previousPath = sourceWatchPaths.updateValue(watchPath, forKey: sourceID)
        if let previousPath,
           previousPath != watchPath,
           sourceWatchPaths.values.contains(previousPath) == false {
            watchersByPath.removeValue(forKey: previousPath)?.stop()
            watcherGenerations.removeValue(forKey: previousPath)
            relocationEvents.removeValue(forKey: previousPath)
        }
        guard watchersByPath[watchPath] == nil else { return }
        let generation = UUID()
        watcherGenerations[watchPath] = generation
        let watcher = FSEventsWatcher { [weak self] events in
            Task { @MainActor [weak self] in
                guard let self, watcherGenerations[watchPath] == generation else { return }
                if sourceWatchPaths.contains(where: { id, path in
                    path == watchPath && sourceScansDescendants[id] == false &&
                    sourceURLs[id]?.hasDirectoryPath == true
                }) {
                    let now = ContinuousClock().now
                    if recoveryTask != nil {
                        relocationEvents[watchPath, default: IndexedRelocationHints()].holdForRecovery(at: now)
                    }
                    relocationEvents[watchPath, default: IndexedRelocationHints()].append(events, now: now)
                }
                scheduleMaintenance()
            }
        }
        watchersByPath[watchPath] = watcher
        watcher.start(watching: watchURL)
    }

    private func disconnectSource(_ sourceID: String) {
        resources.removeValue(forKey: sourceID)
        sourceScopeGenerations.removeValue(forKey: sourceID)
        sourceURLs.removeValue(forKey: sourceID)
        knownSourceURLs.removeValue(forKey: sourceID)
        sourceBookmarks.removeValue(forKey: sourceID)
        sourceDisplayNames.removeValue(forKey: sourceID)
        sourceScansDescendants.removeValue(forKey: sourceID)
        sourceScanPolicyExplicit.removeValue(forKey: sourceID)
        guard let watchPath = sourceWatchPaths.removeValue(forKey: sourceID),
              sourceWatchPaths.values.contains(watchPath) == false else { return }
        watchersByPath.removeValue(forKey: watchPath)?.stop()
        relocationEvents.removeValue(forKey: watchPath)
        watcherGenerations.removeValue(forKey: watchPath)
    }

    private func resetRuntimeSourceConnections() {
        resources.removeAll()
        sourceScopeGenerations.removeAll()
        sourceURLs.removeAll()
        for watcher in watchersByPath.values {
            watcher.stop()
        }
        watchersByPath.removeAll()
        sourceWatchPaths.removeAll()
        watchedRelocations.removeAll()
        relocationEvents.removeAll()
        watcherGenerations.removeAll()
        relocationConflictPaths.removeAll()
        relocationConflictVideoIDs.removeAll()
    }

    private func makeBookmark(for url: URL) throws -> Data {
        try url.bookmarkData(
            options: [.withSecurityScope, .securityScopeAllowOnlyReadAccess],
            includingResourceValuesForKeys: nil,
            relativeTo: nil
        )
    }

    private func prepareImportSource(
        for root: VideoImportRoot,
        requestIndex: Int,
        forceNewSource: Bool = false
    ) throws -> PendingImportSource {
        let url = root.url
        let existingSourceID = forceNewSource
            ? nil
            : knownSourceURLs.first {
                $0.value.standardizedFileURL == url.standardizedFileURL
            }?.key
        let sourceID = existingSourceID ?? UUID().uuidString

        let isTemporarilyAccessing = url.startAccessingSecurityScopedResource()
        defer {
            if isTemporarilyAccessing {
                url.stopAccessingSecurityScopedResource()
            }
        }

        let bookmark: Data
        do {
            bookmark = try makeBookmark(for: url)
        } catch {
            let nsError = error as NSError
            AppLogger.library.error(
                "Import bookmark creation failed with domain: \(nsError.domain, privacy: .public), code: \(nsError.code, privacy: .public), temporary access: \(isTemporarilyAccessing, privacy: .public)"
            )
            throw error
        }

        let authorizedURL: URL
        do {
            var isStale = false
            authorizedURL = try URL(
                resolvingBookmarkData: bookmark,
                options: [.withSecurityScope, .withoutUI],
                relativeTo: nil,
                bookmarkDataIsStale: &isStale
            )
        } catch {
            AppLogger.library.error(
                "Import bookmark resolution failed with category: \(String(describing: type(of: error)), privacy: .public)"
            )
            throw error
        }

        do {
            try connect(sourceID: sourceID, url: authorizedURL)
        } catch {
            AppLogger.library.error(
                "Import scoped access failed with category: \(String(describing: type(of: error)), privacy: .public)"
            )
            throw error
        }

        sourceBookmarks[sourceID] = bookmark
        return PendingImportSource(
            id: sourceID,
            url: authorizedURL,
            bookmark: bookmark,
            isNew: existingSourceID == nil,
            kind: root.kind,
            requestIndex: requestIndex
        )
    }

    private func verifyOriginalRecoveryPath(file: URL, recordedPath: String, root: URL,
                                            retaining scopes: [SecurityScopedResource],
                                            allowExactFileScope: Bool = false) async throws -> Bool {
        guard !scopes.isEmpty else { return false }
        let present = try await recoveryReadBudget.run(retaining: scopes) {
            try Task.checkCancellation()
            return try OriginalRecoveryExistence.isRecordedFilePresent(file, recordedPath: recordedPath, inside: root,
                allowExactFileScope: allowExactFileScope)
        }
        try Task.checkCancellation()
        return present
    }

    private func restoreAccessibleProtectedVideos() async throws {
        let locations = try await database.fetchVideoLocations(includeUnavailable: true)
        let trash = TrashDirectories()
        var restoredIDs = Set(resolvedVideoURLs.keys).union(cloudPlaceholderURLs.keys)
        // Only previously lost positions are checked. Healthy positions keep normal startup behavior.
        for location in locations where location.requiresRecoveryVerification {
            try Task.checkCancellation()
            guard !restoredIDs.contains(location.videoID), let path = location.lastKnownPath,
                  let video = try await database.fetchVideo(id: location.videoID),
                  video.availability == .available else { continue }
            let file = URL(fileURLWithPath: path).standardizedFileURL
            guard !Self.isURLInTrash(file, trash: trash), !Self.isOnUnmountedExternalVolume(file) else { continue }
            let scopes = sourceURLs.filter { id, root in
                let normalizedRoot = root.standardizedFileURL
                return resources[id] != nil && (normalizedRoot == file || Self.isURL(file, inside: normalizedRoot))
            }.sorted { left, right in
                if left.value.pathComponents.count != right.value.pathComponents.count {
                    return left.value.pathComponents.count > right.value.pathComponents.count
                }
                return left.key < right.key
            }
            for (sourceID, root) in scopes {
                guard let resource = resources[sourceID], let generation = sourceScopeGenerations[sourceID],
                      let relativePath = RecoveryScope.recordedRelativePath(file: file, inside: root,
                        checkResolvedPaths: false, allowExactFileScope: true) else { continue }
                do {
                    // Do not memoize absence: a later normal availability pass may see the vnode again.
                    guard try await verifyOriginalRecoveryPath(file: file, recordedPath: path, root: root,
                        retaining: [resource], allowExactFileScope: relativePath.isEmpty) else { continue }
                    try Task.checkCancellation()
                    guard sourceScopeGenerations[sourceID] == generation else { continue }
                    recoveredMediaExclusions.beginAutomaticRecovery(video.id)
                    defer { recoveredMediaExclusions.finishAutomaticRecovery(video.id) }
                    guard try await database.restoreOriginalPathAccess(videoID: video.id, recordedPath: path,
                        relativePath: relativePath, toSourceID: sourceID,
                        authorizedFilePath: relativePath.isEmpty ? root.path : nil) else { continue }
                    excludeRecoveredMedia(id: video.id)
                    restoredIDs.insert(video.id)
                    break
                } catch is CancellationError { throw CancellationError() }
                catch is RecoveryReadDeferral { continue }
                catch {
                    AppLogger.library.notice("Automatic recovery left a video pending access")
                }
            }
        }
    }

    private func scheduleIndexedRelocationCapture(
        locations: [VideoLocationRecord], resolved: [String: URL], cloud: Set<String>
    ) {
        guard recoveryTask == nil else { return }
        relocationCaptureTask?.cancel()
        relocationCaptureTask = Task(priority: .utility) { [weak self] in
            await self?.captureIndexedRelocations(locations: locations, resolved: resolved, cloud: cloud)
        }
    }

    private func captureIndexedRelocations(
        locations: [VideoLocationRecord], resolved: [String: URL], cloud: Set<String>
    ) async {
        for location in locations where !location.requiresRecoveryVerification && !cloud.contains(location.videoID) {
            guard !Task.isCancelled, recoveryTask == nil else { return }
            guard sourceScansDescendants[location.sourceID] == false,
                  let root = sourceURLs[location.sourceID], root.hasDirectoryPath,
                  let scope = resources[location.sourceID],
                  let generation = sourceScopeGenerations[location.sourceID],
                  let path = location.lastKnownPath, let file = resolved[location.videoID],
                  file.path == path else { continue }
            let key = location.sourceID + "|" + path
            if watchedRelocations[key]?.generation == generation { continue }
            guard let observed = try? await relocationReadBudget.run(retaining: [scope], {
                IndexedFileIdentity.read(at: file, inside: root)
            }), !Task.isCancelled, recoveryTask == nil,
                sourceScopeGenerations[location.sourceID] == generation else { continue }
            watchedRelocations[key] = WatchedRelocation(location: location, generation: generation, identity: observed)
        }
        guard !Task.isCancelled, recoveryTask == nil else { return }
        let indexedPaths = Set(locations.compactMap { location in
            location.lastKnownPath.map { location.sourceID + "|" + $0 }
        })
        watchedRelocations = watchedRelocations.filter {
            indexedPaths.contains($0.key) &&
            sourceScopeGenerations[$0.value.location.sourceID] == $0.value.generation
        }
        relocationConflictPaths.formIntersection(watchedRelocations.keys)
    }

    private func processIndexedRelocations() async throws {
        let clock = ContinuousClock()
        // Do not drain across awaits: maintenance can be canceled/restarted and
        // the second half of a rename can arrive in a later callback.
        for (key, old) in Array(watchedRelocations) {
            try Task.checkCancellation()
            let sourceID = old.location.sourceID
            guard let path = old.location.lastKnownPath,
                  sourceScopeGenerations[sourceID] == old.generation,
                  sourceScansDescendants[sourceID] == false,
                  let root = sourceURLs[sourceID], root.hasDirectoryPath,
                  let scope = resources[sourceID],
                  let watch = sourceWatchPaths[sourceID], let epoch = watcherGenerations[watch],
                  let hints = relocationEvents[watch]?.retained(at: clock.now),
                  !hints.contains(where: \.invalidatesLivePairing)
            else { continue }
            let file = URL(fileURLWithPath: path)
            if hints.contains(where: { $0.path == path && $0.fileID != nil && $0.fileID != old.identity.inode }),
               let current = try? await relocationReadBudget.run(retaining: [scope], {
                   IndexedFileIdentity.read(at: file, inside: root)
               }), current != old.identity, watcherGenerations[watch] == epoch,
               sourceScopeGenerations[sourceID] == old.generation {
                try Task.checkCancellation()
                // Positive evidence of replacement in this session. Keep the
                // database intact and let the existing explicit Relink UI handle it.
                relocationConflictPaths.insert(key)
                continue
            }
            guard hints.contains(where: { $0.path == path && $0.fileID == old.identity.inode && $0.isDirectFileRename })
            else { continue }
            let destination: URL?
            do {
                destination = try await relocationReadBudget.run(retaining: [scope]) {
                    guard IndexedFileIdentity.oldEntryAbsentForLiveMove(at: file, inside: root) else { return nil }
                    return IndexedMoveHint.destination(events: hints, oldPath: path, identity: old.identity, root: root) {
                        IndexedFileIdentity.read(at: $0, inside: root)
                    }
                }
            } catch is CancellationError { throw CancellationError() }
            catch { continue }
            guard let target = destination, sourceScopeGenerations[sourceID] == old.generation,
                  watcherGenerations[watch] == epoch,
                  let latestHints = relocationEvents[watch]?.retained(at: clock.now),
                  IndexedMoveHint.destination(events: latestHints, oldPath: path, identity: old.identity,
                      root: root, currentIdentity: { $0 == target ? old.identity : nil }) == target,
                  let relative = RecoveryScope.recordedRelativePath(file: target, inside: root, checkResolvedPaths: false)
            else { continue }
            // Last recheck before the database actor. This is best effort across
            // the filesystem/SQLite boundary; a later event must be checked again.
            let stillExact: Bool
            do {
                stillExact = try await relocationReadBudget.run(retaining: [scope]) {
                    IndexedFileIdentity.oldEntryAbsentForLiveMove(at: file, inside: root) &&
                    IndexedFileIdentity.read(at: target, inside: root) == old.identity
                }
            } catch is CancellationError { throw CancellationError() }
            catch { continue }
            try Task.checkCancellation()
            guard stillExact, sourceScopeGenerations[sourceID] == old.generation,
                  watcherGenerations[watch] == epoch,
                  let finalHints = relocationEvents[watch]?.retained(at: clock.now),
                  IndexedMoveHint.destination(events: finalHints, oldPath: path, identity: old.identity,
                      root: root, currentIdentity: { $0 == target ? old.identity : nil }) == target else { continue }
            if try await database.moveIndexedVideoLocation(old.location, to: target.path,
                    relativePath: relative, identity: old.identity) {
                watchedRelocations.removeValue(forKey: key)
                relocationConflictPaths.remove(key)
                watchedRelocations[sourceID + "|" + target.path] = WatchedRelocation(
                    location: VideoLocationRecord(videoID: old.location.videoID, sourceID: sourceID,
                        relativePath: relative, fallbackPathKey: fallbackPathKey(for: target),
                        volumeIdentifier: old.location.volumeIdentifier, lastKnownPath: target.path),
                    generation: old.generation, identity: old.identity)
            }
            // A rename prefix, dropped batch or provider ambiguity never writes
            // an unavailable/missing state; the original recorded path is preserved.
        }
    }

    private func scheduleMaintenance() {
        guard !isRestoringLibrary,
              maintenanceReplay.shouldSchedule(recovering: recoveryTask != nil) else { return }
        maintenanceDebounceTask?.cancel()
        maintenanceDebounceTask = Task { [weak self] in
            do {
                try await Task.sleep(nanoseconds: 1_000_000_000)
                guard let self else { return }
                maintenanceDebounceTask = nil
                startMaintenance()
            } catch {}
        }
    }

    private func startMaintenance() {
        guard !isRestoringLibrary,
              maintenanceReplay.shouldSchedule(recovering: recoveryTask != nil),
              importTask == nil, relinkTask == nil else { return }
        maintenanceTask?.cancel()
        let discovery = self.discovery
        let database = self.database
        let generation = UUID()
        maintenanceGeneration = generation
        maintenanceTask = Task(priority: .utility) { [weak self] in
            guard let self else { return }
            defer {
                if maintenanceGeneration == generation {
                    maintenanceGeneration = nil
                    maintenanceTask = nil
                }
            }
            do {
                await refreshSourceURLsFromBookmarks()
                try await processIndexedRelocations()
                try await refreshResolvedVideoURLs()
                try await restoreAccessibleProtectedVideos()
                try await refreshResolvedVideoURLs()
                let sources = sourceURLs.filter { reachableSourceIDs.contains($0.key) }
                guard sources.isEmpty == false else {
                    try await refreshTags(libraryID: LibraryRecord.primaryID)
                    try await refreshVisibleVideosNow()
                    return
                }
                var discoveredVideosBySource: [String: [DiscoveredVideo]] = [:]
                for sourceID in sources.keys.sorted() {
                    guard let url = sources[sourceID] else { continue }
                    // A recovered ancestor is an access grant, not opt-in to enumerate its tree.
                    guard sourceScansDescendants[sourceID] == true || !url.hasDirectoryPath else { continue }
                    do {
                        let discoveryTask = Task.detached(priority: .utility) {
                            try discovery.discoverVideoResult(at: url)
                        }
                        let discoveryResult = try await withTaskCancellationHandler {
                            try await discoveryTask.value
                        } onCancel: {
                            discoveryTask.cancel()
                        }
                        if discoveryResult.failedCount == 0 {
                            discoveredVideosBySource[sourceID] = discoveryResult.videos
                        }
                    } catch is CancellationError {
                        throw CancellationError()
                    } catch {
                        AppLogger.library.error(
                            "Source maintenance discovery failed with category: \(String(describing: type(of: error)), privacy: .public)"
                        )
                    }
                }
                try Task.checkCancellation()
                let result = try await database.reconcileSources(
                    discoveredVideosBySource: discoveredVideosBySource
                )
                try Task.checkCancellation()
                try await refreshResolvedVideoURLs()
                try await refreshTags(libraryID: LibraryRecord.primaryID)
                try await refreshVisibleVideosNow()
                if result.deletedThumbnailIDs.isEmpty == false {
                    try? await mediaService?.removeThumbnails(identifiers: result.deletedThumbnailIDs)
                }
                // Exact-content recovery can preserve all metadata while the JPEG cache is absent.
                // Queue accessible records for the background needsProcessing check as well.
                let videos = try await database.fetchVideos(libraryID: LibraryRecord.primaryID)
                startMediaProcessing(videos: await mediaService?.videosNeedingProcessing(videos) ?? videos)
                AppLogger.library.notice("Silent source maintenance completed")
            } catch is CancellationError {
                return
            } catch {
                AppLogger.library.error("Silent source maintenance failed with category: \(String(describing: type(of: error)), privacy: .public)")
            }
        }
    }

    private func refreshSourceURLsFromBookmarks() async {
        let bookmarks = sourceBookmarks
        for (sourceID, bookmark) in bookmarks where bookmark.isEmpty == false {
            var phase = "resolve"
            do {
                var isStale = false
                let resolvedURL = try URL(
                    resolvingBookmarkData: bookmark,
                    options: [.withSecurityScope, .withoutUI, .withoutMounting],
                    relativeTo: nil,
                    bookmarkDataIsStale: &isStale
                )
                let locationChanged = knownSourceURLs[sourceID]?.standardizedFileURL != resolvedURL.standardizedFileURL
                let needsConnection = resources[sourceID] == nil
                guard locationChanged || isStale || needsConnection else { continue }
                knownSourceURLs[sourceID] = resolvedURL
                phase = "activate"
                try connect(sourceID: sourceID, url: resolvedURL)
                phase = "refresh"
                let refreshedBookmark = isStale ? try makeBookmark(for: resolvedURL) : bookmark
                sourceBookmarks[sourceID] = refreshedBookmark
                sourceDisplayNames[sourceID] = resolvedURL.lastPathComponent
                phase = "persist"
                try await database.saveSourceAuthorization(SourceAuthorizationRecord(
                    id: sourceID,
                    libraryID: LibraryRecord.primaryID,
                    displayName: resolvedURL.lastPathComponent,
                    rootBookmarkData: refreshedBookmark,
                    createdAt: Date(),
                    scansDescendants: sourceScansDescendants[sourceID] ?? false,
                    scanPolicyExplicit: sourceScanPolicyExplicit[sourceID] ?? true
                ))
            } catch {
                let failure = error as NSError
                let standardDomains = [NSCocoaErrorDomain, NSPOSIXErrorDomain, NSOSStatusErrorDomain]
                let domain = standardDomains.contains(failure.domain) ? failure.domain : "other"
                AppLogger.library.error(
                    "Source bookmark refresh failed: phase=\(phase, privacy: .public), domain=\(domain, privacy: .public), code=\(failure.code, privacy: .public)"
                )
            }
        }
    }

    /// Works out where every video's file is and whether it can be opened. That reads each file's
    /// state on disk, which takes seconds in a large library; `onlyVideoIDs` limits it to videos
    /// whose records just changed, such as ones an undo brought back, and keeps what is known about
    /// the rest.
    private func refreshResolvedVideoURLs(onlyVideoIDs scope: Set<String>? = nil) async throws {
        var locations = try await database.fetchVideoLocations()
        var allLocations = try await database.fetchVideoLocations(includeUnavailable: true)
        if let scope {
            locations = locations.filter { scope.contains($0.videoID) }
            allLocations = allLocations.filter { scope.contains($0.videoID) }
        }
        let knownURLs = knownSourceURLs
        let activeSourceIDs = Set(resources.keys)
        let authorizedSourceIDs = Set(sourceBookmarks.keys)
        let displayNames = sourceDisplayNames
        let conflicts = relocationConflictPaths
        let usableLocations = locations.filter { location in
            guard let path = location.lastKnownPath else { return true }
            return !conflicts.contains(location.sourceID + "|" + path)
        }
        let usableCloudLocations = allLocations.filter { location in
            guard let path = location.lastKnownPath else { return true }
            return !conflicts.contains(location.sourceID + "|" + path)
        }
        let resolution = await Task.detached(priority: .utility) {
            Self.resolveVideoAccess(
                locations: usableLocations,
                cloudCandidateLocations: usableCloudLocations,
                sourceURLs: knownURLs,
                activeSourceIDs: activeSourceIDs,
                authorizedSourceIDs: authorizedSourceIDs,
                sourceDisplayNames: displayNames
            )
        }.value
        try Task.checkCancellation()
        let lostLocations = locations.filter {
            !$0.requiresRecoveryVerification && !activeSourceIDs.contains($0.sourceID)
                && resolution.accessLostSourceNames[$0.videoID] != nil
        }
        restorePhase = "locations.protect-lost"
        try await database.protectLostLocations(lostLocations)
        restorePhase = "locations.backfill-fallback-keys"
        try await database.backfillVideoLocationFallbackKeys(resolution.fallbackUpdates)
        restorePhase = "locations.confirm-missing"
        try await database.confirmMissingLocations(resolution.confirmedMissingLocations)
        try Task.checkCancellation()
        let conflictVideoIDs = Set(locations.compactMap { location -> String? in
            guard resolution.resolvedURLs[location.videoID] == nil,
                  resolution.cloudPlaceholderURLs[location.videoID] == nil,
                  let path = location.lastKnownPath,
                  conflicts.contains(location.sourceID + "|" + path) else { return nil }
            return location.videoID
        })
        let lastKnownCandidates = allLocations
        let lastKnownResolution = await Task.detached(priority: .utility) {
            Self.resolveLastKnownVideoPaths(locations: lastKnownCandidates, sourceURLs: knownURLs)
        }.value
        restorePhase = "locations.update-last-known-paths"
        try await database.updateVideoLocationLastKnownPaths(lastKnownResolution.updates)
        if let scope {
            forgetResolvedAccess(videoIDs: scope)
            resolvedVideoURLs.merge(resolution.resolvedURLs) { _, new in new }
            cloudPlaceholderURLs.merge(resolution.cloudPlaceholderURLs) { _, new in new }
            relocationConflictVideoIDs.formUnion(conflictVideoIDs)
            lastKnownVideoPaths.merge(lastKnownResolution.paths) { _, new in new }
            offlineSourceNameByVideoID.merge(resolution.offlineSourceNames) { _, new in new }
            accessLostSourceNameByVideoID.merge(resolution.accessLostSourceNames) { _, new in new }
            if recoveryTask == nil {
                // Relocation watching covers the whole library at once; files already watched are
                // not read again, so this reads only the videos in scope.
                let everyLocation = try await database.fetchVideoLocations()
                scheduleIndexedRelocationCapture(
                    locations: everyLocation, resolved: resolvedVideoURLs, cloud: Set(cloudPlaceholderURLs.keys)
                )
            }
            return
        }
        resolvedVideoURLs = resolution.resolvedURLs
        cloudPlaceholderURLs = resolution.cloudPlaceholderURLs
        relocationConflictVideoIDs = conflictVideoIDs
        lastKnownVideoPaths = lastKnownResolution.paths
        offlineSourceNameByVideoID = resolution.offlineSourceNames
        accessLostSourceNameByVideoID = resolution.accessLostSourceNames
        reachableSourceIDs = resolution.reachableSourceIDs
        if recoveryTask == nil {
            scheduleIndexedRelocationCapture(locations: locations, resolved: resolvedVideoURLs, cloud: Set(cloudPlaceholderURLs.keys))
            drainReadyDeferredMedia()
        }
    }

    nonisolated private static func resolveLastKnownVideoPaths(
        locations: [VideoLocationRecord],
        sourceURLs: [String: URL]
    ) -> (paths: [String: String], updates: [VideoLocationLastKnownPathUpdate]) {
        let trash = TrashDirectories()
        func isURLInTrash(_ url: URL) -> Bool { Self.isURLInTrash(url, trash: trash) }
        func isFolderInTrash(_ url: URL) -> Bool { trash.folder(url, isInTrash: isURLInTrash) }
        var paths: [String: String] = [:]
        var updates: [VideoLocationLastKnownPathUpdate] = []
        for location in locations {
            let components = location.relativePath.split(separator: "/")
            guard components.contains("..") == false else { continue }
            let sourceURL = sourceURLs[location.sourceID]?.standardizedFileURL
            if location.requiresRecoveryVerification, let path = location.lastKnownPath {
                if paths[location.videoID] == nil { paths[location.videoID] = path }
                continue
            }
            if let sourceURL, isFolderInTrash(sourceURL) == false {
                let path = Self.standardizedPath(components, under: sourceURL)
                if paths[location.videoID] == nil { paths[location.videoID] = path }
                if location.lastKnownPath != path {
                    updates.append(VideoLocationLastKnownPathUpdate(
                        videoID: location.videoID,
                        sourceID: location.sourceID,
                        relativePath: location.relativePath,
                        lastKnownPath: path
                    ))
                }
            } else if paths[location.videoID] == nil,
                      let lastKnownPath = location.lastKnownPath,
                      lastKnownPath.isEmpty == false,
                      isURLInTrash(URL(fileURLWithPath: lastKnownPath)) == false {
                paths[location.videoID] = lastKnownPath
            }
        }
        return (paths, updates)
    }

    nonisolated static func presumeVideoAccess(
        locations: [VideoLocationRecord],
        sourceURLs: [String: URL],
        activeSourceIDs: Set<String>,
        authorizedSourceIDs: Set<String>,
        sourceDisplayNames: [String: String]
    ) -> PresumedVideoAccess {
        let mounts = MountedVolumeNames()
        let trash = TrashDirectories()
        let mountedVolumeIdentifiers = mountedVolumeIdentifiers()
        var presentVideoIDs = Set<String>()
        var fileURLs: [String: URL] = [:]
        var offline: [String: String] = [:]
        var accessLost: [String: String] = [:]
        for location in locations {
            let name = sourceDisplayNames[location.sourceID]
                ?? sourceURLs[location.sourceID]?.lastPathComponent ?? ""
            if location.requiresRecoveryVerification {
                if let path = location.lastKnownPath,
                   isOnUnmountedExternalVolume(URL(fileURLWithPath: path), mounts: mounts) {
                    offline[location.videoID] = sourceDisplayNames[location.sourceID] ?? ""
                } else {
                    accessLost[location.videoID] = sourceDisplayNames[location.sourceID] ?? ""
                }
                continue
            }
            let components = location.relativePath.split(separator: "/")
            guard components.contains("..") == false else { continue }
            let rootURL = sourceURLs[location.sourceID]
            let volumeIsOffline = isVolumeOffline(
                location, rootURL: rootURL,
                mountedVolumeIdentifiers: mountedVolumeIdentifiers, mounts: mounts
            )
            if activeSourceIDs.contains(location.sourceID), volumeIsOffline == false {
                presentVideoIDs.insert(location.videoID)
                // Only an address for the file; nothing is read until the check that follows.
                if fileURLs[location.videoID] == nil, let rootURL,
                   trash.folder(rootURL, isInTrash: { isURLInTrash($0, trash: trash) }) == false,
                   mayEnterTrash(components) == false {
                    fileURLs[location.videoID] = components.isEmpty
                        ? rootURL
                        : components.dropLast().reduce(rootURL) {
                            $0.appendingPathComponent(String($1), isDirectory: true)
                        }.appendingPathComponent(String(components[components.count - 1]), isDirectory: false)
                }
            } else if volumeIsOffline {
                offline[location.videoID] = offline[location.videoID] ?? name
            } else if authorizedSourceIDs.contains(location.sourceID) {
                accessLost[location.videoID] = accessLost[location.videoID] ?? name
            }
        }
        return PresumedVideoAccess(
            fileURLs: fileURLs,
            offlineSourceNames: offline.filter { presentVideoIDs.contains($0.key) == false },
            accessLostSourceNames: accessLost.filter {
                presentVideoIDs.contains($0.key) == false && offline[$0.key] == nil
            }
        )
    }

    nonisolated private static func isVolumeOffline(
        _ location: VideoLocationRecord,
        rootURL: URL?,
        mountedVolumeIdentifiers: Set<Data>,
        mounts: MountedVolumeNames
    ) -> Bool {
        if let path = location.lastKnownPath, !path.hasPrefix("/Volumes/") {
            return false
        } else if let volumeIdentifier = location.volumeIdentifier {
            return mountedVolumeIdentifiers.contains(volumeIdentifier) == false
        } else {
            return rootURL.map { isOnUnmountedExternalVolume($0, mounts: mounts) } ?? false
        }
    }

    nonisolated private static func resolveVideoAccess(
        locations: [VideoLocationRecord],
        cloudCandidateLocations: [VideoLocationRecord],
        sourceURLs: [String: URL],
        activeSourceIDs: Set<String>,
        authorizedSourceIDs: Set<String>,
        sourceDisplayNames: [String: String],
        isCloudPlaceholder: (URL) -> Bool = CloudPlaceholderProbe().isPlaceholder(at:)
    ) -> VideoAccessResolution {
        let trash = TrashDirectories()
        func isURLInTrash(_ url: URL) -> Bool { Self.isURLInTrash(url, trash: trash) }
        func isFolderInTrash(_ url: URL) -> Bool { trash.folder(url, isInTrash: isURLInTrash) }
        let mounts = MountedVolumeNames()
        func isOnUnmountedExternalVolume(_ url: URL) -> Bool { Self.isOnUnmountedExternalVolume(url, mounts: mounts) }
        let mountedVolumeIdentifiers = mountedVolumeIdentifiers()
        var resolvedURLs: [String: URL] = [:]
        var offlineCandidates: [String: String] = [:]
        var accessLostCandidates: [String: String] = [:]
        var fallbackUpdates: [VideoLocationFallbackUpdate] = []
        var missingCandidates: [VideoLocationRecord] = []
        var reachableSourceIDs = Set<String>()
        for (sourceID, sourceURL) in sourceURLs
            where activeSourceIDs.contains(sourceID)
                && FileManager.default.fileExists(atPath: sourceURL.path)
                && isURLInTrash(sourceURL) == false {
            reachableSourceIDs.insert(sourceID)
        }

        // An available security scope can expose provider metadata even when fileExists says no
        // or the database still carries an earlier missing observation. This does not restore access.
        var cloudURLs: [String: Set<URL>] = [:]
        for location in cloudCandidateLocations where !location.requiresRecoveryVerification
            && activeSourceIDs.contains(location.sourceID) {
            let components = location.relativePath.split(separator: "/")
            guard let root = sourceURLs[location.sourceID],
                  let url = fileURL(sourceURL: root, relativePath: location.relativePath),
                  !isFolderInTrash(root), !(mayEnterTrash(components) && isURLInTrash(url)),
                  !Self.isOnUnmountedExternalVolume(path: url.path, mounts: mounts),
                  isCloudPlaceholder(url) else { continue }
            cloudURLs[location.videoID, default: []].insert(url)
        }

        for location in locations {
            if location.requiresRecoveryVerification {
                if let path = location.lastKnownPath, isOnUnmountedExternalVolume(URL(fileURLWithPath: path)) {
                    offlineCandidates[location.videoID] = sourceDisplayNames[location.sourceID] ?? ""
                } else {
                    accessLostCandidates[location.videoID] = sourceDisplayNames[location.sourceID] ?? ""
                }
                continue
            }
            let rootURL = sourceURLs[location.sourceID]
            let components = location.relativePath.split(separator: "/")
            guard components.contains("..") == false else { continue }
            let fileURL = rootURL.map { root in
                Self.appending(components, to: root)
            }

            if let fileURL, location.fallbackPathKey == nil {
                fallbackUpdates.append(VideoLocationFallbackUpdate(
                    videoID: location.videoID,
                    sourceID: location.sourceID,
                    relativePath: location.relativePath,
                    fallbackPathKey: fallbackPathKey(for: fileURL)
                ))
            }

            let sourceIsInTrash = rootURL.map(isFolderInTrash) ?? false
            let pathMayEnterTrash = mayEnterTrash(components)
            let volumeIsOffline = isVolumeOffline(
                location, rootURL: rootURL, mountedVolumeIdentifiers: mountedVolumeIdentifiers, mounts: mounts
            )
            if let fileURL,
               activeSourceIDs.contains(location.sourceID),
               sourceIsInTrash == false,
               FileManager.default.fileExists(atPath: fileURL.path),
               (pathMayEnterTrash && isURLInTrash(fileURL)) == false {
                if resolvedURLs[location.videoID] == nil {
                    resolvedURLs[location.videoID] = fileURL
                }
                continue
            }

            if volumeIsOffline == false,
               (sourceIsInTrash && authorizedSourceIDs.contains(location.sourceID))
                || (activeSourceIDs.contains(location.sourceID)
                    && fileURL.map { pathMayEnterTrash ? isURLInTrash($0) : sourceIsInTrash } == true) {
                missingCandidates.append(location)
                continue
            }

            if let fileURL, cloudURLs[location.videoID]?.contains(fileURL.standardizedFileURL) == true {
                continue
            }
            if volumeIsOffline == false,
               location.relativePath.isEmpty,
               activeSourceIDs.contains(location.sourceID),
               rootURL != nil {
                missingCandidates.append(location)
                continue
            }
            if volumeIsOffline == false,
               authorizedSourceIDs.contains(location.sourceID),
               activeSourceIDs.contains(location.sourceID) == false {
                accessLostCandidates[location.videoID] =
                    accessLostCandidates[location.videoID]
                    ?? sourceDisplayNames[location.sourceID]
                    ?? rootURL?.lastPathComponent
                    ?? ""
                continue
            }
            guard volumeIsOffline else { continue }
            offlineCandidates[location.videoID] = offlineCandidates[location.videoID]
                ?? sourceDisplayNames[location.sourceID]
                ?? rootURL?.lastPathComponent
                ?? ""
        }

        let offlineSourceNames = offlineCandidates.filter { resolvedURLs[$0.key] == nil }
        let accessLostSourceNames = accessLostCandidates.filter {
            resolvedURLs[$0.key] == nil && offlineCandidates[$0.key] == nil
        }
        let confirmedMissingLocations = missingCandidates.filter {
            resolvedURLs[$0.videoID] == nil
        }
        return VideoAccessResolution(
            resolvedURLs: resolvedURLs,
            cloudPlaceholderURLs: cloudURLs.reduce(into: [:]) { placeholders, entry in
                let (id, urls) = entry
                if let resolved = resolvedURLs[id] {
                    if urls.contains(resolved.standardizedFileURL) { placeholders[id] = resolved }
                } else if let url = urls.min(by: { $0.path < $1.path }) {
                    placeholders[id] = url
                }
            },
            offlineSourceNames: offlineSourceNames,
            accessLostSourceNames: accessLostSourceNames,
            reachableSourceIDs: reachableSourceIDs,
            fallbackUpdates: fallbackUpdates,
            confirmedMissingLocations: confirmedMissingLocations
        )
    }

    nonisolated private static func mountedVolumeIdentifiers() -> Set<Data> {
        let keys: [URLResourceKey] = [.volumeIdentifierKey]
        let volumeURLs = FileManager.default.mountedVolumeURLs(
            includingResourceValuesForKeys: keys,
            options: []
        ) ?? []
        return Set(volumeURLs.compactMap { url in
            guard let value = try? url.resourceValues(forKeys: Set(keys)).volumeIdentifier else {
                return nil
            }
            return encodedIdentifier(value)
        })
    }

    nonisolated private static func encodedIdentifier(_ value: Any?) -> Data? {
        if let data = value as? Data { return data }
        if let data = value as? NSData { return data as Data }
        if let string = value as? String { return Data(string.utf8) }
        if let number = value as? NSNumber { return Data(number.stringValue.utf8) }
        return nil
    }

    nonisolated private static func isOnUnmountedExternalVolume(
        _ url: URL, mounts: MountedVolumeNames = MountedVolumeNames()
    ) -> Bool {
        isOnUnmountedExternalVolume(path: url.standardizedFileURL.path, mounts: mounts)
    }

    nonisolated private static func isOnUnmountedExternalVolume(path: String, mounts: MountedVolumeNames) -> Bool {
        let components = path.split(separator: "/", maxSplits: 2)
        guard path.hasPrefix("/"), components.count >= 2, components[0] == "Volumes" else { return false }
        return mounts.isMounted(String(components[1])) == false
    }

    nonisolated static func isURLInTrash(_ url: URL, trash: TrashDirectories = TrashDirectories()) -> Bool {
        let candidate = url.standardizedFileURL
        let path = candidate.path
        if let trashPath = trash.directory(for: candidate)?.path, isPath(path, inside: trashPath) {
            return true
        }
        if isPath(path, inside: trash.homeTrash.path) {
            return true
        }
        let components = path.split(separator: "/", maxSplits: 3)
        if components.first == ".Trashes" {
            return true
        }
        return components.count >= 3 && components[0] == "Volumes" && components[2] == ".Trashes"
    }

    /// Whether a file reached from a folder through these path components can be in a Trash the
    /// folder is not in: only through a folder named like one.
    nonisolated private static func mayEnterTrash(_ components: [Substring]) -> Bool {
        components.contains { $0 == ".Trash" || $0 == ".Trashes" }
    }

    nonisolated private static func isPath(_ path: String, inside directory: String) -> Bool {
        path == directory || path.hasPrefix(directory.hasSuffix("/") ? directory : directory + "/")
    }

    nonisolated private static func isURL(_ candidate: URL, inside directory: URL) -> Bool {
        let candidateComponents = candidate.pathComponents
        let directoryComponents = directory.pathComponents
        guard candidateComponents.count >= directoryComponents.count else { return false }
        return Array(candidateComponents.prefix(directoryComponents.count)) == directoryComponents
    }

    nonisolated private static func isDirectoryURL(_ url: URL) -> Bool {
        if let values = try? url.resourceValues(forKeys: [.isDirectoryKey]),
           let isDirectory = values.isDirectory {
            return isDirectory
        }
        return url.hasDirectoryPath
    }

    nonisolated private static func collapsedDirectorySources(
        _ sources: [String: URL]
    ) -> [(String, URL)] {
        let ordered = sources.sorted {
            let leftCount = $0.value.standardizedFileURL.pathComponents.count
            let rightCount = $1.value.standardizedFileURL.pathComponents.count
            if leftCount != rightCount { return leftCount < rightCount }
            return $0.value.path.localizedStandardCompare($1.value.path) == .orderedAscending
        }
        var result: [(String, URL)] = []
        for (sourceID, sourceURL) in ordered {
            let standardizedURL = sourceURL.standardizedFileURL
            if result.contains(where: { isURL(standardizedURL, inside: $0.1) }) {
                continue
            }
            result.append((sourceID, standardizedURL))
        }
        return result
    }

    nonisolated private static func uncoveredFileParentCount(
        sourceURLs: [String: URL],
        scansDescendants: [String: Bool]
    ) -> Int {
        let directoryURLs = sourceURLs.compactMap { sourceID, sourceURL in
            scansDescendants[sourceID] == true && isDirectoryURL(sourceURL)
                ? sourceURL.standardizedFileURL
                : nil
        }
        let parents = sourceURLs.compactMap { sourceID, sourceURL -> URL? in
            guard scansDescendants[sourceID] != true,
                  isDirectoryURL(sourceURL) == false else { return nil }
            let parent = sourceURL.deletingLastPathComponent().standardizedFileURL
            guard directoryURLs.contains(where: { isURL(parent, inside: $0) }) == false else {
                return nil
            }
            return parent
        }
        return Set(parents.map(\.path)).count
    }

    nonisolated private static func fileURL(
        sourceURL: URL,
        relativePath: String
    ) -> URL? {
        let components = relativePath.split(separator: "/")
        guard components.contains("..") == false else { return nil }
        return appending(components, to: sourceURL.standardizedFileURL).standardizedFileURL
    }

    /// The standardized path of a file reached from a standardized folder.
    nonisolated private static func standardizedPath(_ components: [Substring], under root: URL) -> String {
        guard components.contains(".") == false else {
            return appending(components, to: root).standardizedFileURL.path
        }
        let rootPath = root.path
        guard components.isEmpty == false else { return rootPath }
        return (rootPath.hasSuffix("/") ? rootPath : rootPath + "/") + components.joined(separator: "/")
    }

    /// Appends the components of a relative path. Only the last one is looked up on disk to tell a
    /// file from a folder; the ones before it lead to it, so they are folders.
    nonisolated private static func appending(_ components: [Substring], to root: URL) -> URL {
        guard let last = components.last else { return root }
        return components.dropLast().reduce(root) { url, component in
            url.appendingPathComponent(String(component), isDirectory: true)
        }.appendingPathComponent(String(last))
    }

    private func drainReadyDeferredMedia() {
        let readyVideos = deferredMediaVideos.takeReady(
            resolvedURLs: resolvedVideoURLs, excluding: recoveredMediaExclusions.blockedIDs
        )
        if !readyVideos.isEmpty { startMediaProcessing(videos: readyVideos) }
    }

    private func holdProvisionalMedia(_ video: VideoRecord) {
        if recoveredMediaExclusions.isProvisional(video.id) { deferredMediaVideos.hold(video) }
    }

    private func excludeRecoveredMedia(id: String) {
        recoveredMediaExclusions.recordRestored(id)
        pendingMediaVideos.removeValue(forKey: id)
        deferredMediaVideos.remove(id: id)
    }

    /// Reads the media of videos with these file extensions again where it could not be read before,
    /// such as MXF videos once a format extension is installed.
    func retryUnreadMedia(fileExtensions: Set<String>) {
        guard let fileExtensions = unreadMediaRetries.request(
            fileExtensions,
            canRunNow: isRestoringLibrary == false && recoveryTask == nil
        ) else { return }
        let database = self.database
        Task { [weak self] in
            do {
                let videos = try await database.fetchVideosWithUnreadMedia(
                    libraryID: LibraryRecord.primaryID,
                    fileExtensions: fileExtensions
                )
                guard let self, videos.isEmpty == false else { return }
                AppLogger.library.info("Retrying media that could not be read: \(videos.count, privacy: .public)")
                // Recovery holds media work; retry when it finishes.
                guard recoveryTask == nil else {
                    unreadMediaRetries.hold(fileExtensions)
                    return
                }
                mediaRetryVideoIDs.formUnion(videos.map(\.id))
                startMediaProcessing(videos: videos)
            } catch {
                // The format already counts as readable, so keep the retry for the next chance.
                self?.unreadMediaRetries.hold(fileExtensions)
                AppLogger.library.error(
                    "Unread media retry failed with category: \(String(describing: type(of: error)), privacy: .public)"
                )
            }
        }
    }

    private func startMediaProcessing(videos: [VideoRecord], explicitIntent: Bool = false) {
        guard recoveryTask == nil else { return }
        guard let mediaService else { return }
        for video in videos {
            guard recoveredMediaExclusions.admit(video.id, explicitIntent: explicitIntent) else { continue }
            if resolvedVideoURLs[video.id] != nil {
                deferredMediaVideos.remove(id: video.id)
                pendingMediaVideos[video.id] = video
            } else {
                deferredMediaVideos.hold(video)
            }
        }
        guard !pendingMediaVideos.isEmpty else { return }
        guard mediaTask == nil else { return }
        let database = self.database

        mediaTask = Task { [weak self] in
            guard let self else { return }
            defer { mediaTask = nil }
            while !pendingMediaVideos.isEmpty {
                let preferredID = mediaPriorityVideoIDs?().first { pendingMediaVideos[$0] != nil }
                let next = preferredID.flatMap { pendingMediaVideos[$0] } ?? pendingMediaVideos.values.min {
                    if $0.firstIndexedAt != $1.firstIndexedAt { return $0.firstIndexedAt > $1.firstIndexedAt }
                    return $0.id < $1.id
                }
                guard let queued = next else { break }
                pendingMediaVideos.removeValue(forKey: queued.id)
                var generatedThumbnailID: String?
                do {
                    try Task.checkCancellation()
                    guard recoveredMediaExclusions.permitsAutomaticWork(queued.id) else {
                        holdProvisionalMedia(queued)
                        continue
                    }
                    guard let fileURL = resolvedVideoURLs[queued.id] else {
                        deferredMediaVideos.hold(queued)
                        continue
                    }
                    let mediaSnapshot = try await database.mediaProcessingSnapshot(videoID: queued.id,
                            pathKey: fallbackPathKey(for: fileURL))
                    guard recoveredMediaExclusions.permitsAutomaticWork(queued.id) else {
                        holdProvisionalMedia(queued)
                        continue
                    }
                    let isRetry = mediaRetryVideoIDs.remove(queued.id) != nil
                    guard let snapshot = mediaSnapshot else { continue }
                    let needsProcessing = await mediaService.needsProcessing(snapshot.video)
                    guard isRetry || needsProcessing else { continue }
                    guard recoveredMediaExclusions.permitsAutomaticWork(queued.id) else {
                        holdProvisionalMedia(queued)
                        continue
                    }
                    // A selectable URL can still point at an iCloud/File Provider placeholder.
                    guard await mediaService.hasLocalMedia(at: fileURL) else { continue }
                    guard recoveredMediaExclusions.permitsAutomaticWork(queued.id) else {
                        holdProvisionalMedia(queued)
                        continue
                    }
                    let video = snapshot.video
                    let result = await mediaService.process(video: video, fileURL: fileURL)
                    generatedThumbnailID = result.generatedThumbnailID
                    try Task.checkCancellation()
                    let stillSamePath = resolvedVideoURLs[video.id]?.standardizedFileURL == fileURL.standardizedFileURL
                    let updated: VideoRecord?
                    if stillSamePath && recoveredMediaExclusions.permitsAutomaticWork(queued.id) {
                        updated = try await database.commitMediaProcessing(result, expected: snapshot)
                    } else {
                        holdProvisionalMedia(queued)
                        updated = nil
                    }
                    if let updated {
                        generatedThumbnailID = nil // The database now owns this artifact.
                        onVideoChanged?(presentedVideo(updated))
                        if video.duration != updated.duration || video.width != updated.width || video.height != updated.height
                            || video.mediaSourceInfo != updated.mediaSourceInfo || video.metadataStatus != updated.metadataStatus {
                            scheduleMediaFactsRefresh()
                        }
                        if let oldID = video.thumbnailID, oldID != updated.thumbnailID,
                           try await database.isThumbnailReferenced(oldID) == false {
                            try? await mediaService.removeThumbnails(identifiers: [oldID])
                        }
                    } else {
                        if let generatedThumbnailID {
                            try? await mediaService.removeThumbnails(identifiers: [generatedThumbnailID])
                        }
                        generatedThumbnailID = nil
                        // Requeue only a changed, still accessible snapshot, never a removed/protected record.
                        if let latestURL = resolvedVideoURLs[video.id],
                           let latest = try await database.mediaProcessingSnapshot(videoID: video.id,
                             pathKey: fallbackPathKey(for: latestURL)), latest != snapshot,
                           recoveredMediaExclusions.permitsAutomaticWork(video.id) {
                            pendingMediaVideos[video.id] = latest.video
                        }
                    }
                } catch is CancellationError {
                    if let generatedThumbnailID { try? await mediaService.removeThumbnails(identifiers: [generatedThumbnailID]) }
                    return
                } catch {
                    if let generatedThumbnailID { try? await mediaService.removeThumbnails(identifiers: [generatedThumbnailID]) }
                    AppLogger.library.error("Media processing failed with category: \(String(describing: type(of: error)), privacy: .public)")
                }
            }
        }
    }

    private func scheduleMediaFactsRefresh() {
        mediaFactsRefreshTask?.cancel()
        mediaFactsRefreshRevision += 1
        let revision = mediaFactsRefreshRevision
        mediaFactsRefreshTask = Task { [weak self] in
            do {
                try await Task.sleep(nanoseconds: 300_000_000)
                guard let self, mediaFactsRefreshRevision == revision else { return }
                try await refreshVisibleVideosNow()
            } catch is CancellationError {
                return
            } catch {
                AppLogger.database.error(
                    "Media fact refresh failed with category: \(String(describing: type(of: error)), privacy: .public)"
                )
            }
            guard let self, mediaFactsRefreshRevision == revision else { return }
            mediaFactsRefreshTask = nil
        }
    }

    private func refreshTags(libraryID: String) async throws {
        tags = try await database.fetchTags(libraryID: libraryID)
        onTagsChanged?(tags)
    }

    private func refreshCollections(libraryID: String) async throws {
        collections = try await database.fetchCollections(libraryID: libraryID)
        for index in collections.indices {
            let videos = try await database.fetchVideos(libraryID: libraryID, query: collections[index].videoQuery)
            collections[index].videoCount = videos.count
        }
        onCollectionsChanged?(collections)
    }

    private func mutateTags(
        actionName: String,
        resolvedActionName: (() -> String)? = nil,
        operation: @escaping @Sendable (DatabaseStore) async throws -> Void,
        completion: ((Bool) -> Void)? = nil,
        onUndoable: ((TagMutationUndoID) -> Void)? = nil
    ) {
        let database = self.database
        let previousTask = tagMutationTask
        let previousImportTask = importTask
        pendingTagMutationCount += 1
        tagMutationTask = Task { [weak self] in
            _ = await previousTask?.value
            _ = await previousImportTask?.value
            guard let self else { return }
            defer { pendingTagMutationCount -= 1 }
            do {
                let startingRevision = tagStateRevision
                let snapshot = try await database.captureTagState(libraryID: LibraryRecord.primaryID)
                try await operation(database)
                try await refreshTags(libraryID: LibraryRecord.primaryID)
                try await refreshVisibleVideosNow()
                completion?(true)
                onTagAssignmentsChanged?()
                invalidateUndoHistory()
                if tagStateRevision == startingRevision {
                    undoManager.registerUndo(withTarget: self) { target in
                        target.restoreTagState(snapshot)
                    }
                    undoManager.setActionName(resolvedActionName?() ?? actionName)
                    let undoID = TagMutationUndoID()
                    lastUndoMutation = .tag(undoID)
                    onUndoable?(undoID)
                }
            } catch {
                completion?(false)
                AppLogger.database.error("Tag mutation failed with category: \(String(describing: type(of: error)), privacy: .public)")
                onOperationError?(String(localized: .errorTagOperation))
            }
        }
    }

    private func restoreTagState(_ snapshot: TagStateSnapshot) {
        let previousTask = tagMutationTask
        pendingTagMutationCount += 1
        tagMutationTask = Task { [weak self] in
            _ = await previousTask?.value
            guard let self else { return }
            defer { pendingTagMutationCount -= 1 }
            do {
                try await database.restoreTagState(snapshot)
                try await refreshTags(libraryID: snapshot.libraryID)
                try await refreshVisibleVideosNow()
                onTagAssignmentsChanged?()
                invalidateUndoHistory()
            } catch {
                AppLogger.database.error("Tag undo failed with category: \(String(describing: type(of: error)), privacy: .public)")
                onOperationError?(String(localized: .errorUndo))
            }
        }
    }

    private func refreshVisibleVideos(debounceNanoseconds: UInt64 = 0) {
        queryTask?.cancel()
        let database = self.database
        let filter = currentFilter
        let search = currentSearch
        let rule = currentRule
        let generation = currentQueryGeneration
        queryTask = Task {
            do {
                if debounceNanoseconds > 0 { try await Task.sleep(nanoseconds: debounceNanoseconds) }
                let records = try await database.fetchVideos(
                    libraryID: LibraryRecord.primaryID,
                    query: LibraryQueryRequest(
                        baseFilter: filter,
                        temporaryFilenameSearch: search,
                        rule: rule
                    )
                )
                try Task.checkCancellation()
                let videos = presentedVideos(records)
                var folders: [String: VideoAddedFolder] = [:]
                if filter == .unavailable { folders = await addedFolders(of: videos) }
                try Task.checkCancellation()
                addedFolderByVideoID = folders
                onVideosChanged?(
                    filter == .unavailable
                        ? orderedUnavailableVideos(videos)
                        : videos,
                    generation
                )
            } catch is CancellationError {
                return
            } catch {
                AppLogger.database.error("Video query failed with category: \(String(describing: type(of: error)), privacy: .public)")
                onOperationError?(String(localized: .errorFilter))
            }
        }
    }

    /// Marks videos offline or without access from what is known without reading their files:
    /// whether each folder's access was restored and whether its drive is connected.
    private func presumeVideoAccessFromSources() async throws {
        let locations = try await database.fetchVideoLocations()
        let sourceURLs = knownSourceURLs
        let activeSourceIDs = Set(resources.keys)
        let authorizedSourceIDs = Set(sourceBookmarks.keys)
        let displayNames = sourceDisplayNames
        let presumed = await Task.detached(priority: .userInitiated) {
            Self.presumeVideoAccess(
                locations: locations,
                sourceURLs: sourceURLs,
                activeSourceIDs: activeSourceIDs,
                authorizedSourceIDs: authorizedSourceIDs,
                sourceDisplayNames: displayNames
            )
        }.value
        // Opening, revealing and sharper thumbnails work while the files are being checked.
        resolvedVideoURLs.merge(presumed.fileURLs) { current, _ in current }
        offlineSourceNameByVideoID.merge(presumed.offlineSourceNames) { current, _ in current }
        accessLostSourceNameByVideoID.merge(presumed.accessLostSourceNames) { current, _ in current }
    }

    /// Removes thumbnails no video uses and keeps the cache within its size, before media
    /// processing starts adding to it.
    private func sweepThumbnailCache() async {
        guard let mediaService else { return }
        let previousCleanupTask = artifactCleanupTask
        let sweep = Task { [database] in
            _ = await previousCleanupTask?.value
            do {
                // A thumbnail is saved to the library a moment after its file is written.
                let cutoff = Date().addingTimeInterval(-Self.unsavedThumbnailAllowance)
                let referencedThumbnailIDs = try await database.fetchReferencedThumbnailIDs()
                try await mediaService.removeUnreferencedThumbnails(
                    retaining: referencedThumbnailIDs, writtenBefore: cutoff
                )
            } catch {
                AppLogger.library.error(
                    "Startup thumbnail cleanup failed with category: \(String(describing: type(of: error)), privacy: .public)"
                )
            }
            do {
                try await mediaService.pruneCache()
            } catch {
                AppLogger.library.error(
                    "Startup thumbnail cache trim failed with category: \(String(describing: type(of: error)), privacy: .public)"
                )
            }
        }
        artifactCleanupTask = sweep
        await sweep.value
    }

    private static let unsavedThumbnailAllowance: TimeInterval = 10 * 60

    private func trimThumbnailCache() async {
        do {
            try await mediaService?.pruneCache()
        } catch {
            AppLogger.library.error(
                "Startup thumbnail cache trim failed with category: \(String(describing: type(of: error)), privacy: .public)"
            )
        }
    }

    private func restoreSupplementalData(
        _ phase: String,
        operation: () async throws -> Void
    ) async -> Bool {
        restorePhase = phase
        do {
            try await operation()
            return true
        } catch {
            AppLogger.library.error(
                "Optional library restore failed: phase=\(phase, privacy: .public), category=\(String(describing: type(of: error)), privacy: .public)"
            )
            return false
        }
    }

    private func refreshVisibleVideosNow() async throws {
        try await publishVisibleVideosNow()
        try await refreshSidebarFilterCounts()
        try await refreshCollections(libraryID: LibraryRecord.primaryID)
        try await refreshRecoveryCandidates()
    }

    private func publishVisibleVideosNow() async throws {
        queryTask?.cancel()
        let filter = currentFilter
        let generation = currentQueryGeneration
        let records = try await database.fetchVideos(
            libraryID: LibraryRecord.primaryID,
            query: LibraryQueryRequest(
                baseFilter: filter,
                temporaryFilenameSearch: currentSearch,
                rule: currentRule
            )
        )
        let videos = presentedVideos(records)
        var folders: [String: VideoAddedFolder] = [:]
        if filter == .unavailable { folders = await addedFolders(of: videos) }
        addedFolderByVideoID = folders
        onVideosChanged?(
            filter == .unavailable
                ? orderedUnavailableVideos(videos)
                : videos,
            generation
        )
    }

    /// The folder each unavailable video was added from, so Unavailable Videos can group them by it.
    func addedFolder(for video: VideoRecord) -> VideoAddedFolder? {
        addedFolderByVideoID[video.id]
    }

    /// Grouping only: when the folders can't be read, the videos still show, under Unknown Folder.
    private func addedFolders(of videos: [VideoRecord]) async -> [String: VideoAddedFolder] {
        let unavailable = videos.filter { $0.availability != .available }
        guard unavailable.isEmpty == false else { return [:] }
        let locations: [VideoLocationRecord]
        do {
            locations = try await database.fetchVideoLocations(includeUnavailable: true)
        } catch {
            AppLogger.database.error(
                "Added folder lookup failed with category: \(String(describing: type(of: error)), privacy: .public)"
            )
            return [:]
        }
        let sourceURLs = knownSourceURLs
        return await Task.detached(priority: .userInitiated) {
            Self.addedFolders(for: unavailable, locations: locations, sourceURLs: sourceURLs)
        }.value
    }

    private func refreshRecoveryCandidates() async throws {
        guard recoveryTask == nil else { return }
        recoveryCandidates = try await database.fetchVideos(libraryID: LibraryRecord.primaryID)
            .map { presentedVideo($0) }.filter { $0.unavailableReason == .accessLost }
        recoveryStatus.candidateCount = recoveryCandidates.count
        publishRecoveryStatus()
    }

    private func refreshSidebarFilterCounts() async throws {
        let databaseCounts = try await database.fetchSidebarFilterCounts(libraryID: LibraryRecord.primaryID)
        let missingVideoIDs = try await database.fetchMissingVideoIDs(
            libraryID: LibraryRecord.primaryID
        )
        let unavailableVideoIDs = missingVideoIDs
            .union(accessLostSourceNameByVideoID.keys)
            .union(offlineSourceNameByVideoID.keys)
            .union(relocationConflictVideoIDs)
        onSidebarFilterCountsChanged?(SidebarFilterCounts(
            all: databaseCounts.all,
            untagged: databaseCounts.untagged,
            recent: databaseCounts.recent,
            unavailable: unavailableVideoIDs.count,
            duplicates: looksForDuplicates
                ? try await database.fetchDuplicateVideoCount(libraryID: LibraryRecord.primaryID)
                : 0
        ))
    }

    private func presentedVideos(_ videos: [VideoRecord]) -> [VideoRecord] {
        videos.map(presentedVideo)
    }

    private func orderedUnavailableVideos(_ videos: [VideoRecord]) -> [VideoRecord] {
        videos.enumerated()
            .filter { $0.element.availability != .available }
            .sorted { left, right in
                let leftPriority = left.element.availability == .unavailable ? 0 : 1
                let rightPriority = right.element.availability == .unavailable ? 0 : 1
                return leftPriority == rightPriority
                    ? left.offset < right.offset
                    : leftPriority < rightPriority
            }
            .map(\.element)
    }

    private func presentedVideo(_ video: VideoRecord) -> VideoRecord {
        let cloud = cloudPlaceholderURLs[video.id] != nil
        if !cloud, relocationConflictVideoIDs.contains(video.id) {
            return video.withAvailability(.unavailable, unavailableReason: .missingFromKnownLocation)
        }
        if !cloud, accessLostSourceNameByVideoID[video.id] != nil {
            return video.withAvailability(.unavailable, unavailableReason: .accessLost)
        }
        if !cloud, offlineSourceNameByVideoID[video.id] != nil {
            return video.withAvailability(.offline)
        }
        return cloud ? video.withAvailability(video.availability, isCloudPlaceholder: true) : video
    }
}

extension LibraryAccessCoordinator {
    /// The video's files for Details, primary first, one row per file even where two sources reach
    /// it. Reads only this video's files.
    func videoCopies(for video: VideoRecord) async -> [VideoCopy] {
        guard let locations = try? await database.fetchVideoLocations(includeUnavailable: true, videoID: video.id)
        else { return [] }
        let sourceURLs = knownSourceURLs
        let activeSourceIDs = Set(resources.keys)
        return await Task.detached(priority: .userInitiated) {
            Self.videoCopies(locations: locations, sourceURLs: sourceURLs, activeSourceIDs: activeSourceIDs)
        }.value
    }

    nonisolated static func videoCopies(
        locations: [VideoLocationRecord],
        sourceURLs: [String: URL],
        activeSourceIDs: Set<String>
    ) -> [VideoCopy] {
        let mountedVolumes = mountedVolumeIdentifiers()
        let mounts = MountedVolumeNames()
        var shownPaths = Set<String>()
        var copies: [VideoCopy] = []
        for location in locations {
            let rootURL = sourceURLs[location.sourceID]
            let url = rootURL.flatMap { fileURL(sourceURL: $0, relativePath: location.relativePath) }
            if rootURL != nil, url == nil { continue }
            let path = location.requiresRecoveryVerification
                ? location.lastKnownPath
                : url?.path ?? location.lastKnownPath
            guard shownPaths.insert(path ?? location.sourceID + "/" + location.relativePath).inserted else { continue }
            let isOffline: Bool
            if let lastKnownPath = location.lastKnownPath, !lastKnownPath.hasPrefix("/Volumes/") {
                isOffline = false
            } else if let volumeIdentifier = location.volumeIdentifier {
                isOffline = mountedVolumes.contains(volumeIdentifier) == false
            } else {
                isOffline = (path.map { URL(fileURLWithPath: $0) } ?? rootURL).map { isOnUnmountedExternalVolume($0, mounts: mounts) } ?? false
            }
            let status: VideoCopy.Status
            if isOffline {
                status = .notConnected
            } else if location.requiresRecoveryVerification || activeSourceIDs.contains(location.sourceID) == false {
                status = .noAccess
            } else if let url, FileManager.default.fileExists(atPath: url.path), isURLInTrash(url) == false {
                status = .available
            } else {
                status = .missing
            }
            copies.append(VideoCopy(
                videoID: location.videoID,
                sourceID: location.sourceID,
                relativePath: location.relativePath,
                path: path,
                isPrimary: location.isPrimary,
                status: status
            ))
        }
        return copies
    }

    /// The file URL of a copy that can be shown in Finder now.
    func fileURL(for copy: VideoCopy) -> URL? {
        guard copy.status == .available, let path = copy.path else { return nil }
        return URL(fileURLWithPath: path)
    }

    func setPrimaryCopy(_ copy: VideoCopy, completion: @escaping (Bool) -> Void) {
        mutateCopies(of: copy.videoID, completion: completion) { database in
            try await database.setPrimaryLocation(
                videoID: copy.videoID,
                sourceID: copy.sourceID,
                relativePath: copy.relativePath
            )
            return true
        }
    }

    /// Forgets a copy of the video; its file stays where it is.
    func removeCopy(_ copy: VideoCopy, completion: @escaping (Bool) -> Void) {
        mutateCopies(of: copy.videoID, completion: completion) { database in
            try await database.removeLocation(
                videoID: copy.videoID,
                sourceID: copy.sourceID,
                relativePath: copy.relativePath
            )
        }
    }

    /// Changes which files a video has, after queued tag work, then checks only that video's files.
    private func mutateCopies(
        of videoID: String,
        completion: @escaping (Bool) -> Void,
        change: @escaping (DatabaseStore) async throws -> Bool
    ) {
        guard recoveryTask == nil else {
            completion(false)
            return
        }
        let previousTask = tagMutationTask
        pendingTagMutationCount += 1
        tagMutationTask = Task { [weak self] in
            _ = await previousTask?.value
            guard let self else { return }
            defer { pendingTagMutationCount -= 1 }
            do {
                guard try await change(database) else {
                    completion(false)
                    return
                }
                try await refreshResolvedVideoURLs(onlyVideoIDs: [videoID])
                try await refreshVisibleVideosNow()
                completion(true)
            } catch {
                AppLogger.database.error(
                    "Video copy change failed with category: \(String(describing: type(of: error)), privacy: .public)"
                )
                onOperationError?(String(localized: "error.videoCopies", defaultValue: "The video’s copies couldn’t be changed."))
                completion(false)
            }
        }
    }

    // MARK: Duplicates

    /// Looks for videos with the same content and shows them in the sidebar.
    func findDuplicateVideos() {
        guard recoveryTask == nil else { return }
        let previousTask = tagMutationTask
        pendingTagMutationCount += 1
        tagMutationTask = Task { [weak self] in
            _ = await previousTask?.value
            guard let self else { return }
            defer { pendingTagMutationCount -= 1 }
            do {
                let summary = try await database.fetchDuplicateVideos(libraryID: LibraryRecord.primaryID)
                looksForDuplicates = true
                try await refreshSidebarFilterCounts()
                onDuplicatesFound?(summary)
            } catch {
                AppLogger.database.error(
                    "Finding duplicates failed with category: \(String(describing: type(of: error)), privacy: .public)"
                )
                onOperationError?(String(localized: "error.findDuplicates", defaultValue: "Duplicate videos couldn’t be found."))
            }
        }
    }

    /// Merges the groups of duplicates that hold any of these videos, or every group when nil.
    func mergeDuplicateVideos(containing videoIDs: [String]? = nil) {
        guard recoveryTask == nil else { return }
        let previousTask = tagMutationTask
        let previousImportTask = importTask
        pendingTagMutationCount += 1
        tagMutationTask = Task { [weak self] in
            _ = await previousTask?.value
            _ = await previousImportTask?.value
            guard let self else { return }
            defer { pendingTagMutationCount -= 1 }
            do {
                let summary = try await database.fetchDuplicateVideos(libraryID: LibraryRecord.primaryID)
                let groups: [[String]]
                if let videoIDs {
                    let wanted = Set(videoIDs)
                    groups = summary.groups.filter { $0.contains(where: wanted.contains) }
                } else {
                    groups = summary.groups
                }
                let snapshots = try await database.mergeDuplicateVideos(groups: groups)
                guard snapshots.isEmpty == false else { return }
                let mergedIDs = Set(snapshots.flatMap { $0.merged.videos.map(\.id) })
                let survivorIDs = Set(snapshots.compactMap(\.survivorID))
                for videoID in mergedIDs {
                    pendingMediaVideos.removeValue(forKey: videoID)
                    deferredMediaVideos.remove(id: videoID)
                }
                invalidateUndoHistory()
                installDuplicateMergeUndo(snapshots)
                forgetResolvedAccess(videoIDs: mergedIDs)
                do {
                    try await refreshResolvedVideoURLs(onlyVideoIDs: survivorIDs)
                    try await refreshTags(libraryID: LibraryRecord.primaryID)
                    try await refreshVisibleVideosNow()
                    onTagAssignmentsChanged?()
                } catch {
                    AppLogger.database.error(
                        "Duplicate merge refresh failed with category: \(String(describing: type(of: error)), privacy: .public)"
                    )
                }
                onDuplicatesMerged?(snapshots.count)
            } catch {
                AppLogger.database.error(
                    "Merging duplicates failed with category: \(String(describing: type(of: error)), privacy: .public)"
                )
                onOperationError?(String(localized: "error.mergeDuplicates", defaultValue: "The duplicate videos couldn’t be merged."))
            }
        }
    }

    /// Undoes the last merge, unless something else was done since.
    func undoLatestDuplicateMerge() {
        guard case .duplicateMerge = lastUndoMutation else { return }
        undoLastMutation()
    }

    private func installDuplicateMergeUndo(_ snapshots: [VideoMergeSnapshot]) {
        lastUndoMutation = .duplicateMerge(snapshots)
        undoManager.registerUndo(withTarget: self) { target in
            target.undoDuplicateMerges(snapshots)
        }
        undoManager.setActionName(String(localized: "duplicates.undoAction", defaultValue: "Merge Duplicates"))
    }

    private func undoDuplicateMerges(_ snapshots: [VideoMergeSnapshot]) {
        guard recoveryTask == nil else {
            installDuplicateMergeUndo(snapshots)
            return
        }
        let previousTask = tagMutationTask
        let previousImportTask = importTask
        pendingTagMutationCount += 1
        tagMutationTask = Task { [weak self] in
            _ = await previousTask?.value
            _ = await previousImportTask?.value
            guard let self else { return }
            defer { pendingTagMutationCount -= 1 }
            do {
                let restoredIDs = try await database.undoDuplicateMerges(snapshots)
                undoManager.removeAllActions()
                lastUndoMutation = nil
                do {
                    try await refreshResolvedVideoURLs(onlyVideoIDs: Set(restoredIDs))
                    try await refreshTags(libraryID: LibraryRecord.primaryID)
                    try await refreshVisibleVideosNow()
                    onTagAssignmentsChanged?()
                } catch {
                    AppLogger.database.error(
                        "Duplicate merge undo refresh failed with category: \(String(describing: type(of: error)), privacy: .public)"
                    )
                    onOperationError?(String(localized: .errorRestoreRefresh))
                }
                // A thumbnail may have been pruned while the videos were merged; processing
                // recreates only the missing ones.
                var restoredVideos: [VideoRecord] = []
                for id in restoredIDs {
                    if let video = try? await database.fetchVideo(id: id) { restoredVideos.append(video) }
                }
                startMediaProcessing(videos: restoredVideos)
            } catch {
                undoManager.removeAllActions()
                installDuplicateMergeUndo(snapshots)
                AppLogger.database.error(
                    "Duplicate merge undo failed with category: \(String(describing: type(of: error)), privacy: .public)"
                )
                onOperationError?(String(localized: .errorRestore))
            }
        }
    }

    /// Once a merge can no longer be undone, thumbnails only the merged records used go.
    private func cleanupDiscardedMerges(_ snapshots: [VideoMergeSnapshot]) {
        let database = self.database
        let mediaService = self.mediaService
        // The kept record may have given up its own unfinished thumbnail for another's.
        let thumbnailIDs = Set(snapshots.flatMap {
            ($0.merged.videos + $0.survivor.videos).compactMap(\.thumbnailID)
        })
        let previousCleanupTask = artifactCleanupTask
        artifactCleanupTask = Task {
            _ = await previousCleanupTask?.value
            do {
                var removable: [String] = []
                for id in thumbnailIDs where try await database.isThumbnailReferenced(id) == false {
                    removable.append(id)
                }
                try await mediaService?.removeThumbnails(identifiers: removable)
            } catch {
                AppLogger.library.error(
                    "Merged video cleanup failed with category: \(String(describing: type(of: error)), privacy: .public)"
                )
            }
        }
    }
}

struct RecoveryStatus: Equatable {
    var candidateCount = 0
    var running = false
    var total = 0
    var completed = 0
    var deferred = 0
    var canStart = true
    var message: String?
}


// Recovery is not an intent to read video bytes. Only subsequent explicit
// import/relink of this exact item lifts its in-session exclusion.
struct RecoveryMediaExclusions {
    private var restoredIDs: Set<String> = []
    private var provisionalIDs: Set<String> = []

    mutating func beginRecovery(_ ids: [String]) { provisionalIDs = Set(ids) }
    mutating func finishRecovery() { provisionalIDs.removeAll() }
    private var automaticCounts: [String: Int] = [:]

    mutating func beginAutomaticRecovery(_ id: String) { automaticCounts[id, default: 0] += 1 }
    mutating func finishAutomaticRecovery(_ id: String) {
        if let count = automaticCounts[id], count > 1 { automaticCounts[id] = count - 1 }
        else { automaticCounts.removeValue(forKey: id) }
    }

    var blockedIDs: Set<String> { restoredIDs.union(provisionalIDs).union(automaticCounts.keys) }
    func isProvisional(_ id: String) -> Bool {
        !restoredIDs.contains(id) && (provisionalIDs.contains(id) || automaticCounts[id] != nil)
    }

    mutating func recordRestored(_ id: String) { restoredIDs.insert(id) }

    func permitsAutomaticWork(_ id: String) -> Bool { !restoredIDs.contains(id) && !isProvisional(id) }

    mutating func admit(_ id: String, explicitIntent: Bool) -> Bool {
        if explicitIntent { restoredIDs.remove(id) }
        return permitsAutomaticWork(id)
    }
}

enum RelocationRelinkEligibility {
    static func allowsAvailableRecord(reason: VideoRecord.UnavailableReason?, hasRuntimeConflict: Bool,
                                      hasUsableLocation: Bool) -> Bool {
        reason == .accessLost ||
            (reason == .missingFromKnownLocation && hasRuntimeConflict && !hasUsableLocation)
    }
}

// Record only unresolved work; permission and identity are rechecked by the worker once resolved.
/// Formats whose unread videos should be read again. A request waits while the library restores
/// or access recovery runs, and one that couldn't run is kept, since the format already counts as
/// readable and won't be requested again.
struct UnreadMediaRetryQueue {
    private(set) var pending = Set<String>()

    /// The formats to retry now, or nil when they are held for later.
    mutating func request(_ fileExtensions: Set<String>, canRunNow: Bool) -> Set<String>? {
        guard fileExtensions.isEmpty == false else { return nil }
        guard canRunNow else {
            pending.formUnion(fileExtensions)
            return nil
        }
        return fileExtensions
    }

    mutating func hold(_ fileExtensions: Set<String>) {
        pending.formUnion(fileExtensions)
    }

    mutating func takePending() -> Set<String> {
        defer { pending = [] }
        return pending
    }
}

struct DeferredMediaVideos {
    private var videos: [String: VideoRecord] = [:]

    mutating func hold(_ video: VideoRecord) { videos[video.id] = video }
    mutating func remove(id: String) { videos.removeValue(forKey: id) }
    mutating func removeAll() { videos.removeAll() }

    mutating func takeReady(resolvedURLs: [String: URL], excluding: Set<String> = []) -> [VideoRecord] {
        let ids = videos.keys.filter { resolvedURLs[$0] != nil && !excluding.contains($0) }
        return ids.compactMap { videos.removeValue(forKey: $0) }
    }
}

/// What launch shows before any video file is checked: videos in connected folders on mounted
/// drives at their recorded place, the rest offline or without access.
struct PresumedVideoAccess: Sendable {
    let fileURLs: [String: URL]
    let offlineSourceNames: [String: String]
    let accessLostSourceNames: [String: String]
}

/// Whether each volume under /Volumes is mounted, checked once per volume name.
final class MountedVolumeNames {
    private var mountedByName: [String: Bool] = [:]

    func isMounted(_ name: String) -> Bool {
        if let known = mountedByName[name] { return known }
        let volumeURL = URL(fileURLWithPath: "/Volumes", isDirectory: true)
            .appendingPathComponent(name, isDirectory: true)
        let mounted = FileManager.default.fileExists(atPath: volumeURL.path)
        mountedByName[name] = mounted
        return mounted
    }
}

/// The Trash that holds items of each folder, looked up once per folder: asking the system for the
/// Trash of every file costs about a tenth of a millisecond, seconds across a large library.
final class TrashDirectories {
    private var directoryByParentPath: [String: URL?] = [:]
    private var folderIsInTrash: [URL: Bool] = [:]

    /// Whether a source folder is in the Trash, worked out once per folder.
    func folder(_ url: URL, isInTrash check: (URL) -> Bool) -> Bool {
        if let known = folderIsInTrash[url] { return known }
        let inTrash = check(url)
        folderIsInTrash[url] = inTrash
        return inTrash
    }
    private(set) lazy var homeTrash = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent(".Trash", isDirectory: true)
        .standardizedFileURL

    /// The Trash for the volume that holds `url`, or nil when that volume has none.
    func directory(for url: URL) -> URL? {
        let parentPath = url.deletingLastPathComponent().path
        if let known = directoryByParentPath[parentPath] { return known }
        let directory = (try? FileManager.default.url(
            for: .trashDirectory,
            in: .userDomainMask,
            appropriateFor: url,
            create: false
        ))?.standardizedFileURL
        directoryByParentPath[parentPath] = directory
        return directory
    }
}

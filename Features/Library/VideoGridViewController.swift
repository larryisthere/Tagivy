import AppKit
import ImageIO
import QuartzCore

enum VideoGroupingKey: String, CaseIterable, Sendable {
    case none
    case addedDate
    case createdDate
    case modifiedDate
    case duration
    case fileSize
    case resolution
    case orientation
    case codec
    case frameRate

    /// Codecs read A to Z first; other groupings start with the newest or largest.
    var defaultDirection: VideoGroupingDirection {
        self == .codec ? .ascending : .descending
    }

    /// Orientations always follow one another as landscape, portrait, square.
    var hasDirection: Bool {
        self != .none && self != .orientation
    }
}

enum VideoGroupingDirection: String, CaseIterable, Sendable {
    case ascending
    case descending
}

/// The grouping in use, and the order chosen for each kind of grouping, which comes back when
/// that grouping is chosen again, as Finder remembers each column's sort order.
struct VideoGroupingPreference: Equatable, Sendable {
    private static let keyDefaultsKey = "VideoGroupingKey"
    /// The current grouping's order; earlier versions kept only this one.
    private static let directionDefaultsKey = "VideoGroupingDirection"
    private static let directionsDefaultsKey = "VideoGroupingDirections"

    private(set) var key: VideoGroupingKey
    var direction: VideoGroupingDirection {
        didSet { directions[key] = direction }
    }
    private(set) var directions: [VideoGroupingKey: VideoGroupingDirection]

    init(
        key: VideoGroupingKey,
        direction: VideoGroupingDirection? = nil,
        directions: [VideoGroupingKey: VideoGroupingDirection] = [:]
    ) {
        self.key = key
        let direction = direction ?? directions[key] ?? key.defaultDirection
        self.direction = direction
        var directions = directions
        directions[key] = direction
        self.directions = directions
    }

    static let standard = VideoGroupingPreference(key: .none)

    /// Switches to another grouping in the order last chosen for it.
    mutating func select(_ key: VideoGroupingKey) {
        self = VideoGroupingPreference(key: key, directions: directions)
    }

    static func persisted(defaults: UserDefaults = .standard) -> VideoGroupingPreference {
        let key = defaults.string(forKey: keyDefaultsKey)
            .flatMap(VideoGroupingKey.init(rawValue:)) ?? .none
        let stored = defaults.dictionary(forKey: directionsDefaultsKey) as? [String: String]
        guard let stored else {
            // Saved by an earlier version: its one order belongs to the grouping in use.
            let direction = defaults.string(forKey: directionDefaultsKey)
                .flatMap(VideoGroupingDirection.init(rawValue:))
            return VideoGroupingPreference(key: key, direction: direction)
        }
        let directions = Dictionary(uniqueKeysWithValues: stored.compactMap { rawKey, rawDirection in
            VideoGroupingKey(rawValue: rawKey).flatMap { key in
                VideoGroupingDirection(rawValue: rawDirection).map { (key, $0) }
            }
        })
        return VideoGroupingPreference(key: key, directions: directions)
    }

    func persist(defaults: UserDefaults = .standard) {
        defaults.set(key.rawValue, forKey: Self.keyDefaultsKey)
        defaults.set(direction.rawValue, forKey: Self.directionDefaultsKey)
        defaults.set(
            Dictionary(uniqueKeysWithValues: directions.map { ($0.key.rawValue, $0.value.rawValue) }),
            forKey: Self.directionsDefaultsKey
        )
    }
}

struct VideoRevealRequest: Equatable, Sendable {
    let videoIDs: [String]
    let destination: LibraryFilter

    init(videoIDs: [String], destination: LibraryFilter) {
        var seen = Set<String>()
        self.videoIDs = videoIDs.filter { seen.insert($0).inserted }
        self.destination = destination
    }
}

@MainActor
final class VideoGridViewController: NSViewController, NSCollectionViewDataSource, NSCollectionViewDelegate {
    static let contentLeadingInset: CGFloat = 20
    /// Each item already keeps room around its picture for the selection ring, so the grid adds
    /// nothing between items.
    static let interitemSpacing: CGFloat = 0
    /// Without names, rows sit as close as columns, so the square pictures keep an even gap both
    /// ways. Names add a little room so a name doesn't crowd the picture below it.
    static func lineSpacing(showsFileNames: Bool) -> CGFloat {
        showsFileNames ? 4 : interitemSpacing
    }

    enum EmptyContent: Equatable {
        case importVideos, noMatches, noVideos, emptyCollection, hidden

        /// - Parameters:
        ///   - showsAllVideos: All Videos is shown, not a tag, collection, or other sidebar item.
        ///   - narrowsResults: a search or a filter bar condition is narrowing what the grid shows.
        ///   - showsManualCollection: a manual collection is shown.
        static func resolve(
            libraryAvailable: Bool,
            libraryCount: Int,
            showsAllVideos: Bool,
            narrowsResults: Bool,
            showsManualCollection: Bool = false
        ) -> Self {
            guard libraryAvailable else { return .hidden }
            if narrowsResults { return .noMatches }
            if showsManualCollection { return .emptyCollection }
            return showsAllVideos && libraryCount == 0 ? .importVideos : .noVideos
        }
    }
    private var emptyContent: EmptyContent = .importVideos

    func setEmptyContent(_ content: EmptyContent) {
        emptyContent = content
        if isViewLoaded { updateEmptyState() }
    }

    private static let itemIdentifier = NSUserInterfaceItemIdentifier("VideoCollectionViewItem")
    private static let groupHeaderIdentifier = NSUserInterfaceItemIdentifier("VideoGroupHeaderView")
    /// Thumbnail width saved by earlier versions; read once to pick the matching column count.
    private static let gridItemWidthDefaultsKey = "VideoGridItemWidth"
    private static let gridColumnCountDefaultsKey = "VideoGridColumnCount"
    private static let aspectRatioGridDefaultsKey = "VideoGridShowsAspectRatio"
    private static let fileNamesDefaultsKey = "VideoGridShowsFileNames"
    static let defaultGridItemWidth = 180.0
    static let minimumGridItemWidth = 150.0
    static let maximumGridItemWidth = 280.0
    /// The cell's height beyond its width: the square picture is inset from the cell's sides and
    /// top, and the filename and duration sit below it.
    fileprivate static func gridItemChromeHeight(showsFileNames: Bool) -> Double {
        showsFileNames ? 28 : 0
    }
    private let defaults: UserDefaults

    private struct GroupSection {
        let id: String
        let title: String?
        var videos: [VideoRecord]
    }

    private enum SelectionGestureMode {
        case replacing
        case extending
    }

    private let collectionView = VideoCollectionView()
    private let scrollViewport = NSView()
    private var scrollView = NSScrollView()
    private let onOpenVideo: (VideoRecord) -> Void
    private let onRevealVideos: ([VideoRecord]) -> Void
    private let onCopyPaths: ([VideoRecord]) -> Void
    private let onRelinkVideos: ([VideoRecord]) -> Void
    private let onRetryRelinkVideo: (String) -> Void
    private let onPreviewVideos: ([VideoRecord]) -> Void
    var onSelectionChanged: ([VideoRecord]) -> Void
    private let thumbnailURL: (VideoRecord) -> URL?
    private let resolveVideos: ([VideoRecord]) -> ResolvedVideos
    private let onAssignTagID: (String, [String]) -> Void
    private let onCancelImport: () -> Void
    private let onImportDroppedItems: ([URL]) -> Void
    private let onRemoveVideos: ([String], @escaping (Bool) -> Void) -> Void
    private let onUndoLastMutation: () -> Void
    private let onDismissNotification: () -> Void
    var onViewVideos: ((VideoRevealRequest) -> Void)?
    private let importStatusView = ImportStatusView()
    private var scrollTopWithoutStatus: NSLayoutConstraint?
    private var statusLayout: [NSLayoutConstraint] = []
    private var importState: LibraryImportState = .idle
    /// The removal notice, so it can be taken down once its removal can no longer be undone.
    private var videoRemovalNotice: TransientNotice.ID?
    private var relinkNotice: TransientNotice.ID?
    private var relinkingVideoIDs = Set<String>()
    private var relinkBrowsingContextRevision: Int?
    private var browsingContextRevision = 0
    private var videos: [VideoRecord] = []
    private var sections: [GroupSection] = []
    private var grouping = VideoGroupingPreference.standard
    /// Duplicates show one group per content, whatever grouping is chosen.
    private var groupsDuplicates = false
    /// Unavailable Videos groups videos by the folder they were added from, so each group can be
    /// relinked at once.
    private var groupsByAddedFolder = false
    private var isGrouped: Bool { groupsDuplicates || groupsByAddedFolder || grouping.key != .none }
    var onMergeDuplicates: (([String]) -> Void)?
    var addedFolder: ((VideoRecord) -> VideoAddedFolder?)?
    private var collapsedGroupIDs = Set<String>()
    private var selectedVideoIDs = Set<String>()
    private var selectionAnchorVideoID: String? {
        didSet { selectionLeadVideoID = nil }
    }
    /// Where the next Shift-Page step starts.
    private var selectionLeadVideoID: String?
    private var selectionGestureMode: SelectionGestureMode = .replacing
    /// A plain click on one of several selected videos narrows the selection to it right away, but a drag
    /// that starts from that click still carries all of them, as in Finder.
    private var selectionBeforeClickNarrowed: Set<String>?
    private var isSynchronizingSelection = false
    private var draggedItemViews: [VideoCollectionItemView] = []
    private var draggedExportIndexPaths = Set<IndexPath>()
    private var draggedSkippedIndexPaths = Set<IndexPath>()
    private var dragExportCaption: DragExportCaption?
    private let filterResultOverlay = FilterResultOverlayView()
    private var scrollObserver: NSObjectProtocol?
    private var overlayScrollOrigin = NSPoint.zero
    private var gridFrameObserver: NSObjectProtocol?
    /// The number of thumbnails per row the user chose. Resizing the window keeps it and resizes the
    /// thumbnails instead, until they would be narrower than the minimum width.
    private var preferredColumnCount: Int?
    /// Called when the column count or the most columns the grid can show changes.
    var onZoomChanged: (() -> Void)?
    /// As in Photos' Aspect Ratio Grid: every video shown whole in its square, instead of filling it.
    private(set) lazy var showsAspectRatioGrid = defaults.bool(forKey: Self.aspectRatioGridDefaultsKey)
    /// View → Show File Names: without them, only the pictures show and more rows fit.
    private(set) lazy var showsFileNames = defaults.object(forKey: Self.fileNamesDefaultsKey) as? Bool ?? true
    /// A frame sharper than the cached thumbnail, for thumbnails shown wider than it.
    var sharpThumbnail: ((VideoRecord, Int) async -> CGImage?)?
    /// The frames shown while skimming, made the first time the pointer rests on a thumbnail.
    var skimmingFrames: ((VideoRecord, Int) async -> AsyncStream<SkimmingFrame>?)?
    /// View → Skimming: moving the pointer across a thumbnail shows the video at that point.
    var skimsVideos = true {
        didSet { if skimsVideos != oldValue { refreshHover() } }
    }
    var onExportToEditor: (VideoScope, NLEExportFormat) -> Void = { _, _ in }
    /// The manual collections the shortcut menu offers to add the selection to.
    var manualCollections: () -> [CollectionRecord] = { [] }
    /// The manual collection being shown, whose videos Delete takes out of it.
    var currentManualCollection: () -> CollectionRecord? = { nil }
    /// Adds the selection to a manual collection by ID, or to a new one for nil.
    var onAddSelectionToCollection: (String?) -> Void = { _ in }
    var onRemoveSelectionFromCollection: () -> Void = {}
    /// A key press in the grid and the selected videos' ids; returns whether a shortcut used it.
    var onShortcutKey: ((NSEvent, () -> [String]) -> Bool)?
    /// Remove's current shortcut, shown on the Remove items of the grid's shortcut menus.
    var removeShortcut: () -> KeyShortcut? = { KeyShortcut(key: "\u{8}", modifiers: [.command]) }

    private let emptyState = NSStackView()
    private let emptyTitleLabel = NSTextField(labelWithString: String(localized: .importEmptyTitle))
    private let emptyDetailLabel = NSTextField(wrappingLabelWithString: String(localized: .importEmptyDetail))
    init(
        onOpenVideo: @escaping (VideoRecord) -> Void,
        onRevealVideos: @escaping ([VideoRecord]) -> Void,
        onCopyPaths: @escaping ([VideoRecord]) -> Void,
        onRelinkVideos: @escaping ([VideoRecord]) -> Void,
        onRetryRelinkVideo: @escaping (String) -> Void,
        onPreviewVideos: @escaping ([VideoRecord]) -> Void,
        onSelectionChanged: @escaping ([VideoRecord]) -> Void,
        thumbnailURL: @escaping (VideoRecord) -> URL?,
        resolveVideos: @escaping ([VideoRecord]) -> ResolvedVideos,
        onAssignTagID: @escaping (String, [String]) -> Void,
        onCancelImport: @escaping () -> Void,
        onImportDroppedItems: @escaping ([URL]) -> Void,
        onRemoveVideos: @escaping ([String], @escaping (Bool) -> Void) -> Void,
        onUndoLastMutation: @escaping () -> Void,
        onDismissNotification: @escaping () -> Void,
        defaults: UserDefaults = .standard
    ) {
        self.defaults = defaults
        self.onOpenVideo = onOpenVideo
        self.onRevealVideos = onRevealVideos
        self.onCopyPaths = onCopyPaths
        self.onRelinkVideos = onRelinkVideos
        self.onRetryRelinkVideo = onRetryRelinkVideo
        self.onPreviewVideos = onPreviewVideos
        self.onSelectionChanged = onSelectionChanged
        self.thumbnailURL = thumbnailURL
        self.resolveVideos = resolveVideos
        self.onAssignTagID = onAssignTagID
        self.onCancelImport = onCancelImport
        self.onImportDroppedItems = onImportDroppedItems
        self.onRemoveVideos = onRemoveVideos
        self.onUndoLastMutation = onUndoLastMutation
        self.onDismissNotification = onDismissNotification
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func loadView() {
        let container = VideoImportDropView()
        container.onImportDroppedItems = { [weak self] urls in
            self?.onImportDroppedItems(urls)
        }

        let layout = NSCollectionViewFlowLayout()
        layout.itemSize = gridItemSize(for: Self.persistedGridItemWidth(defaults: defaults))
        layout.minimumInteritemSpacing = Self.interitemSpacing
        layout.minimumLineSpacing = Self.lineSpacing(showsFileNames: showsFileNames)
        layout.sectionInset = NSEdgeInsets(top: 20, left: Self.contentLeadingInset, bottom: 20, right: 20)
        collectionView.collectionViewLayout = layout
        collectionView.postsFrameChangedNotifications = true
        gridFrameObserver = NotificationCenter.default.addObserver(
            forName: NSView.frameDidChangeNotification,
            object: collectionView,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.gridWidthDidChange() }
        }
        collectionView.dataSource = self
        collectionView.delegate = self
        collectionView.isSelectable = true
        collectionView.allowsMultipleSelection = true
        collectionView.backgroundColors = [.clear]
        collectionView.register(VideoCollectionViewItem.self, forItemWithIdentifier: Self.itemIdentifier)
        collectionView.register(
            VideoGroupHeaderView.self,
            forSupplementaryViewOfKind: NSCollectionView.elementKindSectionHeader,
            withIdentifier: Self.groupHeaderIdentifier
        )
        collectionView.registerForDraggedTypes([SidebarViewController.tagPasteboardType])
        // Other apps receive copies; dragging out never moves or deletes the original video.
        collectionView.setDraggingSourceOperationMask(.copy, forLocal: false)
        collectionView.onDoubleClickItem = { [weak self] indexPath in
            self?.openVideo(at: indexPath)
        }
        collectionView.onContextMenuItem = { [weak self] indexPath in
            self?.contextMenu(for: indexPath)
        }
        collectionView.onPreviewSelection = { [weak self] in
            self?.previewSelection()
        }
        collectionView.onSelectionGesture = { [weak self] indexPath, modifiers in
            self?.handleSelectionGesture(at: indexPath, modifiers: modifiers) ?? false
        }
        collectionView.onClickEnded = { [weak self] in
            self?.finishNarrowingClick()
        }
        collectionView.onRemoveSelection = { [weak self] in
            self?.requestRemoveSelectedVideos()
        }
        // In a manual collection, Delete takes the selection out of it, as in a Photos album;
        // Command-Delete still removes videos from the library.
        collectionView.onDeleteKey = { [weak self] in
            guard let self, currentManualCollection() != nil, selectedVideoIDs.isEmpty == false else { return false }
            onRemoveSelectionFromCollection()
            return true
        }
        collectionView.onOpenSelection = { [weak self] in
            self?.openSelectedVideos()
        }
        collectionView.onSelectAll = { [weak self] in
            self?.selectAllVisibleVideos()
        }
        collectionView.onExtendSelection = { [weak self] key in
            self?.extendSelection(key)
        }
        collectionView.onPointerMoved = { [weak self] in self?.refreshHover() }
        collectionView.onPinchStep = { [weak self] zoomsIn in
            if zoomsIn { self?.zoomIn() } else { self?.zoomOut() }
        }
        collectionView.onShortcutKey = { [weak self] event in
            guard let self, let onShortcutKey else { return false }
            return onShortcutKey(event) { [weak self] in self?.selectedVideos().map(\.id) ?? [] }
        }

        scrollViewport.translatesAutoresizingMaskIntoConstraints = false
        // Installed once and kept above the grid, so a filter change never alters the view tree.
        filterResultOverlay.frame = scrollViewport.bounds
        scrollViewport.addSubview(filterResultOverlay)
        installScrollView(scrollView)

        emptyState.translatesAutoresizingMaskIntoConstraints = false
        emptyState.orientation = .vertical
        emptyState.alignment = .centerX
        emptyState.spacing = 10

        let icon = NSImageView(
            image: NSImage(
                systemSymbolName: "film.stack",
                accessibilityDescription: String(localized: .accessibilityVideo)
            ) ?? NSImage()
        )
        icon.symbolConfiguration = .init(pointSize: 32, weight: .light)
        icon.contentTintColor = .secondaryLabelColor

        emptyTitleLabel.font = .systemFont(ofSize: 17, weight: .semibold)
        emptyDetailLabel.textColor = .secondaryLabelColor
        emptyDetailLabel.alignment = .center

        emptyState.addArrangedSubview(icon)
        emptyState.addArrangedSubview(emptyTitleLabel)
        emptyState.addArrangedSubview(emptyDetailLabel)

        importStatusView.translatesAutoresizingMaskIntoConstraints = false
        importStatusView.onCancel = { [weak self] in self?.onCancelImport() }
        importStatusView.onDismiss = { [weak self] in self?.dismissNotification() }
        container.addSubview(scrollViewport)
        container.addSubview(emptyState)
        let scrollTopWithoutStatus = scrollViewport.topAnchor.constraint(equalTo: container.topAnchor)
        self.scrollTopWithoutStatus = scrollTopWithoutStatus
        statusLayout = [
            importStatusView.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            importStatusView.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            importStatusView.topAnchor.constraint(equalTo: container.topAnchor),
            importStatusView.heightAnchor.constraint(equalToConstant: 52),
            scrollViewport.topAnchor.constraint(equalTo: importStatusView.bottomAnchor),
        ]
        NSLayoutConstraint.activate([
            scrollViewport.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            scrollViewport.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            scrollTopWithoutStatus,
            scrollViewport.bottomAnchor.constraint(equalTo: container.bottomAnchor),
            emptyState.centerXAnchor.constraint(equalTo: scrollViewport.centerXAnchor),
            emptyState.centerYAnchor.constraint(equalTo: scrollViewport.centerYAnchor, constant: -24),
            emptyState.widthAnchor.constraint(lessThanOrEqualToConstant: 380),
        ])
        view = container
        rebuildSections()
        updateEmptyState()
    }

    private func installScrollView(_ scroll: NSScrollView) {
        scroll.translatesAutoresizingMaskIntoConstraints = false
        scroll.hasVerticalScroller = !videos.isEmpty
        scroll.autohidesScrollers = true
        scroll.drawsBackground = false
        // The viewport is already below the rule bar and any active status.
        scroll.automaticallyAdjustsContentInsets = false
        scroll.contentView.clipsToBounds = true
        scroll.contentView.postsBoundsChangedNotifications = true
        scrollObserver.map(NotificationCenter.default.removeObserver)
        // Snapshots of leaving thumbnails sit above the grid and would not scroll with it. Only a
        // scroll moves them out of place: the grid getting shorter, as when the removal notice
        // appears above it, moves them along with it.
        overlayScrollOrigin = scroll.contentView.bounds.origin
        scrollObserver = NotificationCenter.default.addObserver(
            forName: NSView.boundsDidChangeNotification,
            object: scroll.contentView,
            queue: .main
        ) { [weak self, weak clipView = scroll.contentView] _ in
            MainActor.assumeIsolated {
                guard let self, let origin = clipView?.bounds.origin, origin != self.overlayScrollOrigin else { return }
                self.overlayScrollOrigin = origin
                self.filterResultOverlay.removeSnapshots()
                // Items scrolling in are placed on the grid's next layout pass.
                DispatchQueue.main.async { [weak self] in self?.refreshHover() }
            }
        }
        scrollViewport.addSubview(scroll, positioned: .below, relativeTo: filterResultOverlay)
        scroll.documentView = collectionView
        NSLayoutConstraint.activate([
            scroll.leadingAnchor.constraint(equalTo: scrollViewport.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: scrollViewport.trailingAnchor),
            scroll.topAnchor.constraint(equalTo: scrollViewport.topAnchor),
            scroll.bottomAnchor.constraint(equalTo: scrollViewport.bottomAnchor),
        ])
    }

    /// Marks the one item under the pointer, and skims it where the pointer is. The grid's layout
    /// decides it, after every pointer move and scroll: items scrolling under a still pointer get no
    /// reliable exit or entry of their own.
    private func refreshHover() {
        guard let window = collectionView.window else { return }
        let point = collectionView.convert(window.mouseLocationOutsideOfEventStream, from: nil)
        let pointed = window.isKeyWindow && collectionView.visibleRect.contains(point)
            ? collectionView.indexPathForItem(at: point)
            : nil
        for indexPath in collectionView.indexPathsForVisibleItems() {
            guard let item = collectionView.item(at: indexPath) as? VideoCollectionViewItem else { continue }
            if indexPath == pointed {
                item.setHovered(true, skimmingAt: skimsVideos ? item.view.convert(point, from: collectionView) : nil)
            } else {
                item.setHovered(false, skimmingAt: nil)
            }
        }
    }

    private func renewScrollViewAfterPinnedHeaders() {
        // On macOS 26+, AppKit can keep the old pinned header's blur after
        // removing its supplementary view. Replacing the host removes that effect.
        let oldScroll = scrollView
        let origin = oldScroll.contentView.bounds.origin
        let window = oldScroll.window
        let firstResponder = window?.firstResponder
        let focusedGrid = firstResponder === collectionView
            || (firstResponder as? NSView)?.isDescendant(of: collectionView) == true
        let focusedScroll = firstResponder === oldScroll

        oldScroll.documentView = nil
        oldScroll.removeFromSuperview()
        let replacement = NSScrollView()
        scrollView = replacement
        installScrollView(replacement)
        scrollViewport.layoutSubtreeIfNeeded()
        replacement.contentView.scroll(to: origin)
        replacement.reflectScrolledClipView(replacement.contentView)

        if focusedGrid {
            window?.makeFirstResponder(firstResponder)
        } else if focusedScroll {
            window?.makeFirstResponder(replacement)
        }
    }

    func setGrouping(_ preference: VideoGroupingPreference) {
        loadViewIfNeeded()
        guard grouping != preference else { return }
        let wasGrouped = isGrouped
        if #available(macOS 26.0, *), wasGrouped, groupsDuplicates == false, preference.key == .none {
            renewScrollViewAfterPinnedHeaders()
        }
        grouping = preference
        collapsedGroupIDs.removeAll()
        rebuildSections()
        reloadCollectionDataPreservingSelection()

        if preference.key == .none, wasGrouped,
           let selectedID = videos.first(where: { selectedVideoIDs.contains($0.id) })?.id,
           let selectedIndexPath = indexPath(forVideoID: selectedID) {
            collectionView.scrollToItems(at: [selectedIndexPath], scrollPosition: .nearestVerticalEdge)
        } else {
            scrollView.contentView.scroll(to: .zero)
            scrollView.reflectScrolledClipView(scrollView.contentView)
        }
    }

    func setGroupsDuplicates(_ groupsDuplicates: Bool) {
        loadViewIfNeeded()
        guard self.groupsDuplicates != groupsDuplicates else { return }
        if #available(macOS 26.0, *), groupsDuplicates == false, grouping.key == .none {
            renewScrollViewAfterPinnedHeaders()
        }
        self.groupsDuplicates = groupsDuplicates
        collapsedGroupIDs.removeAll()
        rebuildSections()
        reloadCollectionDataPreservingSelection()
    }

    func setGroupsByAddedFolder(_ groupsByAddedFolder: Bool) {
        loadViewIfNeeded()
        guard self.groupsByAddedFolder != groupsByAddedFolder else { return }
        if #available(macOS 26.0, *), groupsByAddedFolder == false, groupsDuplicates == false, grouping.key == .none {
            renewScrollViewAfterPinnedHeaders()
        }
        self.groupsByAddedFolder = groupsByAddedFolder
        collapsedGroupIDs.removeAll()
        rebuildSections()
        reloadCollectionDataPreservingSelection()
    }

    private func groupBucket(for video: VideoRecord) -> VideoGroupBucket {
        VideoGroupBucket.bucket(for: video, key: grouping.key)
    }

    private func rebuildSections() {
        if groupsByAddedFolder {
            sections = Self.addedFolderSections(videos, folder: addedFolder ?? { (_: VideoRecord) -> VideoAddedFolder? in nil })
            collapsedGroupIDs.formIntersection(sections.map(\.id))
            updateCollectionLayoutForGrouping()
            return
        }
        if groupsDuplicates {
            sections = Self.duplicateSections(videos)
            collapsedGroupIDs.formIntersection(sections.map(\.id))
            updateCollectionLayoutForGrouping()
            return
        }
        guard grouping.key != .none else {
            sections = [GroupSection(id: "all", title: nil, videos: videos)]
            collapsedGroupIDs.removeAll()
            updateCollectionLayoutForGrouping()
            return
        }

        var buckets: [String: (bucket: VideoGroupBucket, videos: [VideoRecord])] = [:]
        for video in videos {
            let bucket = groupBucket(for: video)
            buckets[bucket.id, default: (bucket, [])].videos.append(video)
        }
        sections = buckets.values
            .sorted { left, right in
                if left.bucket.isUnknown != right.bucket.isUnknown {
                    return right.bucket.isUnknown
                }
                if let leftName = left.bucket.sortName, let rightName = right.bucket.sortName {
                    var order = leftName.localizedStandardCompare(rightName)
                    // Unnamed tags differing only in case compare the same; keep their order stable.
                    if order == .orderedSame { order = left.bucket.id < right.bucket.id ? .orderedAscending : .orderedDescending }
                    return grouping.direction == .ascending ? order == .orderedAscending : order == .orderedDescending
                }
                if grouping.direction == .descending, grouping.key.hasDirection {
                    return left.bucket.rank > right.bucket.rank
                }
                return left.bucket.rank < right.bucket.rank
            }
            .map { value in
                GroupSection(
                    id: "\(grouping.key.rawValue).\(value.bucket.id)",
                    title: value.bucket.title,
                    videos: value.videos
                )
            }
        collapsedGroupIDs.formIntersection(sections.map(\.id))
        updateCollectionLayoutForGrouping()
    }

    /// One section per content, in the order the videos come, named after its first video. A search
    /// can leave one video of a group; it still shows, so every listed video can be seen.
    private static func duplicateSections(_ videos: [VideoRecord]) -> [GroupSection] {
        var order: [Data] = []
        var members: [Data: [VideoRecord]] = [:]
        for video in videos {
            guard let fingerprint = video.contentFingerprint else { continue }
            if members[fingerprint] == nil { order.append(fingerprint) }
            members[fingerprint, default: []].append(video)
        }
        return order.compactMap { fingerprint in
            guard let group = members[fingerprint] else { return nil }
            return GroupSection(
                id: "duplicates." + fingerprint.map { String(format: "%02x", $0) }.joined(),
                title: group[0].filename,
                videos: group
            )
        }
    }

    /// One section per folder, in the order the videos come; videos with no known folder last.
    static func addedFolderGroups(
        _ videos: [VideoRecord], folder: (VideoRecord) -> VideoAddedFolder?
    ) -> [(id: String, title: String?, videos: [VideoRecord])] {
        var order: [String] = []
        var titles: [String: String] = [:]
        var members: [String: [VideoRecord]] = [:]
        var unknown: [VideoRecord] = []
        for video in videos {
            guard let folder = folder(video) else {
                unknown.append(video)
                continue
            }
            if members[folder.path] == nil {
                order.append(folder.path)
                titles[folder.path] = folder.title
            }
            members[folder.path, default: []].append(video)
        }
        var sections = order.map { path in
            (id: "folder." + path, title: titles[path], videos: members[path] ?? [])
        }
        if unknown.isEmpty == false {
            sections.append((
                id: "folder.unknown",
                title: String(localized: "unavailable.group.unknownFolder", defaultValue: "Unknown Folder"),
                videos: unknown
            ))
        }
        return sections
    }

    private static func addedFolderSections(
        _ videos: [VideoRecord], folder: (VideoRecord) -> VideoAddedFolder?
    ) -> [GroupSection] {
        addedFolderGroups(videos, folder: folder).map { GroupSection(id: $0.id, title: $0.title, videos: $0.videos) }
    }

    private func updateCollectionLayoutForGrouping() {
        guard let layout = collectionView.collectionViewLayout as? NSCollectionViewFlowLayout else { return }
        layout.headerReferenceSize = isGrouped ? NSSize(width: 0, height: 34) : .zero
        layout.sectionHeadersPinToVisibleBounds = isGrouped
        layout.sectionInset = NSEdgeInsets(
            top: isGrouped ? 8 : 20,
            left: Self.contentLeadingInset,
            bottom: 20,
            right: 20
        )
        layout.invalidateLayout()
    }

    var canExpandAllGroups: Bool {
        isGrouped && sections.contains { collapsedGroupIDs.contains($0.id) }
    }

    var canCollapseAllGroups: Bool {
        isGrouped && sections.contains { collapsedGroupIDs.contains($0.id) == false }
    }

    func setAllGroupsExpanded(_ expanded: Bool) {
        guard isGrouped else { return }
        let collapsed = expanded ? Set<String>() : Set(sections.map(\.id))
        guard collapsed != collapsedGroupIDs else { return }
        collapsedGroupIDs = collapsed
        reloadCollectionDataPreservingSelection()
        notifySelectionChanged()
    }

    private func toggleGroup(_ groupID: String) {
        if collapsedGroupIDs.contains(groupID) {
            collapsedGroupIDs.remove(groupID)
        } else {
            collapsedGroupIDs.insert(groupID)
        }
        reloadCollectionDataPreservingSelection()
        notifySelectionChanged()
    }

    private func video(at indexPath: IndexPath) -> VideoRecord? {
        guard sections.indices.contains(indexPath.section),
              sections[indexPath.section].videos.indices.contains(indexPath.item),
              collapsedGroupIDs.contains(sections[indexPath.section].id) == false else {
            return nil
        }
        return sections[indexPath.section].videos[indexPath.item]
    }

    private func indexPath(forVideoID videoID: String) -> IndexPath? {
        for (sectionIndex, section) in sections.enumerated() where collapsedGroupIDs.contains(section.id) == false {
            if let itemIndex = section.videos.firstIndex(where: { $0.id == videoID }) {
                return IndexPath(item: itemIndex, section: sectionIndex)
            }
        }
        return nil
    }

    private func visibleItemIndexPaths() -> [IndexPath] {
        var indexPaths: [IndexPath] = []
        for (sectionIndex, section) in sections.enumerated()
            where collapsedGroupIDs.contains(section.id) == false {
            indexPaths.append(contentsOf: section.videos.indices.map {
                IndexPath(item: $0, section: sectionIndex)
            })
        }
        return indexPaths
    }

    /// ⌘A: every video the grid shows, leaving collapsed groups out like a Shift-click range does.
    func selectAllVisibleVideos() {
        selectedVideoIDs = Set(visibleItemIndexPaths().compactMap { video(at: $0)?.id })
        syncCollectionSelectionFromIDs()
        notifySelectionChanged()
    }

    var hasVisibleVideos: Bool {
        visibleItemIndexPaths().isEmpty == false
    }

    /// Select All from the sidebar: the grid takes keyboard focus too, so the next key acts on the
    /// selected videos rather than on the sidebar row.
    func selectAllVisibleVideosAndFocus() {
        selectAllVisibleVideos()
        view.window?.makeFirstResponder(collectionView)
    }

    /// View → Focus Video Grid: the grid takes keyboard focus; with no video selected, the first one is
    /// selected so the arrow keys and Video menu commands act right away, as in Finder.
    func focusGrid() {
        loadViewIfNeeded()
        if collectionView.selectionIndexPaths.isEmpty,
           let first = visibleItemIndexPaths().first,
           let video = video(at: first) {
            selectedVideoIDs = [video.id]
            selectionAnchorVideoID = video.id
            syncCollectionSelectionFromIDs()
            collectionView.scrollToItems(at: [first], scrollPosition: .nearestHorizontalEdge)
            notifySelectionChanged()
        }
        view.window?.makeFirstResponder(collectionView)
    }

    private func syncCollectionSelectionFromIDs() {
        isSynchronizingSelection = true
        collectionView.selectionIndexPaths = Set(selectedVideoIDs.compactMap(indexPath(forVideoID:)))
        isSynchronizingSelection = false
    }

    private func reloadCollectionDataPreservingSelection() {
        isSynchronizingSelection = true
        collectionView.reloadData()
        collectionView.selectionIndexPaths = Set(selectedVideoIDs.compactMap(indexPath(forVideoID:)))
        isSynchronizingSelection = false
    }

    func setImportState(_ state: LibraryImportState) {
        loadViewIfNeeded()
        // The banner keeps the other import's progress and its Cancel button, so this appears as a notice.
        if case let .failed(message, othersRemain: true) = state {
            showImportNotice(title: String(localized: .importFailedTitle), detail: message)
            return
        }
        importState = state
        renderImportState(state)
    }

    private func renderImportState(_ state: LibraryImportState) {
        switch state {
        case .idle:
            hideImportStatus()
        case let .importing(title, detail, progress):
            importStatusView.configureImporting(title: title, detail: detail, progress: progress)
            showImportStatus()
        case let .completed(summary):
            hideImportStatus()
            showImportResult(summary)
        case .cancelled:
            hideImportStatus()
            showImportNotice(
                title: String(localized: .importCancelledTitle),
                detail: String(localized: .importCancelledDetail)
            )
        case let .failed(message, _):
            importStatusView.configureFinished(
                title: String(localized: .importFailedTitle),
                detail: message
            )
            showImportStatus()
        }
    }

    /// Relink results are one-off, so they appear as a notice that fades on its own; the import banner is left as it is.
    func setOperationStatus(_ status: LibraryOperationStatus?) {
        loadViewIfNeeded()
        // A content check finishing later reports wherever the person is now.
        if let status, status.isFolderRelinkCheckResult == false,
           relinkBrowsingContextRevision != browsingContextRevision {
            return
        }
        if let relinkNotice {
            TransientNotice.dismiss(relinkNotice)
            self.relinkNotice = nil
        }
        guard let status, let window = view.window else { return }
        switch status {
        case let .relinkSucceeded(filename):
            relinkNotice = TransientNotice.show(
                in: window,
                title: String(
                    localized: "unavailable.relink.succeeded",
                    defaultValue: "Relinked"
                ),
                detail: String(
                    format: String(
                        localized: "unavailable.relink.succeeded.detail",
                        defaultValue: "“%@” is accessible again"
                    ),
                    filename
                )
            )
        case let .relinkExisting(existingVideoID, isUnavailable):
            relinkNotice = TransientNotice.show(
                in: window,
                title: String(
                    localized: "unavailable.relink.existing.title",
                    defaultValue: "The selected file already exists in Tagivy"
                ),
                detail: String(
                    localized: "unavailable.relink.existing.detail",
                    defaultValue: "The current unavailable record was not changed."
                ),
                action: TransientNotice.Action(title: String(
                    localized: "unavailable.relink.existing.view",
                    defaultValue: "View Existing Video"
                )) { [weak self] in
                    self?.onViewVideos?(VideoRevealRequest(
                        videoIDs: [existingVideoID],
                        destination: isUnavailable ? .unavailable : .all
                    ))
                }
            )
        case let .relinkFailed(videoID, message):
            relinkNotice = TransientNotice.show(
                in: window,
                title: String(
                    localized: "unavailable.relink.failed",
                    defaultValue: "Could Not Relink Original"
                ),
                detail: message,
                action: TransientNotice.Action(title: String(localized: "action.retry", defaultValue: "Retry")) { [weak self] in
                    self?.onRetryRelinkVideo(videoID)
                }
            )
        case let .folderRelinkSucceeded(count):
            relinkNotice = TransientNotice.show(
                in: window,
                title: String(localized: "unavailable.relink.succeeded", defaultValue: "Relinked"),
                detail: String(
                    format: String(
                        localized: "unavailable.relinkFolder.succeeded.detail",
                        defaultValue: "Videos accessible again: %lld"
                    ),
                    count
                )
            )
        case let .folderRelinkUnlinked(count):
            relinkNotice = TransientNotice.show(
                in: window,
                title: String(
                    localized: "unavailable.relinkFolder.unlinked.title",
                    defaultValue: "Some Relinked Files Were Different Videos"
                ),
                detail: String(
                    format: String(
                        localized: "unavailable.relinkFolder.unlinked.detail",
                        defaultValue: "Unlinked again after checking their content: %lld"
                    ),
                    count
                )
            )
        }
    }

    func setRelinkingVideoIDs(_ videoIDs: Set<String>) {
        let headersChange = groupsByAddedFolder && relinkingVideoIDs.isEmpty != videoIDs.isEmpty
        relinkingVideoIDs = videoIDs
        if headersChange { reloadCollectionDataPreservingSelection() }
        if videoIDs.isEmpty == false {
            relinkBrowsingContextRevision = browsingContextRevision
        } else {
            relinkBrowsingContextRevision = nil
        }
    }

    private func clearFinishedImportState() {
        guard case .importing = importState else {
            setImportState(.idle)
            return
        }
    }

    func endBrowsingContextNotificationLifecycle() {
        browsingContextRevision &+= 1
        clearFinishedImportState()
    }

    private func dismissNotification() {
        setImportState(.idle)
    }

    /// Undo stays on Edit > Undo after the notice fades; the notice goes as soon as the removal can no longer be undone.
    func showVideoRemovalUndo(videoCount: Int) {
        guard let window = view.window else { return }
        videoRemovalNotice = TransientNotice.show(
            in: window,
            title: String(localized: .videoResultRemoved(videoCount)),
            detail: String(localized: .importResultOriginalRemains(videoCount)),
            action: TransientNotice.Action(title: String(localized: .actionUndo)) { [weak self] in
                self?.onUndoLastMutation()
            }
        )
    }

    func removeVideoRemovalUndoOffer() {
        guard let videoRemovalNotice else { return }
        TransientNotice.dismiss(videoRemovalNotice)
        self.videoRemovalNotice = nil
    }

    /// The import result, naming only the counts that aren't zero.
    static func importResultParts(
        added: Int,
        existing: Int,
        createdFolderTags: Int,
        failedVideos: Int,
        failedInputs: Int
    ) -> [String] {
        var parts: [String] = []
        if added > 0 { parts.append(String(localized: .importResultAdded(added))) }
        if existing > 0 { parts.append(String(localized: .importResultExisting(existing))) }
        if createdFolderTags > 0 { parts.append(String(localized: .importResultFolderTagsCreated(createdFolderTags))) }
        if failedVideos > 0 { parts.append(String(localized: .importResultFailedVideo(failedVideos))) }
        if failedInputs > 0 { parts.append(String(localized: .importResultFailedInput(failedInputs))) }
        return parts
    }

    /// A finished import is a one-off result, so it fades on its own like other notices; only an import
    /// in progress or one that failed keeps the banner above the grid.
    private func showImportResult(_ summary: LibraryImportSummary) {
        let hasReportedResult = summary.addedCount > 0
            || summary.existingCount > 0
            || summary.failedVideoCount > 0
            || summary.failedInputCount > 0
        guard hasReportedResult else {
            showImportNotice(
                title: String(localized: .importNoVideosTitle),
                detail: summary.checkedFolderCount == summary.checkedInputCount
                    ? String(localized: .importCheckedFolderCount(summary.checkedInputCount))
                    : String(localized: .importCheckedItemCount(summary.checkedInputCount))
            )
            return
        }
        let detail = AppLocalization.list(Self.importResultParts(
            added: summary.addedCount,
            existing: summary.existingCount,
            createdFolderTags: summary.createdFolderTagCount,
            failedVideos: summary.failedVideoCount,
            failedInputs: summary.failedInputCount
        ))
        let request = summary.existingVideoIDs.isEmpty
            ? VideoRevealRequest(videoIDs: summary.addedVideoIDs, destination: .recent)
            : VideoRevealRequest(videoIDs: summary.addedVideoIDs + summary.existingVideoIDs, destination: .all)
        let action = request.videoIDs.isEmpty
            ? nil
            : TransientNotice.Action(title: String(localized: .actionView)) { [weak self] in
                self?.onViewVideos?(request)
            }
        showImportNotice(title: summary.title, detail: detail, action: action)
    }

    private func showImportNotice(title: String, detail: String, action: TransientNotice.Action? = nil) {
        guard let window = view.window else { return }
        TransientNotice.show(in: window, title: title, detail: detail, action: action)
    }

    private func showImportStatus() {
        guard importStatusView.superview == nil else { return }
        view.addSubview(importStatusView)
        scrollTopWithoutStatus?.isActive = false
        NSLayoutConstraint.activate(statusLayout)
    }

    private func hideImportStatus() {
        guard importStatusView.superview != nil else { return }
        NSLayoutConstraint.deactivate(statusLayout)
        importStatusView.removeFromSuperview()
        scrollTopWithoutStatus?.isActive = true
    }

    func setVideos(_ videos: [VideoRecord], resetBrowsingState: Bool = false, isFilterChange: Bool = false) {
        loadViewIfNeeded()
        // Folder groups come from the library, not from the videos, so each new list regroups.
        if !resetBrowsingState, groupsByAddedFolder == false, self.videos.map(\.id) == videos.map(\.id),
           zip(self.videos, videos).allSatisfy({ groupBucket(for: $0.0).id == groupBucket(for: $0.1).id }) {
            for video in videos { updateVideo(video, refreshThumbnail: false) }
            return
        }
        var transition = beginFilterResultTransition(
            isFilterChange: isFilterChange,
            newIDs: Set(videos.map(\.id))
        )
        selectedVideoIDs = resetBrowsingState ? [] : selectedVideoIDs.intersection(videos.map(\.id))
        self.videos = videos
        if resetBrowsingState {
            selectionAnchorVideoID = nil
            collapsedGroupIDs.removeAll()
        } else if let selectionAnchorVideoID,
           videos.contains(where: { $0.id == selectionAnchorVideoID }) == false {
            self.selectionAnchorVideoID = nil
        }
        rebuildSections()
        transition = transition.flatMap { snapshotLeavingThumbnails($0, resetsScroll: resetBrowsingState) }
        reloadCollectionDataPreservingSelection()
        if resetBrowsingState {
            scrollView.contentView.scroll(to: .zero)
            scrollView.reflectScrolledClipView(scrollView.contentView)
        }
        scrollView.hasVerticalScroller = videos.isEmpty == false
        transition.map(finishFilterResultTransition)
        updateEmptyState()
        notifySelectionChanged()
        // Other videos now sit under the pointer; the grid places them on its next layout pass.
        DispatchQueue.main.async { [weak self] in self?.refreshHover() }
    }

    /// Set while removed videos leave the grid, so they shrink away as deleted rather than filtered.
    private var isRemovingVideosAhead = false

    /// Takes videos being removed off the grid at once, while the library deletes them: they shrink
    /// toward their centre and fade, as in Photos, while the rest close the gap.
    func removeVideosAhead(ids: [String]) {
        let removedIDs = Set(ids)
        guard videos.contains(where: { removedIDs.contains($0.id) }) else { return }
        isRemovingVideosAhead = true
        setVideos(videos.filter { removedIDs.contains($0.id) == false }, isFilterChange: true)
        isRemovingVideosAhead = false
    }

    // MARK: - Filter result transition

    private struct PendingFilterResultTransition {
        let newIDs: Set<String>
        let departing: [(id: String, view: NSView)]
        /// Where each departing thumbnail was drawn, in the overlay's coordinates.
        let startFrames: [String: NSRect]
        /// Position of the first departing thumbnail in the old display order.
        let firstDepartingIndex: Int
        var snapshots: [String: CALayer] = [:]

        var departingIDs: [String] { departing.map(\.id) }
    }

    /// Stops what an earlier filter change left running, then records where the on-screen thumbnails
    /// are so the coming reload can be animated, or starts a crossfade when motion is reduced.
    private func beginFilterResultTransition(isFilterChange: Bool, newIDs: Set<String>) -> PendingFilterResultTransition? {
        cancelFilterResultTransition()
        let canAnimate = isFilterChange && view.window != nil && view.isHiddenOrHasHiddenAncestor == false
        let departing = canAnimate ? onScreenItemViews() : []
        let style = FilterResultTransition.style(
            isFilterChange: canAnimate,
            reduceMotion: NSWorkspace.shared.accessibilityDisplayShouldReduceMotion,
            oldVisibleIDs: departing.map(\.id),
            newIDs: newIDs
        )
        switch style {
        case .instant:
            return nil
        case .crossfade:
            let fade = CATransition()
            fade.type = .fade
            fade.duration = FilterResultTransition.reducedMotionCrossfadeDuration
            scrollView.contentView.layer?.add(fade, forKey: kCATransition)
            return nil
        case .animated:
            break
        }
        let overlay = filterResultOverlay
        var startFrames: [String: NSRect] = [:]
        for (id, itemView) in departing {
            let offset = itemView.layer.map { GridReflow.currentOffset(of: $0, frame: itemView.frame) } ?? .zero
            startFrames[id] = overlay.convert(itemView.frame.offsetBy(dx: offset.width, dy: offset.height), from: collectionView)
        }
        let departingIDs = Set(departing.map(\.id))
        return PendingFilterResultTransition(
            newIDs: newIDs,
            departing: departing,
            startFrames: startFrames,
            firstDepartingIndex: displayOrder().firstIndex(where: departingIDs.contains) ?? 0
        )
    }

    /// Runs after the sections hold the new result but before the grid reloads, while the item
    /// views still show the old one. Snapshots only the thumbnails expected to leave the screen,
    /// and gives up before any snapshot when the change is expected to land without motion.
    private func snapshotLeavingThumbnails(
        _ pending: PendingFilterResultTransition,
        resetsScroll: Bool
    ) -> PendingFilterResultTransition? {
        guard let layout = collectionView.collectionViewLayout as? NSCollectionViewFlowLayout else { return nil }
        let newOrder = displayOrder()
        let window = FilterResultTransition.expectedOnScreenRange(
            firstOldIndex: resetsScroll ? 0 : pending.firstDepartingIndex,
            onScreenCount: pending.departing.count,
            newCount: newOrder.count
        )
        guard FilterResultTransition.plan(
            oldVisibleIDs: pending.departingIDs,
            newVisibleIDs: Array(newOrder[window]),
            newIDs: pending.newIDs
        ) != nil else { return nil }
        let newIndices = Dictionary(newOrder.enumerated().map { ($0.element, $0.offset) }, uniquingKeysWith: { first, _ in first })
        let leaving = Set(FilterResultTransition.idsExpectedToLeaveScreen(
            oldVisibleIDs: pending.departingIDs,
            newIndices: newIndices,
            expectedOnScreen: window,
            margin: columnCount(in: layout, itemWidth: layout.itemSize.width)
        ))
        var result = pending
        let scale = view.window?.backingScaleFactor ?? 2
        for (id, itemView) in pending.departing where leaving.contains(id) {
            guard let frame = pending.startFrames[id], let layer = itemView.layer,
                  let image = FilterResultTransition.snapshot(of: layer, scale: scale) else { continue }
            let snapshot = CALayer()
            snapshot.frame = frame
            snapshot.contents = image
            snapshot.contentsScale = scale
            result.snapshots[id] = snapshot
        }
        return result
    }

    /// Runs after the grid has reloaded with the new result.
    private func finishFilterResultTransition(_ pending: PendingFilterResultTransition) {
        // Settle the scroll position first; a later clamp would drop the snapshots added below.
        scrollView.layoutSubtreeIfNeeded()
        collectionView.layoutSubtreeIfNeeded()
        let arriving = onScreenItemViews()
        guard let plan = FilterResultTransition.plan(
            oldVisibleIDs: pending.departingIDs,
            newVisibleIDs: arriving.map(\.id),
            newIDs: pending.newIDs
        ) else { return }
        let overlay = filterResultOverlay
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        let arrivingViews = Dictionary(arriving.map { ($0.id, $0.view) }, uniquingKeysWith: { first, _ in first })

        for id in plan.removed {
            guard let snapshot = pending.snapshots[id] else { continue }
            overlay.layer?.addSublayer(snapshot)
            FilterResultTransition.fadeOut(snapshot, asDeletion: isRemovingVideosAhead)
        }
        for id in plan.staying {
            guard let start = pending.startFrames[id] else { continue }
            if let itemView = arrivingViews[id], let layer = itemView.layer {
                let end = overlay.convert(itemView.frame, from: collectionView)
                GridReflow.glide(layer, from: CGSize(width: start.minX - end.minX, height: start.minY - end.minY))
            } else if let snapshot = pending.snapshots[id] {
                // Still in the result but moved off screen, or into a collapsed group: show it leaving.
                overlay.layer?.addSublayer(snapshot)
                if let path = indexPath(forVideoID: id),
                   let attributes = collectionView.layoutAttributesForItem(at: path) {
                    let end = overlay.convert(attributes.frame, from: collectionView)
                    snapshot.frame = end
                    CATransaction.begin()
                    CATransaction.setDisableActions(true)
                    CATransaction.setCompletionBlock { snapshot.removeFromSuperlayer() }
                    GridReflow.glide(snapshot, from: CGSize(width: start.minX - end.minX, height: start.minY - end.minY))
                    CATransaction.commit()
                } else {
                    FilterResultTransition.fadeOut(snapshot)
                }
            }
        }
        let insertedViews = Set(plan.inserted.compactMap { arrivingViews[$0].map(ObjectIdentifier.init) })
        for item in collectionView.visibleItems() where insertedViews.contains(ObjectIdentifier(item.view)) {
            (item as? VideoCollectionViewItem)?.fadeInAsNewResult()
        }
    }

    /// Lands an earlier filter change at once, so the next one starts from a settled grid.
    private func cancelFilterResultTransition() {
        filterResultOverlay.removeSnapshots()
        for item in collectionView.visibleItems() {
            (item as? VideoCollectionViewItem)?.cancelNewResultFade()
        }
    }

    /// Video IDs in the order the grid shows them, skipping collapsed groups.
    private func displayOrder() -> [String] {
        sections.filter { collapsedGroupIDs.contains($0.id) == false }.flatMap { $0.videos.map(\.id) }
    }

    /// Thumbnails that are at least partly on screen, with the video each one shows.
    private func onScreenItemViews() -> [(id: String, view: NSView)] {
        let visibleRect = collectionView.visibleRect
        return collectionView.visibleItems().compactMap { item in
            guard item.view.frame.intersects(visibleRect),
                  let path = collectionView.indexPath(for: item),
                  let video = video(at: path) else { return nil }
            return (video.id, item.view)
        }
    }

    func updateVideo(_ video: VideoRecord, refreshThumbnail: Bool = true) {
        guard let index = videos.firstIndex(where: { $0.id == video.id }), refreshThumbnail || videos[index] != video else { return }
        let previous = videos[index]
        videos[index] = video
        if groupBucket(for: previous).id == groupBucket(for: video).id {
            for section in sections.indices {
                if let item = sections[section].videos.firstIndex(where: { $0.id == video.id }) {
                    sections[section].videos[item] = video
                    let path = IndexPath(item: item, section: section)
                    if let cell = collectionView.item(at: path) as? VideoCollectionViewItem {
                        cell.sharpThumbnail = sharpThumbnail
                        cell.skimmingFrames = skimmingFrames
                        cell.setShowsWholeFrame(showsAspectRatioGrid, animated: false)
                        cell.setShowsFileNames(showsFileNames)
                        cell.configure(with: video, thumbnailURL: thumbnailURL(video), refreshThumbnail: refreshThumbnail)
                    }
                    break
                }
            }
        } else {
            rebuildSections()
            reloadCollectionDataPreservingSelection()
        }
        if selectedVideoIDs.contains(video.id) { notifySelectionChanged() }
    }

    // Actual viewport first, nearby items next, then the current displayed ordering.
    func mediaPriorityVideoIDs() -> [String] {
        guard isViewLoaded, !view.isHidden else { return [] }
        let ordered = sections.filter { !collapsedGroupIDs.contains($0.id) }.flatMap { $0.videos.map(\.id) }
        let visible = Set(collectionView.visibleItems().compactMap { item -> String? in
            guard let path = collectionView.indexPath(for: item) else { return nil }
            return video(at: path)?.id
        })
        let indices = ordered.indices.filter { visible.contains(ordered[$0]) }
        guard let first = indices.first, let last = indices.last else { return ordered }
        let nearby = Array(ordered[max(0, first - 12)..<min(ordered.count, last + 13)])
        var seen = Set<String>()
        return (ordered.filter { visible.contains($0) } + nearby + ordered).filter { seen.insert($0).inserted }
    }

    func selectedVideos() -> [VideoRecord] {
        videosInGridOrder(selectedVideoIDs)
    }

    private func videosInGridOrder(_ ids: Set<String>) -> [VideoRecord] {
        videos.filter { ids.contains($0.id) }
    }

    func setSelectedVideoIDs(_ videoIDs: [String], notify: Bool = true) {
        loadViewIfNeeded()
        selectedVideoIDs = Set(videoIDs).intersection(videos.map(\.id))
        syncCollectionSelectionFromIDs()
        if notify { notifySelectionChanged() }
    }

    @discardableResult
    func selectAndRevealVideos(ids videoIDs: [String]) -> Bool {
        loadViewIfNeeded()
        var seen = Set<String>()
        let uniqueVideoIDs = videoIDs.filter { seen.insert($0).inserted }
        guard uniqueVideoIDs.isEmpty == false,
              uniqueVideoIDs.allSatisfy({ id in videos.contains(where: { $0.id == id }) }) else {
            return false
        }
        let targetGroupIDs = Set(sections.compactMap { section in
            section.videos.contains(where: { uniqueVideoIDs.contains($0.id) }) ? section.id : nil
        })
        if collapsedGroupIDs.isDisjoint(with: targetGroupIDs) == false {
            collapsedGroupIDs.subtract(targetGroupIDs)
            reloadCollectionDataPreservingSelection()
        }
        selectedVideoIDs = Set(uniqueVideoIDs)
        selectionAnchorVideoID = uniqueVideoIDs[0]
        syncCollectionSelectionFromIDs()
        guard let firstIndexPath = indexPath(forVideoID: uniqueVideoIDs[0]) else { return false }
        collectionView.scrollToItems(at: [firstIndexPath], scrollPosition: .centeredVertically)
        // The shown videos are selected to act on, so commands such as Remove reach them. Text being
        // typed keeps its focus.
        if let window = view.window, (window.firstResponder is NSText) == false {
            window.makeFirstResponder(collectionView)
        }
        notifySelectionChanged()
        return true
    }

    func showRestoredVideos(_ videoIDs: [String]) {
        setSelectedVideoIDs(videoIDs)
        videoRemovalNotice = nil
        guard let window = view.window else { return }
        TransientNotice.show(
            in: window,
            title: String(localized: .importResultRestored(videoIDs.count)),
            detail: String(localized: .importResultRestoredDetail(videoIDs.count))
        )
    }

    func numberOfSections(in collectionView: NSCollectionView) -> Int {
        sections.count
    }

    func collectionView(_ collectionView: NSCollectionView, numberOfItemsInSection section: Int) -> Int {
        guard sections.indices.contains(section), collapsedGroupIDs.contains(sections[section].id) == false else {
            return 0
        }
        return sections[section].videos.count
    }

    func collectionView(
        _ collectionView: NSCollectionView,
        itemForRepresentedObjectAt indexPath: IndexPath
    ) -> NSCollectionViewItem {
        guard let item = collectionView.makeItem(
            withIdentifier: Self.itemIdentifier,
            for: indexPath
        ) as? VideoCollectionViewItem else {
            return NSCollectionViewItem()
        }
        guard let video = video(at: indexPath) else { return item }
        item.sharpThumbnail = sharpThumbnail
        item.skimmingFrames = skimmingFrames
        item.setShowsWholeFrame(showsAspectRatioGrid, animated: false)
        item.setShowsFileNames(showsFileNames)
        item.configure(with: video, thumbnailURL: thumbnailURL(video))
        return item
    }

    func collectionView(
        _ collectionView: NSCollectionView,
        viewForSupplementaryElementOfKind kind: NSCollectionView.SupplementaryElementKind,
        at indexPath: IndexPath
    ) -> NSView {
        guard kind == NSCollectionView.elementKindSectionHeader,
              isGrouped,
              sections.indices.contains(indexPath.section),
              let header = collectionView.makeSupplementaryView(
                ofKind: kind,
                withIdentifier: Self.groupHeaderIdentifier,
                for: indexPath
              ) as? VideoGroupHeaderView else {
            return NSView()
        }
        let section = sections[indexPath.section]
        header.configure(
            title: section.title ?? "",
            count: section.videos.count,
            isExpanded: collapsedGroupIDs.contains(section.id) == false,
            canExpandAll: canExpandAllGroups,
            canCollapseAll: canCollapseAllGroups,
            onToggle: { [weak self] in self?.toggleGroup(section.id) },
            onSetAllExpanded: { [weak self] expanded in self?.setAllGroupsExpanded(expanded) },
            action: groupsDuplicates
                ? VideoGroupHeaderAction(
                    title: String(localized: "duplicates.merge", defaultValue: "Merge"),
                    help: String(
                        localized: "duplicates.merge.help",
                        defaultValue: "Keep one video with all their tags, and its files as copies. Files aren’t changed."
                    )
                ) { [weak self] in self?.onMergeDuplicates?(section.videos.map(\.id)) }
                : groupsByAddedFolder && section.id != "folder.unknown"
                ? VideoGroupHeaderAction(
                    title: String(localized: "unavailable.inspector.relink", defaultValue: "Relink…"),
                    help: String(
                        localized: "unavailable.group.relink.help",
                        defaultValue: "Relink the videos in this group."
                    ),
                    isEnabled: relinkingVideoIDs.isEmpty
                ) { [weak self] in
                    let videos = section.videos.filter { $0.availability != .available }
                    guard videos.isEmpty == false else { return }
                    self?.onRelinkVideos(videos)
                }
                : nil
        )
        return header
    }

    func collectionView(
        _ collectionView: NSCollectionView,
        didSelectItemsAt indexPaths: Set<IndexPath>
    ) {
        guard isSynchronizingSelection == false else { return }
        noteKeyboardSelectionChange(selected: indexPaths)
        let visibleIDs = Set(collectionView.selectionIndexPaths.compactMap { video(at: $0)?.id })
        if selectionGestureMode == .replacing {
            selectedVideoIDs = visibleIDs
        } else {
            selectedVideoIDs.formUnion(indexPaths.compactMap { video(at: $0)?.id })
        }
        notifySelectionChanged()
    }

    func collectionView(
        _ collectionView: NSCollectionView,
        didDeselectItemsAt indexPaths: Set<IndexPath>
    ) {
        guard isSynchronizingSelection == false else { return }
        noteKeyboardSelectionChange(selected: [])
        selectedVideoIDs.subtract(indexPaths.compactMap { video(at: $0)?.id })
        notifySelectionChanged()
    }

    /// Plain arrow keys move the selection inside the collection view, and the video they land on
    /// starts a new range.
    private func noteKeyboardSelectionChange(selected indexPaths: Set<IndexPath>) {
        guard let event = NSApp.currentEvent, event.type == .keyDown else { return }
        if event.modifierFlags.contains(.shift) == false,
           indexPaths.count == 1, let indexPath = indexPaths.first, let video = video(at: indexPath) {
            selectionAnchorVideoID = video.id
        } else {
            selectionLeadVideoID = nil
        }
    }

    func collectionView(_ collectionView: NSCollectionView, pasteboardWriterForItemAt indexPath: IndexPath) -> NSPasteboardWriting? {
        let selectedIDs = collectionView.selectionIndexPaths.contains(indexPath)
            ? videosInGridOrder(selectionBeforeClickNarrowed ?? selectedVideoIDs).map(\.id)
            : video(at: indexPath).map { [$0.id] } ?? []
        guard selectedIDs.isEmpty == false else { return nil }
        // Writers are requested just before the collection view hides the dragged items, so pin them now.
        if let itemView = collectionView.item(at: indexPath)?.view as? VideoCollectionItemView,
           draggedItemViews.contains(where: { $0 === itemView }) == false {
            itemView.staysVisibleWhileDragged = true
            draggedItemViews.append(itemView)
        }
        let item = NSPasteboardItem()
        item.setString(selectedIDs.joined(separator: "\n"), forType: SidebarViewController.videoPasteboardType)
        if let video = video(at: indexPath), let resolved = resolveVideos([video]).ready.first {
            item.setString(resolved.url.absoluteString, forType: .fileURL)
            draggedExportIndexPaths.insert(indexPath)
        } else {
            draggedSkippedIndexPaths.insert(indexPath)
        }
        return item
    }

    func collectionView(
        _ collectionView: NSCollectionView,
        draggingSession session: NSDraggingSession,
        willBeginAt screenPoint: NSPoint,
        forItemsAt indexPaths: Set<IndexPath>
    ) {
        if let selectionBeforeClickNarrowed {
            self.selectionBeforeClickNarrowed = nil
            selectedVideoIDs = selectionBeforeClickNarrowed
            syncCollectionSelectionFromIDs()
            notifySelectionChanged()
        }
        for itemView in indexPaths.compactMap({ collectionView.item(at: $0)?.view as? VideoCollectionItemView })
        where draggedItemViews.contains(where: { $0 === itemView }) == false {
            itemView.staysVisibleWhileDragged = true
            draggedItemViews.append(itemView)
        }
        if draggedExportIndexPaths.isEmpty == false || draggedSkippedIndexPaths.isEmpty == false {
            dragExportCaption = DragExportCaption(
                exportCount: draggedExportIndexPaths.count,
                skippedCount: draggedSkippedIndexPaths.count,
                session: session,
                view: collectionView
            )
        }
    }

    func collectionView(
        _ collectionView: NSCollectionView,
        draggingSession session: NSDraggingSession,
        endedAt screenPoint: NSPoint,
        dragOperation operation: NSDragOperation
    ) {
        draggedExportIndexPaths = []
        draggedSkippedIndexPaths = []
        dragExportCaption?.stop()
        dragExportCaption = nil
        let views = draggedItemViews
        draggedItemViews = []
        // The collection view restores the source items right after this call, so release them on the next turn.
        DispatchQueue.main.async {
            views.forEach { $0.staysVisibleWhileDragged = false }
        }
    }

    func collectionView(
        _ collectionView: NSCollectionView,
        validateDrop draggingInfo: NSDraggingInfo,
        proposedIndexPath proposedDropIndexPath: AutoreleasingUnsafeMutablePointer<NSIndexPath>,
        dropOperation proposedDropOperation: UnsafeMutablePointer<NSCollectionView.DropOperation>
    ) -> NSDragOperation {
        draggingInfo.draggingPasteboard.string(forType: SidebarViewController.tagPasteboardType) == nil ? [] : .copy
    }

    func collectionView(
        _ collectionView: NSCollectionView,
        acceptDrop draggingInfo: NSDraggingInfo,
        indexPath: IndexPath,
        dropOperation: NSCollectionView.DropOperation
    ) -> Bool {
        guard let tagID = draggingInfo.draggingPasteboard.string(forType: SidebarViewController.tagPasteboardType),
              let targetVideo = video(at: indexPath) else { return false }
        let videoIDs = collectionView.selectionIndexPaths.contains(indexPath)
            ? selectedVideos().map(\.id)
            : [targetVideo.id]
        onAssignTagID(tagID, videoIDs)
        return true
    }

    private func updateEmptyState() {
        emptyState.isHidden = !videos.isEmpty || emptyContent == .hidden
        emptyDetailLabel.isHidden = emptyContent == .noVideos
        switch emptyContent {
        case .importVideos, .hidden:
            emptyTitleLabel.stringValue = String(localized: .importEmptyTitle)
            emptyDetailLabel.stringValue = String(localized: .importEmptyDetail)
        case .noMatches:
            emptyTitleLabel.stringValue = String(localized: "library.noMatches", defaultValue: "No Matching Videos")
            emptyDetailLabel.stringValue = String(localized: "library.noMatches.detail",
                                                  defaultValue: "Try a different search or change the filters.")
        case .noVideos:
            emptyTitleLabel.stringValue = String(localized: "library.noVideos", defaultValue: "No Videos")
            emptyDetailLabel.stringValue = ""
        case .emptyCollection:
            emptyTitleLabel.stringValue = String(localized: "collection.empty", defaultValue: "No Videos in This Collection")
            emptyDetailLabel.stringValue = String(
                localized: "collection.empty.detail",
                defaultValue: "Drag videos onto the collection in the sidebar, or choose Video > Add to Collection."
            )
        }
    }

    private func openVideo(at indexPath: IndexPath) {
        guard let video = video(at: indexPath) else { return }
        onOpenVideo(video)
    }

    // MARK: Commands on the selection, shared by the shortcut menu, the Video menu, and keys in the grid

    /// Selected videos whose files are on hand; open, Quick Look, Show in Finder, and Copy Pathname use these.
    var selectedVideosThatCanBeOpened: [VideoRecord] {
        selectedVideos().filter { $0.availability == .available }
    }

    /// The grid has keyboard focus, so Command-Delete in the menu means removing the selected videos.
    var hasKeyboardFocus: Bool {
        guard isViewLoaded, let window = view.window else { return false }
        return window.firstResponder === collectionView
    }

    /// Selected videos that Export to Editing App includes: on this Mac or in iCloud.
    var selectedVideosThatCanBeExported: [VideoRecord] {
        selectedVideos().filter(ResolvedVideos.canHandOut)
    }

    /// Opening many videos at once asks first, as Finder does.
    func openSelectedVideos() {
        let videos = selectedVideosThatCanBeOpened
        guard videos.isEmpty == false else { return }
        guard OpenVideosConfirmation.isNeeded(count: videos.count), let window = view.window else {
            videos.forEach(onOpenVideo)
            return
        }
        let alert = NSAlert()
        alert.messageText = String(
            format: String(localized: "video.open.confirm.title", defaultValue: "Open %lld videos?"),
            videos.count
        )
        alert.addButton(withTitle: String(localized: "video.open.confirm.action", defaultValue: "Open"))
        alert.addButton(withTitle: String(localized: .actionCancel))
        alert.beginSheetModal(for: window) { [weak self] response in
            guard response == .alertFirstButtonReturn else { return }
            videos.forEach { self?.onOpenVideo($0) }
        }
    }

    func previewSelection() {
        let selectedVideos = selectedVideosThatCanBeOpened
        guard selectedVideos.isEmpty == false else { return }
        onPreviewVideos(selectedVideos)
    }

    func revealSelectedVideos() {
        let selectedVideos = selectedVideosThatCanBeOpened
        guard selectedVideos.isEmpty == false else { return }
        onRevealVideos(selectedVideos)
    }

    func copySelectedVideoPaths() {
        let selectedVideos = selectedVideosThatCanBeOpened
        guard selectedVideos.isEmpty == false else { return }
        onCopyPaths(selectedVideos)
    }

    /// One filename per line, in grid order. Names are known for offline and missing videos too.
    func copySelectedVideoFilenames() {
        let filenames = selectedVideos().map(\.filename)
        guard filenames.isEmpty == false else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(filenames.joined(separator: "\n"), forType: .string)
    }

    func exportSelectedVideos(format: NLEExportFormat) {
        let selected = selectedVideos()
        guard selected.isEmpty == false else { return }
        onExportToEditor(.videos(selected), format)
    }

    /// The remove command's title for the current selection, matching the shortcut menu.
    var removeSelectedVideosTitle: String? {
        let selected = selectedVideos()
        guard selected.isEmpty == false else { return nil }
        return Self.removeTitle(
            count: selected.count,
            unavailable: selected.contains(where: ResolvedVideos.canHandOut) == false
        )
    }

    private static func removeTitle(count: Int, unavailable: Bool) -> String {
        if unavailable {
            return count > 1
                ? String(
                    format: String(
                        localized: "unavailable.remove.action.multiple",
                        defaultValue: "Remove %lld Videos from Tagivy…"
                    ),
                    count
                )
                : String(localized: "unavailable.remove.action", defaultValue: "Remove from Tagivy…")
        }
        return count > 1
            ? String(localized: .videoRemoveMenuMultiple(count))
            : String(localized: .videoRemoveMenuSingle)
    }

    private func contextMenu(for indexPath: IndexPath) -> NSMenu? {
        guard let video = video(at: indexPath) else { return nil }
        selectionAnchorVideoID = video.id
        if collectionView.selectionIndexPaths.contains(indexPath) == false {
            selectedVideoIDs = [video.id]
            syncCollectionSelectionFromIDs()
            notifySelectionChanged()
        }

        let selected = selectedVideos()
        if selected.isEmpty == false,
           selected.contains(where: ResolvedVideos.canHandOut) == false {
            return unavailableContextMenu(for: selected)
        }
        let menu = NSMenu()
        menu.autoenablesItems = false
        let canOpen = selectedVideosThatCanBeOpened.isEmpty == false
        menu.addItem(makeContextMenuItem(
            title: String(localized: .videoActionOpen),
            action: #selector(openVideoFromContextMenu(_:)),
            isEnabled: canOpen
        ))
        menu.addItem(makeContextMenuItem(
            title: String(localized: .videoActionReveal),
            action: #selector(revealVideoFromContextMenu(_:)),
            isEnabled: canOpen
        ))
        menu.addItem(makeContextMenuItem(
            title: String(localized: .videoActionCopyPath),
            action: #selector(copyPathFromContextMenu(_:)),
            isEnabled: canOpen
        ))
        menu.addItem(makeContextMenuItem(
            title: String(localized: .videoActionCopyFilename),
            action: #selector(copyFilenameFromContextMenu(_:)),
            isEnabled: selected.isEmpty == false
        ))
        menu.addItem(.separator())
        menu.addItem(addToCollectionMenuItem())
        if currentManualCollection() != nil {
            menu.addItem(makeContextMenuItem(
                title: String(localized: "collection.removeVideos", defaultValue: "Remove from Collection"),
                action: #selector(removeFromCollectionFromContextMenu(_:)),
                isEnabled: selected.isEmpty == false
            ))
        }
        menu.addItem(EditorExportMenu.item(
            scope: nil,
            isEnabled: true,
            target: self,
            action: #selector(exportToEditorFromContextMenu(_:))
        ))
        menu.addItem(.separator())
        let selectedCount = selectedVideoIDs.count
        let removeItem = NSMenuItem(
            title: Self.removeTitle(count: selectedCount, unavailable: false),
            action: #selector(removeVideosFromContextMenu(_:)),
            keyEquivalent: removeShortcut()?.key ?? ""
        )
        removeItem.keyEquivalentModifierMask = removeShortcut()?.modifierFlags ?? []
        removeItem.target = self
        removeItem.isEnabled = selectedCount > 0
        menu.addItem(removeItem)
        return menu
    }

    /// Add to Collection: each manual collection other than the one shown, then New Collection.
    private func addToCollectionMenuItem() -> NSMenuItem {
        let item = NSMenuItem(
            title: String(localized: "collection.addVideos", defaultValue: "Add to Collection"),
            action: nil,
            keyEquivalent: ""
        )
        let submenu = NSMenu(title: item.title)
        submenu.autoenablesItems = false
        let shownID = currentManualCollection()?.id
        let targets = manualCollections().filter { $0.id != shownID }
        for collection in targets {
            let collectionItem = makeContextMenuItem(
                title: collection.name,
                action: #selector(addToCollectionFromContextMenu(_:)),
                isEnabled: true
            )
            collectionItem.representedObject = collection.id
            collectionItem.image = NSImage(systemSymbolName: "rectangle.stack", accessibilityDescription: nil)
            submenu.addItem(collectionItem)
        }
        if targets.isEmpty == false { submenu.addItem(.separator()) }
        submenu.addItem(makeContextMenuItem(
            title: String(localized: "collection.new", defaultValue: "New Collection"),
            action: #selector(addToCollectionFromContextMenu(_:)),
            isEnabled: true
        ))
        item.submenu = submenu
        return item
    }

    @objc private func addToCollectionFromContextMenu(_ sender: NSMenuItem) {
        onAddSelectionToCollection(sender.representedObject as? String)
    }

    @objc private func removeFromCollectionFromContextMenu(_ sender: NSMenuItem) {
        onRemoveSelectionFromCollection()
    }

    @objc private func exportToEditorFromContextMenu(_ sender: NSMenuItem) {
        guard let choice = sender.representedObject as? NLEExportMenuChoice else { return }
        exportSelectedVideos(format: choice.format)
    }

    private func unavailableContextMenu(for selected: [VideoRecord]) -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false

        if selected.isEmpty == false, selected.allSatisfy({ $0.availability != .available }) {
            let relinkItem = NSMenuItem(
                title: selected.count == 1
                    ? String(localized: "unavailable.relink.action", defaultValue: "Relink Original…")
                    : String(localized: "unavailable.relinkFolder.action", defaultValue: "Relink from Folder…"),
                action: #selector(relinkVideosFromContextMenu(_:)),
                keyEquivalent: ""
            )
            relinkItem.target = self
            relinkItem.isEnabled = relinkingVideoIDs.isEmpty
            menu.addItem(relinkItem)
        }
        menu.addItem(makeContextMenuItem(
            title: String(localized: .videoActionCopyFilename),
            action: #selector(copyFilenameFromContextMenu(_:)),
            isEnabled: true
        ))
        menu.addItem(.separator())

        let removeItem = NSMenuItem(
            title: Self.removeTitle(count: selected.count, unavailable: true),
            action: #selector(removeVideosFromContextMenu(_:)),
            keyEquivalent: removeShortcut()?.key ?? ""
        )
        removeItem.keyEquivalentModifierMask = removeShortcut()?.modifierFlags ?? []
        removeItem.target = self
        removeItem.isEnabled = true
        menu.addItem(removeItem)
        return menu
    }

    func requestRemoveSelectedVideos() {
        let selected = selectedVideos()
        guard selected.isEmpty == false, let window = view.window else { return }
        let isUnavailableSelection = selected.allSatisfy { $0.availability != .available }
        let alert = NSAlert()
        alert.alertStyle = .warning
        if isUnavailableSelection {
            if selected.count > 1 {
                alert.messageText = String(
                    format: String(
                        localized: "unavailable.remove.title.multiple",
                        defaultValue: "Remove %lld records from Tagivy?"
                    ),
                    selected.count
                )
                alert.informativeText = String(
                    localized: "unavailable.remove.detail.multiple",
                    defaultValue: "The original tags and media information for these records will be deleted from Tagivy. This will not affect original files that may exist on your Mac."
                )
            } else {
                alert.messageText = String(
                    localized: "unavailable.remove.title",
                    defaultValue: "Remove this record from Tagivy?"
                )
                alert.informativeText = String(
                    localized: "unavailable.remove.detail",
                    defaultValue: "The original tags and media information will be deleted from Tagivy. This will not affect the original file that may exist on your Mac."
                )
            }
        } else {
            alert.messageText = selected.count > 1
                ? String(localized: .videoRemoveTitleMultiple(selected.count))
                : String(localized: .videoRemoveTitleSingle)
            alert.informativeText = selected.count > 1
                ? String(localized: .videoRemoveDetailMultiple)
                : String(localized: .videoRemoveDetailSingle)
        }
        alert.addRemoveAndCancelButtons()
        let videoIDs = selected.map(\.id)
        let removalContextRevision = browsingContextRevision
        alert.beginSheetModal(for: window) { [weak self] response in
            guard response == .alertFirstButtonReturn else { return }
            self?.onRemoveVideos(videoIDs) { [weak self] succeeded in
                guard let self, succeeded else { return }
                guard browsingContextRevision == removalContextRevision else {
                    onDismissNotification()
                    return
                }
                self.showVideoRemovalUndo(videoCount: videoIDs.count)
            }
        }
    }

    private func handleSelectionGesture(
        at indexPath: IndexPath?,
        modifiers: NSEvent.ModifierFlags
    ) -> Bool {
        let modifiers = modifiers.intersection(.deviceIndependentFlagsMask)
        selectionBeforeClickNarrowed = nil
        selectionGestureMode = modifiers.contains(.command) || modifiers.contains(.shift)
            ? .extending
            : .replacing
        guard let indexPath, let selectedVideo = video(at: indexPath) else {
            // Shift or Command keeps the selection, so a rectangle drawn from here adds to it.
            if selectionGestureMode == .replacing {
                selectionAnchorVideoID = nil
                selectedVideoIDs.removeAll()
                syncCollectionSelectionFromIDs()
                notifySelectionChanged()
            }
            // The grid goes on to draw a selection rectangle from the empty space.
            return false
        }

        guard modifiers.contains(.shift) else {
            selectionAnchorVideoID = selectedVideo.id
            if modifiers.contains(.command) == false,
               collectionView.selectionIndexPaths.contains(indexPath),
               selectedVideoIDs != [selectedVideo.id] {
                selectionBeforeClickNarrowed = selectedVideoIDs
                selectedVideoIDs = [selectedVideo.id]
                notifySelectionChanged()
            }
            return false
        }

        let visibleIndexPaths = visibleItemIndexPaths()
        guard let targetPosition = visibleIndexPaths.firstIndex(of: indexPath) else { return false }
        let anchorPosition = selectionAnchorVideoID
            .flatMap(indexPath(forVideoID:))
            .flatMap { visibleIndexPaths.firstIndex(of: $0) } ?? targetPosition
        selectionAnchorVideoID = video(at: visibleIndexPaths[anchorPosition])?.id
        selectionLeadVideoID = selectedVideo.id

        let lowerBound = min(anchorPosition, targetPosition)
        let upperBound = max(anchorPosition, targetPosition)
        let rangeSelection = Set(visibleIndexPaths[lowerBound...upperBound])
        if modifiers.contains(.command) {
            selectedVideoIDs.formUnion(rangeSelection.compactMap { video(at: $0)?.id })
        } else {
            selectedVideoIDs = Set(rangeSelection.compactMap { video(at: $0)?.id })
        }
        syncCollectionSelectionFromIDs()
        notifySelectionChanged()
        return true
    }

    /// A plain click on one of several selected videos leaves only that video selected once the button
    /// comes up without a drag, as in Finder.
    private func finishNarrowingClick() {
        guard selectionBeforeClickNarrowed != nil else { return }
        selectionBeforeClickNarrowed = nil
        syncCollectionSelectionFromIDs()
    }

    /// Shift with an arrow key, Home, End, Page Up or Page Down: moves the far end of the range from the
    /// anchor by one video, a row or a page, or to the first or last video, as Shift-click would.
    private func extendSelection(_ key: VideoGridScrollKey) {
        let visibleIndexPaths = visibleItemIndexPaths()
        guard visibleIndexPaths.isEmpty == false else { return }
        let position: (String?) -> Int? = { [weak self] id in
            guard let self, let id, self.selectedVideoIDs.contains(id) else { return nil }
            return self.indexPath(forVideoID: id).flatMap { visibleIndexPaths.firstIndex(of: $0) }
        }
        let anchorPosition = position(selectionAnchorVideoID)
            ?? visibleIndexPaths.firstIndex { collectionView.selectionIndexPaths.contains($0) }
        // Without a lead of our own, as after a selection rectangle, the far end of the selected run
        // that holds the anchor is where the range last grew to.
        let leadPosition = position(selectionLeadVideoID) ?? anchorPosition.map { anchor -> Int in
            let isSelected = { (index: Int) in
                self.collectionView.selectionIndexPaths.contains(visibleIndexPaths[index])
            }
            var after = anchor
            while after + 1 < visibleIndexPaths.count, isSelected(after + 1) { after += 1 }
            var before = anchor
            while before > 0, isSelected(before - 1) { before -= 1 }
            return after - anchor >= anchor - before ? after : before
        }
        let frames = visibleIndexPaths.map {
            collectionView.layoutAttributesForItem(at: $0)?.frame ?? .zero
        }
        let scrollView = collectionView.enclosingScrollView
        let pageHeight = max((scrollView?.contentView.bounds.height ?? 0) - (scrollView?.verticalPageScroll ?? 0), 1)
        guard let targetPosition = key.selectionTarget(
            from: leadPosition ?? 0,
            frames: frames,
            pageHeight: pageHeight
        ) else { return }
        let anchor = anchorPosition ?? targetPosition
        selectionAnchorVideoID = video(at: visibleIndexPaths[anchor])?.id
        selectionLeadVideoID = video(at: visibleIndexPaths[targetPosition])?.id
        let range = visibleIndexPaths[min(anchor, targetPosition)...max(anchor, targetPosition)]
        selectedVideoIDs = Set(range.compactMap { video(at: $0)?.id })
        syncCollectionSelectionFromIDs()
        notifySelectionChanged()
        // In a vertical grid, the horizontal edges are the top and bottom.
        collectionView.scrollToItems(at: [visibleIndexPaths[targetPosition]], scrollPosition: .nearestHorizontalEdge)
    }

    private func makeContextMenuItem(title: String, action: Selector, isEnabled: Bool) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
        item.target = self
        item.isEnabled = isEnabled
        return item
    }

    private func video(from menuItem: NSMenuItem) -> VideoRecord? {
        guard let videoID = menuItem.representedObject as? String else { return nil }
        return videos.first { $0.id == videoID }
    }

    @objc private func openVideoFromContextMenu(_ sender: NSMenuItem) {
        openSelectedVideos()
    }

    @objc private func revealVideoFromContextMenu(_ sender: NSMenuItem) {
        revealSelectedVideos()
    }

    @objc private func copyPathFromContextMenu(_ sender: NSMenuItem) {
        copySelectedVideoPaths()
    }

    @objc private func copyFilenameFromContextMenu(_ sender: NSMenuItem) {
        copySelectedVideoFilenames()
    }

    @objc private func relinkVideosFromContextMenu(_ sender: NSMenuItem) {
        let selected = selectedVideos()
        guard selected.isEmpty == false, selected.allSatisfy({ $0.availability != .available }) else { return }
        onRelinkVideos(selected)
    }

    @objc private func removeVideosFromContextMenu(_ sender: NSMenuItem) {
        requestRemoveSelectedVideos()
    }

    private var availableGridWidth: Double {
        guard let layout = collectionView.collectionViewLayout as? NSCollectionViewFlowLayout else { return 0 }
        return collectionView.bounds.width - layout.sectionInset.left - layout.sectionInset.right
    }

    private var interitemSpacing: Double {
        ((collectionView.collectionViewLayout as? NSCollectionViewFlowLayout)?.minimumInteritemSpacing).map(Double.init) ?? 0
    }

    /// The most thumbnails per row that are still at least the minimum width.
    var maximumColumnCount: Int {
        GridColumns.maximumCount(
            availableWidth: availableGridWidth,
            minimumItemWidth: Self.minimumGridItemWidth,
            interitemSpacing: interitemSpacing
        )
    }

    /// Thumbnails per row right now.
    var displayedColumnCount: Int {
        GridColumns.clamped(preferredColumnCount ?? defaultColumnCount, maximum: maximumColumnCount)
    }

    /// Actual Size: as many columns as fit at the default thumbnail width.
    private var defaultColumnCount: Int {
        GridColumns.count(
            forItemWidth: Self.defaultGridItemWidth,
            availableWidth: availableGridWidth,
            interitemSpacing: interitemSpacing
        )
    }

    func toggleAspectRatioGrid() {
        showsAspectRatioGrid.toggle()
        defaults.set(showsAspectRatioGrid, forKey: Self.aspectRatioGridDefaultsKey)
        let animates = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion == false && view.window != nil
        for case let item as VideoCollectionViewItem in collectionView.visibleItems() {
            item.setShowsWholeFrame(showsAspectRatioGrid, animated: animates)
        }
        relayoutKeepingVisibleVideo { _ in }
    }

    func toggleFileNames() {
        showsFileNames.toggle()
        defaults.set(showsFileNames, forKey: Self.fileNamesDefaultsKey)
        for case let item as VideoCollectionViewItem in collectionView.visibleItems() {
            item.setShowsFileNames(showsFileNames)
        }
        relayoutKeepingVisibleVideo { layout in
            layout.itemSize = gridItemSize(for: layout.itemSize.width)
            layout.minimumLineSpacing = Self.lineSpacing(showsFileNames: showsFileNames)
        }
    }

    /// Item heights changed by a View option keep the video in view where it was, as zooming does.
    private func relayoutKeepingVisibleVideo(_ change: (NSCollectionViewFlowLayout) -> Void) {
        guard let layout = collectionView.collectionViewLayout as? NSCollectionViewFlowLayout else { return }
        let oldVisible = collectionView.visibleRect
        let anchor = zoomAnchor(in: oldVisible)
        change(layout)
        layout.invalidateLayout()
        layout.prepare()
        scrollView.layoutSubtreeIfNeeded()
        collectionView.layoutSubtreeIfNeeded()
        if let anchor, let end = layout.layoutAttributesForItem(at: anchor.indexPath)?.frame {
            let maxY = max(0, layout.collectionViewContentSize.height - oldVisible.height)
            let targetY = min(max(0, end.midY - anchor.distanceFromTop), maxY)
            if abs(targetY - oldVisible.minY) >= 0.5 {
                collectionView.scroll(NSPoint(x: oldVisible.minX, y: targetY))
            }
        }
        refreshHover()
    }

    var canZoomIn: Bool { availableGridWidth > 0 && displayedColumnCount > 1 }
    var canZoomOut: Bool { availableGridWidth > 0 && displayedColumnCount < maximumColumnCount }
    var canResetZoom: Bool { availableGridWidth > 0 && displayedColumnCount != defaultColumnCount }

    func zoomIn() {
        setColumnCount(GridColumns.zoomedIn(from: displayedColumnCount, maximum: maximumColumnCount))
    }

    func zoomOut() {
        setColumnCount(GridColumns.zoomedOut(from: displayedColumnCount, maximum: maximumColumnCount))
    }

    func resetZoom() {
        setColumnCount(defaultColumnCount)
    }

    func setColumnCount(_ columns: Int) {
        guard availableGridWidth > 0 else { return }
        let columns = GridColumns.clamped(columns, maximum: maximumColumnCount)
        guard columns != preferredColumnCount else { return }
        preferredColumnCount = columns
        defaults.set(columns, forKey: Self.gridColumnCountDefaultsKey)
        applyColumnLayout(zooms: true)
        refreshHover()
        onZoomChanged?()
    }

    /// The first time the grid has a width, the saved column count is restored; a thumbnail width
    /// saved by an earlier version becomes the column count it gave at this width.
    private func gridWidthDidChange() {
        guard availableGridWidth > 0 else { return }
        if preferredColumnCount == nil {
            if let saved = defaults.object(forKey: Self.gridColumnCountDefaultsKey) as? Int, saved > 0 {
                preferredColumnCount = saved
            } else {
                preferredColumnCount = GridColumns.count(
                    forItemWidth: Self.persistedGridItemWidth(defaults: defaults),
                    availableWidth: availableGridWidth,
                    interitemSpacing: interitemSpacing
                )
            }
        }
        applyColumnLayout(zooms: false)
        onZoomChanged?()
    }

    /// A zoom step resizes every thumbnail and, as in Photos, keeps the thumbnail you were looking at
    /// where it was: the selected one if it is on screen, otherwise the one nearest the middle. At the
    /// top of the grid the top stays put. Thumbnails then grow or shrink from where they were drawn,
    /// the ones pushed off screen travel out, and the ones that had no place on screen fade in.
    private func applyColumnLayout(zooms: Bool) {
        guard let layout = collectionView.collectionViewLayout as? NSCollectionViewFlowLayout,
              availableGridWidth > 0 else { return }
        let columns = displayedColumnCount
        let size = gridItemSize(for: GridColumns.itemWidth(
            columns: columns,
            availableWidth: availableGridWidth,
            interitemSpacing: interitemSpacing
        ))
        guard size != layout.itemSize else { return }
        guard zooms, columnCount(in: layout, itemWidth: layout.itemSize.width) != columns else {
            layout.itemSize = size
            layout.invalidateLayout()
            return
        }
        let animates = GridReflow.shouldGlide(
            fromColumns: columnCount(in: layout, itemWidth: layout.itemSize.width),
            toColumns: columns,
            reduceMotion: NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        ) && view.window != nil
        filterResultOverlay.removeSnapshots()
        let oldVisible = collectionView.visibleRect
        let startFrames = animates ? drawnFramesNearViewport(in: layout) : [:]
        let onScreen = animates ? onScreenItems(in: oldVisible) : []
        let anchor = zoomAnchor(in: oldVisible)

        layout.itemSize = size
        layout.invalidateLayout()
        // Work out the new frames now, before the layout pass reassigns the item views.
        layout.prepare()

        var scrollDelta: CGFloat = 0
        if let anchor, let end = layout.layoutAttributesForItem(at: anchor.indexPath)?.frame {
            let maxY = max(0, layout.collectionViewContentSize.height - oldVisible.height)
            let targetY = min(max(0, end.midY - anchor.distanceFromTop), maxY)
            scrollDelta = targetY - oldVisible.minY
        }
        let newVisible = oldVisible.offsetBy(dx: 0, dy: scrollDelta)
        let leaving = animates ? snapshotsLeaving(onScreen, newVisible: newVisible, in: layout) : []

        scrollView.layoutSubtreeIfNeeded()
        collectionView.layoutSubtreeIfNeeded()
        if abs(scrollDelta) >= 0.5 {
            collectionView.scroll(NSPoint(x: oldVisible.minX, y: newVisible.minY))
        }
        guard animates else { return }
        // Where each element was on screen, in the grid's coordinates after the scroll.
        let shifted = startFrames.mapValues { $0.offsetBy(dx: 0, dy: scrollDelta) }
        zoomElements(from: shifted)
        zoomOut(leaving, scrollDelta: scrollDelta)
    }

    private struct ZoomAnchor {
        let indexPath: IndexPath
        /// From the top of the visible area to the middle of the anchor thumbnail.
        let distanceFromTop: CGFloat
    }

    private func zoomAnchor(in visible: NSRect) -> ZoomAnchor? {
        guard visible.minY > 0.5 else { return nil }
        let candidates = onScreenItems(in: visible)
        let selected = candidates.first { collectionView.selectionIndexPaths.contains($0.indexPath) }
        let middle = candidates.min { lhs, rhs in
            hypot(lhs.frame.midX - visible.midX, lhs.frame.midY - visible.midY)
                < hypot(rhs.frame.midX - visible.midX, rhs.frame.midY - visible.midY)
        }
        guard let chosen = selected ?? middle else { return nil }
        return ZoomAnchor(indexPath: chosen.indexPath, distanceFromTop: chosen.frame.midY - visible.minY)
    }

    private func onScreenItems(in visible: NSRect) -> [(indexPath: IndexPath, view: NSView, frame: NSRect)] {
        collectionView.visibleItems().compactMap { item in
            guard let indexPath = collectionView.indexPath(for: item) else { return nil }
            let frame = item.view.layer.map { GridReflow.currentFrame(of: $0, frame: item.view.frame) } ?? item.view.frame
            guard frame.intersects(visible) else { return nil }
            return (indexPath, item.view, frame)
        }
    }

    private struct LeavingThumbnail {
        let snapshot: CALayer
        /// Drawn and destined frames in the grid's coordinates, before the zoom's scroll.
        let start: NSRect
        let end: NSRect
    }

    /// Snapshots thumbnails on screen now that the new layout puts off screen, while their views still
    /// show them; the layout pass may hand those views to other videos.
    private func snapshotsLeaving(
        _ onScreen: [(indexPath: IndexPath, view: NSView, frame: NSRect)],
        newVisible: NSRect,
        in layout: NSCollectionViewFlowLayout
    ) -> [LeavingThumbnail] {
        let scale = view.window?.backingScaleFactor ?? 2
        let leaving = onScreen.compactMap { entry -> (NSView, NSRect, NSRect)? in
            guard let end = layout.layoutAttributesForItem(at: entry.indexPath)?.frame,
                  end.intersects(newVisible) == false else { return nil }
            return (entry.view, entry.frame, end)
        }
        guard leaving.count <= FilterResultTransition.maxAnimatedItemsPerRole else { return [] }
        return leaving.compactMap { itemView, start, end in
            guard let layer = itemView.layer,
                  let image = FilterResultTransition.snapshot(of: layer, scale: scale) else { return nil }
            let snapshot = CALayer()
            snapshot.contents = image
            snapshot.contentsScale = scale
            return LeavingThumbnail(snapshot: snapshot, start: start, end: end)
        }
    }

    private func zoomOut(_ leaving: [LeavingThumbnail], scrollDelta: CGFloat) {
        guard leaving.isEmpty == false, let overlayLayer = filterResultOverlay.layer else { return }
        let overlay = filterResultOverlay
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for thumbnail in leaving {
            let start = overlay.convert(thumbnail.start.offsetBy(dx: 0, dy: scrollDelta), from: collectionView)
            var end = overlay.convert(thumbnail.end, from: collectionView)
            // A picture of the cell scales evenly, so its text does not stretch on the way out.
            end.size.height = start.height * end.width / max(1, start.width)
            let snapshot = thumbnail.snapshot
            snapshot.frame = end
            overlayLayer.addSublayer(snapshot)
            CATransaction.begin()
            CATransaction.setCompletionBlock { snapshot.removeFromSuperlayer() }
            GridReflow.zoom(snapshot, from: start, to: end)
            CATransaction.commit()
        }
        CATransaction.commit()
    }

    private enum GridElement: Hashable {
        case item(IndexPath)
        case header(IndexPath)
    }

    /// Frames as drawn now, for items and headers on screen and within a screen above or below it,
    /// so the ones that scroll into view during the glide also come from where they were.
    private func drawnFramesNearViewport(in layout: NSCollectionViewFlowLayout) -> [GridElement: NSRect] {
        let visibleRect = collectionView.visibleRect
        var frames: [GridElement: NSRect] = [:]
        for attributes in layout.layoutAttributesForElements(in: visibleRect.insetBy(dx: 0, dy: -visibleRect.height)) {
            guard let indexPath = attributes.indexPath else { continue }
            switch attributes.representedElementCategory {
            case .item:
                frames[.item(indexPath)] = attributes.frame
            case .supplementaryView where attributes.representedElementKind == NSCollectionView.elementKindSectionHeader:
                frames[.header(indexPath)] = attributes.frame
            default:
                break
            }
        }
        for (element, view) in elementViews() {
            frames[element] = view.layer.map { GridReflow.currentFrame(of: $0, frame: view.frame) } ?? view.frame
        }
        return frames
    }

    private func zoomElements(from startFrames: [GridElement: NSRect]) {
        collectionView.layoutSubtreeIfNeeded()
        let visible = collectionView.visibleRect
        for (element, view) in elementViews() {
            guard let layer = view.layer else { continue }
            if let start = startFrames[element] {
                if case let .item(indexPath) = element,
                   let item = collectionView.item(at: indexPath) as? VideoCollectionViewItem {
                    item.zoom(from: start, to: view.frame)
                } else {
                    GridReflow.zoom(layer, from: start, to: view.frame)
                }
            } else if view.frame.intersects(visible) {
                GridReflow.zoomFadeIn(layer)
            } else {
                layer.removeAnimation(forKey: GridReflow.glideAnimationKey)
            }
        }
    }

    private func elementViews() -> [(GridElement, NSView)] {
        let items = collectionView.visibleItems().compactMap { item in
            collectionView.indexPath(for: item).map { (GridElement.item($0), item.view) }
        }
        let headerKind = NSCollectionView.elementKindSectionHeader
        let headers = collectionView.indexPathsForVisibleSupplementaryElements(ofKind: headerKind).compactMap { indexPath in
            collectionView.supplementaryView(forElementKind: headerKind, at: indexPath).map { (GridElement.header(indexPath), $0) }
        }
        return items + headers
    }

    private func columnCount(in layout: NSCollectionViewFlowLayout, itemWidth: Double) -> Int {
        GridReflow.columnCount(
            availableWidth: collectionView.bounds.width - layout.sectionInset.left - layout.sectionInset.right,
            itemWidth: itemWidth,
            interitemSpacing: layout.minimumInteritemSpacing
        )
    }

    static func persistedGridItemWidth(defaults: UserDefaults = .standard) -> Double {
        guard let storedWidth = defaults.object(forKey: gridItemWidthDefaultsKey) as? NSNumber else {
            return defaultGridItemWidth
        }
        return clampedGridItemWidth(storedWidth.doubleValue)
    }

    private static func clampedGridItemWidth(_ width: Double) -> Double {
        min(maximumGridItemWidth, max(minimumGridItemWidth, width))
    }

    private func gridItemSize(for width: Double) -> NSSize {
        NSSize(
            width: width,
            height: ceil(width + Self.gridItemChromeHeight(showsFileNames: showsFileNames))
        )
    }

    private func notifySelectionChanged() {
        onSelectionChanged(selectedVideos())
    }
}

/// The button at the end of a group's title row, such as Merge for a group of duplicates.
private struct VideoGroupHeaderAction {
    let title: String
    let help: String
    var isEnabled = true
    let perform: () -> Void
}

@MainActor
private final class VideoGroupHeaderView: NSView {
    private let disclosureButton = NSButton()
    private let titleButton = NSButton()
    private let countLabel = NSTextField(labelWithString: "")
    private let mergeButton = NSButton()
    private let separator = NSBox()
    private var onToggle: (() -> Void)?
    private var onAction: (() -> Void)?
    private var onSetAllExpanded: ((Bool) -> Void)?
    private var isExpanded = true
    private var canExpandAll = false
    private var canCollapseAll = false

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true

        disclosureButton.translatesAutoresizingMaskIntoConstraints = false
        disclosureButton.title = ""
        disclosureButton.imagePosition = .imageOnly
        disclosureButton.isBordered = false
        disclosureButton.bezelStyle = .inline
        disclosureButton.controlSize = .small
        disclosureButton.contentTintColor = .secondaryLabelColor
        // The whole row is one control (see `mouseDown`); the arrow and title only show its state.
        disclosureButton.refusesFirstResponder = true
        disclosureButton.setAccessibilityElement(false)

        titleButton.translatesAutoresizingMaskIntoConstraints = false
        titleButton.isBordered = false
        titleButton.bezelStyle = .inline
        titleButton.alignment = .left
        titleButton.font = .systemFont(ofSize: 12, weight: .semibold)
        titleButton.refusesFirstResponder = true
        titleButton.setAccessibilityElement(false)

        countLabel.translatesAutoresizingMaskIntoConstraints = false
        countLabel.font = .systemFont(ofSize: 11)
        countLabel.textColor = .secondaryLabelColor

        mergeButton.translatesAutoresizingMaskIntoConstraints = false
        mergeButton.title = String(localized: "duplicates.merge", defaultValue: "Merge")
        mergeButton.bezelStyle = .push
        mergeButton.controlSize = .small
        mergeButton.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        mergeButton.target = self
        mergeButton.action = #selector(merge)
        mergeButton.toolTip = String(
            localized: "duplicates.merge.help",
            defaultValue: "Keep one video with all their tags, and its files as copies. Files aren’t changed."
        )
        mergeButton.isHidden = true

        separator.translatesAutoresizingMaskIntoConstraints = false
        separator.boxType = .separator

        addSubview(disclosureButton)
        addSubview(titleButton)
        addSubview(countLabel)
        addSubview(mergeButton)
        addSubview(separator)
        NSLayoutConstraint.activate([
            disclosureButton.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 20),
            disclosureButton.centerYAnchor.constraint(equalTo: centerYAnchor),
            disclosureButton.widthAnchor.constraint(equalToConstant: 16),
            disclosureButton.heightAnchor.constraint(equalToConstant: 22),
            titleButton.leadingAnchor.constraint(equalTo: disclosureButton.trailingAnchor, constant: 2),
            titleButton.centerYAnchor.constraint(equalTo: centerYAnchor),
            countLabel.leadingAnchor.constraint(equalTo: titleButton.trailingAnchor, constant: 6),
            countLabel.centerYAnchor.constraint(equalTo: centerYAnchor),
            countLabel.trailingAnchor.constraint(lessThanOrEqualTo: mergeButton.leadingAnchor, constant: -8),
            mergeButton.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -20),
            mergeButton.centerYAnchor.constraint(equalTo: centerYAnchor),
            separator.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 20),
            separator.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -20),
            separator.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var wantsUpdateLayer: Bool { true }

    override func updateLayer() {
        layer?.backgroundColor = NSColor.controlBackgroundColor.withAlphaComponent(0.94).cgColor
    }

    func configure(
        title: String,
        count: Int,
        isExpanded: Bool,
        canExpandAll: Bool,
        canCollapseAll: Bool,
        onToggle: @escaping () -> Void,
        onSetAllExpanded: @escaping (Bool) -> Void,
        action: VideoGroupHeaderAction? = nil
    ) {
        self.onToggle = onToggle
        onAction = action?.perform
        mergeButton.isHidden = action == nil
        if let action {
            mergeButton.title = action.title
            mergeButton.toolTip = action.help
            mergeButton.isEnabled = action.isEnabled
        }
        self.onSetAllExpanded = onSetAllExpanded
        self.isExpanded = isExpanded
        self.canExpandAll = canExpandAll
        self.canCollapseAll = canCollapseAll
        disclosureButton.image = NSImage(
            systemSymbolName: isExpanded ? "chevron.down" : "chevron.right",
            accessibilityDescription: nil
        )
        disclosureButton.symbolConfiguration = .init(pointSize: 9, weight: .semibold)
        titleButton.title = title
        countLabel.stringValue = NumberFormatter.localizedString(from: NSNumber(value: count), number: .decimal)
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityLabel(title)
        setAccessibilityExpanded(isExpanded)
    }

    /// Clicks anywhere in the row reach the row itself, as with a group header in Finder's list view,
    /// except on its Merge button.
    override func hitTest(_ point: NSPoint) -> NSView? {
        // A header the grid keeps hidden for reuse, where a group was, is no longer there.
        guard super.hitTest(point) != nil else { return nil }
        if mergeButton.isHidden == false, mergeButton.frame.contains(convert(point, from: superview)) {
            return mergeButton
        }
        return self
    }

    @objc private func merge() {
        onAction?()
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    /// A click on the row opens or closes its group once the button comes up inside the row;
    /// Option-click opens or closes every group, as a disclosure triangle does in Finder.
    override func mouseDown(with event: NSEvent) {
        guard event.modifierFlags.contains(.control) == false else {
            super.mouseDown(with: event)
            return
        }
        // Decide now: a library refresh while the button is down can reuse this view for another group.
        let action: (() -> Void)?
        if event.modifierFlags.contains(.option) {
            let expand = isExpanded == false
            action = onSetAllExpanded.map { setAll in { setAll(expand) } }
        } else {
            action = onToggle
        }
        while let next = window?.nextEvent(matching: [.leftMouseUp, .leftMouseDragged]) {
            guard next.type == .leftMouseUp else { continue }
            if bounds.contains(convert(next.locationInWindow, from: nil)) {
                action?()
            }
            return
        }
    }

    override func accessibilityPerformPress() -> Bool {
        toggle(all: false)
        return true
    }

    private func toggle(all: Bool) {
        if all {
            onSetAllExpanded?(isExpanded == false)
        } else {
            onToggle?()
        }
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let menu = NSMenu()
        menu.autoenablesItems = false
        let expand = NSMenuItem(
            title: String(localized: "menu.view.expandAllGroups", defaultValue: "Expand All Groups"),
            action: #selector(expandAll),
            keyEquivalent: ""
        )
        expand.target = self
        expand.isEnabled = canExpandAll
        let collapse = NSMenuItem(
            title: String(localized: "menu.view.collapseAllGroups", defaultValue: "Collapse All Groups"),
            action: #selector(collapseAll),
            keyEquivalent: ""
        )
        collapse.target = self
        collapse.isEnabled = canCollapseAll
        menu.addItem(expand)
        menu.addItem(collapse)
        return menu
    }

    @objc private func expandAll() {
        onSetAllExpanded?(true)
    }

    @objc private func collapseAll() {
        onSetAllExpanded?(false)
    }
}

@MainActor
private final class ImportStatusView: NSView {
    private enum ActionMode {
        case cancel
        case dismiss
    }

    var onCancel: (() -> Void)?
    var onDismiss: (() -> Void)?

    private let titleLabel = NSTextField(labelWithString: "")
    private let detailLabel = NSTextField(labelWithString: "")
    private let progressIndicator = NSProgressIndicator()
    private let actionButton = NSButton()
    private let closeButton = NSButton()
    private var actionMode: ActionMode = .dismiss

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true

        titleLabel.font = .systemFont(ofSize: 12, weight: .semibold)
        titleLabel.lineBreakMode = .byTruncatingTail
        detailLabel.font = .systemFont(ofSize: 11)
        detailLabel.textColor = .secondaryLabelColor
        detailLabel.lineBreakMode = .byTruncatingTail

        let copyStack = NSStackView(views: [titleLabel, detailLabel])
        copyStack.translatesAutoresizingMaskIntoConstraints = false
        copyStack.orientation = .vertical
        copyStack.alignment = .leading
        copyStack.spacing = 1

        progressIndicator.translatesAutoresizingMaskIntoConstraints = false
        progressIndicator.style = .bar
        progressIndicator.controlSize = .small
        progressIndicator.isIndeterminate = true

        actionButton.translatesAutoresizingMaskIntoConstraints = false
        actionButton.controlSize = .small
        actionButton.bezelStyle = .rounded
        actionButton.target = self
        actionButton.action = #selector(performAction)

        closeButton.translatesAutoresizingMaskIntoConstraints = false
        closeButton.image = NSImage(
            systemSymbolName: "xmark",
            accessibilityDescription: String(localized: .notificationDismiss)
        )
        closeButton.title = ""
        closeButton.imagePosition = .imageOnly
        closeButton.bezelStyle = .inline
        closeButton.controlSize = .small
        closeButton.contentTintColor = .secondaryLabelColor
        closeButton.target = self
        closeButton.action = #selector(dismissNotification)
        closeButton.toolTip = String(localized: .notificationDismiss)
        closeButton.setAccessibilityLabel(String(localized: .notificationDismiss))

        let separator = NSBox()
        separator.translatesAutoresizingMaskIntoConstraints = false
        separator.boxType = .separator

        addSubview(copyStack)
        addSubview(progressIndicator)
        addSubview(actionButton)
        addSubview(closeButton)
        addSubview(separator)
        NSLayoutConstraint.activate([
            copyStack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 16),
            copyStack.centerYAnchor.constraint(equalTo: centerYAnchor),
            progressIndicator.leadingAnchor.constraint(greaterThanOrEqualTo: copyStack.trailingAnchor, constant: 14),
            progressIndicator.centerYAnchor.constraint(equalTo: centerYAnchor),
            progressIndicator.widthAnchor.constraint(equalToConstant: 150),
            actionButton.leadingAnchor.constraint(equalTo: progressIndicator.trailingAnchor, constant: 12),
            actionButton.trailingAnchor.constraint(equalTo: closeButton.leadingAnchor, constant: -8),
            actionButton.centerYAnchor.constraint(equalTo: centerYAnchor),
            actionButton.widthAnchor.constraint(greaterThanOrEqualToConstant: 58),
            closeButton.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12),
            closeButton.centerYAnchor.constraint(equalTo: centerYAnchor),
            closeButton.widthAnchor.constraint(equalToConstant: 20),
            closeButton.heightAnchor.constraint(equalToConstant: 20),
            separator.leadingAnchor.constraint(equalTo: leadingAnchor),
            separator.trailingAnchor.constraint(equalTo: trailingAnchor),
            separator.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func updateLayer() {
        layer?.backgroundColor = NSColor.controlAccentColor.withAlphaComponent(0.08).cgColor
    }

    override var wantsUpdateLayer: Bool { true }

    func configureImporting(title: String, detail: String, progress: Double?) {
        titleLabel.stringValue = title
        detailLabel.stringValue = detail
        progressIndicator.isHidden = false
        if let progress {
            progressIndicator.stopAnimation(nil)
            progressIndicator.isIndeterminate = false
            progressIndicator.minValue = 0
            progressIndicator.maxValue = 1
            progressIndicator.doubleValue = min(1, max(0, progress))
        } else {
            progressIndicator.isIndeterminate = true
            progressIndicator.startAnimation(nil)
        }
        actionButton.title = String(localized: .actionCancel)
        actionMode = .cancel
        actionButton.isHidden = false
        closeButton.isHidden = true
    }

    func configureFinished(title: String, detail: String) {
        titleLabel.stringValue = title
        detailLabel.stringValue = detail
        progressIndicator.stopAnimation(nil)
        progressIndicator.isHidden = true
        actionButton.title = String(localized: .actionDone)
        actionMode = .dismiss
        actionButton.isHidden = false
        closeButton.isHidden = false
    }

    @objc private func performAction() {
        switch actionMode {
        case .cancel: onCancel?()
        case .dismiss: onDismiss?()
        }
    }

    @objc private func dismissNotification() {
        onDismiss?()
    }
}

/// Tells the user, on the image that follows the pointer, how many videos the drag exports and, if any,
/// how many it leaves out because their files cannot be reached.
@MainActor
final class DragExportCaption: NSObject {
    private let text: String
    private weak var session: NSDraggingSession?
    private weak var view: NSView?
    private var original: (frame: NSRect, components: [NSDraggingImageComponent])?
    private var isShown = false
    private var timer: Timer?

    /// Shows the caption only while the pointer is outside Tagivy, where the drag can only be an export.
    /// Drags inside Tagivy, such as assigning or moving tags, keep their usual image.
    init(exportCount: Int, skippedCount: Int, session: NSDraggingSession, view: NSView) {
        if skippedCount == 0 {
            text = String.localizedStringWithFormat(
                NSLocalizedString("drag.exportCaption.all", comment: "Caption on a drag out of Tagivy"),
                exportCount
            )
        } else if exportCount == 0 {
            text = String.localizedStringWithFormat(
                NSLocalizedString("drag.exportCaption.none", comment: "Caption on a drag whose videos are all unavailable"),
                skippedCount
            )
        } else {
            text = String.localizedStringWithFormat(
                NSLocalizedString("drag.exportCaption", comment: "Caption on a drag that leaves out unavailable videos"),
                exportCount,
                skippedCount
            )
        }
        self.session = session
        self.view = view
        super.init()
        // Drag tracking runs the main run loop in event tracking mode, so the timer is added to common modes.
        let timer = Timer(timeInterval: 0.1, target: self, selector: #selector(update), userInfo: nil, repeats: true)
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    func stop() {
        timer?.invalidate()
        timer = nil
    }

    @objc private func update() {
        let shouldShow = Self.isOutsideApp(NSEvent.mouseLocation)
        guard shouldShow != isShown, let session, let view else { return }
        isShown = shouldShow
        let caption = shouldShow ? Self.captionImage(text) : nil
        var isUpdated = false
        session.enumerateDraggingItems(
            options: [],
            for: view,
            classes: [NSPasteboardItem.self],
            searchOptions: [:]
        ) { item, _, stop in
            guard isUpdated == false else { return }
            isUpdated = true
            stop.pointee = true
            if original == nil {
                original = (item.draggingFrame, item.imageComponents ?? [])
            }
            guard let original else { return }
            guard let caption else {
                item.draggingFrame = original.frame
                let components = original.components
                item.imageComponentsProvider = { components }
                return
            }
            let frame = original.frame
            let snapshot = view.bitmapImageRepForCachingDisplay(in: frame)
            if let snapshot { view.cacheDisplay(in: frame, to: snapshot) }
            let gap: CGFloat = 6
            let size = NSSize(
                width: max(frame.width, caption.size.width),
                height: frame.height + gap + caption.size.height
            )
            let image = NSImage(size: size, flipped: false) { _ in
                snapshot?.draw(
                    in: NSRect(
                        x: (size.width - frame.width) / 2,
                        y: caption.size.height + gap,
                        width: frame.width,
                        height: frame.height
                    )
                )
                caption.draw(at: NSPoint(x: (size.width - caption.size.width) / 2, y: 0), from: .zero, operation: .sourceOver, fraction: 1)
                return true
            }
            let originY = view.isFlipped ? frame.minY : frame.maxY - size.height
            item.setDraggingFrame(
                NSRect(x: frame.midX - size.width / 2, y: originY, width: size.width, height: size.height),
                contents: image
            )
        }
    }

    private static func isOutsideApp(_ screenPoint: NSPoint) -> Bool {
        NSApp.windows.contains { $0.isVisible && $0.frame.contains(screenPoint) } == false
    }

    private static func captionImage(_ text: String) -> NSImage {
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 12, weight: .medium),
            .foregroundColor: NSColor.white,
        ]
        let symbol = NSImage(systemSymbolName: "square.and.arrow.up", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 12, weight: .medium).applying(.init(paletteColors: [.white])))
        let textSize = (text as NSString).size(withAttributes: attributes)
        let symbolWidth: CGFloat = symbol == nil ? 0 : 18
        let padding = NSEdgeInsets(top: 4, left: 10, bottom: 4, right: 10)
        let size = NSSize(
            width: ceil(padding.left + symbolWidth + textSize.width + padding.right),
            height: ceil(padding.top + textSize.height + padding.bottom)
        )
        return NSImage(size: size, flipped: false) { rect in
            NSColor.black.withAlphaComponent(0.78).setFill()
            NSBezierPath(roundedRect: rect, xRadius: size.height / 2, yRadius: size.height / 2).fill()
            if let symbol {
                let symbolSize = symbol.size
                symbol.draw(in: NSRect(
                    x: padding.left,
                    y: (size.height - symbolSize.height) / 2,
                    width: symbolSize.width,
                    height: symbolSize.height
                ))
            }
            (text as NSString).draw(
                at: NSPoint(x: padding.left + symbolWidth, y: padding.bottom),
                withAttributes: attributes
            )
            return true
        }
    }
}

@MainActor
private final class VideoImportDropView: NSView {
    var onImportDroppedItems: (([URL]) -> Void)?
    private var cachedDraggingSequenceNumber: Int?
    private var cachedImportPlan: VideoImportPlan?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        registerForDraggedTypes([.fileURL])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        dragOperation(for: importPlan(from: sender))
    }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        dragOperation(for: importPlan(from: sender))
    }

    override func draggingExited(_ sender: NSDraggingInfo?) {
        clearCachedImportPlan()
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        let plan = importPlan(from: sender)
        clearCachedImportPlan()
        guard plan.acceptedRoots.isEmpty == false else { return false }
        onImportDroppedItems?(plan.acceptedRoots.map(\.url))
        return true
    }

    private func dragOperation(for plan: VideoImportPlan) -> NSDragOperation {
        plan.acceptedRoots.isEmpty ? [] : .copy
    }

    private func importPlan(from sender: NSDraggingInfo) -> VideoImportPlan {
        // Drags that start inside Tagivy carry videos that are already in the library.
        if sender.draggingSource != nil {
            return VideoImportPlan(acceptedRoots: [], roots: [])
        }
        let sequenceNumber = sender.draggingSequenceNumber
        if cachedDraggingSequenceNumber == sequenceNumber, let cachedImportPlan {
            return cachedImportPlan
        }
        let plan = VideoFileDiscovery.importPlan(for: droppedURLs(from: sender))
        cachedDraggingSequenceNumber = sequenceNumber
        cachedImportPlan = plan
        return plan
    }

    private func clearCachedImportPlan() {
        cachedDraggingSequenceNumber = nil
        cachedImportPlan = nil
    }

    private func droppedURLs(from sender: NSDraggingInfo) -> [URL] {
        let options: [NSPasteboard.ReadingOptionKey: Any] = [.urlReadingFileURLsOnly: true]
        let objects = sender.draggingPasteboard.readObjects(
            forClasses: [NSURL.self],
            options: options
        ) as? [NSURL]
        return objects?.map { $0 as URL } ?? []
    }
}

@MainActor
private final class VideoCollectionView: NSCollectionView {
    var onDoubleClickItem: ((IndexPath) -> Void)?
    var onContextMenuItem: ((IndexPath) -> NSMenu?)?
    var onPreviewSelection: (() -> Void)?
    var onSelectionGesture: ((IndexPath?, NSEvent.ModifierFlags) -> Bool)?
    /// The mouse button came up after a click on the grid.
    var onClickEnded: (() -> Void)?
    var onRemoveSelection: (() -> Void)?
    /// Delete or Forward Delete without modifiers; returns whether it was used.
    var onDeleteKey: (() -> Bool)?
    var onOpenSelection: (() -> Void)?
    var onSelectAll: (() -> Void)?
    var onExtendSelection: ((VideoGridScrollKey) -> Void)?
    var onShortcutKey: ((NSEvent) -> Bool)?
    var onPointerMoved: (() -> Void)?
    private var pointerTrackingArea: NSTrackingArea?

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        pointerTrackingArea.map(removeTrackingArea)
        let area = NSTrackingArea(
            rect: .zero,
            options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        pointerTrackingArea = area
    }

    override func mouseMoved(with event: NSEvent) {
        super.mouseMoved(with: event)
        onPointerMoved?()
    }

    override func mouseEntered(with event: NSEvent) {
        super.mouseEntered(with: event)
        onPointerMoved?()
    }

    override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        onPointerMoved?()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        NotificationCenter.default.removeObserver(self, name: NSWindow.didResignKeyNotification, object: nil)
        NotificationCenter.default.removeObserver(self, name: NSWindow.didBecomeKeyNotification, object: nil)
        if let window {
            for name in [NSWindow.didResignKeyNotification, NSWindow.didBecomeKeyNotification] {
                NotificationCenter.default.addObserver(self, selector: #selector(windowKeyStateDidChange), name: name, object: window)
            }
        }
    }

    @objc private func windowKeyStateDidChange() {
        onPointerMoved?()
    }

    /// Called with true to zoom in one step, false to zoom out, as a pinch spreads or closes.
    var onPinchStep: ((Bool) -> Void)?
    /// How far a pinch has spread or closed since its last zoom step.
    private var pinchSinceStep: CGFloat = 0
    /// One column step per this much pinch, so a single deliberate pinch moves a step or two.
    private static let pinchPerStep: CGFloat = 0.18

    override func magnify(with event: NSEvent) {
        guard let onPinchStep else { return super.magnify(with: event) }
        if event.phase == .began { pinchSinceStep = 0 }
        pinchSinceStep += event.magnification
        while abs(pinchSinceStep) >= Self.pinchPerStep {
            let zoomsIn = pinchSinceStep > 0
            pinchSinceStep -= zoomsIn ? Self.pinchPerStep : -Self.pinchPerStep
            onPinchStep(zoomsIn)
        }
        if event.phase == .ended || event.phase == .cancelled { pinchSinceStep = 0 }
    }

    private func scroll(by key: VideoGridScrollKey) {
        guard let scrollView = enclosingScrollView else { return }
        let clipView = scrollView.contentView
        var bounds = clipView.bounds
        bounds.origin.y = key.targetOffset(
            current: bounds.origin.y,
            visibleHeight: bounds.height,
            contentHeight: frame.height,
            pageOverlap: scrollView.verticalPageScroll
        )
        clipView.setBoundsOrigin(clipView.constrainBoundsRect(bounds).origin)
        scrollView.reflectScrolledClipView(clipView)
    }

    override func selectAll(_ sender: Any?) {
        guard let onSelectAll else { return super.selectAll(sender) }
        onSelectAll()
    }

    /// Only an item's picture and name count as the item; the room around them is the grid's empty
    /// space, as in Finder, so a click there deselects or starts a selection rectangle.
    override func indexPathForItem(at point: NSPoint) -> IndexPath? {
        guard let indexPath = super.indexPathForItem(at: point) else { return nil }
        guard let item = item(at: indexPath) as? VideoCollectionViewItem else { return indexPath }
        return item.contentContains(item.view.convert(point, from: self)) ? indexPath : nil
    }

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        let indexPath = indexPathForItem(at: point)
        if onSelectionGesture?(indexPath, event.modifierFlags) == true {
            window?.makeFirstResponder(self)
            return
        }
        super.mouseDown(with: event)
        // The collection view may follow the click until the button comes up.
        if NSEvent.pressedMouseButtons & 1 == 0 { onClickEnded?() }
        guard event.clickCount == 2 else { return }
        guard let indexPath else { return }
        onDoubleClickItem?(indexPath)
    }

    override func mouseUp(with event: NSEvent) {
        super.mouseUp(with: event)
        onClickEnded?()
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let point = convert(event.locationInWindow, from: nil)
        guard let indexPath = indexPathForItem(at: point) else { return nil }
        return onContextMenuItem?(indexPath)
    }

    override func keyDown(with event: NSEvent) {
        let relevantModifiers: NSEvent.ModifierFlags = [.command, .control, .option, .shift]
        let modifiers = event.modifierFlags.intersection(relevantModifiers)
        // In a manual collection Delete takes videos out of it, as in a Photos album, even where a
        // custom shortcut puts Delete on a library command.
        if event.keyCode == 51 || event.keyCode == 117, modifiers.isEmpty, onDeleteKey?() == true {
            return
        }
        if onShortcutKey?(event) == true { return }
        if event.keyCode == 51, modifiers == [.command] {
            onRemoveSelection?()
            return
        }
        if VideoGridOpenKey.matches(event) {
            onOpenSelection?()
            return
        }
        if let scrollKey = VideoGridScrollKey(event) {
            scroll(by: scrollKey)
            return
        }
        if let extensionKey = VideoGridScrollKey.selectionExtension(event), let onExtendSelection {
            onExtendSelection(extensionKey)
            return
        }
        let disallowedModifiers: NSEvent.ModifierFlags = [.command, .control, .option, .shift]
        if event.charactersIgnoringModifiers == " ",
           event.modifierFlags.intersection(disallowedModifiers).isEmpty {
            onPreviewSelection?()
            return
        }
        super.keyDown(with: event)
    }
}

@MainActor
private final class VideoCollectionViewItem: NSCollectionViewItem {
    fileprivate static let inset: CGFloat = 6
    /// The grid sets each item's height, so the picture takes what the name below it leaves.
    private static func slotBottomMargin(showsFileNames: Bool) -> CGFloat {
        CGFloat(VideoGridViewController.gridItemChromeHeight(showsFileNames: showsFileNames)) + inset
    }
    private var showsFileNames = true
    private var slotBottomConstraint: NSLayoutConstraint?
    private static let filenameGap: CGFloat = 10
    /// The selection ring sits this far outside the picture: a small gap, then the ring itself.
    private static let ringOutset: CGFloat = 4
    private static let ringWidth: CGFloat = 3
    private static let filenamePillPadding = NSSize(width: 5, height: 1)

    private let thumbnailView = VideoThumbnailView()
    private let selectionRingView = SelectionHighlightView(
        style: .ring(width: ringWidth, cornerRadius: VideoThumbnailView.cornerRadius + ringOutset)
    )
    private let filenamePillView = SelectionHighlightView(style: .fill)
    private let filenameLabel = NSTextField(labelWithString: "")
    /// The square every picture is placed in, so labels line up across a row whatever the picture's shape.
    private let pictureSlot = NSLayoutGuide()
    private var pictureConstraints: [NSLayoutConstraint] = []
    private var pictureAspect: CGFloat?
    private var isHovered = false
    private var imageTask: Task<Void, Never>?
    private var isLoadingImage = false
    private var imageRequest = UUID()
    private var configuredVideo: VideoRecord?
    private var configuredURL: URL?
    private var placeholderWait = ThumbnailWait()
    var sharpThumbnail: ((VideoRecord, Int) async -> CGImage?)?
    var skimmingFrames: ((VideoRecord, Int) async -> AsyncStream<SkimmingFrame>?)?
    private var skimTask: Task<Void, Never>?
    /// The skimming frames of the configured video that are ready, by position.
    private var skimFrames: [CGImage?] = []
    /// The frame size shown or being made; zooming in makes larger frames, zooming out keeps these.
    private var skimPixelSize = 0
    private var sharpTask: Task<Void, Never>?
    /// The sharper frame size shown or being made; a smaller one is never fetched after a larger.
    private var sharpTier: Int?
    /// Set while a new filter result stays hidden waiting for its image; the image then shows
    /// at once and the whole item fades in, so the placeholder never fades in first.
    private var awaitsImageToFadeInUntil: CFTimeInterval = 0
    private var awaitsImageToFadeIn: Bool { CACurrentMediaTime() < awaitsImageToFadeInUntil }

    /// Lands a fade-in left by an earlier filter change at full opacity.
    func cancelNewResultFade() {
        awaitsImageToFadeInUntil = 0
        view.layer?.removeAnimation(forKey: FilterResultTransition.insertionAnimationKey)
    }

    func fadeInAsNewResult() {
        guard let layer = view.layer else { return }
        if thumbnailView.image != nil || isLoadingImage == false {
            FilterResultTransition.fadeIn(layer)
        } else {
            awaitsImageToFadeInUntil = CACurrentMediaTime() + FilterResultTransition.longestImageWait
            FilterResultTransition.fadeInAwaitingImage(layer)
        }
    }

    /// Where the picture and labels sit in a cell of `size`, as the constraints lay them out.
    private func contentFrames(forCellSize size: NSSize) -> [(NSView, NSRect)] {
        let width = size.width - 2 * Self.inset
        let slot = NSRect(
            x: Self.inset, y: Self.inset, width: width,
            height: size.height - Self.slotBottomMargin(showsFileNames: showsFileNames) - Self.inset
        )
        let thumbnail = Self.pictureFrame(in: slot, aspect: shownAspect)
        let ring = thumbnail.insetBy(dx: -Self.ringOutset, dy: -Self.ringOutset)
        let filename = NSRect(
            x: Self.inset, y: slot.maxY + Self.filenameGap,
            width: width, height: filenameLabel.frame.height
        )
        let pill = filename.insetBy(dx: 0, dy: -Self.filenamePillPadding.height)
        return [
            (thumbnailView, thumbnail), (selectionRingView, ring),
            (filenamePillView, pill), (filenameLabel, filename),
        ]
    }

    /// The picture's shape when the whole frame shows; a filled square otherwise.
    private var shownAspect: CGFloat? {
        thumbnailView.showsWholeFrame ? pictureAspect : nil
    }

    /// Where a picture of `aspect` sits in its square: whole and centred.
    private static func pictureFrame(in slot: NSRect, aspect: CGFloat?) -> NSRect {
        guard let aspect, aspect > 0, abs(aspect - 1) > 0.001 else { return slot }
        if aspect > 1 {
            let height = (slot.width / aspect).rounded()
            return NSRect(x: slot.minX, y: (slot.midY - height / 2).rounded(), width: slot.width, height: height)
        }
        let width = (slot.height * aspect).rounded()
        return NSRect(x: slot.midX - width / 2, y: slot.minY, width: width, height: slot.height)
    }

    private func updatePictureConstraints() {
        let aspect = shownAspect.flatMap { abs($0 - 1) > 0.001 ? $0 : nil }
        NSLayoutConstraint.deactivate(pictureConstraints)
        pictureConstraints = [
            thumbnailView.centerXAnchor.constraint(equalTo: pictureSlot.centerXAnchor),
            thumbnailView.centerYAnchor.constraint(equalTo: pictureSlot.centerYAnchor),
            thumbnailView.widthAnchor.constraint(equalTo: pictureSlot.widthAnchor, multiplier: min(1, aspect ?? 1)),
            thumbnailView.heightAnchor.constraint(equalTo: pictureSlot.widthAnchor, multiplier: min(1, 1 / (aspect ?? 1))),
        ]
        NSLayoutConstraint.activate(pictureConstraints)
    }

    /// The picture's shape, from its image once shown, else from the video's dimensions.
    private func refreshPictureAspect() {
        var aspect: CGFloat?
        if let image = thumbnailView.image, image.width > 0, image.height > 0 {
            aspect = CGFloat(image.width) / CGFloat(image.height)
        } else if let video = configuredVideo, let width = video.width, let height = video.height, width > 0, height > 0 {
            aspect = CGFloat(width) / CGFloat(height)
        }
        guard aspect != pictureAspect else { return }
        pictureAspect = aspect
        if thumbnailView.showsWholeFrame { updatePictureConstraints() }
    }

    /// One zoom step, after the grid has laid the cell out at its new frame `end`: the cell travels
    /// from `start`, its picture grows or shrinks with it, and its labels move along at their own
    /// size, so the text never stretches.
    func zoom(from start: NSRect, to end: NSRect) {
        view.layoutSubtreeIfNeeded()
        guard let layer = view.layer else { return }
        GridReflow.glideResizing(layer, from: start, to: end)
        for (content, drawn) in contentFrames(forCellSize: start.size) {
            guard let contentLayer = content.layer else { continue }
            if content === thumbnailView || content === selectionRingView {
                GridReflow.zoom(contentLayer, from: drawn, to: content.frame)
                if content === thumbnailView { thumbnailView.fadeInInfoAfterZoom() }
            } else {
                GridReflow.glide(
                    contentLayer,
                    from: CGSize(width: drawn.midX - content.frame.midX, height: drawn.minY - content.frame.minY),
                    zooming: true
                )
            }
        }
    }

    private func cancelZoom() {
        for layer in [
            view.layer, thumbnailView.layer, selectionRingView.layer,
            filenamePillView.layer, filenameLabel.layer,
        ] {
            layer?.removeAnimation(forKey: GridReflow.glideAnimationKey)
        }
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        cancelZoom()
        view.layer?.removeAnimation(forKey: FilterResultTransition.insertionAnimationKey)
        awaitsImageToFadeInUntil = 0
        imageTask?.cancel()
        imageTask = nil
        resetSharpThumbnail()
        stopSkimming()
        isLoadingImage = false
        imageRequest = UUID()
        configuredVideo = nil
        configuredURL = nil
        thumbnailView.setImage(nil, reveal: .immediate)
        refreshPictureAspect()
        isHovered = false
        updateSelectionAppearance()
    }


    override var isSelected: Bool {
        didSet { updateSelectionAppearance() }
    }

    /// While a selection rectangle is dragged, the items it would select or deselect show so at once.
    override var highlightState: NSCollectionViewItem.HighlightState {
        didSet { updateSelectionAppearance() }
    }

    private var looksSelected: Bool {
        switch highlightState {
        case .forSelection: true
        case .forDeselection: false
        default: isSelected
        }
    }

    /// `skimmingAt` is the pointer in the item's view while skimming, or nil to show the thumbnail.
    func setHovered(_ hovered: Bool, skimmingAt pointer: NSPoint?) {
        if hovered != isHovered {
            isHovered = hovered
            updateSelectionAppearance()
        }
        guard hovered, let pointer else {
            stopSkimming()
            return
        }
        let picture = thumbnailView.frame
        // Over the name below the picture, the thumbnail shows; frames made so far are kept.
        guard picture.width > 0, picture.minX...picture.maxX ~= pointer.x,
              picture.minY...picture.maxY ~= pointer.y else {
            thumbnailView.showSkimmingFrame(nil, progress: 0)
            return
        }
        startSkimmingIfNeeded()
        let offset = pointer.x - picture.minX
        let index = SkimmingFrames.index(forX: offset, width: picture.width)
        let shown = SkimmingFrames.nearestReady(to: index, ready: skimFrames.map { $0 != nil })
        thumbnailView.showSkimmingFrame(
            shown.flatMap { skimFrames[$0] },
            progress: offset / picture.width,
            frameIndex: shown ?? index
        )
    }

    /// Shows the frames once ready: kept in memory for videos skimmed recently, read from the
    /// thumbnail cache, or made from the video once the pointer rests on it briefly, so a pointer
    /// passing over thumbnails on its way elsewhere makes nothing.
    private func startSkimmingIfNeeded() {
        guard let video = configuredVideo, let skimmingFrames,
              video.availability == .available,
              let key = SkimmingFrameCache.key(for: video),
              SkimmingFrameCache.isUnavailable(key) == false else { return }
        let pixelSize = SkimmingFrames.pixelSize(
            forLongEdge: thumbnailView.neededLongEdge * (view.window?.backingScaleFactor ?? 2)
        )
        guard pixelSize > skimPixelSize else { return }
        skimTask?.cancel()
        skimTask = nil
        skimPixelSize = pixelSize
        let videoLongEdge = video.width.flatMap { width in video.height.map { max(width, $0) } }
        if let frames = SkimmingFrameCache.frames(for: key, pixelSize: pixelSize, videoLongEdge: videoLongEdge) {
            skimFrames = frames
            return
        }
        let request = imageRequest
        skimTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(120))
            // None for a video that isn't on this Mac now, such as one still in iCloud; it is asked
            // again the next time the pointer rests on it.
            guard !Task.isCancelled, let stream = await skimmingFrames(video, pixelSize), !Task.isCancelled else { return }
            var made = [CGImage?](repeating: nil, count: SkimmingFrames.count)
            for await frame in stream {
                guard !Task.isCancelled, let self, imageRequest == request else { return }
                made[frame.index] = frame.image
                // Smaller frames from before a zoom show until the larger ones replace them.
                var shown = skimFrames.count == SkimmingFrames.count ? skimFrames : made
                shown[frame.index] = frame.image
                skimFrames = shown
                refreshSkimmingFrame()
            }
            guard !Task.isCancelled else { return }
            let frames = made.compactMap { $0 }
            if frames.count == SkimmingFrames.count {
                SkimmingFrameCache.remember(frames, for: key)
            } else if frames.isEmpty {
                // AVFoundation can't read the video; the thumbnail keeps showing.
                SkimmingFrameCache.markUnavailable(key)
            }
        }
    }

    /// Shows the frame under the pointer once it arrives.
    private func refreshSkimmingFrame() {
        guard let window = view.window else { return }
        let pointer = view.convert(window.mouseLocationOutsideOfEventStream, from: nil)
        setHovered(isHovered, skimmingAt: isHovered ? pointer : nil)
    }

    private func stopSkimming() {
        skimTask?.cancel()
        skimTask = nil
        skimFrames = []
        skimPixelSize = 0
        thumbnailView.showSkimmingFrame(nil, progress: 0)
    }

    override func loadView() {
        let container = VideoCollectionItemView()
        container.contentContains = { [weak self] point in self?.contentContains(point) ?? false }
        container.wantsLayer = true

        thumbnailView.translatesAutoresizingMaskIntoConstraints = false
        thumbnailView.onImageChanged = { [weak self] in self?.refreshPictureAspect() }
        selectionRingView.translatesAutoresizingMaskIntoConstraints = false
        filenamePillView.translatesAutoresizingMaskIntoConstraints = false

        filenameLabel.translatesAutoresizingMaskIntoConstraints = false
        filenameLabel.lineBreakMode = .byTruncatingMiddle
        // As in Finder, the full name shows over the label only when it is cut short; a tooltip
        // over the whole item covered the thumbnail while skimming and repeated the label.
        filenameLabel.allowsExpansionToolTips = true
        filenameLabel.alignment = .center
        filenameLabel.font = .systemFont(ofSize: 12, weight: .medium)


        // Own layers, so a zoom can move the text without stretching it with the cell.
        filenameLabel.wantsLayer = true

        container.addLayoutGuide(pictureSlot)
        container.addSubview(thumbnailView)
        container.addSubview(selectionRingView)
        container.addSubview(filenamePillView)
        container.addSubview(filenameLabel)
        let ring = Self.ringOutset
        let pill = Self.filenamePillPadding
        NSLayoutConstraint.activate([
            pictureSlot.topAnchor.constraint(equalTo: container.topAnchor, constant: Self.inset),
            pictureSlot.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: Self.inset),
            pictureSlot.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -Self.inset),
            selectionRingView.leadingAnchor.constraint(equalTo: thumbnailView.leadingAnchor, constant: -ring),
            selectionRingView.trailingAnchor.constraint(equalTo: thumbnailView.trailingAnchor, constant: ring),
            selectionRingView.topAnchor.constraint(equalTo: thumbnailView.topAnchor, constant: -ring),
            selectionRingView.bottomAnchor.constraint(equalTo: thumbnailView.bottomAnchor, constant: ring),
            // The name hugs its text, so the selected name reads as a highlighted word, not a bar.
            filenameLabel.centerXAnchor.constraint(equalTo: container.centerXAnchor),
            filenameLabel.leadingAnchor.constraint(greaterThanOrEqualTo: container.leadingAnchor, constant: Self.inset + pill.width),
            filenameLabel.trailingAnchor.constraint(lessThanOrEqualTo: container.trailingAnchor, constant: -Self.inset - pill.width),
            filenameLabel.topAnchor.constraint(equalTo: pictureSlot.bottomAnchor, constant: Self.filenameGap),
            filenamePillView.leadingAnchor.constraint(equalTo: filenameLabel.leadingAnchor, constant: -pill.width),
            filenamePillView.trailingAnchor.constraint(equalTo: filenameLabel.trailingAnchor, constant: pill.width),
            filenamePillView.topAnchor.constraint(equalTo: filenameLabel.topAnchor, constant: -pill.height),
            filenamePillView.bottomAnchor.constraint(equalTo: filenameLabel.bottomAnchor, constant: pill.height),
        ])
        let slotBottom = pictureSlot.bottomAnchor.constraint(
            equalTo: container.bottomAnchor,
            constant: -Self.slotBottomMargin(showsFileNames: showsFileNames)
        )
        slotBottom.isActive = true
        slotBottomConstraint = slotBottom
        updatePictureConstraints()
        view = container
        updateSelectionAppearance()
    }

    func configure(with video: VideoRecord, thumbnailURL: URL?, refreshThumbnail: Bool = false) {
        loadViewIfNeeded()
        let needsImage = refreshThumbnail || configuredVideo?.id != video.id || configuredURL != thumbnailURL
            || configuredVideo?.thumbnailStatus != video.thumbnailStatus
            || configuredVideo?.contentFingerprint != video.contentFingerprint
        let isSameVideo = configuredVideo?.id == video.id
        if isSameVideo == false {
            isHovered = false
            updateSelectionAppearance()
        }
        if isSameVideo == false || configuredVideo?.thumbnailID != video.thumbnailID
            || configuredVideo?.availability != video.availability {
            stopSkimming()
        }
        configuredVideo = video
        configuredURL = thumbnailURL
        if needsImage {
            imageTask?.cancel()
            resetSharpThumbnail()
            let request = UUID()
            imageRequest = request
            let previewMayStillArrive = video.thumbnailStatus == .pending
            // A refreshed thumbnail of the same video replaces the old image instead of
            // dropping back to the placeholder first.
            if isSameVideo == false {
                // A reload hands views to other videos; one already shown elsewhere keeps its
                // image instead of flashing the placeholder while the cache answers.
                thumbnailView.setImage(thumbnailURL.flatMap(ShownThumbnails.image(at:)), reveal: .immediate)
                placeholderWait = ThumbnailWait()
            }
            if let thumbnailURL {
                thumbnailView.showsMissingPreview = false
                isLoadingImage = true
                imageTask = Task { [weak self] in
                    let image = await DecodedVideoThumbnailCache.shared.image(at: thumbnailURL)
                    guard !Task.isCancelled, let self, imageRequest == request else { return }
                    isLoadingImage = false
                    let reveal: ThumbnailReveal = awaitsImageToFadeIn
                        ? .immediate
                        : thumbnailView.image == nil ? placeholderWait.reveal : .fade
                    if let image { ShownThumbnails.remember(image, at: thumbnailURL) }
                    thumbnailView.setImage(image, reveal: reveal)
                    thumbnailView.showsMissingPreview = image == nil && previewMayStillArrive == false
                    if awaitsImageToFadeIn, let layer = view.layer {
                        awaitsImageToFadeInUntil = 0
                        FilterResultTransition.fadeIn(layer, after: 0)
                    }
                    requestSharpThumbnailIfNeeded()
                }
            } else {
                imageTask = nil
                isLoadingImage = false
                thumbnailView.setImage(nil, reveal: .immediate)
                thumbnailView.showsMissingPreview = previewMayStillArrive == false
            }
        }
        thumbnailView.setStatus(video.accessPresentation)
        thumbnailView.orientation = VideoOrientation(width: video.width, height: video.height)
        refreshPictureAspect()
        filenameLabel.stringValue = video.filename
        thumbnailView.setDuration(video.duration, fallback: video.fileExtension.uppercased())
        thumbnailView.setCopyCount(video.copyCount, missing: video.missingCopyCount)
    }

    func setShowsFileNames(_ showsFileNames: Bool) {
        loadViewIfNeeded()
        guard self.showsFileNames != showsFileNames else { return }
        self.showsFileNames = showsFileNames
        slotBottomConstraint?.constant = -Self.slotBottomMargin(showsFileNames: showsFileNames)
        updateSelectionAppearance()
    }

    override func viewDidLayout() {
        super.viewDidLayout()
        requestSharpThumbnailIfNeeded()
    }

    func setShowsWholeFrame(_ showsWholeFrame: Bool, animated: Bool) {
        loadViewIfNeeded()
        guard thumbnailView.showsWholeFrame != showsWholeFrame else { return }
        if animated, let layer = view.layer {
            let fade = CATransition()
            fade.type = .fade
            fade.duration = 0.2
            layer.add(fade, forKey: "showsWholeFrame")
        }
        thumbnailView.setShowsWholeFrame(showsWholeFrame)
        updatePictureConstraints()
        // A filled square crops the frame's long side, so it may need a larger frame than a whole one.
        requestSharpThumbnailIfNeeded()
    }

    private func resetSharpThumbnail() {
        sharpTask?.cancel()
        sharpTask = nil
        sharpTier = nil
    }

    /// With few columns the thumbnail is wider than the cached image, which then looks soft. The
    /// cached image stays on screen while a sharper frame of the right size is made, and is
    /// replaced once it is ready. Sharper frames are kept in memory only.
    private func requestSharpThumbnailIfNeeded() {
        guard let video = configuredVideo,
              let sharpThumbnail,
              video.availability == .available,
              isLoadingImage == false,
              thumbnailView.image != nil,
              let shown = thumbnailView.image,
              let tier = SharpThumbnailSize.tier(
                forLongEdge: thumbnailView.neededLongEdge * (view.window?.backingScaleFactor ?? 2),
                shownLongEdge: Double(max(shown.width, shown.height))
              ),
              tier > (sharpTier ?? 0) else { return }
        sharpTask?.cancel()
        sharpTier = tier
        let key = SharpThumbnails.key(video: video, tier: tier)
        if let image = SharpThumbnails.image(for: key) {
            thumbnailView.setImage(image, reveal: .immediate)
            return
        }
        let request = imageRequest
        sharpTask = Task { [weak self] in
            // Live resizing and zoom glides pass through sizes; make a frame once the size settles.
            try? await Task.sleep(for: .milliseconds(200))
            guard !Task.isCancelled, let image = await sharpThumbnail(video, tier), !Task.isCancelled,
                  let self, imageRequest == request else { return }
            SharpThumbnails.remember(image, for: key)
            thumbnailView.setImage(image, reveal: .immediate)
        }
    }

    /// Whether `point`, in the item's view, is on its picture or on its name.
    func contentContains(_ point: NSPoint) -> Bool {
        thumbnailView.frame.contains(point) || (showsFileNames && filenamePillView.frame.contains(point))
    }

    private func updateSelectionAppearance() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let looksSelected = looksSelected
        selectionRingView.isHidden = looksSelected == false && isHovered == false
        selectionRingView.isEmphasized = looksSelected
        filenameLabel.isHidden = showsFileNames == false
        filenamePillView.isHidden = looksSelected == false || showsFileNames == false
        filenameLabel.textColor = looksSelected ? .alternateSelectedControlTextColor : .labelColor
        CATransaction.commit()
    }
}

@MainActor
private final class VideoThumbnailView: NSView {
    private let placeholderView = NSImageView()
    private let offlineOverlayView = NSView()
    private let offlineBadgeView = NSView()
    private let statusIcon = NSImageView()
    private let skimmingView = SkimmingFrameView()
    private let infoShade = NSView()
    private let portraitIcon = NSImageView()
    private let copiesIcon = NSImageView()
    private let timeLabel = NSTextField(labelWithString: "")
    private let timeGroup = NSStackView()
    private var duration: Double?
    private var durationFallback = ""
    private var isSkimming = false {
        didSet { if isSkimming != oldValue { dimInfo(isSkimming) } }
    }

    private(set) var image: CGImage?
    static let cornerRadius: CGFloat = 6
    private(set) var showsWholeFrame = false
    var onImageChanged: (() -> Void)?

    /// Set from the video's dimensions, which may be known before its image arrives.
    var orientation: VideoOrientation? {
        didSet { updatePortraitBadge() }
    }

    /// A zoom scales the picture's layer, text included, so the text sits out the zoom and fades back.
    func fadeInInfoAfterZoom() {
        for layer in [infoShade.layer, timeGroup.layer] {
            guard let layer else { continue }
            let fade = CABasicAnimation(keyPath: "opacity")
            fade.fromValue = 0
            fade.toValue = 1
            fade.beginTime = CACurrentMediaTime() + GridReflow.zoomDuration
            fade.duration = 0.15
            fade.fillMode = .backwards
            layer.add(fade, forKey: "infoAfterZoom")
        }
    }

    /// Marks a video the library has more than one file of, in orange when some of them can't be
    /// found, as Details marks those copies.
    func setCopyCount(_ count: Int, missing: Int) {
        copiesIcon.isHidden = count < 2
        guard count > 1 else { return }
        let label = missing > 0
            ? String(
                format: String(localized: "grid.copiesMissing", defaultValue: "%1$lld Copies, %2$lld Can’t Be Found"),
                count, missing
            )
            : String(
                format: String(localized: "grid.copies", defaultValue: "%lld Copies"),
                count
            )
        copiesIcon.contentTintColor = missing > 0 ? .systemOrange : .white
        copiesIcon.toolTip = label
        copiesIcon.setAccessibilityLabel(label)
    }

    func setDuration(_ duration: Double?, fallback: String) {
        self.duration = duration
        durationFallback = fallback
        updateInfo()
    }

    private func updateInfo(skimmingFrame: Int? = nil) {
        let time: String
        if let skimmingFrame, let duration, let times = SkimmingFrames.times(duration: duration),
           times.indices.contains(skimmingFrame) {
            time = Self.formattedTime(times[skimmingFrame].seconds)
        } else {
            time = duration.map(Self.formattedTime) ?? durationFallback
        }
        if timeLabel.stringValue != time { timeLabel.stringValue = time }
    }

    /// While skimming, the time steps back so the frame reads cleanly.
    private func dimInfo(_ dims: Bool) {
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.2
            context.allowsImplicitAnimation = true
            for view in [infoShade, timeGroup] {
                view.animator().alphaValue = dims ? 0.35 : 1
            }
        }
    }

    private static func formattedTime(_ duration: Double) -> String {
        let seconds = max(0, Int(duration.rounded()))
        return String(format: "%d:%02d", seconds / 60, seconds % 60)
    }

    /// Pixels on the frame's long edge, in points, that fill the square without softening.
    var neededLongEdge: Double {
        let side = Double(bounds.width)
        guard showsWholeFrame == false, let image, image.width > 0, image.height > 0 else { return side }
        let long = Double(max(image.width, image.height))
        let short = Double(min(image.width, image.height))
        return side * long / short
    }

    func setShowsWholeFrame(_ showsWholeFrame: Bool) {
        self.showsWholeFrame = showsWholeFrame
        layer?.contentsGravity = showsWholeFrame ? .resizeAspect : .resizeAspectFill
        skimmingView.layer?.contentsGravity = layer?.contentsGravity ?? .resizeAspectFill
        updatePortraitBadge()
    }

    /// Shows a skimming frame over the thumbnail, with how far into the video it is, or the thumbnail
    /// again for nil.
    func showSkimmingFrame(_ frame: CGImage?, progress: CGFloat, frameIndex: Int = 0) {
        guard let frame else {
            skimmingView.hide()
            isSkimming = false
            updateInfo()
            return
        }
        skimmingView.show(frame, progress: progress, scale: window?.backingScaleFactor ?? 2)
        isSkimming = true
        updateInfo(skimmingFrame: frameIndex)
    }

    /// A cropped square hides which way the video runs; the whole frame already shows it.
    private func updatePortraitBadge() {
        portraitIcon.isHidden = showsWholeFrame || orientation != .portrait
    }

    /// The film symbol marks a video that has no preview. While one may still arrive the
    /// placeholder stays a plain fill, so the thumbnail fades in over nothing distracting.
    var showsMissingPreview = false {
        didSet { updatePlaceholder() }
    }

    func setImage(_ newImage: CGImage?, reveal: ThumbnailReveal) {
        guard newImage !== image else { return }
        (newImage == nil ? ThumbnailReveal.immediate : reveal).prepare(layer)
        image = newImage
        updatePlaceholder()
        updateImageLayer()
        onImageChanged?()
    }

    private func updatePlaceholder() {
        placeholderView.isHidden = image != nil || showsMissingPreview == false
    }

    override var wantsUpdateLayer: Bool { true }

    override func updateLayer() {
        layer?.backgroundColor = NSColor.quaternarySystemFill.cgColor
    }

    func setStatus(_ status: VideoThumbnailStatus) {
        let label = status.accessibilityLabel
        offlineOverlayView.isHidden = status == .none || status == .cloud
        offlineBadgeView.isHidden = status.symbol == nil
        statusIcon.image = status.symbol.flatMap { NSImage(systemSymbolName: $0, accessibilityDescription: label) }
        statusIcon.toolTip = label
        statusIcon.setAccessibilityElement(label != nil)
        statusIcon.setAccessibilityLabel(label)
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.cornerRadius = Self.cornerRadius
        layer?.masksToBounds = true
        layer?.contentsGravity = .resizeAspectFill

        placeholderView.translatesAutoresizingMaskIntoConstraints = false
        placeholderView.image = NSImage(
            systemSymbolName: "film",
            accessibilityDescription: String(localized: .accessibilityVideo)
        )
        placeholderView.symbolConfiguration = .init(pointSize: 34, weight: .light)
        placeholderView.contentTintColor = .secondaryLabelColor
        placeholderView.imageScaling = .scaleProportionallyUpOrDown
        placeholderView.isHidden = true
        addSubview(placeholderView)

        skimmingView.frame = bounds
        skimmingView.autoresizingMask = [.width, .height]
        skimmingView.layer?.contentsGravity = .resizeAspectFill
        addSubview(skimmingView)

        offlineOverlayView.translatesAutoresizingMaskIntoConstraints = false
        offlineOverlayView.wantsLayer = true
        offlineOverlayView.layer?.backgroundColor = NSColor.black.withAlphaComponent(0.50).cgColor
        offlineOverlayView.isHidden = true
        addSubview(offlineOverlayView)

        offlineBadgeView.translatesAutoresizingMaskIntoConstraints = false
        offlineBadgeView.wantsLayer = true
        offlineBadgeView.layer?.cornerRadius = 5
        offlineBadgeView.layer?.backgroundColor = NSColor.black.withAlphaComponent(0.72).cgColor
        offlineBadgeView.layer?.borderColor = NSColor.white.withAlphaComponent(0.42).cgColor
        offlineBadgeView.layer?.borderWidth = 1
        offlineBadgeView.isHidden = true
        statusIcon.translatesAutoresizingMaskIntoConstraints = false
        statusIcon.symbolConfiguration = .init(pointSize: 12, weight: .regular)
        statusIcon.contentTintColor = .white
        statusIcon.imageScaling = .scaleProportionallyDown
        offlineBadgeView.addSubview(statusIcon)
        addSubview(offlineBadgeView)

        let portraitLabel = String(localized: "filter.orientation.portrait", defaultValue: "Portrait")
        portraitIcon.image = NSImage(systemSymbolName: "rectangle.portrait", accessibilityDescription: portraitLabel)
        portraitIcon.symbolConfiguration = .init(pointSize: 9, weight: .semibold)
        portraitIcon.contentTintColor = .white
        portraitIcon.toolTip = portraitLabel
        portraitIcon.isHidden = true

        let textShadow = NSShadow()
        textShadow.shadowColor = NSColor.black.withAlphaComponent(0.6)
        textShadow.shadowBlurRadius = 2
        textShadow.shadowOffset = NSSize(width: 0, height: -0.5)
        timeLabel.translatesAutoresizingMaskIntoConstraints = false
        timeLabel.textColor = .white
        timeLabel.shadow = textShadow
        timeLabel.font = .monospacedDigitSystemFont(ofSize: 11, weight: .semibold)
        timeLabel.setContentCompressionResistancePriority(.required, for: .horizontal)

        copiesIcon.image = NSImage(systemSymbolName: "square.on.square", accessibilityDescription: nil)
        copiesIcon.symbolConfiguration = .init(pointSize: 9, weight: .semibold)
        copiesIcon.contentTintColor = .white
        copiesIcon.isHidden = true
        timeGroup.addArrangedSubview(copiesIcon)
        timeGroup.addArrangedSubview(portraitIcon)
        timeGroup.addArrangedSubview(timeLabel)
        timeGroup.translatesAutoresizingMaskIntoConstraints = false
        timeGroup.orientation = .horizontal
        timeGroup.spacing = 3
        timeGroup.alignment = .centerY
        timeGroup.detachesHiddenViews = true
        timeGroup.wantsLayer = true

        infoShade.translatesAutoresizingMaskIntoConstraints = false
        let shade = CAGradientLayer()
        shade.colors = [NSColor.black.withAlphaComponent(0).cgColor, NSColor.black.withAlphaComponent(0.35).cgColor]
        shade.startPoint = CGPoint(x: 0.5, y: 1)
        shade.endPoint = CGPoint(x: 0.5, y: 0)
        infoShade.layer = shade
        infoShade.wantsLayer = true
        addSubview(infoShade)
        addSubview(timeGroup)

        NSLayoutConstraint.activate([
            placeholderView.centerXAnchor.constraint(equalTo: centerXAnchor),
            placeholderView.centerYAnchor.constraint(equalTo: centerYAnchor),
            placeholderView.widthAnchor.constraint(equalToConstant: 42),
            placeholderView.heightAnchor.constraint(equalToConstant: 42),
            offlineOverlayView.leadingAnchor.constraint(equalTo: leadingAnchor),
            offlineOverlayView.trailingAnchor.constraint(equalTo: trailingAnchor),
            offlineOverlayView.topAnchor.constraint(equalTo: topAnchor),
            offlineOverlayView.bottomAnchor.constraint(equalTo: bottomAnchor),
            offlineBadgeView.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 6),
            offlineBadgeView.topAnchor.constraint(equalTo: topAnchor, constant: 6),
            offlineBadgeView.widthAnchor.constraint(equalToConstant: 23),
            offlineBadgeView.heightAnchor.constraint(equalToConstant: 20),
            statusIcon.centerXAnchor.constraint(equalTo: offlineBadgeView.centerXAnchor),
            statusIcon.centerYAnchor.constraint(equalTo: offlineBadgeView.centerYAnchor),
            statusIcon.widthAnchor.constraint(equalToConstant: 16),
            statusIcon.heightAnchor.constraint(equalToConstant: 15),
            infoShade.leadingAnchor.constraint(equalTo: leadingAnchor),
            infoShade.trailingAnchor.constraint(equalTo: trailingAnchor),
            infoShade.bottomAnchor.constraint(equalTo: bottomAnchor),
            infoShade.heightAnchor.constraint(equalToConstant: 26),
            timeGroup.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -6),
            timeGroup.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -5),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        layer?.contentsScale = window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2
    }

    private func updateImageLayer() {
        guard let image else {
            layer?.contents = nil
            return
        }
        layer?.contents = image
        layer?.contentsScale = window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2
    }
}

/// A skimming frame over the thumbnail, with a thin bar along its bottom edge showing how far into
/// the video the frame is.
@MainActor
private final class SkimmingFrameView: NSView {
    private static let barHeight: CGFloat = 3
    private let barTrack = NSView()
    private let barFill = NSView()
    private var progress: CGFloat = 0

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        isHidden = true
        barTrack.wantsLayer = true
        barTrack.layer?.backgroundColor = NSColor.black.withAlphaComponent(0.35).cgColor
        barFill.wantsLayer = true
        barFill.layer?.backgroundColor = NSColor.white.withAlphaComponent(0.9).cgColor
        addSubview(barTrack)
        addSubview(barFill)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    /// The frame and the pointer only; the picture underneath takes the clicks and drags.
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func show(_ frame: CGImage, progress: CGFloat, scale: CGFloat) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if layer?.contents as AnyObject? !== frame {
            layer?.contents = frame
            layer?.contentsScale = scale
        }
        self.progress = min(1, max(0, progress))
        isHidden = false
        layoutBar()
        CATransaction.commit()
    }

    /// Lets go of the frame too: a frame read from the cache holds the memory of all ten.
    func hide() {
        isHidden = true
        layer?.contents = nil
    }

    override func layout() {
        super.layout()
        layoutBar()
    }

    private func layoutBar() {
        let track = NSRect(x: 0, y: isFlipped ? bounds.height - Self.barHeight : 0, width: bounds.width, height: Self.barHeight)
        barTrack.frame = track
        barFill.frame = NSRect(x: track.minX, y: track.minY, width: (track.width * progress).rounded(), height: track.height)
    }
}

/// The accent-coloured mark of a selected item, redrawn when the accent colour or appearance changes.
@MainActor
private final class SelectionHighlightView: NSView {
    enum Style {
        case ring(width: CGFloat, cornerRadius: CGFloat)
        case fill
    }

    private let style: Style
    /// A ring in the accent colour marks a selected item; a faint one marks the item under the pointer.
    var isEmphasized = true {
        didSet { if isEmphasized != oldValue { needsDisplay = true } }
    }

    init(style: Style) {
        self.style = style
        super.init(frame: .zero)
        wantsLayer = true
        isHidden = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var wantsUpdateLayer: Bool { true }

    override func layout() {
        super.layout()
        updateCorners()
    }

    private func updateCorners() {
        switch style {
        case let .ring(_, cornerRadius): layer?.cornerRadius = cornerRadius
        case .fill: layer?.cornerRadius = min(5, bounds.height / 2)
        }
    }

    override func updateLayer() {
        updateCorners()
        let accent = NSColor.controlAccentColor.cgColor
        switch style {
        case let .ring(width, _):
            layer?.borderWidth = width
            layer?.borderColor = isEmphasized ? accent : NSColor.tertiaryLabelColor.cgColor
            layer?.backgroundColor = nil
        case .fill:
            layer?.backgroundColor = accent
        }
    }
}

@MainActor
private final class VideoCollectionItemView: NSView {
    /// Laid out from the top, like the grid, so a zoom can resize the cell from its top-left corner
    /// while the picture and labels stay put.
    override var isFlipped: Bool { true }

    /// Whether a point in this view is on the item's picture or name; elsewhere the grid takes the click.
    var contentContains: ((NSPoint) -> Bool)?

    override func hitTest(_ point: NSPoint) -> NSView? {
        if let contentContains, contentContains(convert(point, from: superview)) == false { return nil }
        return super.hitTest(point)
    }

    /// Keeps a dragged item in place. NSCollectionView otherwise fades the source items out while
    /// they are dragged and back in on drop, which reads as reordering, and the grid does not reorder.
    var staysVisibleWhileDragged = false {
        didSet {
            guard staysVisibleWhileDragged else { return }
            super.isHidden = false
            super.alphaValue = 1
        }
    }

    override var isHidden: Bool {
        get { super.isHidden }
        set { super.isHidden = staysVisibleWhileDragged ? false : newValue }
    }

    override var alphaValue: CGFloat {
        get { super.alphaValue }
        set { super.alphaValue = staysVisibleWhileDragged ? 1 : newValue }
    }
}

/// Thumbnails already decoded and shown, readable on the main actor without file I/O. They are the
/// same images the decoded cache holds, so this adds references rather than memory.
@MainActor
private enum ShownThumbnails {
    private static let cache: NSCache<NSURL, CGImage> = {
        let cache = NSCache<NSURL, CGImage>()
        cache.totalCostLimit = 64 * 1_024 * 1_024
        return cache
    }()

    static func image(at url: URL) -> CGImage? {
        cache.object(forKey: url as NSURL)
    }

    static func remember(_ image: CGImage, at url: URL) {
        cache.setObject(image, forKey: url as NSURL, cost: image.bytesPerRow * image.height)
    }
}

/// Skimming frames of videos skimmed recently, so skimming one again shows them at once.
@MainActor
enum SkimmingFrameCache {
    private final class Frames {
        let images: [CGImage]
        init(images: [CGImage]) { self.images = images }
    }

    private static let cache: NSCache<NSString, Frames> = {
        let cache = NSCache<NSString, Frames>()
        cache.totalCostLimit = 96 * 1_024 * 1_024
        return cache
    }()
    /// Videos whose frames could not be read, with when, so they are not tried at every hover. They
    /// are tried again later, in case the read failed only because the drive was going away.
    private static var unavailable: [NSString: Date] = [:]
    private static let retryInterval: TimeInterval = 300

    /// A regenerated thumbnail gets a new identifier, so its skimming frames are made again too.
    static func key(for video: VideoRecord) -> NSString? {
        video.thumbnailID.map { "\(video.id)|\($0)" as NSString }
    }

    static func frames(for key: NSString, pixelSize: Int, videoLongEdge: Int?) -> [CGImage]? {
        guard let frames = cache.object(forKey: key), let first = frames.images.first,
              SkimmingFrames.isSharpEnough(
                framesLongEdge: max(first.width, first.height), pixelSize: pixelSize, videoLongEdge: videoLongEdge
              ) else { return nil }
        return frames.images
    }

    static func remember(_ images: [CGImage], for key: NSString) {
        // Frames read from the cache share the strip's memory, whose rows are ten frames wide, so the
        // cost is counted from each frame's own size.
        let cost = images.reduce(0) { $0 + $1.width * $1.height * 4 }
        cache.setObject(Frames(images: images), forKey: key, cost: cost)
    }

    static func isUnavailable(_ key: NSString, now: Date = Date()) -> Bool {
        unavailable[key].map { now.timeIntervalSince($0) < retryInterval } ?? false
    }

    static func markUnavailable(_ key: NSString, now: Date = Date()) { unavailable[key] = now }
}

/// Sharper frames for wide thumbnails, in memory only, so the thumbnail cache on disk does not grow.
@MainActor
private enum SharpThumbnails {
    private static let cache: NSCache<NSString, CGImage> = {
        let cache = NSCache<NSString, CGImage>()
        cache.totalCostLimit = 128 * 1_024 * 1_024
        return cache
    }()

    /// A regenerated thumbnail gets a new identifier, so its sharper frames are made again too.
    static func key(video: VideoRecord, tier: Int) -> NSString {
        "\(video.id)|\(video.thumbnailID ?? "")|\(tier)" as NSString
    }

    static func image(for key: NSString) -> CGImage? {
        cache.object(forKey: key)
    }

    static func remember(_ image: CGImage, for key: NSString) {
        cache.setObject(image, forKey: key, cost: image.bytesPerRow * image.height)
    }
}

// File I/O and eager JPEG decoding stay on this actor, away from AppKit's main actor.
private actor DecodedVideoThumbnailCache {
    static let shared = DecodedVideoThumbnailCache()
    private let cache: NSCache<NSString, CGImage> = {
        let cache = NSCache<NSString, CGImage>()
        cache.totalCostLimit = 64 * 1_024 * 1_024
        cache.countLimit = 256
        return cache
    }()

    func image(at url: URL) -> CGImage? {
        guard !Task.isCancelled,
              let values = try? url.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey]) else { return nil }
        let key = "\(url.path)|\(values.contentModificationDate?.timeIntervalSince1970 ?? 0)|\(values.fileSize ?? 0)" as NSString
        if let image = cache.object(forKey: key) { return image }
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceThumbnailMaxPixelSize: 640,
                kCGImageSourceShouldCacheImmediately: true
              ] as CFDictionary), !Task.isCancelled else { return nil }
        cache.setObject(image, forKey: key, cost: image.bytesPerRow * image.height)
        return image
    }
}

/// How many videos Open sends to the player without asking first.
enum OpenVideosConfirmation {
    static let threshold = 10

    static func isNeeded(count: Int) -> Bool {
        count > threshold
    }
}

/// A section of the grouped video grid. Sections with a sort name follow it; the others their rank.
struct VideoGroupBucket {
    let id: String
    let title: String
    let rank: Int
    let isUnknown: Bool
    var sortName: String? = nil

    static func bucket(for video: VideoRecord, key: VideoGroupingKey) -> VideoGroupBucket {
        switch key {
        case .none:
            return VideoGroupBucket(id: "all", title: "", rank: 0, isUnknown: false)
        case .addedDate:
            return dateBucket(for: video.firstIndexedAt)
        case .createdDate:
            return dateBucket(for: video.creationDate)
        case .modifiedDate:
            return dateBucket(for: video.modificationDate)
        case .duration:
            guard let duration = video.duration, duration.isFinite, duration > 0 else {
                return unknownBucket(
                    id: "duration-unknown",
                    title: String(localized: "grouping.section.durationUnknown", defaultValue: "Duration Unknown")
                )
            }
            if duration < 60 {
                return VideoGroupBucket(
                    id: "duration-under-1",
                    title: String(localized: "grouping.section.durationUnder1", defaultValue: "Under 1 Minute"),
                    rank: 0,
                    isUnknown: false
                )
            }
            if duration < 180 {
                return VideoGroupBucket(
                    id: "duration-1-3",
                    title: String(localized: "grouping.section.duration1To3", defaultValue: "1–3 Minutes"),
                    rank: 1,
                    isUnknown: false
                )
            }
            return VideoGroupBucket(
                id: "duration-over-3",
                title: String(localized: "grouping.section.durationOver3", defaultValue: "3 Minutes or More"),
                rank: 2,
                isUnknown: false
            )
        case .fileSize:
            guard video.fileSize > 0 else {
                return unknownBucket(
                    id: "size-unknown",
                    title: String(localized: "grouping.section.sizeUnknown", defaultValue: "Size Unknown")
                )
            }
            let gigabyte = Int64(1_000_000_000)
            if video.fileSize < gigabyte {
                return VideoGroupBucket(
                    id: "size-under-1",
                    title: String(localized: "grouping.section.sizeUnder1GB", defaultValue: "Under 1 GB"),
                    rank: 0,
                    isUnknown: false
                )
            }
            if video.fileSize < gigabyte * 2 {
                return VideoGroupBucket(
                    id: "size-1-2",
                    title: String(localized: "grouping.section.size1To2GB", defaultValue: "1–2 GB"),
                    rank: 1,
                    isUnknown: false
                )
            }
            return VideoGroupBucket(
                id: "size-over-2",
                title: String(localized: "grouping.section.sizeOver2GB", defaultValue: "2 GB or More"),
                rank: 2,
                isUnknown: false
            )
        case .resolution:
            guard let width = video.width, let height = video.height, width > 0, height > 0 else {
                return unknownBucket(
                    id: "resolution-unknown",
                    title: String(localized: "grouping.section.resolutionUnknown", defaultValue: "Resolution Unknown")
                )
            }
            // The tiers of the resolution filter: each covers every frame below the next one.
            let value = ResolutionTier.value(width: width, height: height)
            let steps = NumericConditionKind.resolutionSteps
            guard let index = steps.lastIndex(where: { value >= Double($0.tier) }), index > 0 else {
                return VideoGroupBucket(
                    id: "resolution-720",
                    title: String(localized: "grouping.section.resolution720", defaultValue: "720p or Lower"),
                    rank: 0,
                    isUnknown: false
                )
            }
            return VideoGroupBucket(id: "resolution-\(steps[index].tier)", title: steps[index].name, rank: index, isUnknown: false)
        case .orientation:
            guard let orientation = VideoOrientation(width: video.width, height: video.height) else {
                return unknownBucket(
                    id: "orientation-unknown",
                    title: String(localized: "grouping.section.orientationUnknown", defaultValue: "Orientation Unknown")
                )
            }
            let rank = VideoOrientation.allCases.firstIndex(of: orientation) ?? 0
            return VideoGroupBucket(id: "orientation-\(orientation.rawValue)", title: orientation.title, rank: rank, isUnknown: false)
        case .codec:
            guard let tag = video.mediaSourceInfo?.videoCodecTag, tag.isEmpty == false else {
                return unknownBucket(
                    id: "codec-unknown",
                    title: String(localized: "grouping.section.codecUnknown", defaultValue: "Codec Unknown")
                )
            }
            let canonicalTag = VideoCodec.canonicalTag(for: tag)
            let name = VideoCodec.name(tag: canonicalTag) ?? canonicalTag
            return VideoGroupBucket(id: "codec-\(canonicalTag)", title: name, rank: 0, isUnknown: false, sortName: name)
        case .frameRate:
            guard let measuredRate = video.mediaSourceInfo?.frameRate, measuredRate.isFinite, measuredRate > 0 else {
                return unknownBucket(
                    id: "frame-rate-unknown",
                    title: String(localized: "grouping.section.frameRateUnknown", defaultValue: "Frame Rate Unknown")
                )
            }
            let rate = FrameRate.groupRate(measuredRate)
            if rate >= FrameRate.groupedHighRate {
                return VideoGroupBucket(
                    id: "frame-rate-high",
                    title: String(localized: "grouping.section.frameRateHigh", defaultValue: "120 fps or More"),
                    rank: Int(FrameRate.groupedHighRate),
                    isUnknown: false
                )
            }
            return VideoGroupBucket(
                id: "frame-rate-\(Int(rate))",
                title: NumericConditionKind.frameRate.formatted(rate),
                rank: Int(rate),
                isUnknown: false
            )
        }
    }

    private static func dateBucket(for date: Date?) -> VideoGroupBucket {
        guard let date else {
            return unknownBucket(
                id: "date-unknown",
                title: String(localized: "grouping.section.dateUnknown", defaultValue: "Date Unknown")
            )
        }
        let calendar = Calendar.autoupdatingCurrent
        let today = calendar.startOfDay(for: Date())
        let valueDay = calendar.startOfDay(for: date)
        let elapsedDays = max(0, calendar.dateComponents([.day], from: valueDay, to: today).day ?? 0)
        if elapsedDays == 0 {
            return VideoGroupBucket(
                id: "today",
                title: String(localized: "grouping.section.today", defaultValue: "Today"),
                rank: 3,
                isUnknown: false
            )
        }
        if elapsedDays <= 7 {
            return VideoGroupBucket(
                id: "last-7-days",
                title: String(localized: "grouping.section.last7Days", defaultValue: "Last 7 Days"),
                rank: 2,
                isUnknown: false
            )
        }
        if elapsedDays <= 30 {
            return VideoGroupBucket(
                id: "last-30-days",
                title: String(localized: "grouping.section.last30Days", defaultValue: "Last 30 Days"),
                rank: 1,
                isUnknown: false
            )
        }
        return VideoGroupBucket(
            id: "older",
            title: String(localized: "grouping.section.older", defaultValue: "Older"),
            rank: 0,
            isUnknown: false
        )
    }

    private static func unknownBucket(id: String, title: String) -> VideoGroupBucket {
        VideoGroupBucket(id: id, title: title, rank: Int.min, isUnknown: true)
    }
}

extension VideoGridViewController: NSCollectionViewDelegateFlowLayout {
    func collectionView(
        _ collectionView: NSCollectionView,
        layout collectionViewLayout: NSCollectionViewLayout,
        sizeForItemAt indexPath: IndexPath
    ) -> NSSize {
        guard let layout = collectionViewLayout as? NSCollectionViewFlowLayout else { return .zero }
        let size = layout.itemSize
        guard showsAspectRatioGrid, sections.indices.contains(indexPath.section) else { return size }
        let videos = sections[indexPath.section].videos
        guard videos.indices.contains(indexPath.item) else { return size }
        let columns = max(1, columnCount(in: layout, itemWidth: size.width))
        let rowStart = indexPath.item / columns * columns
        let row = videos[rowStart..<min(rowStart + columns, videos.count)]
        let slotWidth = size.width - 2 * VideoCollectionViewItem.inset
        let slotHeight = GridRowLayout.slotHeight(slotWidth: Double(slotWidth), aspects: row.map { video in
            guard let width = video.width, let height = video.height, width > 0, height > 0 else { return nil }
            return Double(width) / Double(height)
        })
        return NSSize(width: size.width, height: size.height - slotWidth + CGFloat(slotHeight))
    }

    /// A collapsed group is its header alone, so collapsed groups sit one under another.
    func collectionView(
        _ collectionView: NSCollectionView,
        layout collectionViewLayout: NSCollectionViewLayout,
        insetForSectionAt section: Int
    ) -> NSEdgeInsets {
        let inset = (collectionViewLayout as? NSCollectionViewFlowLayout)?.sectionInset ?? NSEdgeInsetsZero
        guard sections.indices.contains(section), collapsedGroupIDs.contains(sections[section].id) else {
            return inset
        }
        return NSEdgeInsets(top: 0, left: inset.left, bottom: 0, right: inset.right)
    }
}

extension NSAlert {
    /// Removing videos from the library keeps the files and can be undone, so Remove is the default
    /// button. It isn't marked as destructive: in an alert, a destructive button doesn't respond to Return.
    func addRemoveAndCancelButtons() {
        addButton(withTitle: String(localized: .actionRemove)).keyEquivalent = "\r"
        addButton(withTitle: String(localized: .actionCancel)).keyEquivalent = "\u{1b}"
    }
}

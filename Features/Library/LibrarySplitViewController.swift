import AppKit

@MainActor
final class LibrarySplitViewController: NSSplitViewController, NSToolbarDelegate, NSToolbarItemValidation {
    private enum NavigationTarget {
        case filter(LibraryFilter)
        case collection(CollectionRecord)
    }

    static let toolbarIdentifier = NSToolbar.Identifier("LibraryToolbar")
    static let searchItemIdentifier = NSToolbarItem.Identifier("LibrarySearch")
    static let scanItemIdentifier = NSToolbarItem.Identifier("ScanForNewVideos")
    static let zoomItemIdentifier = NSToolbarItem.Identifier("LibraryZoom")
    static let zoomOverflowPriority = NSToolbarItem.VisibilityPriority.low
    // Among equal priorities the toolbar removes trailing items first, so one step lower makes the
    // Aspect Ratio Grid button leave together with the zoom group to its right instead of after it.
    static let aspectRatioGridOverflowPriority = NSToolbarItem.VisibilityPriority(rawValue: NSToolbarItem.VisibilityPriority.low.rawValue - 1)
    static let aspectRatioGridItemIdentifier = NSToolbarItem.Identifier("LibraryAspectRatioGrid")
    private static let zoomOutItemIdentifier = NSToolbarItem.Identifier("LibraryZoomOut")
    private static let zoomSliderItemIdentifier = NSToolbarItem.Identifier("LibraryZoomSlider")
    private static let zoomInItemIdentifier = NSToolbarItem.Identifier("LibraryZoomIn")
    private static let toggleSidebarItemIdentifier = NSToolbarItem.Identifier("ToggleLibrarySidebar")
    private static let toggleInspectorItemIdentifier = NSToolbarItem.Identifier("ToggleLibraryInspector")
    static let contextTitleItemIdentifier = NSToolbarItem.Identifier("LibraryContextTitle")
    private static let splitViewAutosaveName = "MainLibrarySplitView"
    private static let splitViewAutosaveDefaultsKey = "NSSplitView Subview Frames \(splitViewAutosaveName)"

    private let videoGridViewController: VideoGridViewController
    private let scanResultsViewController: ScanResultsViewController
    private let ruleBarViewController = LibraryRuleBarViewController()
    private let libraryContentViewController: LibraryContentViewController
    private let inspectorViewController: InspectorViewController
    private let sidebarViewController: SidebarViewController
    var onExportToEditor: (VideoScope, NLEExportFormat) -> Void = { _, _ in } {
        didSet {
            sidebarViewController.onExportToEditor = onExportToEditor
            videoGridViewController.onExportToEditor = onExportToEditor
        }
    }
    /// A key press in the video grid and the selected videos' ids; returns whether a shortcut used it.
    var onGridShortcutKey: ((NSEvent, () -> [String]) -> Bool)? {
        didSet { videoGridViewController.onShortcutKey = onGridShortcutKey }
    }
    /// Shortcut hints outside the menus, after the shortcuts changed in Settings.
    func refreshShortcutHints() {
        toolbarShortcutHints.removeAll { $0.item == nil }
        toolbarShortcutHints.forEach { $0.apply() }
        ruleBarViewController.refreshShortcutHints()
        sidebarViewController.refreshShortcutHints()
    }

    private static var searchLabel: String {
        String(localized: "filter.searchTooltip", defaultValue: "Search filenames, tags and collections")
    }

    var removeShortcut: () -> KeyShortcut? {
        get { videoGridViewController.removeShortcut }
        set { videoGridViewController.removeShortcut = newValue }
    }
    /// The query, whether to debounce it, and its filter-change generation.
    private let onQueryChanged: (LibraryQueryRequest, Bool, Int) -> Void
    private let onCreateSmartCollection: (
        String,
        LibraryQueryRule,
        @escaping (CollectionRecord?) -> Void
    ) -> Void
    private let onUpdateCollection: (
        String,
        String?,
        LibraryQueryRule?,
        @escaping (CollectionRecord?) -> Void
    ) -> Void
    private let onDeleteCollection: (String, @escaping (Bool) -> Void) -> Void
    private let onEndVideoRemovalUndo: () -> Void
    private let onScanForNewVideos: () -> Void
    private let onChooseAdditionalScanFolders: () -> Void
    private let onImportScannedVideos: ([String]) -> Void
    private let onClearScanResults: () -> Void
    private var contextTitle = String(localized: .libraryAllVideos)
    private var contextTagID: String?
    private var contextStatus: String?
    private var isImporting = false
    private var isScanWorking = false
    private var isShowingScanResults = false
    private var currentScanResults: LibraryScanResults?
    private var scanSearchText = ""
    private var libraryVideoCount = 0
    private var sidebarFilterCounts = SidebarFilterCounts.zero
    private var contextBeforeScan: (title: String, tagID: String?, status: String?)?
    private var visibleVideoCount = 0
    /// The videos the library last showed, before removals still waiting are left out.
    private var publishedVideos: [VideoRecord] = []
    /// Videos whose removal is confirmed and not yet finished, with how many removals ask for each.
    private var videoIDsBeingRemoved: [String: Int] = [:]
    private var tags: [TagRecord] = []
    private var collections: [CollectionRecord] = []
    private var currentBaseFilter: LibraryFilter = .all {
        didSet { if oldValue != currentBaseFilter { forgetSearch() } }
    }
    private var temporaryFilenameSearch = ""
    private var currentRule = LibraryQueryRule.standard
    private var currentGrouping = VideoGroupingPreference.persisted()
    private var groupingBeforeRecent: VideoGroupingPreference?
    private var selectedCollection: CollectionRecord? {
        didSet { if oldValue?.id != selectedCollection?.id { forgetSearch() } }
    }
    private var pendingNavigationTarget: NavigationTarget?
    private var isPresentingSmartCollectionAlert = false
    private var dropsConditionsOfRemovedCollection = false
    private var pendingVideoRevealRequest: VideoRevealRequest?
    private var resetBrowsingStateForNextVideoUpdate = false
    private var filterQueryGenerations = FilterQueryGenerations()
    private var didApplyInitialLayout = false
    private var shouldApplyInitialLayout = false
    private var isLibraryAvailable = true
    private weak var searchToolbarItem: NSToolbarItem?
    /// The toolbar shows this button until a search is used, then the field in its place.
    private lazy var searchButton = makeToolbarIconButton(
        symbolName: "magnifyingglass",
        label: Self.searchLabel,
        target: self,
        action: #selector(openSearchFromToolbar(_:)),
        buttonType: .momentaryPushIn
    )
    private lazy var searchField: NSSearchField = {
        let field = NSSearchField()
        field.placeholderString = String(localized: .toolbarSearch)
        field.sendsSearchStringImmediately = true
        field.target = self
        field.action = #selector(searchChanged(_:))
        field.delegate = self
        field.setAccessibilityLabel(Self.searchLabel)
        field.widthAnchor.constraint(equalToConstant: 300).isActive = true
        return field
    }()
    private let searchSuggestions = LibrarySearchSuggestionsController()
    /// The suggestion highlighted under the search field, which the grid shows until another is chosen.
    private var searchPreview: LibrarySearchSuggestion?
    private var searchCountTask: Task<Void, Never>?
    private var searchFocusObservation: NSKeyValueObservation?
    private var searchResignKeyObserver: NSObjectProtocol?
    private let recentSearches = LibraryRecentSearchStore()
    /// While ⌘F or the button waits for the toolbar to place the field, nothing closes it.
    private var isOpeningSearchField = false
    /// Counts ⌘F presses, so only the latest one keeps waiting for the field.
    private var searchFieldOpenCount = 0
    /// The videos selected when the search list opened. Previews narrow the grid's selection to what they
    /// show; it comes back once the grid shows the chosen result.
    private var selectionBeforeSearch: [String]?
    /// The conditions the search being typed started from, until the field gives up the keyboard.
    private var searchStartRule: LibraryQueryRule?
    private var lastSearchConditions = LastSearchConditions()
    private var restoresSelectionAtGeneration: Int?
    private var shownQueryGeneration = 0
    /// How many videos each query lists, for the search suggestions.
    var countVideos: ([LibraryQueryRequest]) async -> [Int?] = { queries in queries.map { _ in nil } }
    private weak var scanToolbarButton: NSButton?
    private weak var zoomSlider: NSSlider?
    private weak var aspectRatioGridButton: NSButton?
    private weak var aspectRatioGridMenuItem: NSMenuItem?
    private(set) var toolbarShortcutHints: [ToolbarShortcutHint] = []
    private weak var zoomOutButton: NSButton?
    private weak var zoomInButton: NSButton?
    private weak var sidebarToggleButton: NSButton?
    private weak var inspectorToggleButton: NSButton?
    private weak var contextTitleView: ToolbarTitleView?
    private var sidebarSplitViewItem: NSSplitViewItem?
    private var inspectorSplitViewItem: NSSplitViewItem?
    private lazy var libraryToolbar: NSToolbar = {
        let toolbar = NSToolbar(identifier: Self.toolbarIdentifier)
        toolbar.delegate = self
        toolbar.displayMode = .iconOnly
        toolbar.allowsUserCustomization = false
        return toolbar
    }()
    init(
        onCancelImport: @escaping () -> Void,
        onImportDroppedItems: @escaping ([URL], ImportDestination?) -> Void,
        onScanForNewVideos: @escaping () -> Void,
        onChooseAdditionalScanFolders: @escaping () -> Void,
        onImportScannedVideos: @escaping ([String]) -> Void,
        onClearScanResults: @escaping () -> Void,
        onRemoveVideos: @escaping ([String], @escaping (Bool) -> Void) -> Void,
        onRelinkVideos: @escaping ([VideoRecord]) -> Void,
        onRetryRelinkVideo: @escaping (String) -> Void,
        onUndoLastMutation: @escaping () -> Void,
        onEndVideoRemovalUndo: @escaping () -> Void,
        onOpenVideo: @escaping (VideoRecord) -> Void,
        onRevealVideos: @escaping ([VideoRecord]) -> Void,
        onCopyPaths: @escaping ([VideoRecord]) -> Void,
        onPreviewVideos: @escaping ([VideoRecord]) -> Void,
        thumbnailURL: @escaping (VideoRecord) -> URL?,
        resolveVideos: @escaping ([VideoRecord]) -> ResolvedVideos,
        resolveVideosInScopes: @escaping @MainActor ([VideoScope]) async -> ResolvedVideos,
        filePath: @escaping (VideoRecord) -> String?,
        offlineSourceName: @escaping (VideoRecord) -> String?,
        onQueryChanged: @escaping (LibraryQueryRequest, Bool, Int) -> Void,
        onCreateSmartCollection: @escaping (
            String,
            LibraryQueryRule,
            @escaping (CollectionRecord?) -> Void
        ) -> Void,
        onUpdateCollection: @escaping (
            String,
            String?,
            LibraryQueryRule?,
            @escaping (CollectionRecord?) -> Void
        ) -> Void,
        onDeleteCollection: @escaping (String, @escaping (Bool) -> Void) -> Void,
        onCreateTag: @escaping (String, String?) -> Void,
        onRenameTag: @escaping (TagRecord, String) -> Void,
        onDeleteTags: @escaping ([TagRecord]) -> Void,
        onMoveTags: @escaping ([TagRecord], String?, Int) -> Void,
        onSetTagColor: @escaping ([TagRecord], String?) -> Void,
        onMergeTags: @escaping ([TagRecord], TagRecord) -> Void,
        onAssignVideos: @escaping (TagRecord, [String]) -> Void,
        onAssignTagID: @escaping (String, [String]) -> Void,
        onApplyTagDraft: @escaping ([TagCreationDraft], [String: Bool], [String], @escaping (Bool) -> Void) -> Void,
        loadTagStates: @escaping ([String], @escaping ([String: TagAssignmentState]) -> Void) -> Void
    ) {
        self.onQueryChanged = onQueryChanged
        self.onCreateSmartCollection = onCreateSmartCollection
        self.onUpdateCollection = onUpdateCollection
        self.onDeleteCollection = onDeleteCollection
        self.onEndVideoRemovalUndo = onEndVideoRemovalUndo
        self.onScanForNewVideos = onScanForNewVideos
        self.onChooseAdditionalScanFolders = onChooseAdditionalScanFolders
        self.onImportScannedVideos = onImportScannedVideos
        self.onClearScanResults = onClearScanResults
        // Removed videos leave the grid as soon as the removal is confirmed, while the library
        // deletes them, and come back if the removal fails.
        let libraryReference = LibraryReference()
        let onRemoveVideos: ([String], @escaping (Bool) -> Void) -> Void = { videoIDs, completion in
            libraryReference.library?.beginRemovingVideos(ids: videoIDs)
            onRemoveVideos(videoIDs) { succeeded in
                libraryReference.library?.endRemovingVideos(ids: videoIDs, succeeded: succeeded)
                completion(succeeded)
            }
        }
        let inspector = InspectorViewController(
            onApplyTagDraft: onApplyTagDraft,
            loadTagStates: loadTagStates,
            filePath: filePath,
            offlineSourceName: offlineSourceName,
            onRelinkVideos: onRelinkVideos,
            onRemoveVideos: onRemoveVideos
        )
        inspectorViewController = inspector
        sidebarViewController = SidebarViewController(
            onFilterChanged: { _ in },
            onCollectionSelected: { _ in },
            onRenameCollection: { _, _ in },
            onDeleteCollection: { _ in },
            onScanResultsSelected: {},
            onCloseScanResults: {},
            onCreateTag: onCreateTag,
            onRenameTag: onRenameTag,
            onDeleteTags: onDeleteTags,
            onMoveTags: onMoveTags,
            onSetColor: onSetTagColor,
            onMergeTags: onMergeTags,
            onAssignVideos: onAssignVideos
        )
        videoGridViewController = VideoGridViewController(
            onOpenVideo: onOpenVideo,
            onRevealVideos: onRevealVideos,
            onCopyPaths: onCopyPaths,
            onRelinkVideos: onRelinkVideos,
            onRetryRelinkVideo: onRetryRelinkVideo,
            onPreviewVideos: onPreviewVideos,
            onSelectionChanged: { [weak inspector] videos in inspector?.setSelection(videos) },
            thumbnailURL: thumbnailURL,
            resolveVideos: resolveVideos,
            onAssignTagID: onAssignTagID,
            onCancelImport: onCancelImport,
            onImportDroppedItems: { urls in
                onImportDroppedItems(urls, libraryReference.library?.gridDropDestination)
            },
            onRemoveVideos: onRemoveVideos,
            onUndoLastMutation: onUndoLastMutation,
            onDismissNotification: onEndVideoRemovalUndo
        )
        let scanResults = ScanResultsViewController()
        scanResultsViewController = scanResults
        libraryContentViewController = LibraryContentViewController(
            ruleBarViewController: ruleBarViewController,
            videoGridViewController: videoGridViewController,
            scanResultsViewController: scanResults
        )
        super.init(nibName: nil, bundle: nil)
        libraryReference.library = self
        sidebarViewController.resolveVideosInScopes = resolveVideosInScopes
        sidebarViewController.onImportDroppedItems = onImportDroppedItems
        sidebarViewController.canSelectAllVideos = { [weak self] in
            guard let self else { return false }
            return showsLibraryGrid && videoGridViewController.hasVisibleVideos
        }
        sidebarViewController.onSelectAllVideos = { [weak self] in
            self?.videoGridViewController.selectAllVisibleVideosAndFocus()
        }
        inspectorViewController.onReleaseFocus = { [weak self] in
            self?.focusVideoGrid()
        }
        inspectorViewController.onVideoRemoved = { [weak self] count in
            self?.videoGridViewController.showVideoRemovalUndo(videoCount: count)
        }
        videoGridViewController.onZoomChanged = { [weak self] in
            self?.updateZoomControls()
        }
        videoGridViewController.onSelectionChanged = { [weak self] videos in
            self?.inspectorViewController.setSelection(videos)
        }
        videoGridViewController.onViewVideos = { [weak self] request in
            self?.viewVideos(request)
        }
        sidebarViewController.setNavigationHandlers(
            filter: { [weak self] filter in self?.requestNavigation(to: .filter(filter)) },
            collection: { [weak self] collection in
                self?.requestNavigation(to: collection.kind == .manual
                    ? .filter(.collection(collection.id))
                    : .collection(collection))
            },
            renameCollection: { [weak self] collection, name in
                self?.renameCollection(collection, to: name)
            },
            deleteCollection: { [weak self] collection in
                self?.presentDeleteCollection(collection)
            },
            scanResults: { [weak self] in self?.showCurrentScanResults() },
            closeScanResults: { [weak self] in self?.onClearScanResults() }
        )
        scanResultsViewController.onImportSelected = { [weak self] ids in
            self?.onImportScannedVideos(ids)
        }
        scanResultsViewController.onChooseFolders = { [weak self] in
            self?.onChooseAdditionalScanFolders()
        }
        scanResultsViewController.onCloseResults = { [weak self] in
            self?.onClearScanResults()
        }
        scanResultsViewController.onSelectionChanged = { [weak self] candidates in
            self?.inspectorViewController.setScannedCandidates(candidates)
        }
        sidebarViewController.onAddVideosToCollection = { [weak self] collection, videoIDs in
            self?.onAddVideosToCollection(collection, videoIDs)
        }
        videoGridViewController.manualCollections = { [weak self] in self?.manualCollections ?? [] }
        videoGridViewController.currentManualCollection = { [weak self] in self?.currentManualCollection }
        videoGridViewController.onAddSelectionToCollection = { [weak self] collectionID in
            guard let self else { return }
            if let collectionID {
                addSelectedVideos(toCollectionID: collectionID)
            } else {
                createCollection()
            }
        }
        videoGridViewController.onRemoveSelectionFromCollection = { [weak self] in
            self?.removeSelectedVideosFromCollection()
        }
        configureRuleBarCallbacks()
        searchSuggestions.onHighlight = { [weak self] suggestion in
            self?.previewSearchSuggestion(suggestion)
        }
        searchSuggestions.onChoose = { [weak self] suggestion in
            self?.chooseSearchSuggestion(suggestion)
        }
        searchSuggestions.onHide = { [weak self] in
            self?.endSearchSelectionKeeping()
        }
    }

    func showRestoredVideos(_ videoIDs: [String]) {
        videoGridViewController.showRestoredVideos(videoIDs)
    }

    func removeVideoRemovalUndoOffer() {
        videoGridViewController.removeVideoRemovalUndoOffer()
    }

    /// Before the window shows something else, such as the lock screen.
    func hideSearchSuggestions() {
        searchSuggestions.hide()
    }

    var canUseRuleCommands: Bool {
        isLibraryAvailable && isShowingScanResults == false
    }

    // Toolbar controls stay usable when the library fails to load; the failure is reported in the title.
    var canFocusFilenameSearch: Bool { true }

    func focusFilenameSearch() {
        guard canFocusFilenameSearch else { return }
        if let toolbar = view.window?.toolbar, toolbar.isVisible == false { toolbar.isVisible = true }
        searchFieldOpenCount &+= 1
        isOpeningSearchField = true
        // Swapping out a focused search button moves the keyboard, so note where it is only afterwards.
        showsSearchField(true)
        focusShownSearchField(open: searchFieldOpenCount, from: view.window?.firstResponder, attemptsLeft: 5)
    }

    private func focusShownSearchField(open: Int, from responder: NSResponder?, attemptsLeft: Int) {
        guard open == searchFieldOpenCount else { return }
        // Someone moved on before the field arrived: leave the keyboard where they put it.
        guard view.window?.firstResponder === responder else {
            isOpeningSearchField = false
            updateSearchToolbarItem()
            return
        }
        // The toolbar may have made a new search item since the last attempt.
        showsSearchField(true)
        if searchField.window == nil { view.window?.layoutIfNeeded() }
        guard searchField.window != nil else {
            // A toolbar that was hidden puts the field in the window over its next layouts.
            guard attemptsLeft > 0 else {
                isOpeningSearchField = false
                updateSearchToolbarItem()
                NSSound.beep()
                return
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in
                self?.focusShownSearchField(open: open, from: responder, attemptsLeft: attemptsLeft - 1)
            }
            return
        }
        isOpeningSearchField = false
        view.window?.makeFirstResponder(searchField)
        searchField.selectText(nil)
        updateSearchSuggestions(highlightsFirst: false)
    }

    func presentAddFilterMenu() {
        guard canUseRuleCommands else { return }
        ruleBarViewController.presentAddFilterMenu()
    }

    /// A smart view such as Recent sorts its own way, so the rule bar offers no sort there.
    var canAddSort: Bool {
        canUseRuleCommands && (selectedCollection != nil || currentBaseFilter.presetSort == nil)
    }

    func presentAddSortMenu() {
        guard canAddSort else { return }
        ruleBarViewController.presentAddSortMenu()
    }

    func presentAddGroupingMenu() {
        guard canUseRuleCommands else { return }
        ruleBarViewController.presentAddGroupingMenu()
    }

    var canChangeTagRelationship: Bool {
        guard canUseRuleCommands else { return false }
        return (currentRule.requiredConditions + currentRule.conditions).contains {
            if case .tags = $0 { return true }
            return false
        }
    }

    func changeTagRelationship() {
        guard canChangeTagRelationship else { return }
        ruleBarViewController.presentTagRelationshipMenu()
    }

    var canChangeMatchCondition: Bool {
        canUseRuleCommands && ruleBarViewController.canChangeMatchCondition
    }

    func changeMatchCondition() {
        guard canChangeMatchCondition else { return }
        ruleBarViewController.presentMatchConditionMenu()
    }

    var canEditFilterCondition: Bool {
        canUseRuleCommands && ruleBarViewController.canEditFilterCondition
    }

    func editFilterCondition() {
        guard canEditFilterCondition else { return }
        ruleBarViewController.editNextFilterCondition()
    }

    var isEditingFilterCondition: Bool {
        ruleBarViewController.isEditingFilterCondition
    }

    var canRemoveFilterCondition: Bool {
        canUseRuleCommands && ruleBarViewController.canRemoveFilterCondition
    }

    func removeFilterCondition() {
        guard canRemoveFilterCondition else { return }
        ruleBarViewController.removeEditedFilterCondition()
    }

    /// The same as the rule bar's clear button, which a smart collection's rule doesn't have.
    var canClearSearchFiltersAndSort: Bool {
        canUseRuleCommands && ruleBarContext.collection == nil && ruleBarContext.hasUserAddedConditions
    }

    func clearSearchFiltersAndSort() {
        guard canClearSearchFiltersAndSort else { return }
        ruleBarViewController.clearSearchFiltersAndSort()
    }

    /// What View > Sort By and Group By can choose now, or nil where the rule bar can't be used.
    var arrangementState: ArrangementMenuState? {
        guard canUseRuleCommands else { return nil }
        let presetSort = selectedCollection == nil ? currentBaseFilter.presetSort : nil
        return ArrangementMenuState(
            sort: presetSort == nil ? currentRule.sort : nil,
            defaultSort: defaultSort,
            grouping: currentGrouping
        )
    }

    func chooseArrangement(_ item: NSMenuItem) {
        guard let state = arrangementState, ArrangementMenu.validate(item, state: state) else { return }
        if let sort = ArrangementMenu.sort(choosing: item, from: currentRule.sort) {
            guard sort != currentRule.sort else { return }
            currentRule.sort = sort
            refreshRuleBar()
            applyCurrentQuery()
        } else if let grouping = ArrangementMenu.grouping(choosing: item, from: currentGrouping) {
            applyGrouping(grouping)
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        videoGridViewController.setGrouping(currentGrouping)

        let sidebarItem = NSSplitViewItem(sidebarWithViewController: sidebarViewController)
        sidebarItem.minimumThickness = 190
        sidebarItem.maximumThickness = 320
        sidebarItem.preferredThicknessFraction = 0.2
        sidebarSplitViewItem = sidebarItem

        let gridItem = NSSplitViewItem(viewController: libraryContentViewController)
        gridItem.minimumThickness = 420

        let inspectorItem = NSSplitViewItem(inspectorWithViewController: inspectorViewController)
        inspectorItem.minimumThickness = 240
        inspectorItem.maximumThickness = 380
        inspectorItem.canCollapse = true
        inspectorItem.preferredThicknessFraction = 0.24
        inspectorItem.isCollapsed = false
        inspectorSplitViewItem = inspectorItem

        addSplitViewItem(sidebarItem)
        addSplitViewItem(gridItem)
        addSplitViewItem(inspectorItem)

        splitView.dividerStyle = .thin
        shouldApplyInitialLayout = UserDefaults.standard.object(forKey: Self.splitViewAutosaveDefaultsKey) == nil
        splitView.autosaveName = Self.splitViewAutosaveName
    }

    func makeToolbar() -> NSToolbar { libraryToolbar }

    func setSidebarBottomAccessory(_ accessory: NSView) {
        sidebarViewController.setBottomAccessory(accessory)
    }

    override func viewDidLayout() {
        super.viewDidLayout()
        updateSplitViewToggleState()
        alignToolbarTitle()
    }

    override func viewDidAppear() {
        super.viewDidAppear()
        updateWindowTitle()
        observeSearchFocus()
        guard didApplyInitialLayout == false else { return }
        didApplyInitialLayout = true
        guard shouldApplyInitialLayout else { return }

        let width = splitView.bounds.width
        guard width > 0 else { return }
        splitView.setPosition(220, ofDividerAt: 0)
        splitView.setPosition(max(640, width - 280), ofDividerAt: 1)
    }

    func setVideos(_ videos: [VideoRecord], queryGeneration: Int) {
        if isLibraryAvailable == false {
            // A later successful load recovers from an earlier library error.
            isLibraryAvailable = true
            setContextStatus(nil)
            updateGridEmptyContent()
            updateToolbarState()
        }
        publishedVideos = videos
        let shownVideos = videosShownWhileRemoving(videos)
        visibleVideoCount = shownVideos.count
        let resetBrowsingState = resetBrowsingStateForNextVideoUpdate
        resetBrowsingStateForNextVideoUpdate = false
        let isFilterChange = filterQueryGenerations.resultIsFilterChange(generation: queryGeneration)
        videoGridViewController.setVideos(
            shownVideos,
            resetBrowsingState: resetBrowsingState,
            isFilterChange: isFilterChange
        )
        if let request = pendingVideoRevealRequest,
           videoGridViewController.selectAndRevealVideos(ids: request.videoIDs) {
            pendingVideoRevealRequest = nil
        }
        shownQueryGeneration = max(shownQueryGeneration, queryGeneration)
        restoreSelectionBeforeSearchIfShown()
        updateWindowTitle()
    }

    /// Videos whose removal is confirmed but still waiting, for example behind an import, stay off
    /// the grid even when the library shows its result before deleting them.
    private func videosShownWhileRemoving(_ videos: [VideoRecord]) -> [VideoRecord] {
        guard videoIDsBeingRemoved.isEmpty == false else { return videos }
        return videos.filter { videoIDsBeingRemoved[$0.id] == nil }
    }

    fileprivate func beginRemovingVideos(ids: [String]) {
        for id in Set(ids) { videoIDsBeingRemoved[id, default: 0] += 1 }
        videoGridViewController.removeVideosAhead(ids: ids)
        visibleVideoCount = videosShownWhileRemoving(publishedVideos).count
        updateWindowTitle()
    }

    /// After a failed removal the videos come back as the library last showed them, so they only
    /// return to a result they belong to, and never once they are gone.
    fileprivate func endRemovingVideos(ids: [String], succeeded: Bool) {
        for id in Set(ids) {
            let remaining = (videoIDsBeingRemoved[id] ?? 1) - 1
            videoIDsBeingRemoved[id] = remaining > 0 ? remaining : nil
        }
        guard succeeded == false else { return }
        let shownVideos = videosShownWhileRemoving(publishedVideos)
        visibleVideoCount = shownVideos.count
        videoGridViewController.setVideos(shownVideos, isFilterChange: true)
        updateWindowTitle()
    }

    func setOperationStatus(_ status: LibraryOperationStatus?) {
        videoGridViewController.setOperationStatus(status)
    }

    func setRelinkingVideoIDs(_ videoIDs: Set<String>) {
        videoGridViewController.setRelinkingVideoIDs(videoIDs)
        inspectorViewController.setRelinkingVideoIDs(videoIDs)
    }

    func setSidebarFilterCounts(_ counts: SidebarFilterCounts) {
        libraryVideoCount = counts.all + counts.unavailable
        updateGridEmptyContent()
        sidebarFilterCounts = counts
        sidebarViewController.setFilterCounts(counts)
        inspectorViewController.refreshVideoCopies()
        updateToolbarState()
        if !isShowingScanResults, selectedCollection == nil,
           !isPresetVisible(currentBaseFilter) {
            // The preset emptied because of what was just done in it, such as removing its last videos,
            // so the result and its Undo stay offered in All Videos.
            performNavigation(to: .filter(.all), endsNotificationLifecycle: false)
        }
    }

    var canScanForNewVideos: Bool {
        libraryVideoCount > 0
            && isImporting == false
            && isScanWorking == false
    }

    func setScanState(_ state: LibraryScanState) {
        switch state {
        case .idle:
            isScanWorking = false
            sidebarViewController.setScanResultsCloseEnabled(true)
            currentScanResults = nil
            sidebarViewController.setScanResultCount(nil)
            scanResultsViewController.reset()
            leaveScanResults()
        case let .scanning(title, detail):
            isScanWorking = true
            sidebarViewController.setScanResultsCloseEnabled(false)
            currentScanResults = nil
            sidebarViewController.setScanResultCount(nil)
            if isShowingScanResults == false { contextStatus = nil }
            enterScanResults(selectSidebar: false)
            contextTitle = title
            updateWindowTitle()
            scanResultsViewController.showScanning(title: title, detail: detail)
        case let .results(results):
            isScanWorking = false
            sidebarViewController.setScanResultsCloseEnabled(true)
            currentScanResults = results
            let keepsTemporaryGroup = results.candidates.isEmpty == false
                || results.notice != nil
            sidebarViewController.setScanResultCount(
                keepsTemporaryGroup ? results.candidates.count : nil
            )
            if keepsTemporaryGroup
                || results.uncheckedFolderCount > 0
                || results.failedFolderCount > 0 {
                enterScanResults(selectSidebar: keepsTemporaryGroup)
                scanResultsViewController.showResults(results)
            } else {
                leaveScanResults()
                setContextStatus(String(
                    localized: "scan.empty.title",
                    defaultValue: "No New Videos Found"
                ))
            }
        case let .importing(title, detail, results):
            isScanWorking = true
            sidebarViewController.setScanResultsCloseEnabled(false)
            currentScanResults = results
            sidebarViewController.setScanResultCount(results.candidates.count)
            enterScanResults(selectSidebar: true)
            contextTitle = title
            updateWindowTitle()
            scanResultsViewController.showImporting(
                title: title,
                detail: detail,
                results: results
            )
        case let .completed(completion):
            isScanWorking = false
            sidebarViewController.setScanResultsCloseEnabled(true)
            currentScanResults = nil
            sidebarViewController.setScanResultCount(nil)
            scanResultsViewController.reset()
            leaveScanResults()
            var seenVideoIDs = Set<String>()
            let targetVideoIDs = (completion.addedVideoIDs + completion.existingVideoIDs)
                .filter { seenVideoIDs.insert($0).inserted }
            if targetVideoIDs.isEmpty == false {
                viewVideos(VideoRevealRequest(
                    videoIDs: targetVideoIDs,
                    destination: completion.existingVideoIDs.isEmpty ? .recent : .all
                ))
            }
        case let .failed(message):
            isScanWorking = false
            sidebarViewController.setScanResultsCloseEnabled(true)
            currentScanResults = nil
            sidebarViewController.setScanResultCount(nil)
            scanResultsViewController.reset()
            leaveScanResults()
            setContextStatus(message)
        }
        updateToolbarState()
    }

    private func showCurrentScanResults() {
        guard let currentScanResults else { return }
        enterScanResults(selectSidebar: true)
        scanResultsViewController.showResults(currentScanResults)
    }

    private func enterScanResults(selectSidebar: Bool) {
        loadViewIfNeeded()
        searchSuggestions.hide()
        if isShowingScanResults == false {
            contextBeforeScan = (contextTitle, contextTagID, contextStatus)
        }
        isShowingScanResults = true
        libraryContentViewController.setShowsScanResults(true)
        inspectorViewController.setBrowsingContext(.scanResults)
        inspectorViewController.setScannedCandidates([])
        contextTitle = String(
            localized: "scan.sidebar.pending",
            defaultValue: "Videos to Import"
        )
        contextTagID = nil
        contextStatus = nil
        searchField.stringValue = scanSearchText
        updateSearchToolbarItem()
        scanResultsViewController.setSearchText(scanSearchText)
        if selectSidebar { sidebarViewController.selectScanResults() }
        updateWindowTitle()
    }

    private func leaveScanResults() {
        guard isShowingScanResults else { return }
        searchSuggestions.hide()
        isShowingScanResults = false
        libraryContentViewController.setShowsScanResults(false)
        if let previous = contextBeforeScan {
            contextTitle = previous.title
            contextTagID = previous.tagID
            contextStatus = previous.status
        }
        contextBeforeScan = nil
        searchField.stringValue = temporaryFilenameSearch
        updateSearchToolbarItem()
        updateInspectorBrowsingContext()
        restoreCurrentSidebarSelection()
        updateWindowTitle()
    }

    func setPresetShortcutHintsVisible(_ visible: Bool) {
        sidebarViewController.setPresetShortcutHintsVisible(visible)
    }

    var canNavigateLibraryPresets: Bool {
        isLibraryAvailable
    }

    /// Untagged and Unavailable Videos are in the sidebar only while they have videos.
    func canNavigateToPreset(_ filter: LibraryFilter) -> Bool {
        canNavigateLibraryPresets && isPresetVisible(filter)
    }

    // MARK: Video menu, acting on the grid's selection

    private var showsLibraryGrid: Bool {
        isLibraryAvailable && isShowingScanResults == false
    }

    var selectedVideosThatCanBeOpened: [VideoRecord] {
        showsLibraryGrid ? videoGridViewController.selectedVideosThatCanBeOpened : []
    }

    var selectedVideosThatCanBeExported: [VideoRecord] {
        showsLibraryGrid ? videoGridViewController.selectedVideosThatCanBeExported : []
    }

    var canQuickLookSelectedVideos: Bool {
        selectedVideosThatCanBeOpened.isEmpty == false
    }

    func openSelectedVideos() {
        guard showsLibraryGrid else { return }
        videoGridViewController.openSelectedVideos()
    }

    func quickLookSelectedVideos() {
        guard showsLibraryGrid else { return }
        videoGridViewController.previewSelection()
    }

    func revealSelectedVideos() {
        guard showsLibraryGrid else { return }
        videoGridViewController.revealSelectedVideos()
    }

    func copySelectedVideoPaths() {
        guard showsLibraryGrid else { return }
        videoGridViewController.copySelectedVideoPaths()
    }

    func copySelectedVideoFilenames() {
        guard showsLibraryGrid else { return }
        videoGridViewController.copySelectedVideoFilenames()
    }

    var hasSelectedVideos: Bool {
        showsLibraryGrid && videoGridViewController.selectedVideos().isEmpty == false
    }

    func exportSelectedVideos(format: NLEExportFormat) {
        guard showsLibraryGrid else { return }
        videoGridViewController.exportSelectedVideos(format: format)
    }

    var removeSelectedVideosTitle: String? {
        videoGridViewController.removeSelectedVideosTitle
    }

    /// Only while the grid has focus, so Command-Delete in the sidebar still deletes tags.
    var canRemoveSelectedVideos: Bool {
        showsLibraryGrid
            && videoGridViewController.hasKeyboardFocus
            && videoGridViewController.selectedVideos().isEmpty == false
    }

    func removeSelectedVideos() {
        guard canRemoveSelectedVideos else { return }
        videoGridViewController.requestRemoveSelectedVideos()
    }

    var canFocusTagInputForSelection: Bool {
        showsLibraryGrid && inspectorViewController.canFocusTagInput
    }

    /// Opens the inspector if it is hidden, then puts the cursor in its tag field.
    func focusTagInputForSelection() {
        guard canFocusTagInputForSelection, let inspectorSplitViewItem else { return }
        guard inspectorSplitViewItem.isCollapsed else {
            inspectorViewController.focusTagInput()
            return
        }
        inspectorToggleButton?.state = .on
        NSAnimationContext.runAnimationGroup { _ in
            inspectorSplitViewItem.animator().isCollapsed = false
        } completionHandler: { [weak self] in
            self?.inspectorViewController.focusTagInput()
        }
    }

    var canSaveAsSmartCollection: Bool {
        guard canUseRuleCommands else { return false }
        if selectedCollection != nil { return smartCollectionIsDirty }
        return ruleBarContext.canSaveRuleAsSmartCollection
    }

    /// The same as Save in the search bar, or Save As… while a smart collection's rule is modified.
    func saveAsSmartCollection() {
        guard canSaveAsSmartCollection else { return }
        presentSaveSmartCollection()
    }

    private func isPresetVisible(_ filter: LibraryFilter) -> Bool {
        switch filter {
        case .untagged: sidebarFilterCounts.untagged > 0
        case .unavailable: sidebarFilterCounts.unavailable > 0
        case .duplicates: sidebarFilterCounts.duplicates > 0
        default: true
        }
    }

    func navigateToPreset(_ filter: LibraryFilter) {
        guard canNavigateLibraryPresets, isPresetVisible(filter) else { return }
        requestNavigation(to: .filter(filter))
    }

    func setFilterFromSystem(_ filter: LibraryFilter) {
        if isSameNavigationTarget(.filter(filter)) == false {
            onEndVideoRemovalUndo()
            resetBrowsingStateForNextVideoUpdate = true
        }
        transitionGrouping(to: .filter(filter))
        currentBaseFilter = filter
        selectedCollection = nil
        sidebarViewController.selectFilter(filter)
        updateContext(for: filter)
        updateInspectorBrowsingContext()
        refreshRuleBar()
    }

    func mediaPriorityVideoIDs() -> [String] {
        guard !isShowingScanResults else { return [] }
        return videoGridViewController.mediaPriorityVideoIDs()
    }

    func updateVideo(_ video: VideoRecord) {
        if let index = publishedVideos.firstIndex(where: { $0.id == video.id }) {
            publishedVideos[index] = video
        }
        videoGridViewController.updateVideo(video)
    }

    func setTags(_ tags: [TagRecord]) {
        self.tags = tags
        if let contextTagID,
           let selectedTag = tags.first(where: { $0.id == contextTagID }) {
            contextTitle = selectedTag.name
        }
        sidebarViewController.setTags(tags)
        inspectorViewController.setTags(tags)
        refreshRuleBar()
        updateWindowTitle()
    }

    func setCollections(_ collections: [CollectionRecord]) {
        self.collections = collections
        var needsQuery = false
        if let selected = selectedCollection {
            if let updated = collections.first(where: { $0.id == selected.id }) {
                // An undo can put back the saved rule; follow it unless the filter has unsaved edits.
                if currentRule.normalized() == selected.rule.normalized(),
                   updated.rule.normalized() != selected.rule.normalized() {
                    currentRule = updated.rule
                    forgetSearch()
                    needsQuery = true
                }
                selectedCollection = updated
                if updated.name != selected.name { setContextTitle(updated.name, tagID: nil) }
            } else {
                // Gone, for example by undoing its creation: show All Videos; an undo keeps its conditions
                // unsaved, a delete drops them.
                if dropsConditionsOfRemovedCollection {
                    currentRule = .standard
                    setTemporaryFilenameSearch("", applyQuery: false)
                }
                dropsConditionsOfRemovedCollection = false
                selectedCollection = nil
                currentBaseFilter = .all
                updateContext(for: .all)
                updateInspectorBrowsingContext()
                needsQuery = true
            }
        }
        if case let .collection(collectionID) = currentBaseFilter, selectedCollection == nil {
            if let shown = collections.first(where: { $0.id == collectionID }) {
                if shown.name != contextTitle { setContextTitle(shown.name, tagID: nil) }
            } else {
                // Deleted, or its creation undone: show All Videos, as for a smart collection.
                currentBaseFilter = .all
                updateContext(for: .all)
                updateInspectorBrowsingContext()
                needsQuery = true
            }
        }
        sidebarViewController.setCollections(collections)
        if selectedCollection == nil, needsQuery { sidebarViewController.selectFilter(currentBaseFilter) }
        refreshRuleBar()
        if needsQuery { applyCurrentQuery() }
    }

    private var smartCollectionIsDirty: Bool {
        guard let selectedCollection else { return false }
        return currentRule.normalized() != selectedCollection.rule.normalized()
    }

    private func configureRuleBarCallbacks() {
        ruleBarViewController.onRuleChanged = { [weak self] rule in
            guard let self else { return }
            currentRule = rule.normalized()
            refreshRuleBar()
            applyCurrentQuery(debounce: true)
        }
        ruleBarViewController.onClearTemporarySearch = { [weak self] in
            self?.setTemporaryFilenameSearch("")
        }
        ruleBarViewController.onClearRules = { [weak self] in
            guard let self else { return }
            currentRule = LibraryQueryRule(sort: defaultSort)
            forgetSearch()
            setTemporaryFilenameSearch("", applyQuery: false)
            refreshRuleBar()
            applyCurrentQuery()
        }
        ruleBarViewController.onSaveAs = { [weak self] in
            self?.presentSaveSmartCollection()
        }
        ruleBarViewController.onRevert = { [weak self] in
            guard let self, let selectedCollection else { return }
            currentRule = selectedCollection.rule
            forgetSearch()
            refreshRuleBar()
            applyCurrentQuery()
        }
        ruleBarViewController.onUpdate = { [weak self] in
            self?.updateCurrentSmartCollection()
        }
        ruleBarViewController.onGroupingChanged = { [weak self] grouping in
            self?.applyGrouping(grouping)
        }
    }

    private func applyGrouping(_ grouping: VideoGroupingPreference) {
        currentGrouping = grouping
        if isBrowsingRecent == false {
            grouping.persist()
        }
        videoGridViewController.setGrouping(grouping)
        refreshRuleBar()
    }

    /// A search or a filter bar condition is narrowing what the grid shows.
    private var narrowsResults: Bool {
        let rule = currentRule.normalized()
        return !temporaryFilenameSearch.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || !rule.conditions.isEmpty || !rule.requiredConditions.isEmpty
            || !rule.requiredTagIDs.isEmpty || !rule.filenameContains.isEmpty
    }

    var gridDropDestination: ImportDestination? {
        ImportDestination.forGridDrop(
            baseFilter: currentBaseFilter,
            tags: tags,
            manualCollection: currentManualCollection,
            showsSmartCollectionOrScanResults: selectedCollection != nil || isShowingScanResults,
            narrowsResults: narrowsResults
        )
    }

    private func updateGridEmptyContent() {
        videoGridViewController.setEmptyContent(
            .resolve(libraryAvailable: isLibraryAvailable,
                     libraryCount: libraryVideoCount,
                     showsAllVideos: currentBaseFilter == .all && selectedCollection == nil,
                     narrowsResults: narrowsResults,
                     showsManualCollection: currentManualCollection != nil)
        )
    }

    private func refreshRuleBar() {
        updateGridEmptyContent()
        ruleBarViewController.configure(ruleBarContext)
    }

    private var ruleBarContext: LibraryRuleBarContext {
        LibraryRuleBarContext(
            scopeTitle: selectedCollection == nil ? currentScopeTitle : nil,
            temporarySearch: temporaryFilenameSearch,
            rule: currentRule,
            presetSort: selectedCollection == nil ? currentBaseFilter.presetSort : nil,
            defaultSort: defaultSort,
            tags: tags,
            collection: selectedCollection,
            isDirty: smartCollectionIsDirty,
            canSaveAsSmartCollection: canSaveCurrentContext,
            grouping: currentGrouping
        )
    }

    private var canSaveCurrentContext: Bool {
        if selectedCollection != nil { return true }
        switch currentBaseFilter {
        case .unavailable, .duplicates, .collection: return false
        case .all, .untagged, .recent, .tag, .tags: return true
        }
    }

    private var currentScopeTitle: String? {
        switch currentBaseFilter {
        case let .tag(tagID):
            tags.first(where: { $0.id == tagID })?.name
        case let .tags(tagIDs):
            String(localized: .selectionTagCount(tagIDs.count))
        case .all:
            nil
        case .untagged:
            String(localized: .libraryUntagged)
        case .recent:
            String(localized: .libraryRecent)
        case .unavailable:
            String(localized: "library.unavailable", defaultValue: "Unavailable Videos")
        case .duplicates:
            String(localized: "library.duplicates", defaultValue: "Duplicate Videos")
        case let .collection(collectionID):
            collections.first(where: { $0.id == collectionID })?.name
        }
    }

    /// Scan results shown over a collection leave its sort alone.
    private var defaultSort: LibraryVideoSort {
        guard selectedCollection == nil, case .collection = currentBaseFilter else { return .standard }
        return .collectionOrder
    }

    /// Without a chosen sort, a manual collection shows its own order; that order means nothing elsewhere.
    private func adaptSortToCurrentContext() {
        if currentRule.sort == .standard || currentRule.sort.key == .collectionOrder {
            currentRule.sort = defaultSort
        }
    }

    private func applyCurrentQuery(debounce: Bool = false) {
        if defaultSort != .collectionOrder, currentRule.sort.key == .collectionOrder {
            currentRule.sort = .standard
            refreshRuleBar()
        }
        onQueryChanged(
            searchPreview.map(searchRequest(for:)) ?? LibraryQueryRequest(
                baseFilter: selectedCollection == nil ? currentBaseFilter : .all,
                temporaryFilenameSearch: temporaryFilenameSearch,
                rule: currentRule
            ),
            debounce,
            filterQueryGenerations.next()
        )
    }

    /// `refreshesSuggestions` false when the search list is about to close anyway.
    private func setTemporaryFilenameSearch(
        _ value: String,
        applyQuery: Bool = true,
        refreshesSuggestions: Bool = true
    ) {
        temporaryFilenameSearch = value
        if searchField.stringValue != value {
            searchField.stringValue = value
            updateSearchToolbarItem()
        }
        // Suggestions and their preview were for the words that were in the field.
        searchPreview = nil
        refreshRuleBar()
        if applyQuery { applyCurrentQuery(debounce: true) }
        if refreshesSuggestions, searchSuggestions.isShown { updateSearchSuggestions() }
    }

    private func requestNavigation(to target: NavigationTarget) {
        guard isSameNavigationTarget(target) == false else {
            if isShowingScanResults {
                leaveScanResults()
            } else {
                restoreCurrentSidebarSelection()
            }
            return
        }
        if smartCollectionIsDirty {
            pendingNavigationTarget = target
            restoreCurrentSidebarSelection()
            presentSmartCollectionLeaveConfirmation()
            return
        }
        performNavigation(to: target)
    }

    private func viewVideos(_ request: VideoRevealRequest) {
        guard request.videoIDs.isEmpty == false else { return }
        pendingVideoRevealRequest = request
        let target = NavigationTarget.filter(request.destination)
        if isSameNavigationTarget(target) {
            performNavigation(to: target)
            return
        }
        requestNavigation(to: target)
    }

    private func isSameNavigationTarget(_ target: NavigationTarget) -> Bool {
        switch target {
        case let .filter(filter):
            return selectedCollection == nil && currentBaseFilter == filter
        case let .collection(collection):
            return selectedCollection?.id == collection.id
        }
    }

    private func performNavigation(to target: NavigationTarget, endsNotificationLifecycle: Bool = true) {
        // A new place starts its own selection, and the list's suggestions were for the old one.
        searchPreview = nil
        searchSuggestions.hide()
        selectionBeforeSearch = nil
        restoresSelectionAtGeneration = nil
        leaveScanResults()
        pendingNavigationTarget = nil
        if endsNotificationLifecycle {
            onEndVideoRemovalUndo()
        }
        transitionGrouping(to: target)
        let isPendingVideoRevealTarget: Bool
        switch target {
        case let .filter(filter):
            isPendingVideoRevealTarget = pendingVideoRevealRequest?.destination == filter
        case .collection:
            isPendingVideoRevealTarget = false
        }
        if isPendingVideoRevealTarget {
            currentRule = .standard
            setTemporaryFilenameSearch("", applyQuery: false)
        } else {
            pendingVideoRevealRequest = nil
            resetBrowsingStateForNextVideoUpdate = true
        }
        switch target {
        case let .filter(filter):
            if selectedCollection != nil {
                currentRule = .standard
                forgetSearch()
            }
            selectedCollection = nil
            currentBaseFilter = filter
            adaptSortToCurrentContext()
            sidebarViewController.selectFilter(filter)
            updateContext(for: filter, endsNotificationLifecycle: endsNotificationLifecycle)
        case let .collection(collection):
            selectedCollection = collection
            currentBaseFilter = .all
            currentRule = collection.rule
            forgetSearch()
            setTemporaryFilenameSearch("", applyQuery: false)
            sidebarViewController.selectCollection(id: collection.id)
            setContextTitle(collection.name, tagID: nil)
        }
        updateInspectorBrowsingContext()
        videoGridViewController.setGroupsDuplicates(isBrowsingDuplicates)
        videoGridViewController.setGroupsByAddedFolder(selectedCollection == nil && currentBaseFilter == .unavailable)
        refreshRuleBar()
        applyCurrentQuery()
    }

    var canFindDuplicateVideos: Bool { canNavigateLibraryPresets }

    var canMergeAllDuplicateVideos: Bool {
        canNavigateLibraryPresets && sidebarFilterCounts.duplicates > 0
    }

    var isBrowsingDuplicates: Bool {
        selectedCollection == nil && currentBaseFilter == .duplicates
    }

    var addedFolder: ((VideoRecord) -> VideoAddedFolder?)? {
        get { videoGridViewController.addedFolder }
        set { videoGridViewController.addedFolder = newValue }
    }

    var onMergeDuplicates: (([String]) -> Void)? {
        get { videoGridViewController.onMergeDuplicates }
        set { videoGridViewController.onMergeDuplicates = newValue }
    }

    private var isBrowsingRecent: Bool {
        selectedCollection == nil && currentBaseFilter == .recent
    }

    private func transitionGrouping(to target: NavigationTarget) {
        let willBrowseRecent: Bool
        switch target {
        case let .filter(filter):
            willBrowseRecent = filter == .recent
        case .collection:
            willBrowseRecent = false
        }
        guard willBrowseRecent != isBrowsingRecent else { return }

        if willBrowseRecent {
            groupingBeforeRecent = currentGrouping
            currentGrouping = VideoGroupingPreference(
                key: .addedDate,
                direction: .descending,
                directions: currentGrouping.directions
            )
        } else {
            currentGrouping = groupingBeforeRecent ?? VideoGroupingPreference.persisted()
            groupingBeforeRecent = nil
        }
        videoGridViewController.setGrouping(currentGrouping)
    }

    private func updateInspectorBrowsingContext() {
        inspectorViewController.setBrowsingContext(
            selectedCollection == nil && currentBaseFilter == .unavailable
                ? .unavailable
                : .library
        )
    }

    private func restoreCurrentSidebarSelection() {
        if let selectedCollection {
            sidebarViewController.selectCollection(id: selectedCollection.id)
        } else {
            sidebarViewController.selectFilter(currentBaseFilter)
        }
    }

    private func updateContext(for filter: LibraryFilter, endsNotificationLifecycle: Bool = true) {
        let title: String
        var tagID: String?
        switch filter {
        case .all:
            title = String(localized: .libraryAllVideos)
        case .untagged:
            title = String(localized: .libraryUntagged)
        case .recent:
            title = String(localized: .libraryRecent)
        case .unavailable:
            title = String(
                localized: "library.unavailable",
                defaultValue: "Unavailable Videos"
            )
        case .duplicates:
            title = String(localized: "library.duplicates", defaultValue: "Duplicate Videos")
        case let .collection(id):
            title = collections.first(where: { $0.id == id })?.name
                ?? String(localized: .libraryAllVideos)
        case let .tag(id):
            title = tags.first(where: { $0.id == id })?.name
                ?? String(localized: "filter.deletedTag", defaultValue: "Deleted Tag")
            tagID = id
        case let .tags(tagIDs):
            title = String(localized: .selectionTagCount(tagIDs.count))
        }
        setContextTitle(title, tagID: tagID, endsNotificationLifecycle: endsNotificationLifecycle)
    }

    private func presentSmartCollectionLeaveConfirmation() {
        guard isPresentingSmartCollectionAlert == false,
              let selectedCollection,
              let window = view.window else { return }
        isPresentingSmartCollectionAlert = true
        let alert = NSAlert()
        alert.messageText = String(
            localized: "smartCollection.leave.title",
            defaultValue: "Save changes to “\(selectedCollection.name)”?"
        )
        alert.informativeText = String(
            localized: "smartCollection.leave.detail",
            defaultValue: "The current results use rules that have not been saved."
        )
        alert.addButton(withTitle: String(
            localized: "smartCollection.leave.update",
            defaultValue: "Update and Continue"
        ))
        alert.addButton(withTitle: String(
            localized: "smartCollection.leave.discard",
            defaultValue: "Discard Changes"
        ))
        alert.addButton(withTitle: String(localized: .actionCancel))
        alert.beginSheetModal(for: window) { [weak self] response in
            guard let self else { return }
            isPresentingSmartCollectionAlert = false
            switch response {
            case .alertFirstButtonReturn:
                updateCurrentSmartCollection { [weak self] succeeded in
                    guard let self else { return }
                    if succeeded, let target = pendingNavigationTarget {
                        performNavigation(to: target)
                    } else {
                        pendingNavigationTarget = nil
                        pendingVideoRevealRequest = nil
                        restoreCurrentSidebarSelection()
                    }
                }
            case .alertSecondButtonReturn:
                if let target = pendingNavigationTarget {
                    performNavigation(to: target)
                }
            default:
                pendingNavigationTarget = nil
                pendingVideoRevealRequest = nil
                restoreCurrentSidebarSelection()
            }
        }
    }

    private func ruleForSavingCurrentContext() -> LibraryQueryRule {
        var rule = currentRule
        if selectedCollection == nil {
            switch currentBaseFilter {
            case let .tag(tagID):
                rule.requiredTagIDs.append(tagID)
            case let .tags(tagIDs):
                rule.requiredTagIDs.append(contentsOf: tagIDs)
            case .untagged:
                rule.requiredConditions.append(.untagged)
            case .recent:
                rule.requiredConditions.append(.addedWithinDays(30))
            case .all, .unavailable, .duplicates, .collection:
                break
            }
        }
        rule.filenameContains.append(contentsOf: LibrarySearchText.filenameWords(in: temporaryFilenameSearch))
        return rule.normalized()
    }

    private func presentSaveSmartCollection(
        suggestedName: String? = nil,
        validationMessage: String? = nil
    ) {
        guard canSaveCurrentContext else { return }
        // What gets saved is what is chosen, not a suggestion being looked at.
        searchSuggestions.hide()
        guard let window = view.window else { return }
        let alert = NSAlert()
        alert.messageText = String(
            localized: "smartCollection.save.title",
            defaultValue: "Save as Smart Collection"
        )
        alert.informativeText = validationMessage ?? String(
            localized: "smartCollection.save.detail",
            defaultValue: "The current scope, filename search, filters, and sort order will be saved."
        )
        let field = NSTextField(string: suggestedName
            ?? selectedCollection.map {
                String(
                    localized: "smartCollection.copyName",
                    defaultValue: "\($0.name) Copy"
                )
            }
            ?? String(localized: "smartCollection.defaultName", defaultValue: "New Smart Collection"))
        field.frame = NSRect(x: 0, y: 0, width: 300, height: 24)
        alert.accessoryView = field
        alert.addButton(withTitle: String(localized: .actionSave))
        alert.addButton(withTitle: String(localized: .actionCancel))
        alert.beginSheetModal(for: window) { [weak self] response in
            guard let self, response == .alertFirstButtonReturn else { return }
            let name = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            let normalizedName = normalizedCollectionName(name)
            let duplicate = collections.contains {
                normalizedCollectionName($0.name) == normalizedName
            }
            guard name.isEmpty == false, duplicate == false else {
                let message = name.isEmpty
                    ? String(localized: "smartCollection.name.empty", defaultValue: "Enter a name.")
                    : String(
                        localized: "smartCollection.name.duplicate",
                        defaultValue: "A collection with this name already exists."
                    )
                DispatchQueue.main.async { [weak self] in
                    self?.presentSaveSmartCollection(
                        suggestedName: name,
                        validationMessage: message
                    )
                }
                return
            }
            let savedRule = ruleForSavingCurrentContext()
            onCreateSmartCollection(name, savedRule) { [weak self] collection in
                guard let self, let collection else { return }
                selectedCollection = collection
                currentBaseFilter = .all
                currentRule = collection.rule
                setTemporaryFilenameSearch("", applyQuery: false)
                sidebarViewController.selectCollection(id: collection.id)
                setContextTitle(collection.name, tagID: nil)
                updateInspectorBrowsingContext()
                refreshRuleBar()
                applyCurrentQuery()
            }
        }
    }

    private func updateCurrentSmartCollection(
        completion: ((Bool) -> Void)? = nil
    ) {
        guard let selectedCollection else {
            completion?(false)
            return
        }
        onUpdateCollection(
            selectedCollection.id,
            nil,
            currentRule
        ) { [weak self] collection in
            guard let self else {
                completion?(false)
                return
            }
            guard let collection else {
                completion?(false)
                return
            }
            self.selectedCollection = collection
            currentRule = collection.rule
            // What the last search added is now part of the collection.
            forgetSearch()
            refreshRuleBar()
            applyCurrentQuery()
            completion?(true)
        }
    }

    private func renameCollection(_ collection: CollectionRecord, to name: String) {
        onUpdateCollection(collection.id, name, nil) { [weak self] updated in
            guard let self, let updated else { return }
            if selectedCollection?.id == updated.id {
                selectedCollection = updated
                setContextTitle(updated.name, tagID: nil)
            }
            refreshRuleBar()
        }
    }

    private func presentDeleteCollection(_ collection: CollectionRecord) {
        guard let window = view.window else { return }
        let alert = NSAlert()
        alert.messageText = String(
            localized: "smartCollection.delete.title",
            defaultValue: "Delete “\(collection.name)”?"
        )
        alert.informativeText = String(
            localized: "smartCollection.delete.detail",
            defaultValue: "Videos, files, and tags will not be changed."
        )
        alert.alertStyle = .warning
        alert.addButton(withTitle: String(
            localized: "smartCollection.delete.action",
            defaultValue: "Delete"
        ))
        alert.addButton(withTitle: String(localized: .actionCancel))
        alert.beginSheetModal(for: window) { [weak self] response in
            guard let self, response == .alertFirstButtonReturn else { return }
            if selectedCollection?.id == collection.id {
                dropsConditionsOfRemovedCollection = true
            }
            onDeleteCollection(collection.id) { [weak self] _ in
                self?.dropsConditionsOfRemovedCollection = false
            }
        }
    }

    func refreshTagAssignments() {
        inspectorViewController.refreshTagAssignments()
    }

    var canBeginCreatingRootTag: Bool {
        sidebarViewController.canBeginCreatingRootTag
    }

    // MARK: Manual collections

    /// A new manual collection, its name then edited in the sidebar.
    var onCreateManualCollection: (String, [String], @escaping (CollectionRecord?) -> Void) -> Void = { _, _, completion in
        completion(nil)
    }
    var onAddVideosToCollection: (CollectionRecord, [String]) -> Void = { _, _ in }
    var onRemoveVideosFromCollection: (CollectionRecord, [String]) -> Void = { _, _ in }

    /// Manual collections in sidebar order, which videos can be added to.
    var manualCollections: [CollectionRecord] {
        collections.filter { $0.kind == .manual }
    }

    /// Adding to the collection being shown would change nothing.
    var collectionsToAddSelectionTo: [CollectionRecord] {
        manualCollections.filter { $0.id != currentManualCollection?.id }
    }

    var currentManualCollection: CollectionRecord? {
        guard selectedCollection == nil, isShowingScanResults == false,
              case let .collection(collectionID) = currentBaseFilter else { return nil }
        return collections.first { $0.id == collectionID }
    }

    var canCreateCollection: Bool {
        isLibraryAvailable && sidebarViewController.canBeginCreatingRootTag
    }

    /// New Collection, or New Collection with Selection while videos are selected.
    var newCollectionTitle: String {
        hasSelectedVideos
            ? String(localized: "collection.newWithSelection", defaultValue: "New Collection with Selection")
            : String(localized: "collection.new", defaultValue: "New Collection")
    }

    /// Creates a manual collection holding the selected videos, in grid order, and lets its name be typed.
    func createCollection() {
        guard canCreateCollection else { return }
        let videoIDs = hasSelectedVideos ? videoGridViewController.selectedVideos().map(\.id) : []
        let name = String(localized: "collection.defaultName", defaultValue: "Untitled Collection")
        onCreateManualCollection(name, videoIDs) { [weak self] collection in
            guard let self, let collection else { return }
            if sidebarSplitViewItem?.isCollapsed == true { toggleSidebar() }
            sidebarViewController.beginRenamingCollection(id: collection.id)
        }
    }

    func addSelectedVideos(toCollectionID collectionID: String) {
        guard hasSelectedVideos,
              let collection = manualCollections.first(where: { $0.id == collectionID }) else { return }
        onAddVideosToCollection(collection, videoGridViewController.selectedVideos().map(\.id))
    }

    var canRemoveSelectedVideosFromCollection: Bool {
        currentManualCollection != nil && hasSelectedVideos
    }

    func removeSelectedVideosFromCollection() {
        guard let collection = currentManualCollection, hasSelectedVideos else { return }
        onRemoveVideosFromCollection(collection, videoGridViewController.selectedVideos().map(\.id))
    }

    func beginCreatingRootTag() {
        sidebarViewController.beginCreatingRootTag()
    }

    func setImportState(_ state: LibraryImportState) {
        switch state {
        case .idle:
            isImporting = false
        case .importing:
            isImporting = true
            if isShowingScanResults == false {
                clearSearchForImport()
            }
        case .failed(_, othersRemain: true):
            break
        case .completed, .cancelled, .failed:
            isImporting = false
        }
        // Importing from scan results reports on the scan results page itself.
        if case .completed = state, isShowingScanResults {
            videoGridViewController.setImportState(.idle)
            updateToolbarState()
            return
        }
        videoGridViewController.setImportState(state)
        updateToolbarState()
    }

    func setLibraryError(_ message: String) {
        isLibraryAvailable = false
        updateGridEmptyContent()
        contextTitle = String(localized: .libraryAllVideos)
        contextTagID = nil
        setContextStatus(message)
        updateToolbarState()
    }

    func setOperationError(_ message: String) {
        setContextStatus(message)
    }

    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        return [
            Self.toggleSidebarItemIdentifier,
            .sidebarTrackingSeparator,
            Self.contextTitleItemIdentifier,
            .flexibleSpace,
            Self.aspectRatioGridItemIdentifier,
            Self.zoomItemIdentifier,
            .space,
            Self.scanItemIdentifier,
            Self.searchItemIdentifier,
            .inspectorTrackingSeparator,
            .flexibleSpace,
            Self.toggleInspectorItemIdentifier,
        ]
    }

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        return [
            Self.toggleSidebarItemIdentifier,
            .sidebarTrackingSeparator,
            Self.contextTitleItemIdentifier,
            .flexibleSpace,
            Self.aspectRatioGridItemIdentifier,
            Self.zoomItemIdentifier,
            .space,
            Self.scanItemIdentifier,
            Self.searchItemIdentifier,
            .inspectorTrackingSeparator,
            .flexibleSpace,
            Self.toggleInspectorItemIdentifier,
        ]
    }

    func toolbar(
        _ toolbar: NSToolbar,
        itemForItemIdentifier itemIdentifier: NSToolbarItem.Identifier,
        willBeInsertedIntoToolbar flag: Bool
    ) -> NSToolbarItem? {
        switch itemIdentifier {
        case Self.toggleSidebarItemIdentifier:
            return makeSplitViewToggleToolbarItem(
                identifier: itemIdentifier,
                symbolName: "sidebar.left",
                label: String(localized: .toolbarHideShowSidebar),
                action: #selector(toggleSidebarFromToolbar(_:)),
                menuCommand: (#selector(MainMenuActions.toggleLibrarySidebar), "⌃⌘S"),
                isOn: sidebarSplitViewItem?.isCollapsed == false,
                buttonStore: { [weak self] button in self?.sidebarToggleButton = button }
            )
        case Self.toggleInspectorItemIdentifier:
            return makeSplitViewToggleToolbarItem(
                identifier: itemIdentifier,
                symbolName: "sidebar.right",
                label: String(localized: .toolbarHideShowInspector),
                action: #selector(toggleInspectorFromToolbar(_:)),
                menuCommand: (#selector(MainMenuActions.toggleLibraryInspector), "⌥⌘I"),
                isOn: inspectorSplitViewItem?.isCollapsed == false,
                buttonStore: { [weak self] button in self?.inspectorToggleButton = button }
            )
        case Self.contextTitleItemIdentifier:
            return makeContextTitleToolbarItem(identifier: itemIdentifier)
        case Self.searchItemIdentifier:
            let item = NSToolbarItem(itemIdentifier: itemIdentifier)
            // Search stays in the toolbar while other controls move into the overflow menu.
            item.visibilityPriority = .high
            item.label = String(localized: .toolbarSearch)
            item.paletteLabel = String(localized: .toolbarSearchVideos)
            searchField.stringValue = isShowingScanResults ? scanSearchText : temporaryFilenameSearch
            searchToolbarItem = item
            updateSearchToolbarItem()
            hintShortcut(of: #selector(MainMenuActions.focusFilenameSearch), default: "⌘F", on: item, searchButton)
            return item
        case Self.scanItemIdentifier:
            let label = String(
                localized: "scan.action",
                defaultValue: "Scan for New Videos"
            )
            let button = makeToolbarIconButton(
                symbolName: "arrow.clockwise",
                label: label,
                target: self,
                action: #selector(scanForNewVideos(_:)),
                buttonType: .momentaryPushIn
            )
            button.isEnabled = canScanForNewVideos
            scanToolbarButton = button
            let item = NSToolbarItem(itemIdentifier: itemIdentifier)
            item.paletteLabel = label
            item.view = button
            hintShortcut(of: #selector(MainMenuActions.scanForNewVideos), default: "⌘R", on: item, button)
            return item
        case Self.aspectRatioGridItemIdentifier:
            return makeAspectRatioGridToolbarItem()
        case Self.zoomItemIdentifier:
            return makeZoomToolbarItem(identifier: itemIdentifier)
        default:
            return nil
        }
    }

    func validateToolbarItem(_ item: NSToolbarItem) -> Bool {
        switch item.itemIdentifier {
        case Self.searchItemIdentifier, Self.zoomItemIdentifier, Self.aspectRatioGridItemIdentifier:
            true
        case Self.scanItemIdentifier:
            canScanForNewVideos
        default:
            super.validateUserInterfaceItem(item)
        }
    }

    private func makeZoomToolbarItem(identifier: NSToolbarItem.Identifier) -> NSToolbarItemGroup {
        let smallButton = makeToolbarIconButton(
            symbolName: "minus",
            label: String(localized: .toolbarThumbnailDecrease),
            target: self,
            action: #selector(decreaseZoom(_:)),
            buttonType: .momentaryPushIn
        )
        let largeButton = makeToolbarIconButton(
            symbolName: "plus",
            label: String(localized: .toolbarThumbnailIncrease),
            target: self,
            action: #selector(increaseZoom(_:)),
            buttonType: .momentaryPushIn
        )
        zoomOutButton = smallButton
        zoomInButton = largeButton

        // Positions 1…most columns, set by updateZoomControls() once the grid has a width.
        let slider = NSSlider(value: 1, minValue: 1, maxValue: 1, target: self, action: #selector(changeZoom(_:)))
        slider.controlSize = .small
        slider.toolTip = String(localized: .toolbarThumbnailSizeAdjust)
        slider.setAccessibilityLabel(String(localized: .toolbarThumbnailSize))
        slider.widthAnchor.constraint(equalToConstant: 70).isActive = true
        zoomSlider = slider
        updateZoomControls()

        let zoomOutItem = NSToolbarItem(itemIdentifier: Self.zoomOutItemIdentifier)
        zoomOutItem.label = String(localized: .toolbarThumbnailDecrease)
        zoomOutItem.toolTip = String(localized: .toolbarThumbnailDecrease)
        zoomOutItem.view = smallButton

        let sliderItem = NSToolbarItem(itemIdentifier: Self.zoomSliderItemIdentifier)
        sliderItem.label = String(localized: .toolbarThumbnailSize)
        sliderItem.toolTip = String(localized: .toolbarThumbnailSizeAdjust)
        sliderItem.view = slider

        let zoomInItem = NSToolbarItem(itemIdentifier: Self.zoomInItemIdentifier)
        zoomInItem.label = String(localized: .toolbarThumbnailIncrease)
        zoomInItem.toolTip = String(localized: .toolbarThumbnailIncrease)
        zoomInItem.view = largeButton

        let group = NSToolbarItemGroup(itemIdentifier: identifier)
        group.label = String(localized: .toolbarThumbnailSize)
        group.paletteLabel = String(localized: .toolbarThumbnailSize)
        group.toolTip = String(localized: .toolbarThumbnailSizeAdjust)
        group.controlRepresentation = .expanded
        // The first controls to move into the overflow menu when the window narrows.
        group.visibilityPriority = Self.zoomOverflowPriority
        // On macOS 26 a group draws the hover highlight of its inner buttons across the whole
        // button frame, but insets it at both ends of the capsule. Only − and + sit at the ends,
        // so their highlights match; Aspect Ratio Grid stands alone next to the group.
        group.subitems = [zoomOutItem, sliderItem, zoomInItem]
        hintShortcut(of: #selector(MainMenuActions.zoomOutThumbnails), default: "⌘-", on: zoomOutItem, smallButton)
        hintShortcut(of: #selector(MainMenuActions.zoomInThumbnails), default: "⌘+", on: zoomInItem, largeButton)
        return group
    }

    private func makeAspectRatioGridToolbarItem() -> NSToolbarItem {
        let label = String(localized: "menu.view.aspectRatioGrid", defaultValue: "Aspect Ratio Grid")
        let button = makeToolbarIconButton(
            symbolName: "aspectratio",
            label: label,
            target: self,
            action: #selector(toggleAspectRatioGridFromToolbar(_:)),
            buttonType: .pushOnPushOff
        )
        button.state = showsAspectRatioGrid ? .on : .off
        aspectRatioGridButton = button
        let item = NSToolbarItem(itemIdentifier: Self.aspectRatioGridItemIdentifier)
        item.label = label
        item.paletteLabel = label
        item.view = button
        item.visibilityPriority = Self.aspectRatioGridOverflowPriority
        // In the overflow menu the item shows whether the mode is on, as the View menu does.
        let menuItem = NSMenuItem(title: label, action: #selector(toggleAspectRatioGridFromToolbar(_:)), keyEquivalent: "")
        menuItem.target = self
        menuItem.state = button.state
        item.menuFormRepresentation = menuItem
        aspectRatioGridMenuItem = menuItem
        hintShortcut(of: #selector(MainMenuActions.toggleAspectRatioGrid), default: "⌥⌘0", on: item, button)
        return item
    }

    /// Toolbar controls that run a menu command show its current shortcut in their tooltip, as the
    /// search field does; Settings > Shortcuts changes are picked up by refreshShortcutHints().
    private func hintShortcut(of action: Selector, default defaultText: String, on item: NSToolbarItem, _ button: NSButton) {
        let hint = ToolbarShortcutHint(item: item, button: button, label: button.toolTip ?? item.label, action: action, defaultText: defaultText)
        toolbarShortcutHints.append(hint)
        hint.apply()
    }

    private func makeContextTitleToolbarItem(identifier: NSToolbarItem.Identifier) -> NSToolbarItem {
        let titleView = ToolbarTitleView()
        contextTitleView = titleView

        let item = NSToolbarItem(itemIdentifier: identifier)
        item.label = String(localized: .toolbarCurrentCategory)
        item.paletteLabel = String(localized: .toolbarCurrentCategory)
        item.isBordered = false
        if #available(macOS 26.0, *) {
            item.style = .plain
        }
        item.view = titleView
        updateWindowTitle()
        return item
    }

    private func makeSplitViewToggleToolbarItem(
        identifier: NSToolbarItem.Identifier,
        symbolName: String,
        label: String,
        action: Selector,
        menuCommand: (action: Selector, defaultText: String),
        isOn: Bool,
        buttonStore: (NSButton) -> Void
    ) -> NSToolbarItem {
        let button = makeToolbarIconButton(
            symbolName: symbolName,
            label: label,
            target: self,
            action: action,
            buttonType: .toggle
        )
        button.state = isOn ? .on : .off
        buttonStore(button)

        let item = NSToolbarItem(itemIdentifier: identifier)
        item.paletteLabel = label
        item.view = button
        hintShortcut(of: menuCommand.action, default: menuCommand.defaultText, on: item, button)
        return item
    }

    private func makeToolbarIconButton(
        symbolName: String,
        label: String,
        target: AnyObject?,
        action: Selector,
        buttonType: NSButton.ButtonType
    ) -> NSButton {
        let image = NSImage(systemSymbolName: symbolName, accessibilityDescription: label) ?? NSImage()
        let button = NSButton(image: image, target: target, action: action)
        button.title = ""
        button.imagePosition = .imageOnly
        button.bezelStyle = .toolbar
        button.setButtonType(buttonType)
        button.toolTip = label
        button.setAccessibilityLabel(label)
        return button
    }

    private func updateToolbarState() {
        scanToolbarButton?.isEnabled = canScanForNewVideos
        libraryToolbar.validateVisibleItems()
    }

    private func updateSplitViewToggleState() {
        if let sidebarSplitViewItem {
            sidebarToggleButton?.state = sidebarSplitViewItem.isCollapsed ? .off : .on
        }
        if let inspectorSplitViewItem {
            inspectorToggleButton?.state = inspectorSplitViewItem.isCollapsed ? .off : .on
        }
    }

    private func setContextStatus(_ message: String?) {
        contextStatus = message
        updateWindowTitle()
    }

    private func setContextTitle(_ title: String, tagID: String?, endsNotificationLifecycle: Bool = true) {
        contextTitle = title
        contextTagID = tagID
        if endsNotificationLifecycle {
            videoGridViewController.endBrowsingContextNotificationLifecycle()
        }
        if isImporting == false {
            contextStatus = nil
        }
        updateWindowTitle()
    }

    private func clearSearchForImport() {
        setTemporaryFilenameSearch("")
    }

    private func alignToolbarTitle() {
        guard let title = contextTitleView, let window = title.window,
              libraryContentViewController.viewIfLoaded?.window === window,
              let content = libraryContentViewController.viewIfLoaded else { return }
        let anchor = content.convert(NSPoint(x: VideoGridViewController.contentLeadingInset, y: 0), to: nil)
        title.alignLeading(toWindowX: anchor.x)
    }

    private func updateWindowTitle() {
        var subtitleParts: [String] = []
        if isLibraryAvailable {
            if isShowingScanResults {
                if let count = currentScanResults?.candidates.count {
                    subtitleParts.append(scanVideoCountDescription(count))
                }
            } else {
                subtitleParts.append(String(localized: .libraryVideoCount(visibleVideoCount)))
            }
        }
        if let contextStatus, contextStatus.isEmpty == false {
            subtitleParts.append(contextStatus)
        }
        let subtitle = subtitleParts.joined(separator: " · ")
        contextTitleView?.update(title: contextTitle, subtitle: subtitle)
        guard let window = viewIfLoaded?.window else { return }
        window.title = contextTitle
        window.subtitle = subtitle
        window.titleVisibility = .hidden
        alignToolbarTitle()
    }

    private func scanVideoCountDescription(_ count: Int) -> String {
        count == 1
            ? String(localized: "scan.videoCount.one", defaultValue: "1 video")
            : String(
                localized: "scan.videoCount.many",
                defaultValue: "\(count) videos"
            )
    }

    @objc private func searchChanged(_ sender: NSSearchField) {
        updateSearchToolbarItem()
        if isShowingScanResults {
            scanSearchText = sender.stringValue
            scanResultsViewController.setSearchText(scanSearchText)
            return
        }
        temporaryFilenameSearch = sender.stringValue
        refreshRuleBar()
        updateSearchSuggestions()
        applyCurrentQuery(debounce: true)
    }

    @objc private func scanForNewVideos(_ sender: Any?) {
        guard canScanForNewVideos else { return }
        onScanForNewVideos()
    }

    var isSidebarCollapsed: Bool { sidebarSplitViewItem?.isCollapsed ?? false }
    var isInspectorCollapsed: Bool { inspectorSplitViewItem?.isCollapsed ?? false }

    /// From the View menu; the toolbar button follows.
    func toggleSidebar() {
        guard let item = sidebarSplitViewItem else { return }
        let collapse = !item.isCollapsed
        sidebarToggleButton?.state = collapse ? .off : .on
        item.animator().isCollapsed = collapse
    }

    /// Opens Settings on the Formats pane, from a video that needs a media extension.
    var onShowFormatsSettings: (() -> Void)? {
        get { inspectorViewController.onShowFormatsSettings }
        set { inspectorViewController.onShowFormatsSettings = newValue }
    }

    var captureInfo: ((VideoRecord) async -> VideoCaptureInfo?)? {
        get { inspectorViewController.loadCaptureInfo }
        set { inspectorViewController.loadCaptureInfo = newValue }
    }

    var videoCopies: ((VideoRecord) async -> [VideoCopy])? {
        get { inspectorViewController.loadVideoCopies }
        set { inspectorViewController.loadVideoCopies = newValue }
    }

    var onRevealCopy: ((VideoCopy) -> Void)? {
        get { inspectorViewController.onRevealCopy }
        set { inspectorViewController.onRevealCopy = newValue }
    }

    var onSetPrimaryCopy: ((VideoCopy, @escaping (Bool) -> Void) -> Void)? {
        get { inspectorViewController.onSetPrimaryCopy }
        set { inspectorViewController.onSetPrimaryCopy = newValue }
    }

    var onRemoveCopy: ((VideoCopy, @escaping (Bool) -> Void) -> Void)? {
        get { inspectorViewController.onRemoveCopy }
        set { inspectorViewController.onRemoveCopy = newValue }
    }

    /// The codecs of the library's videos, which a codec filter offers.
    var videoCodecTags: (() async -> [String])? {
        get { ruleBarViewController.loadVideoCodecTags }
        set { ruleBarViewController.loadVideoCodecTags = newValue }
    }

    var recentlyAssignedTagIDs: (() async -> [String])? {
        get { inspectorViewController.loadRecentlyAssignedTagIDs }
        set { inspectorViewController.loadRecentlyAssignedTagIDs = newValue }
    }

    /// A frame sharper than the cached thumbnail, for thumbnails shown wider than it.
    var skimmingFrames: ((VideoRecord, Int) async -> AsyncStream<SkimmingFrame>?)? {
        get { videoGridViewController.skimmingFrames }
        set { videoGridViewController.skimmingFrames = newValue }
    }

    var skimsVideos: Bool {
        get { videoGridViewController.skimsVideos }
        set { videoGridViewController.skimsVideos = newValue }
    }

    var sharpThumbnail: ((VideoRecord, Int) async -> CGImage?)? {
        get { videoGridViewController.sharpThumbnail }
        set { videoGridViewController.sharpThumbnail = newValue }
    }

    var canFocusVideoGrid: Bool { showsLibraryGrid }

    /// View → Focus Video Grid.
    func focusVideoGrid() {
        guard canFocusVideoGrid else { return }
        videoGridViewController.focusGrid()
    }

    /// View → Focus Sidebar shows a hidden sidebar first, and focuses it once it has slid in.
    func focusSidebar() {
        guard let item = sidebarSplitViewItem, item.isCollapsed else {
            sidebarViewController.focusOutline()
            return
        }
        sidebarToggleButton?.state = .on
        NSAnimationContext.runAnimationGroup { _ in
            item.animator().isCollapsed = false
        } completionHandler: { [weak self] in
            self?.sidebarViewController.focusOutline()
        }
    }

    var focusablePanes: [LibraryPane] {
        var panes: [LibraryPane] = []
        if isSidebarCollapsed == false { panes.append(.sidebar) }
        if canFocusVideoGrid { panes.append(.videoGrid) }
        if isInspectorCollapsed == false, inspectorViewController.canFocusTagSearchInPlace { panes.append(.inspector) }
        return panes
    }

    private var focusedPane: LibraryPane? {
        var responder = view.window?.firstResponder
        // In a text field, the first responder is the window's field editor; the field is its delegate.
        if let editor = responder as? NSTextView, editor.isFieldEditor {
            responder = editor.delegate as? NSResponder
        }
        guard let focusedView = responder as? NSView else { return nil }
        if focusedView.isDescendant(of: sidebarViewController.view) { return .sidebar }
        if focusedView.isDescendant(of: videoGridViewController.view) { return .videoGrid }
        if focusedView.isDescendant(of: inspectorViewController.view) { return .inspector }
        return nil
    }

    func focusNeighborPane(forward: Bool) {
        switch LibraryPane.neighbor(of: focusedPane, in: focusablePanes, forward: forward) {
        case .sidebar: sidebarViewController.focusOutline()
        case .videoGrid: focusVideoGrid()
        case .inspector: inspectorViewController.focusTagSearchInPlace()
        case nil: break
        }
    }

    func toggleInspector() {
        guard let item = inspectorSplitViewItem else { return }
        let collapse = !item.isCollapsed
        inspectorToggleButton?.state = collapse ? .off : .on
        item.animator().isCollapsed = collapse
    }

    @objc private func toggleSidebarFromToolbar(_ sender: NSButton) {
        guard let sidebarSplitViewItem else { return }
        sidebarSplitViewItem.animator().isCollapsed = sender.state == .off
    }

    @objc private func toggleInspectorFromToolbar(_ sender: NSButton) {
        guard let inspectorSplitViewItem else { return }
        inspectorSplitViewItem.animator().isCollapsed = sender.state == .off
    }

    @objc private func changeZoom(_ sender: NSSlider) {
        videoGridViewController.setColumnCount(GridColumns.columns(
            forSliderValue: sender.doubleValue,
            maximum: videoGridViewController.maximumColumnCount
        ))
        // Snap the knob to the column it chose.
        updateZoomControls()
    }

    @objc private func decreaseZoom(_ sender: NSButton) {
        zoomOut()
    }

    @objc private func increaseZoom(_ sender: NSButton) {
        zoomIn()
    }

    func zoomIn() { videoGridViewController.zoomIn() }
    func zoomOut() { videoGridViewController.zoomOut() }
    var canZoomIn: Bool { videoGridViewController.canZoomIn }
    var canZoomOut: Bool { videoGridViewController.canZoomOut }
    var canResetZoom: Bool { videoGridViewController.canResetZoom }

    /// Actual Size: as many columns as fit at the thumbnail size a new library starts with.
    func resetZoom() { videoGridViewController.resetZoom() }
    var showsAspectRatioGrid: Bool { videoGridViewController.showsAspectRatioGrid }
    var showsFileNames: Bool { videoGridViewController.showsFileNames }
    func toggleFileNames() { videoGridViewController.toggleFileNames() }
    func toggleAspectRatioGrid() {
        videoGridViewController.toggleAspectRatioGrid()
        aspectRatioGridButton?.state = showsAspectRatioGrid ? .on : .off
        aspectRatioGridMenuItem?.state = showsAspectRatioGrid ? .on : .off
    }

    @objc private func toggleAspectRatioGridFromToolbar(_ sender: Any?) {
        toggleAspectRatioGrid()
    }
    var canExpandAllGroups: Bool { videoGridViewController.canExpandAllGroups }
    var canCollapseAllGroups: Bool { videoGridViewController.canCollapseAllGroups }
    func setAllGroupsExpanded(_ expanded: Bool) { videoGridViewController.setAllGroupsExpanded(expanded) }

    /// The slider has one stop per column count the grid can show at its current width.
    private func updateZoomControls() {
        let maximum = videoGridViewController.maximumColumnCount
        if let slider = zoomSlider {
            slider.maxValue = Double(maximum)
            slider.doubleValue = GridColumns.sliderValue(
                forColumns: videoGridViewController.displayedColumnCount,
                maximum: maximum
            )
            slider.isEnabled = maximum > 1
        }
        zoomInButton?.isEnabled = canZoomIn
        zoomOutButton?.isEnabled = canZoomOut
    }

}

@MainActor
private final class ToolbarTitleView: NSView {
    private let titleLabel = NSTextField(labelWithString: "")
    private let subtitleLabel = NSTextField(labelWithString: "")
    private var textLeading: NSLayoutConstraint?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)

        let textContainer = NSView()
        textContainer.translatesAutoresizingMaskIntoConstraints = false

        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        titleLabel.font = .systemFont(ofSize: 13, weight: .semibold)
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.maximumNumberOfLines = 1
        titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        subtitleLabel.translatesAutoresizingMaskIntoConstraints = false
        subtitleLabel.font = .systemFont(ofSize: 11)
        subtitleLabel.textColor = .secondaryLabelColor
        subtitleLabel.lineBreakMode = .byTruncatingTail
        subtitleLabel.maximumNumberOfLines = 1

        addSubview(textContainer)
        textContainer.addSubview(titleLabel)
        textContainer.addSubview(subtitleLabel)
        let textLeading = textContainer.leadingAnchor.constraint(equalTo: leadingAnchor)
        self.textLeading = textLeading
        NSLayoutConstraint.activate([
            textLeading,
            textContainer.trailingAnchor.constraint(equalTo: trailingAnchor),
            textContainer.centerYAnchor.constraint(equalTo: centerYAnchor),
            textContainer.topAnchor.constraint(greaterThanOrEqualTo: topAnchor),
            textContainer.bottomAnchor.constraint(lessThanOrEqualTo: bottomAnchor),
            titleLabel.leadingAnchor.constraint(equalTo: textContainer.leadingAnchor),
            titleLabel.trailingAnchor.constraint(equalTo: textContainer.trailingAnchor),
            titleLabel.topAnchor.constraint(equalTo: textContainer.topAnchor),
            subtitleLabel.leadingAnchor.constraint(equalTo: textContainer.leadingAnchor),
            subtitleLabel.trailingAnchor.constraint(equalTo: textContainer.trailingAnchor),
            subtitleLabel.topAnchor.constraint(equalTo: titleLabel.bottomAnchor, constant: -1),
            subtitleLabel.bottomAnchor.constraint(equalTo: textContainer.bottomAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var intrinsicContentSize: NSSize {
        NSSize(width: 200, height: 36)
    }

    func alignLeading(toWindowX x: CGFloat) {
        let origin = convert(.zero, to: nil).x
        let inset = max(0, min(VideoGridViewController.contentLeadingInset, x - origin))
        guard let textLeading, abs(textLeading.constant - inset) > 0.5 else { return }
        textLeading.constant = inset
    }

    func update(title: String, subtitle: String) {
        titleLabel.stringValue = title
        subtitleLabel.stringValue = subtitle
        toolTip = subtitle.isEmpty ? nil : subtitle
    }
}

@MainActor
private final class LibraryReference {
    weak var library: LibrarySplitViewController?
}

/// A toolbar control's tooltip: its name, then the shortcut of the menu command it runs.
@MainActor
struct ToolbarShortcutHint {
    weak var item: NSToolbarItem?
    weak var button: NSButton?
    let label: String
    let action: Selector
    let defaultText: String

    func apply() {
        let toolTip = Self.toolTip(label: label, shortcut: ShortcutHints.text(for: action, default: defaultText))
        item?.toolTip = toolTip
        button?.toolTip = toolTip
    }

    static func toolTip(label: String, shortcut: String?) -> String {
        guard let shortcut else { return label }
        return String(localized: "toolbar.toolTipWithShortcut", defaultValue: "\(label) (\(shortcut))")
    }
}

// MARK: Search suggestions

extension LibrarySplitViewController: NSSearchFieldDelegate {
    func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        guard control === searchField, isShowingScanResults == false else { return false }
        switch commandSelector {
        case #selector(NSResponder.moveDown(_:)):
            if searchSuggestions.isShown {
                searchSuggestions.moveHighlight(by: 1)
            } else {
                updateSearchSuggestions(highlightsFirst: false)
                searchSuggestions.moveHighlight(by: 1)
            }
            return true
        case #selector(NSResponder.moveUp(_:)):
            searchSuggestions.moveHighlight(by: -1)
            return searchSuggestions.isShown
        case #selector(NSResponder.insertNewline(_:)):
            // Nothing highlighted, as right after opening the field: Return keeps the words as a filename search.
            let typed = LibrarySearchSuggestion(action: .filename, remainingText: temporaryFilenameSearch)
            guard let suggestion = searchSuggestions.highlighted
                ?? (temporaryFilenameSearch.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : typed)
            else {
                // After tags added with Tab, Return on the empty field ends the search and goes to its videos.
                guard searchStartRule != nil else { return false }
                searchSuggestions.hide()
                endSearch()
                focusVideoGrid()
                return true
            }
            chooseSearchSuggestion(suggestion)
            return true
        case #selector(NSResponder.insertTab(_:)):
            // While the list is open, Tab stays in the search: it adds a highlighted tag to the conditions shown,
            // also those of a search ended earlier, and keeps the search going; on other rows it does nothing.
            guard searchSuggestions.isShown else { return false }
            if let suggestion = searchSuggestions.highlighted {
                switch suggestion.action {
                case .tag, .tags: chooseSearchSuggestion(suggestion, keepsSearching: true)
                case .filename, .goTo, .clearRecentSearches: break
                }
            }
            return true
        case #selector(NSResponder.insertNewlineIgnoringFieldEditor(_:)):
            // Option-Return takes a highlighted tag as one the videos must not have.
            guard let suggestion = searchSuggestions.highlighted else { return true }
            chooseSearchSuggestion(suggestion, excludingTag: true)
            return true
        case #selector(NSResponder.cancelOperation(_:)):
            // Escape clears the words first, then gives the keyboard back to the videos, which keep their selection.
            if temporaryFilenameSearch.isEmpty == false {
                // The cleared query starts first, so the selection comes back once all videos show again.
                setTemporaryFilenameSearch("", refreshesSuggestions: false)
                searchSuggestions.hide()
            } else {
                searchSuggestions.hide()
                focusVideoGrid()
            }
            return true
        default:
            return false
        }
    }

    private var isVideoGridFocused: Bool {
        (view.window?.firstResponder as? NSView)?.isDescendant(of: videoGridViewController.view) == true
    }

    private var isEditingSearch: Bool {
        guard let editor = view.window?.firstResponder as? NSText else { return false }
        return editor.delegate === searchField
    }

    /// Typing highlights the first suggestion. Only opening the field highlights nothing, so nothing is
    /// previewed or chosen until someone types or moves through the list.
    private func updateSearchSuggestions(highlightsFirst: Bool = true) {
        let field = searchField
        guard isShowingScanResults == false, isLibraryAvailable, isEditingSearch else {
            searchSuggestions.hide()
            return
        }
        observeSearchFocus()
        let allowsTag = { [unowned self] (tagID: String, isExcluded: Bool) in
            searchTagFitsCurrentPlace(tagID, isExcluded: isExcluded)
        }
        let suggestions = temporaryFilenameSearch.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? LibrarySearchSuggestions(
                recentSearches: recentSearches.searches,
                tags: tags,
                destinations: searchDestinations,
                allowsTag: allowsTag
            )
            : LibrarySearchSuggestions(
                text: temporaryFilenameSearch,
                tags: tags,
                destinations: searchDestinations,
                allowsTag: allowsTag
            )
        guard suggestions.isEmpty == false else {
            searchSuggestions.hide()
            return
        }
        if selectionBeforeSearch == nil {
            selectionBeforeSearch = videoGridViewController.selectedVideos().map(\.id)
        }
        restoresSelectionAtGeneration = nil
        // With nothing typed, nothing is highlighted either, so the grid doesn't jump to a recent search.
        let hasWords = temporaryFilenameSearch.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
        searchSuggestions.show(searchSuggestionGroups(suggestions), below: field, highlightsFirst: highlightsFirst && hasWords)
        countSearchSuggestions(suggestions.all)
    }

    /// The list closes when the search field loses the keyboard, by a click or Tab.
    private func observeSearchFocus() {
        guard searchFocusObservation == nil, let window = view.window else { return }
        searchFocusObservation = window.observe(\.firstResponder) { [weak self] window, _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.updateSearchToolbarItem()
                if self.isEditingSearch {
                    // A click into the field opens the list too, with recent searches when it is empty.
                    if self.searchSuggestions.isShown == false { self.updateSearchSuggestions(highlightsFirst: false) }
                    return
                }
                if self.searchSuggestions.isShown { self.searchLostFocus(to: window.firstResponder) }
                // Focus passes through the field itself on its way to the field editor.
                if window.firstResponder !== self.searchField { self.endSearch() }
            }
        }
        // A sheet, an alert or another window takes the keyboard: the grid goes back to what is chosen.
        searchResignKeyObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.didResignKeyNotification, object: window, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.searchSuggestions.hide() }
        }
    }

    @objc private func openSearchFromToolbar(_ sender: Any?) {
        focusFilenameSearch()
    }

    /// A button until a search is used. The field stays while it has the keyboard or holds words, so a
    /// grid narrowed by typed words always shows them.
    private func updateSearchToolbarItem() {
        if isEditingSearch || view.window?.firstResponder === searchField || searchField.stringValue.isEmpty == false {
            showsSearchField(true)
            return
        }
        // Focus can pass through the field itself on its way to the field editor: close it only once
        // focus has settled elsewhere, and not while it is being opened.
        DispatchQueue.main.async { [weak self] in
            guard let self, self.isOpeningSearchField == false, self.isEditingSearch == false,
                  self.view.window?.firstResponder !== self.searchField,
                  self.searchField.stringValue.isEmpty else { return }
            self.showsSearchField(false)
        }
    }

    private func showsSearchField(_ showsField: Bool) {
        guard let item = searchToolbarItem else { return }
        let view: NSView = showsField ? searchField : searchButton
        if item.view !== view { item.view = view }
    }

    /// A click in the grid takes what it previews, so the click lands on the videos it was aimed at and
    /// makes its own selection. Tab or a click elsewhere leaves the search as typed.
    private func searchLostFocus(to responder: NSResponder?) {
        let isInGrid = (responder as? NSView)?.isDescendant(of: videoGridViewController.view) == true
        guard isInGrid else {
            searchSuggestions.hide()
            return
        }
        selectionBeforeSearch = nil
        // Going to another place would start a new selection and drop the click's.
        if let suggestion = searchSuggestions.highlighted {
            switch suggestion.action {
            case .tag, .tags: chooseSearchSuggestion(suggestion, focusesGrid: false)
            case .filename where choosingChangesGrid(suggestion):
                chooseSearchSuggestion(suggestion, focusesGrid: false)
            case .filename, .goTo, .clearRecentSearches: break
            }
        }
        searchSuggestions.hide()
    }

    /// A new search replaces what the last one added, rather than narrowing it further, once it is chosen.
    /// Continuing (Tab) adds to the conditions as they are, and the last search's tags become this one's,
    /// so the next new search replaces them all.
    private func beginSearchIfNeeded(continuing: Bool = false) {
        guard searchStartRule == nil else { return }
        let start = lastSearchConditions.ruleForNewSearch(from: currentRule)
        if continuing == false, start != currentRule {
            currentRule = start
            refreshRuleBar()
        }
        searchStartRule = start
    }

    private func forgetSearch() {
        searchStartRule = nil
        lastSearchConditions = LastSearchConditions()
    }

    private func endSearch() {
        guard let start = searchStartRule else { return }
        searchStartRule = nil
        lastSearchConditions.searchEnded(startedFrom: start, endedWith: currentRule)
    }

    /// The conditions a suggestion adds to: those of the search under way, or before its first choice,
    /// those it will start from.
    private var searchBaseRule: LibraryQueryRule {
        searchStartRule == nil ? lastSearchConditions.ruleForNewSearch(from: currentRule) : currentRule
    }

    /// Whether a filename choice shows other videos than the words already in the field do.
    private func choosingChangesGrid(_ suggestion: LibrarySearchSuggestion) -> Bool {
        suggestion.remainingText != temporaryFilenameSearch || searchBaseRule != currentRule
    }

    private func endSearchSelectionKeeping() {
        guard selectionBeforeSearch != nil else { return }
        restoresSelectionAtGeneration = filterQueryGenerations.latest
        restoreSelectionBeforeSearchIfShown()
    }

    /// While the list is open, each preview selects the earlier selection's videos it shows; once the list
    /// closes, the first result of the chosen query gets the earlier selection back and ends the keeping.
    private func restoreSelectionBeforeSearchIfShown() {
        guard let selectionBeforeSearch else { return }
        if searchSuggestions.isShown {
            videoGridViewController.setSelectedVideoIDs(selectionBeforeSearch)
        } else if let generation = restoresSelectionAtGeneration, shownQueryGeneration >= generation {
            videoGridViewController.setSelectedVideoIDs(selectionBeforeSearch)
            self.selectionBeforeSearch = nil
            restoresSelectionAtGeneration = nil
            // None of them is in the result: the grid that has the keyboard starts again at its first video.
            if videoGridViewController.selectedVideos().isEmpty, isVideoGridFocused {
                videoGridViewController.focusGrid()
            }
        }
    }

    private func countSearchSuggestions(_ suggestions: [LibrarySearchSuggestion]) {
        searchCountTask?.cancel()
        let queries = suggestions.map(searchRequest(for:))
        searchCountTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 120_000_000)
            guard Task.isCancelled == false, let self else { return }
            let counts = await countVideos(queries)
            guard Task.isCancelled == false else { return }
            searchSuggestions.setCounts(counts)
        }
    }

    private func previewSearchSuggestion(_ suggestion: LibrarySearchSuggestion?) {
        // The filename suggestion is what the grid already shows for the words in the field. A place
        // keeps to its count: the grid stays where it is, so a click on a video lands where it was aimed.
        let preview: LibrarySearchSuggestion? = switch suggestion?.action {
        case .tag?, .tags?: suggestion
        case .filename?: suggestion.flatMap { choosingChangesGrid($0) ? $0 : nil }
        case .goTo?, .clearRecentSearches?, nil: nil
        }
        guard preview != searchPreview else { return }
        searchPreview = preview
        applyCurrentQuery(debounce: true)
    }

    /// `focusesGrid` false when a click is already giving the grid the keyboard.
    private func chooseSearchSuggestion(
        _ suggestion: LibrarySearchSuggestion,
        excludingTag: Bool = false,
        focusesGrid: Bool = true,
        keepsSearching: Bool = false
    ) {
        if excludingTag {
            let tagIDs: [String] = switch suggestion.action {
            case let .tag(id, _): [id]
            case let .tags(included, _): included
            case .filename, .goTo, .clearRecentSearches: []
            }
            // Excluding the tag being browsed would leave nothing to show.
            guard tagIDs.allSatisfy({ searchTagFitsCurrentPlace($0, isExcluded: true) }) else {
                NSSound.beep()
                return
            }
        }
        searchPreview = nil
        switch suggestion.action {
        case .tag, .tags, .filename: beginSearchIfNeeded(continuing: keepsSearching)
        case .goTo, .clearRecentSearches: break
        }
        switch suggestion.action {
        case .clearRecentSearches:
            recentSearches.clear()
            updateSearchSuggestions()
            return
        case .filename:
            let words = suggestion.remainingText.trimmingCharacters(in: .whitespacesAndNewlines)
            if words.isEmpty == false { recentSearches.add(.filename(words)) }
            setTemporaryFilenameSearch(suggestion.remainingText, refreshesSuggestions: false)
            searchSuggestions.hide()
            endSearch()
            if focusesGrid { focusVideoGrid() }
            return
        case let .tags(included, excluded):
            let chosen: (included: [String], excluded: [String]) = excludingTag
                ? ([], excluded + included)
                : (included, excluded)
            currentRule = Self.rule(currentRule, adding: chosen.included, excluding: chosen.excluded)
            recentSearches.add(.tags(included: chosen.included, excluded: chosen.excluded))
        case let .tag(tagID, isExcluded):
            let excludes = isExcluded || excludingTag
            currentRule = currentRule.addingSearchTag(tagID, isExcluded: excludes)
            recentSearches.add(excludes ? .tags(included: [], excluded: [tagID]) : .tags(included: [tagID], excluded: []))
        case let .goTo(destination):
            // A smart collection opens without search words, also when it is the one already open.
            let isSmartCollection = if case .smartCollection = destination.target { true } else { false }
            setTemporaryFilenameSearch(
                isSmartCollection ? "" : suggestion.remainingText,
                applyQuery: false,
                refreshesSuggestions: false
            )
            // The grid shows the place previewed: if it is already open, or leaving is cancelled, show the current one again.
            applyCurrentQuery()
            searchSuggestions.hide()
            switch destination.target {
            case let .filter(filter):
                requestNavigation(to: .filter(filter))
            case let .smartCollection(id):
                if let collection = collections.first(where: { $0.id == id }) {
                    requestNavigation(to: .collection(collection))
                }
            }
            if focusesGrid { focusVideoGrid() }
            return
        }
        currentRule = currentRule.normalized()
        setTemporaryFilenameSearch(suggestion.remainingText, refreshesSuggestions: false)
        if suggestion.remainingText.isEmpty, keepsSearching {
            searchSuggestions.hide()
        } else if suggestion.remainingText.isEmpty {
            searchSuggestions.hide()
            endSearch()
            if focusesGrid { focusVideoGrid() }
        } else {
            updateSearchSuggestions()
        }
    }

    private static func rule(_ rule: LibraryQueryRule, adding included: [String], excluding excluded: [String]) -> LibraryQueryRule {
        // Tags offered together mean videos with all of them, even beside a condition that matches any.
        let withIncluded = included.reduce(rule) { $0.addingSearchTag($1, isExcluded: false, joiningAny: false) }
        return excluded.reduce(withIncluded) { $0.addingSearchTag($1, isExcluded: true) }
    }

    /// What the grid would show if the suggestion were chosen.
    private func searchRequest(for suggestion: LibrarySearchSuggestion) -> LibraryQueryRequest {
        let baseFilter = selectedCollection == nil ? currentBaseFilter : .all
        let rule = searchBaseRule
        switch suggestion.action {
        case .filename:
            return LibraryQueryRequest(baseFilter: baseFilter, temporaryFilenameSearch: suggestion.remainingText, rule: rule)
        case .clearRecentSearches:
            return LibraryQueryRequest(baseFilter: baseFilter, temporaryFilenameSearch: temporaryFilenameSearch, rule: rule)
        case let .tags(included, excluded):
            return LibraryQueryRequest(
                baseFilter: baseFilter,
                temporaryFilenameSearch: suggestion.remainingText,
                rule: Self.rule(rule, adding: included, excluding: excluded)
            )
        case let .tag(tagID, isExcluded):
            return LibraryQueryRequest(
                baseFilter: baseFilter,
                temporaryFilenameSearch: suggestion.remainingText,
                rule: rule.addingSearchTag(tagID, isExcluded: isExcluded)
            )
        case let .goTo(destination):
            switch destination.target {
            case let .filter(filter):
                return LibraryQueryRequest(
                    baseFilter: filter,
                    temporaryFilenameSearch: suggestion.remainingText,
                    // Going somewhere isn't a new search: the conditions in the filter bar go along.
                    rule: selectedCollection == nil ? currentRule : LibraryQueryRule()
                )
            case let .smartCollection(id):
                let rule = collections.first { $0.id == id }?.rule ?? LibraryQueryRule()
                return LibraryQueryRequest(baseFilter: .all, temporaryFilenameSearch: "", rule: rule)
            }
        }
    }

    /// A tag choice that would leave nothing to show where the grid is: any tag in Untagged, or
    /// excluding the tag being browsed or a tag above it, whose videos include the browsed tag's.
    private func searchTagFitsCurrentPlace(_ tagID: String, isExcluded: Bool) -> Bool {
        guard selectedCollection == nil else { return true }
        let browsedTagIDs: [String]
        switch currentBaseFilter {
        case .untagged: return false
        case let .tag(id): browsedTagIDs = [id]
        case let .tags(ids): browsedTagIDs = ids
        case .all, .recent, .unavailable, .duplicates, .collection: return true
        }
        guard isExcluded else { return true }
        return browsedTagIDs.allSatisfy { browsed in
            var next: String? = browsed
            var steps = 0
            while let id = next, steps < 64 {
                if id == tagID { return false }
                next = tags.first { $0.id == id }?.parentID
                steps += 1
            }
            return true
        }
    }

    /// The library lists the sidebar shows, then the collections.
    private var searchDestinations: [LibrarySearchDestination] {
        let presets: [(LibraryFilter, String)] = [
            (.all, String(localized: .libraryAllVideos)),
            (.recent, String(localized: .libraryRecent)),
            (.untagged, String(localized: .libraryUntagged)),
            (.unavailable, String(localized: "library.unavailable", defaultValue: "Unavailable Videos")),
            (.duplicates, String(localized: "library.duplicates", defaultValue: "Duplicate Videos")),
        ]
        return presets.filter { isPresetVisible($0.0) }.map {
            LibrarySearchDestination(target: .filter($0.0), title: $0.1)
        } + collections.sorted { $0.sortOrder < $1.sortOrder }.map { collection in
            LibrarySearchDestination(
                target: collection.kind == .manual ? .filter(.collection(collection.id)) : .smartCollection(id: collection.id),
                title: collection.name
            )
        }
    }

    private func searchSuggestionGroups(_ suggestions: LibrarySearchSuggestions) -> [LibrarySearchSuggestionsController.Group] {
        let isFieldEmpty = temporaryFilenameSearch.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        return [
            .init(
                title: isFieldEmpty ? String(localized: "search.group.recent", defaultValue: "Recent Searches") : nil,
                items: suggestions.top.map(searchSuggestionItem)
            ),
            .init(title: String(localized: "search.group.tags", defaultValue: "Tags"), items: suggestions.tags.map(searchSuggestionItem)),
            .init(title: String(localized: "search.group.goTo", defaultValue: "Go To"), items: suggestions.destinations.map(searchSuggestionItem)),
        ]
    }

    private func searchSuggestionItem(_ suggestion: LibrarySearchSuggestion) -> LibrarySearchSuggestionsController.Item {
        let symbol = { (name: String) in NSImage(systemSymbolName: name, accessibilityDescription: nil) }
        switch suggestion.action {
        case .clearRecentSearches:
            return .init(
                suggestion: suggestion,
                title: String(localized: "search.clearRecent", defaultValue: "Clear Recent Searches"),
                image: symbol("xmark.circle"),
                tint: nil,
                showsCount: false
            )
        case .filename:
            return .init(
                suggestion: suggestion,
                title: String(localized: "filter.filenameContains", defaultValue: "Filename contains “\(suggestion.remainingText)”"),
                image: symbol("magnifyingglass"),
                tint: nil
            )
        case let .tags(included, excluded):
            let parts = included.map { searchTagTitle($0, isExcluded: false) } + excluded.map { searchTagTitle($0, isExcluded: true) }
            return .init(
                suggestion: suggestion,
                title: ListFormatter.localizedString(byJoining: parts),
                image: symbol("tag"),
                tint: nil
            )
        case let .tag(tagID, isExcluded):
            let color = tags.first { $0.id == tagID }?.color.flatMap(TagColor.init(rawValue:))
            return .init(
                suggestion: suggestion,
                title: searchTagTitle(tagID, isExcluded: isExcluded),
                image: symbol(isExcluded ? "tag.slash" : "tag"),
                tint: color?.color
            )
        case let .goTo(destination):
            let name: String = switch destination.target {
            case .filter(.all): "film"
            case .filter(.recent): "clock"
            case .filter(.untagged): "tag.slash"
            case .filter(.unavailable): "externaldrive.badge.xmark"
            case .filter(.duplicates): "square.on.square"
            case .filter: "rectangle.stack"
            case .smartCollection: "line.3.horizontal.decrease.circle"
            }
            return .init(suggestion: suggestion, title: destination.title, image: symbol(name), tint: nil)
        }
    }

    /// A tag as the sidebar nests it, such as "Travel › Beach".
    private func searchTagTitle(_ tagID: String, isExcluded: Bool) -> String {
        var names: [String] = []
        var next = tags.first { $0.id == tagID }
        while let tag = next, names.count < 32 {
            names.insert(tag.name, at: 0)
            next = tag.parentID.flatMap { parentID in tags.first { $0.id == parentID } }
        }
        let path = names.joined(separator: " › ")
        return isExcluded
            ? String(localized: "search.tag.exclude", defaultValue: "Not tagged “\(path)”")
            : String(localized: "search.tag.include", defaultValue: "Tagged “\(path)”")
    }
}

import AppKit

@MainActor
final class SidebarViewController: NSViewController, NSOutlineViewDataSource, NSOutlineViewDelegate, NSMenuDelegate, NSTextFieldDelegate {
    static let tagPasteboardType = NSPasteboard.PasteboardType("com.larryisthere.tagivy.tag-id")
    static let videoPasteboardType = NSPasteboard.PasteboardType("com.larryisthere.tagivy.video-ids")
    private static let tagSortModeDefaultsKey = "sidebar.tagSortMode"
    private static let expandedTagIDsDefaultsKey = "sidebar.expandedTagIDs"

    private static let collectionPasteboardType = NSPasteboard.PasteboardType(
        "com.larryisthere.tagivy.smart-collection-id"
    )

    private let outlineView = SidebarOutlineView()
    private let bottomAccessory = NSStackView()
    private var tags: [TagRecord] = []
    private var collections: [CollectionRecord] = []
    private var filterCounts = SidebarFilterCounts.zero
    private var scanResultCount: Int?
    private var scanResultsCloseEnabled = true
    private var groups: [SidebarGroupNode] = []
    private var onFilterChanged: (LibraryFilter) -> Void
    private var onCollectionSelected: (CollectionRecord) -> Void
    private var onRenameCollection: (CollectionRecord, String) -> Void
    private var onDeleteCollection: (CollectionRecord) -> Void
    private var onScanResultsSelected: () -> Void
    private var onCloseScanResults: () -> Void
    private let onCreateTag: (String, String?) -> Void
    private let onRenameTag: (TagRecord, String) -> Void
    private let onDeleteTags: ([TagRecord]) -> Void
    private let onMoveTags: ([TagRecord], String?, Int) -> Void
    private let onSetColor: ([TagRecord], String?) -> Void
    private let onMergeTags: ([TagRecord], TagRecord) -> Void
    private let onAssignVideos: (TagRecord, [String]) -> Void
    private var isRestoringSelection = false
    private var tagGroupExpansionPreference = true
    /// Parent tags the user left open, kept across launches. Nil until the user first opens or closes
    /// one: every parent tag starts open.
    private var expandedTagIDs: Set<String>?
    private var isRestoringExpansion = false
    /// Reloading the outline ends any inline editing; that is not the user finishing the name.
    private var isReloadingOutline = false
    /// A library update that arrived while a name was being typed, applied once the name is resolved.
    private var deferredOutlineRefresh: DeferredOutlineRefresh?
    private var pendingRootTagDraft: SidebarDraftTagNode?
    private var isResolvingRootTagDraft = false
    private var inlineRenameTarget: SidebarInlineRenameTarget?
    private var inlineRenameName: String?
    private var hasEditedInlineRenameName = false
    private var isResolvingInlineRename = false
    private var tagSortMode: TagSortMode
    private var showsPresetShortcutHints = false

    /// The preset rows' accessibility help names their shortcut; the hints shown while Command is held
    /// are read when they appear.
    func refreshShortcutHints() {
        guard isViewLoaded else { return }
        let presets = (0..<outlineView.numberOfRows).compactMap { outlineView.item(atRow: $0) as? SidebarFilterNode }
        presets.forEach { outlineView.reloadItem($0) }
    }
    var resolveVideosInScopes: @MainActor ([VideoScope]) async -> ResolvedVideos = { _ in .empty }
    var onExportToEditor: (VideoScope, NLEExportFormat) -> Void = { _, _ in }
    var onAddVideosToCollection: (CollectionRecord, [String]) -> Void = { _, _ in }
    var onImportDroppedItems: ([URL], ImportDestination?) -> Void = { _, _ in }
    /// Checking dropped files reads the disk, so a drag checks them once, not on every move.
    private var droppedImportURLsCache: (sequenceNumber: Int, urls: [URL])?
    /// Select All while the sidebar has focus selects the videos in the grid, as in Finder and Photos.
    var canSelectAllVideos: () -> Bool = { false }
    var onSelectAllVideos: () -> Void = {}
    private var dragPreparationGeneration = 0
    /// The videos a drag from the pressed row hands to other apps, loaded when the row is pressed.
    private var preparedDrag: (targets: SidebarTargets, videos: ResolvedVideos)?
    /// The file already written with a row, so other apps accept the drag from its start.
    private var leadingDragFileURL: URL?
    private var dragExportCaption: DragExportCaption?

    init(
        onFilterChanged: @escaping (LibraryFilter) -> Void,
        onCollectionSelected: @escaping (CollectionRecord) -> Void,
        onRenameCollection: @escaping (CollectionRecord, String) -> Void,
        onDeleteCollection: @escaping (CollectionRecord) -> Void,
        onScanResultsSelected: @escaping () -> Void,
        onCloseScanResults: @escaping () -> Void,
        onCreateTag: @escaping (String, String?) -> Void,
        onRenameTag: @escaping (TagRecord, String) -> Void,
        onDeleteTags: @escaping ([TagRecord]) -> Void,
        onMoveTags: @escaping ([TagRecord], String?, Int) -> Void,
        onSetColor: @escaping ([TagRecord], String?) -> Void,
        onMergeTags: @escaping ([TagRecord], TagRecord) -> Void,
        onAssignVideos: @escaping (TagRecord, [String]) -> Void
    ) {
        self.onFilterChanged = onFilterChanged
        self.onCollectionSelected = onCollectionSelected
        self.onRenameCollection = onRenameCollection
        self.onDeleteCollection = onDeleteCollection
        self.onScanResultsSelected = onScanResultsSelected
        self.onCloseScanResults = onCloseScanResults
        self.onCreateTag = onCreateTag
        self.onRenameTag = onRenameTag
        self.onDeleteTags = onDeleteTags
        self.onMoveTags = onMoveTags
        self.onSetColor = onSetColor
        self.onMergeTags = onMergeTags
        self.onAssignVideos = onAssignVideos
        tagSortMode = UserDefaults.standard.string(forKey: Self.tagSortModeDefaultsKey)
            .flatMap(TagSortMode.init(rawValue:)) ?? .custom
        expandedTagIDs = (UserDefaults.standard.array(forKey: Self.expandedTagIDsDefaultsKey) as? [String])
            .map(Set.init)
        super.init(nibName: nil, bundle: nil)
        rebuildNodes()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func loadView() {
        let container = NSView()
        let scrollView = NSScrollView()
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.hasVerticalScroller = true
        scrollView.drawsBackground = false
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("SidebarColumn"))
        outlineView.addTableColumn(column)
        outlineView.outlineTableColumn = column
        outlineView.headerView = nil
        outlineView.style = .sourceList
        outlineView.rowHeight = 28
        outlineView.intercellSpacing = .zero
        outlineView.indentationPerLevel = 16
        outlineView.floatsGroupRows = false
        outlineView.backgroundColor = .clear
        outlineView.dataSource = self
        outlineView.delegate = self
        outlineView.target = self
        outlineView.doubleAction = #selector(beginInlineRenameFromDoubleClick(_:))
        outlineView.allowsMultipleSelection = true
        outlineView.registerForDraggedTypes([Self.tagPasteboardType, Self.videoPasteboardType, .fileURL])
        outlineView.setDraggingSourceOperationMask(.move, forLocal: true)
        // Other apps receive copies; dragging out never moves or deletes the original videos.
        outlineView.setDraggingSourceOperationMask(.copy, forLocal: false)
        outlineView.onMouseDown = { [weak self] event in
            self?.prepareDragFileURLs(for: event)
        }
        outlineView.onDeleteKey = { [weak self] in
            self?.deleteSelectedItems() ?? false
        }
        outlineView.onRenameKey = { [weak self] in
            self?.renameSelectedItem() ?? false
        }
        outlineView.canSelectAll = { [weak self] in
            self?.canSelectAllVideos() ?? false
        }
        outlineView.onSelectAll = { [weak self] in
            self?.onSelectAllVideos()
        }
        let menu = NSMenu()
        menu.delegate = self
        outlineView.menu = menu
        scrollView.documentView = outlineView

        bottomAccessory.orientation = .vertical
        bottomAccessory.alignment = .width
        bottomAccessory.spacing = 0
        bottomAccessory.translatesAutoresizingMaskIntoConstraints = false
        bottomAccessory.setHuggingPriority(.required, for: .vertical)

        container.addSubview(scrollView)
        container.addSubview(bottomAccessory)
        NSLayoutConstraint.activate([
            scrollView.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            scrollView.topAnchor.constraint(equalTo: container.topAnchor),
            scrollView.bottomAnchor.constraint(equalTo: bottomAccessory.topAnchor),
            bottomAccessory.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            bottomAccessory.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            bottomAccessory.bottomAnchor.constraint(equalTo: container.bottomAnchor),
        ])
        view = container
    }

    /// Pins a view below the tag list, in the window's bottom-left corner. Hidden views take no space.
    func setBottomAccessory(_ accessory: NSView) {
        loadViewIfNeeded()
        bottomAccessory.setViews([accessory], in: .top)
    }

    override func viewDidAppear() {
        super.viewDidAppear()
        restoreExpansionState()
        if outlineView.selectedRow < 0, outlineView.numberOfRows > 1 {
            outlineView.selectRowIndexes(IndexSet(integer: 1), byExtendingSelection: false)
        }
    }

    func setTags(_ tags: [TagRecord]) {
        let selection = selectedItemKeys()
        let revealedParentIDs = SidebarTagExpansion.parentsToReveal(previous: self.tags, current: tags)
        expandedTagIDs?.formUnion(revealedParentIDs)
        self.tags = tags
        if case let .tag(tagID) = inlineRenameTarget,
           tags.contains(where: { $0.id == tagID }) == false {
            clearInlineRenameState()
        }
        refreshOutline(restoringSelection: selection)
    }

    func setCollections(_ collections: [CollectionRecord]) {
        let selection = selectedItemKeys()
        self.collections = collections
        if case let .collection(collectionID) = inlineRenameTarget,
           collections.contains(where: { $0.id == collectionID }) == false {
            clearInlineRenameState()
        }
        refreshOutline(restoringSelection: selection)
    }

    func setFilterCounts(_ counts: SidebarFilterCounts) {
        guard counts != filterCounts else { return }
        let selection = selectedItemKeys()
        filterCounts = counts
        refreshOutline(restoringSelection: selection, quietly: true)
    }

    func setScanResultCount(_ count: Int?) {
        guard scanResultCount != count else { return }
        let selection = selectedItemKeys()
        scanResultCount = count
        refreshOutline(restoringSelection: selection, rollsCounts: false)
    }

    /// Library updates (counts changing as an import is processed, tags or collections changing
    /// elsewhere) rebuild the sidebar. Reloading the outline ends the field editor, so while a tag
    /// or collection name is being typed the rebuild waits until that name is resolved; otherwise
    /// each processed clip would pull focus back and reselect the text being typed.
    private func refreshOutline(
        restoringSelection selection: Set<SidebarSelectionKey>,
        quietly: Bool = false,
        rollsCounts: Bool = true
    ) {
        loadViewIfNeeded()
        let update = DeferredOutlineRefresh(selection: selection, quietly: quietly, rollsCounts: rollsCounts)
        guard isEditingInlineName == false else {
            deferredOutlineRefresh = deferredOutlineRefresh?.merged(with: update) ?? update
            return
        }
        deferredOutlineRefresh = nil
        applyOutlineRefresh(update)
    }

    private func applyOutlineRefresh(_ update: DeferredOutlineRefresh) {
        let previousCounts = update.rollsCounts ? visibleTrailingTexts() : nil
        rebuildNodes()
        let wasRestoringSelection = isRestoringSelection
        isRestoringSelection = wasRestoringSelection || update.quietly
        defer { isRestoringSelection = wasRestoringSelection }
        let scrollOrigin = outlineView.enclosingScrollView?.contentView.bounds.origin
        reloadOutline()
        restoreSelection(update.selection)
        restoreScrollOrigin(scrollOrigin)
        if let previousCounts { showTrailingTexts(rollingFrom: previousCounts) }
    }

    private var isEditingInlineName: Bool {
        pendingRootTagDraft != nil || inlineRenameTarget != nil
    }

    private func refreshOutlineIfDeferred() {
        guard let update = deferredOutlineRefresh, isEditingInlineName == false else { return }
        deferredOutlineRefresh = nil
        applyOutlineRefresh(update)
    }

    func selectScanResults() {
        loadViewIfNeeded()
        guard let row = (0..<outlineView.numberOfRows).first(where: { row in
            outlineView.item(atRow: row) is ScanResultsNode
        }) else { return }
        isRestoringSelection = true
        outlineView.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        isRestoringSelection = false
    }

    func setScanResultsCloseEnabled(_ enabled: Bool) {
        guard scanResultsCloseEnabled != enabled else { return }
        scanResultsCloseEnabled = enabled
        guard isViewLoaded,
              let group = groups.first(where: { $0.kind == .scanResults }) else { return }
        outlineView.reloadItem(group)
    }

    func setPresetShortcutHintsVisible(_ visible: Bool) {
        guard showsPresetShortcutHints != visible else { return }
        showsPresetShortcutHints = visible
        guard isViewLoaded else { return }
        for row in 0..<outlineView.numberOfRows {
            guard let filter = outlineView.item(atRow: row) as? SidebarFilterNode,
                  let rowView = outlineView.rowView(atRow: row, makeIfNecessary: false)
                    as? SidebarCountRowView else { continue }
            let trailingText = trailingText(for: filter)
            rowView.configure(text: trailingText)
            let cell = outlineView.view(atColumn: 0, row: row, makeIfNecessary: false)
                as? SidebarItemCellView
            cell?.configureTrailingLayout(text: trailingText, showsActionButton: false)
        }
    }

    /// View → Focus Sidebar.
    func focusOutline() {
        view.window?.makeFirstResponder(outlineView)
    }

    func selectFilter(_ filter: LibraryFilter) {
        loadViewIfNeeded()
        if case let .collection(collectionID) = filter {
            selectCollection(id: collectionID)
            return
        }
        guard let row = (0..<outlineView.numberOfRows).first(where: { row in
            (outlineView.item(atRow: row) as? SidebarFilterNode)?.filter == filter
        }) else { return }
        isRestoringSelection = true
        outlineView.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        isRestoringSelection = false
    }

    func selectCollection(id: String) {
        loadViewIfNeeded()
        guard let row = (0..<outlineView.numberOfRows).first(where: { row in
            (outlineView.item(atRow: row) as? CollectionNode)?.collection.id == id
        }) else { return }
        isRestoringSelection = true
        outlineView.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        isRestoringSelection = false
    }

    func setNavigationHandlers(
        filter: @escaping (LibraryFilter) -> Void,
        collection: @escaping (CollectionRecord) -> Void,
        renameCollection: @escaping (CollectionRecord, String) -> Void,
        deleteCollection: @escaping (CollectionRecord) -> Void,
        scanResults: @escaping () -> Void,
        closeScanResults: @escaping () -> Void
    ) {
        onFilterChanged = filter
        onCollectionSelected = collection
        onRenameCollection = renameCollection
        onDeleteCollection = deleteCollection
        onScanResultsSelected = scanResults
        onCloseScanResults = closeScanResults
    }

    func outlineView(_ outlineView: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int {
        if item == nil { return groups.count }
        if let group = item as? SidebarGroupNode {
            if group.kind == .tags, tagGroupExpansionPreference == false { return 0 }
            return group.children.count
        }
        if let tag = item as? TagNode { return tag.children.count }
        return 0
    }

    func outlineView(_ outlineView: NSOutlineView, child index: Int, ofItem item: Any?) -> Any {
        if let group = item as? SidebarGroupNode { return group.children[index] }
        if let tag = item as? TagNode { return tag.children[index] }
        return groups[index]
    }

    func outlineView(_ outlineView: NSOutlineView, isItemExpandable item: Any) -> Bool {
        item is SidebarGroupNode || (item as? TagNode)?.children.isEmpty == false
    }

    func outlineView(_ outlineView: NSOutlineView, isGroupItem item: Any) -> Bool { item is SidebarGroupNode }

    func outlineView(_ outlineView: NSOutlineView, shouldShowOutlineCellForItem item: Any) -> Bool {
        guard let group = item as? SidebarGroupNode else { return true }
        return group.kind != .tags
    }

    func outlineView(_ outlineView: NSOutlineView, shouldSelectItem item: Any) -> Bool {
        item is SidebarFilterNode
            || item is CollectionNode
            || item is TagNode
            || item is ScanResultsNode
    }

    func outlineView(
        _ outlineView: NSOutlineView,
        selectionIndexesForProposedSelection proposedSelectionIndexes: IndexSet
    ) -> IndexSet {
        SidebarSelectionRule.allowedRows(
            proposed: proposedSelectionIndexes,
            current: outlineView.selectedRowIndexes,
            actedOnRow: self.outlineView.mouseDownRow
        ) { [outlineView] row in
            switch outlineView.item(atRow: row) {
            case is TagNode: .tag
            case is SidebarFilterNode, is CollectionNode, is ScanResultsNode: .other
            default: nil
            }
        }
    }

    func outlineView(
        _ outlineView: NSOutlineView,
        shouldEdit tableColumn: NSTableColumn?,
        item: Any
    ) -> Bool {
        if item is SidebarDraftTagNode { return true }
        if let collection = item as? CollectionNode {
            return inlineRenameTarget == .collection(collection.collection.id)
        }
        if let tag = item as? TagNode { return inlineRenameTarget == .tag(tag.tag.id) }
        return false
    }

    func outlineView(_ outlineView: NSOutlineView, rowViewForItem item: Any) -> NSTableRowView? {
        let rowView = SidebarCountRowView()
        rowView.configure(text: trailingText(for: item))
        return rowView
    }

    func outlineViewSelectionDidChange(_ notification: Notification) {
        guard isRestoringSelection == false else { return }
        let selectedItems = outlineView.selectedRowIndexes.map { outlineView.item(atRow: $0) }
        if selectedItems.contains(where: { $0 is ScanResultsNode }) {
            onScanResultsSelected()
            return
        }
        if let collection = selectedItems.compactMap({ $0 as? CollectionNode }).first {
            onCollectionSelected(collection.collection)
            return
        }
        let selectedTags = selectedItems.compactMap { ($0 as? TagNode)?.tag }
        if selectedTags.count == 1, let tag = selectedTags.first {
            onFilterChanged(.tag(tag.id))
            return
        }
        if selectedTags.count > 1 {
            onFilterChanged(.tags(selectedTags.map(\.id)))
            return
        }
        if let filter = selectedItems.compactMap({ $0 as? SidebarFilterNode }).first {
            onFilterChanged(filter.filter)
        }
    }

    func outlineView(_ outlineView: NSOutlineView, viewFor tableColumn: NSTableColumn?, item: Any) -> NSView? {
        if let group = item as? SidebarGroupNode {
            if group.kind == .scanResults {
                let identifier = NSUserInterfaceItemIdentifier("SidebarScanGroupCell")
                let cell = outlineView.makeView(withIdentifier: identifier, owner: self)
                    as? SidebarScanGroupCellView
                    ?? makeScanGroupCell(identifier: identifier)
                cell.closeButton.target = self
                cell.closeButton.action = #selector(closeScanResults(_:))
                cell.closeButton.isEnabled = scanResultsCloseEnabled
                return cell
            }
            if group.kind == .tags {
                let identifier = NSUserInterfaceItemIdentifier("SidebarTagGroupCell")
                let cell = outlineView.makeView(withIdentifier: identifier, owner: self) as? SidebarTagGroupCellView
                    ?? makeTagGroupCell(identifier: identifier)
                cell.configure(expanded: tagGroupExpansionPreference)
                cell.toggleButton.target = self
                cell.toggleButton.action = #selector(toggleTagGroup(_:))
                cell.sortButton.target = self
                cell.sortButton.action = #selector(showTagSortMenu(_:))
                cell.sortButton.toolTip = String(localized: .tagSortTooltip(tagSortMode.title))
                cell.sortButton.setAccessibilityLabel(
                    String(localized: .tagSortVoiceover(tagSortMode.title))
                )
                cell.sortButton.contentTintColor = tagSortMode == .custom
                    ? .secondaryLabelColor
                    : .controlAccentColor
                cell.addButton.target = self
                cell.addButton.action = #selector(beginCreatingRootTagFromButton(_:))
                return cell
            }
            let identifier = NSUserInterfaceItemIdentifier("SidebarGroupCell")
            let cell = outlineView.makeView(withIdentifier: identifier, owner: self) as? NSTableCellView
                ?? makeGroupCell(identifier: identifier)
            cell.textField?.stringValue = group.title
            cell.textField?.font = .systemFont(ofSize: 11, weight: .semibold)
            cell.textField?.textColor = .secondaryLabelColor
            return cell
        }

        let identifier = NSUserInterfaceItemIdentifier("SidebarItemCell")
        let cell = outlineView.makeView(withIdentifier: identifier, owner: self) as? SidebarItemCellView
            ?? makeItemCell(identifier: identifier)
        cell.textField?.font = .systemFont(ofSize: 13)
        cell.textField?.textColor = .labelColor
        cell.textField?.identifier = nil
        cell.textField?.placeholderString = nil
        cell.textField?.isEditable = false
        cell.textField?.isSelectable = false
        cell.textField?.isBordered = false
        cell.textField?.drawsBackground = false
        cell.textField?.backgroundColor = .clear
        cell.textField?.focusRingType = .none
        cell.textField?.target = nil
        cell.textField?.action = nil
        cell.textField?.delegate = nil
        cell.imageView?.isHidden = false
        cell.imageView?.imageAlignment = .alignCenter
        cell.imageView?.contentTintColor = .secondaryLabelColor
        cell.collectionActionButton.isHidden = true
        cell.collectionActionButton.identifier = nil
        cell.collectionActionButton.target = nil
        cell.collectionActionButton.action = nil
        cell.setAccessibilityHelp(nil)
        let showsActionButton: Bool
        if let collection = item as? CollectionNode {
            showsActionButton = inlineRenameTarget != .collection(collection.collection.id)
        } else {
            showsActionButton = false
        }
        cell.configureTrailingLayout(
            text: trailingText(for: item),
            showsActionButton: showsActionButton
        )

        if let scanResults = item as? ScanResultsNode {
            let title = String(
                localized: "scan.sidebar.pending",
                defaultValue: "Videos to Import"
            )
            cell.textField?.stringValue = title
            cell.imageView?.image = sidebarSymbol(
                named: "folder.badge.plus",
                description: title
            )
            cell.configureTrailingLayout(
                text: String(scanResults.videoCount),
                showsActionButton: false
            )
        } else if let filter = item as? SidebarFilterNode {
            cell.textField?.stringValue = filter.title
            cell.imageView?.image = sidebarSymbol(named: filter.systemImageName, description: filter.title)
            if let shortcutHint = filter.shortcutHint {
                cell.setAccessibilityHelp(String(
                    localized: "sidebar.presetShortcutHelp",
                    defaultValue: "Keyboard shortcut: \(shortcutHint)"
                ))
            }
        } else if let collection = item as? CollectionNode {
            let name = collection.collection.name
            if inlineRenameTarget == .collection(collection.collection.id) {
                cell.textField?.identifier = SidebarInlineTextField.renameIdentifier
                cell.textField?.stringValue = inlineRenameName ?? name
                configureInlineRenameField(cell.textField, action: #selector(commitInlineRename(_:)))
            } else {
                cell.textField?.stringValue = name
            }
            cell.imageView?.image = sidebarSymbol(
                named: collection.collection.kind == .manual ? "rectangle.stack" : "line.3.horizontal.decrease.circle",
                description: name
            )
            if inlineRenameTarget != .collection(collection.collection.id) {
                cell.collectionActionButton.isHidden = false
                cell.collectionActionButton.identifier = NSUserInterfaceItemIdentifier(
                    collection.collection.id
                )
                cell.collectionActionButton.target = self
                cell.collectionActionButton.action = #selector(showCollectionActions(_:))
            }
        } else if let tag = item as? TagNode {
            let name = tag.tag.name
            if inlineRenameTarget == .tag(tag.tag.id) {
                cell.textField?.identifier = SidebarInlineTextField.renameIdentifier
                cell.textField?.stringValue = inlineRenameName ?? name
                configureInlineRenameField(cell.textField, action: #selector(commitInlineRename(_:)))
            } else {
                cell.textField?.stringValue = name
            }
            cell.imageView?.image = tagDotSymbol(description: name)
            cell.imageView?.imageAlignment = .alignRight
            cell.imageView?.contentTintColor = TagColor(storedValue: tag.tag.color)?.color ?? .secondaryLabelColor
        } else if let draft = item as? SidebarDraftTagNode {
            cell.textField?.identifier = SidebarInlineTextField.draftIdentifier
            cell.textField?.stringValue = draft.name
            cell.textField?.placeholderString = String(localized: .tagCreateTitle)
            cell.textField?.isEditable = true
            cell.textField?.isSelectable = true
            cell.textField?.isBordered = true
            cell.textField?.drawsBackground = true
            cell.textField?.backgroundColor = .controlBackgroundColor
            cell.textField?.focusRingType = .default
            cell.textField?.target = self
            cell.textField?.action = #selector(commitRootTagDraft(_:))
            cell.textField?.delegate = self
            cell.imageView?.image = tagDotSymbol(description: String(localized: .tagCreateTitle))
            cell.imageView?.imageAlignment = .alignRight
            cell.imageView?.contentTintColor = .controlAccentColor
        } else if let placeholder = item as? SidebarPlaceholderNode {
            cell.textField?.stringValue = placeholder.title
            cell.textField?.textColor = .tertiaryLabelColor
            cell.imageView?.isHidden = true
        }
        return cell
    }

    private func trailingText(for item: Any) -> String? {
        if let scanResults = item as? ScanResultsNode {
            return String(scanResults.videoCount)
        }
        if let filter = item as? SidebarFilterNode {
            if showsPresetShortcutHints, let shortcutHint = filter.shortcutHint {
                return shortcutHint
            }
            return String(filter.videoCount)
        }
        if let collection = item as? CollectionNode {
            return collection.collection.videoCount.map(String.init)
        }
        if let tag = item as? TagNode {
            return String(tag.tag.videoCount)
        }
        return nil
    }

    func outlineView(_ outlineView: NSOutlineView, pasteboardWriterForItem item: Any) -> NSPasteboardWriting? {
        guard let target = targetItem(for: item) else { return nil }
        // Other apps decide whether to accept a drag from what it carries when it starts, so the first
        // dragged row carries one file. The remaining files are added once the drag has begun.
        var leadingURL: URL?
        if leadingDragFileURL == nil,
           let preparedDrag,
           preparedDrag.targets.items.contains(target),
           let firstURL = preparedDrag.videos.ready.first?.url {
            leadingDragFileURL = firstURL
            leadingURL = firstURL
        }
        let pasteboardItem = NSPasteboardItem()
        switch target {
        case let .collection(collection):
            pasteboardItem.setString(collection.id, forType: Self.collectionPasteboardType)
        case .tag:
            let draggedTags = targetItems(forClickedRow: outlineView.row(forItem: item)).tags
            pasteboardItem.setString(draggedTags.map(\.id).joined(separator: "\n"), forType: Self.tagPasteboardType)
        }
        if let leadingURL { pasteboardItem.setString(leadingURL.absoluteString, forType: .fileURL) }
        return pasteboardItem
    }

    func outlineView(
        _ outlineView: NSOutlineView,
        draggingSession session: NSDraggingSession,
        willBeginAt screenPoint: NSPoint,
        forItems draggedItems: [Any]
    ) {
        defer { leadingDragFileURL = nil }
        let draggedTargets = SidebarTargets(items: draggedItems.compactMap(targetItem(for:)), allTags: tags)
        guard let preparedDrag, preparedDrag.targets.actsOnSameVideos(as: draggedTargets) else { return }
        let videos = preparedDrag.videos
        if let leadingDragFileURL {
            let remainingURLs = videos.ready.map(\.url).filter { $0 != leadingDragFileURL }
            session.draggingPasteboard.writeObjects(remainingURLs as [NSURL])
        }
        if videos.ready.isEmpty == false || videos.skippedCount > 0 {
            dragExportCaption = DragExportCaption(
                exportCount: videos.ready.count,
                skippedCount: videos.skippedCount,
                session: session,
                view: outlineView
            )
        }
    }

    func outlineView(
        _ outlineView: NSOutlineView,
        draggingSession session: NSDraggingSession,
        endedAt screenPoint: NSPoint,
        operation: NSDragOperation
    ) {
        preparedDrag = nil
        dragExportCaption?.stop()
        dragExportCaption = nil
    }

    /// Starts loading the videos a drag from the pressed row would carry, so they are ready when the drag begins.
    private func prepareDragFileURLs(for event: NSEvent) {
        dragPreparationGeneration += 1
        preparedDrag = nil
        leadingDragFileURL = nil
        let row = outlineView.row(at: outlineView.convert(event.locationInWindow, from: nil))
        // Command and Shift add the pressed row to the selection before the drag starts.
        let extendsSelection = event.modifierFlags.intersection([.command, .shift]).isEmpty == false
        let targets = targetItems(forClickedRow: row, extendingSelection: extendsSelection)
        guard targets.isEmpty == false else { return }
        let generation = dragPreparationGeneration
        let resolve = resolveVideosInScopes
        Task { [weak self] in
            let videos = await resolve(targets.scopes)
            guard let self, generation == dragPreparationGeneration else { return }
            preparedDrag = (targets, videos)
        }
    }

    /// What a drag or context menu from `row` acts on: the whole selection when `row` is part of it,
    /// otherwise `row` alone.
    private func targetItems(forClickedRow row: Int, extendingSelection: Bool = false) -> SidebarTargets {
        guard row >= 0, let clicked = targetItem(for: outlineView.item(atRow: row)) else {
            return SidebarTargets(items: [], allTags: tags)
        }
        var selection = outlineView.selectedRowIndexes.compactMap { targetItem(for: outlineView.item(atRow: $0)) }
        if extendingSelection, selection.contains(clicked) == false { selection.append(clicked) }
        return SidebarTargets(clicked: clicked, selection: selection, allTags: tags)
    }

    private func targetItem(for item: Any?) -> SidebarTargetItem? {
        if let tag = item as? TagNode { return .tag(tag.tag) }
        if let collection = item as? CollectionNode { return .collection(collection.collection) }
        return nil
    }

    func outlineView(_ outlineView: NSOutlineView, validateDrop info: NSDraggingInfo, proposedItem item: Any?, proposedChildIndex index: Int) -> NSDragOperation {
        if info.draggingSource == nil {
            return index == NSOutlineViewDropOnItemIndex
                && importDestination(for: item) != nil
                && droppedImportURLs(from: info).isEmpty == false ? .copy : []
        }
        if info.draggingPasteboard.availableType(from: [Self.videoPasteboardType]) != nil,
           item is TagNode || (item as? CollectionNode)?.collection.kind == .manual,
           index == NSOutlineViewDropOnItemIndex {
            return .copy
        }
        if let rawTagIDs = info.draggingPasteboard.string(forType: Self.tagPasteboardType),
           item is TagNode || (item as? SidebarGroupNode)?.kind == .tags {
            let tagIDs = Set(rawTagIDs.split(separator: "\n").map(String.init))
            let parentID = (item as? TagNode)?.tag.id
            if canMoveTags(tagIDs, toParentID: parentID),
               canDropTagsInCurrentSortMode(tagIDs, toParentID: parentID) {
                return .move
            }
        }
        return []
    }

    func outlineView(_ outlineView: NSOutlineView, acceptDrop info: NSDraggingInfo, item: Any?, childIndex index: Int) -> Bool {
        if info.draggingSource == nil {
            let urls = droppedImportURLs(from: info)
            guard index == NSOutlineViewDropOnItemIndex,
                  let destination = importDestination(for: item),
                  urls.isEmpty == false else { return false }
            onImportDroppedItems(urls, destination)
            return true
        }
        if let target = item as? TagNode,
           index == NSOutlineViewDropOnItemIndex,
           let rawVideoIDs = info.draggingPasteboard.string(forType: Self.videoPasteboardType) {
            onAssignVideos(target.tag, rawVideoIDs.split(separator: "\n").map(String.init))
            return true
        }
        if let target = (item as? CollectionNode)?.collection,
           target.kind == .manual,
           index == NSOutlineViewDropOnItemIndex,
           let rawVideoIDs = info.draggingPasteboard.string(forType: Self.videoPasteboardType) {
            onAddVideosToCollection(target, rawVideoIDs.split(separator: "\n").map(String.init))
            return true
        }
        guard let rawTagIDs = info.draggingPasteboard.string(forType: Self.tagPasteboardType) else { return false }
        let tagIDs = Set(rawTagIDs.split(separator: "\n").map(String.init))
        let parentID = (item as? TagNode)?.tag.id
        guard canMoveTags(tagIDs, toParentID: parentID),
              canDropTagsInCurrentSortMode(tagIDs, toParentID: parentID) else { return false }
        let dragOrder = tagSortMode == .custom
            ? tagsInOutlineOrder()
            : tags.sorted { TagSortMode.custom.orders($0, before: $1) }
        let draggedTags = SidebarTargets.topLevelTags(from: dragOrder.filter { tagIDs.contains($0.id) }, allTags: tags)
        guard draggedTags.isEmpty == false else { return false }
        let sortOrder = tagSortMode == .custom
            ? max(0, index)
            : tags.filter { $0.parentID == parentID && tagIDs.contains($0.id) == false }.count
        onMoveTags(draggedTags, parentID, sortOrder)
        return true
    }

    /// Videos and folders from Finder can be dropped onto a tag or a manual collection, like onto a
    /// folder in Finder.
    private func importDestination(for item: Any?) -> ImportDestination? {
        if let tag = (item as? TagNode)?.tag { return .tag(tag) }
        if let collection = (item as? CollectionNode)?.collection, collection.kind == .manual {
            return .collection(collection)
        }
        return nil
    }

    private func droppedImportURLs(from info: NSDraggingInfo) -> [URL] {
        if let cached = droppedImportURLsCache, cached.sequenceNumber == info.draggingSequenceNumber {
            return cached.urls
        }
        let urls = info.draggingPasteboard.readObjects(
            forClasses: [NSURL.self],
            options: [.urlReadingFileURLsOnly: true]
        ) as? [URL] ?? []
        let accepted = VideoFileDiscovery.importPlan(for: urls).acceptedRoots.map(\.url)
        droppedImportURLsCache = (info.draggingSequenceNumber, accepted)
        return accepted
    }

    private func tagsInOutlineOrder() -> [TagRecord] {
        (0..<outlineView.numberOfRows).compactMap { row in
            (outlineView.item(atRow: row) as? TagNode)?.tag
        }
    }

    private func canMoveTags(_ tagIDs: Set<String>, toParentID parentID: String?) -> Bool {
        guard tagIDs.isEmpty == false else { return false }
        let tagsByID = Dictionary(uniqueKeysWithValues: tags.map { ($0.id, $0) })
        guard tagIDs.allSatisfy({ tagsByID[$0] != nil }) else { return false }
        var ancestorID = parentID
        while let currentID = ancestorID {
            if tagIDs.contains(currentID) { return false }
            ancestorID = tagsByID[currentID]?.parentID
        }
        return true
    }

    private func configureInlineRenameField(_ field: NSTextField?, action: Selector) {
        field?.isEditable = true
        field?.isSelectable = true
        field?.isBordered = true
        field?.drawsBackground = true
        field?.backgroundColor = .controlBackgroundColor
        field?.focusRingType = .default
        field?.target = self
        field?.action = action
        field?.delegate = self
    }

    private func canDropTagsInCurrentSortMode(_ tagIDs: Set<String>, toParentID parentID: String?) -> Bool {
        guard tagSortMode != .custom else { return true }
        let tagsByID = Dictionary(uniqueKeysWithValues: tags.map { ($0.id, $0) })
        return tagIDs.allSatisfy { tagsByID[$0]?.parentID != parentID }
    }

    @objc private func beginInlineRenameFromDoubleClick(_ sender: NSOutlineView) {
        guard sender.clickedRow >= 0 else { return }
        if let collection = (sender.item(atRow: sender.clickedRow) as? CollectionNode)?.collection {
            beginRenamingCollection(collection)
        } else if let tag = (sender.item(atRow: sender.clickedRow) as? TagNode)?.tag {
            beginRenamingTag(tag)
        }
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        if let collection = clickedCollection() {
            let renameItem = NSMenuItem(
                title: String(localized: "smartCollection.rename.action", defaultValue: "Rename"),
                action: #selector(renameCollection(_:)),
                keyEquivalent: ""
            )
            renameItem.target = self
            renameItem.representedObject = collection
            let deleteItem = NSMenuItem(
                title: String(localized: "smartCollection.delete.action", defaultValue: "Delete"),
                action: #selector(deleteCollection(_:)),
                keyEquivalent: ""
            )
            deleteItem.target = self
            deleteItem.representedObject = collection
            menu.addItem(renameItem)
            menu.addItem(.separator())
            menu.addItem(deleteItem)
            menu.addItem(.separator())
            menu.addItem(exportToEditorItem(
                .collection(collection),
                hasVideos: collection.videoCount != 0
            ))
            return
        }
        guard let tag = clickedTag() else {
            guard canCreateRootTagFromContextMenu else { return }
            let item = NSMenuItem(
                title: String(localized: .tagActionCreateMenu),
                action: #selector(createRootTag),
                keyEquivalent: ""
            )
            item.target = self
            menu.addItem(item)
            return
        }
        let targets = SidebarTagMenuTargets(clicked: tag, selection: selectedTagsInOutlineOrder())
        if targets.isMultiple {
            // Several tags: only the commands that make sense for all of them, as in Finder and Mail.
            let deletedCount = SidebarTargets.topLevelTags(from: targets.tags, allTags: tags).count
            let deleteItem = NSMenuItem(
                title: deletedCount > 1
                    ? String(localized: "tag.action.deleteMultiple", defaultValue: "Delete \(deletedCount) Tags")
                    : String(localized: .tagActionDeleteMenu),
                action: #selector(deleteTag),
                keyEquivalent: ""
            )
            deleteItem.target = self
            menu.addItem(deleteItem)
        } else {
            let createChildItem = NSMenuItem(
                title: String(localized: .tagActionCreateChild),
                action: #selector(createTag),
                keyEquivalent: ""
            )
            let renameItem = NSMenuItem(
                title: String(localized: .tagActionRenameMenu),
                action: #selector(renameTag(_:)),
                keyEquivalent: ""
            )
            renameItem.representedObject = TagActionContext(tags: [tag])
            let deleteItem = NSMenuItem(
                title: String(localized: .tagActionDeleteMenu),
                action: #selector(deleteTag),
                keyEquivalent: ""
            )
            for item in [createChildItem, renameItem, deleteItem] {
                item.target = self
                menu.addItem(item)
            }
        }
        menu.addItem(.separator())
        let colorMenu = TagColor.menu(
            sharedStoredValue: targets.sharedColor,
            action: #selector(setColor(_:)),
            target: self
        ) { value in TagActionContext(tags: targets.tags, value: value) }
        let colorItem = NSMenuItem(title: String(localized: .tagActionColor), action: nil, keyEquivalent: "")
        colorItem.submenu = colorMenu
        menu.addItem(colorItem)
        let mergeMenu = NSMenu()
        for destination in targets.mergeDestinations(in: tags) {
            let item = NSMenuItem(title: destination.name, action: #selector(mergeTag(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = TagActionContext(tags: targets.tags, target: destination)
            mergeMenu.addItem(item)
        }
        let mergeItem = NSMenuItem(
            title: String(localized: .tagActionMergeInto),
            action: nil,
            keyEquivalent: ""
        )
        mergeItem.submenu = mergeMenu
        mergeItem.isEnabled = mergeMenu.items.isEmpty == false
        menu.addItem(mergeItem)
        menu.addItem(.separator())
        let exportedTags = targetItems(forClickedRow: outlineView.clickedRow).tags
        menu.addItem(exportToEditorItem(
            .tags(exportedTags),
            hasVideos: exportedTags.contains { $0.videoCount > 0 }
        ))
    }

    private func exportToEditorItem(_ scope: VideoScope, hasVideos: Bool) -> NSMenuItem {
        return EditorExportMenu.item(
            scope: scope,
            isEnabled: hasVideos,
            target: self,
            action: #selector(exportToEditor(_:))
        )
    }

    @objc private func exportToEditor(_ sender: NSMenuItem) {
        guard let choice = sender.representedObject as? NLEExportMenuChoice, let scope = choice.scope else { return }
        onExportToEditor(scope, choice.format)
    }

    private func rebuildNodes() {
        let libraryChildren: [SidebarFilterNode] = [
            SidebarFilterNode(
                title: String(localized: .libraryAllVideos),
                systemImageName: "film",
                filter: .all,
                videoCount: filterCounts.all
            ),
            SidebarFilterNode(
                title: String(localized: .libraryRecent),
                systemImageName: "clock",
                filter: .recent,
                videoCount: filterCounts.recent
            ),
            SidebarFilterNode(
                title: String(localized: .libraryUntagged),
                systemImageName: "tag.slash",
                filter: .untagged,
                videoCount: filterCounts.untagged
            ),
            SidebarFilterNode(
                title: String(
                    localized: "library.unavailable",
                    defaultValue: "Unavailable Videos"
                ),
                systemImageName: "externaldrive.badge.xmark",
                filter: .unavailable,
                videoCount: filterCounts.unavailable
            ),
            SidebarFilterNode(
                title: String(localized: "library.duplicates", defaultValue: "Duplicate Videos"),
                systemImageName: "square.on.square",
                filter: .duplicates,
                videoCount: filterCounts.duplicates
            ),
        ].filter { node in
            switch node.filter {
            case .untagged, .unavailable, .duplicates: node.videoCount > 0
            default: true
            }
        }
        let library = SidebarGroupNode(
            kind: .library,
            title: String(localized: .libraryGroup),
            children: libraryChildren
        )
        let nodes = Dictionary(uniqueKeysWithValues: tags.map { ($0.id, TagNode(tag: $0)) })
        var roots: [TagNode] = []
        for tag in tags {
            guard let node = nodes[tag.id] else { continue }
            if let parentID = tag.parentID, let parent = nodes[parentID] { parent.children.append(node) }
            else { roots.append(node) }
        }
        sortTagNodes(&roots)
        var tagChildren: [Any] = roots
        if let pendingRootTagDraft { tagChildren.insert(pendingRootTagDraft, at: 0) }
        if tagChildren.isEmpty {
            tagChildren = [SidebarPlaceholderNode(title: String(localized: .sidebarNoTags))]
        }
        groups = []
        if let scanResultCount {
            groups.append(SidebarGroupNode(
                kind: .scanResults,
                title: String(
                    localized: "scan.sidebar.group",
                    defaultValue: "Scan Results"
                ),
                children: [ScanResultsNode(videoCount: scanResultCount)]
            ))
        }
        groups.append(library)
        if collections.isEmpty == false {
            groups.append(SidebarGroupNode(
                kind: .collections,
                title: String(localized: "collection.group", defaultValue: "Collections"),
                children: collections.map(CollectionNode.init)
            ))
        }
        groups.append(
            SidebarGroupNode(kind: .tags, title: String(localized: .sidebarTags), children: tagChildren)
        )
    }

    private func sortTagNodes(_ nodes: inout [TagNode]) {
        nodes.sort { tagSortMode.orders($0.tag, before: $1.tag) }
        for node in nodes { sortTagNodes(&node.children) }
    }

    /// Library refreshes rebuild every sidebar node; keep the list where the user left it.
    private func restoreScrollOrigin(_ origin: NSPoint?) {
        guard let origin, let scrollView = outlineView.enclosingScrollView else { return }
        let maxY = max(0, outlineView.frame.height - scrollView.contentView.bounds.height)
        scrollView.contentView.scroll(to: NSPoint(x: origin.x, y: min(origin.y, maxY)))
        scrollView.reflectScrolledClipView(scrollView.contentView)
    }

    /// Every reload of the sidebar goes through here, so tags the user closed stay closed.
    private func reloadOutline() {
        isRestoringExpansion = true
        isReloadingOutline = true
        outlineView.reloadData()
        isReloadingOutline = false
        isRestoringExpansion = false
        restoreExpansionState()
        refocusInlineEditingIfNeeded()
    }

    private func restoreExpansionState() {
        isRestoringExpansion = true
        defer { isRestoringExpansion = false }
        outlineView.beginUpdates()
        for group in groups where group.kind != .tags || tagGroupExpansionPreference {
            outlineView.expandItem(group)
            expandOpenTags(in: group.children)
        }
        outlineView.endUpdates()
        for group in groups { updateTagGroupCell(for: group) }
    }

    private func expandOpenTags(in items: [Any]) {
        for case let node as TagNode in items where node.children.isEmpty == false {
            guard expandedTagIDs?.contains(node.tag.id) ?? true else { continue }
            outlineView.expandItem(node)
            expandOpenTags(in: node.children)
        }
    }

    func outlineViewItemDidExpand(_ notification: Notification) {
        guard isRestoringExpansion == false,
              let node = notification.userInfo?["NSObject"] as? TagNode else { return }
        updateExpandedTagIDs { $0.insert(node.tag.id) }
        // Child tags the user left open open again with their parent.
        isRestoringExpansion = true
        expandOpenTags(in: node.children)
        isRestoringExpansion = false
    }

    func outlineViewItemDidCollapse(_ notification: Notification) {
        guard isRestoringExpansion == false,
              let node = notification.userInfo?["NSObject"] as? TagNode else { return }
        updateExpandedTagIDs { $0.remove(node.tag.id) }
    }

    private func updateExpandedTagIDs(_ change: (inout Set<String>) -> Void) {
        let parentIDs = Set(tags.compactMap(\.parentID))
        var ids = expandedTagIDs ?? parentIDs
        change(&ids)
        ids.formIntersection(parentIDs)
        expandedTagIDs = ids
        UserDefaults.standard.set(ids.sorted(), forKey: Self.expandedTagIDsDefaultsKey)
    }

    var canBeginCreatingRootTag: Bool {
        pendingRootTagDraft == nil
    }

    func beginCreatingRootTag() {
        guard resolveActiveInlineRenameIfNeeded() else {
            focusInlineRename(selectAll: true)
            return
        }
        guard canBeginCreatingRootTag else {
            focusRootTagDraft()
            return
        }
        let selection = selectedItemKeys()
        pendingRootTagDraft = SidebarDraftTagNode()
        tagGroupExpansionPreference = true
        rebuildNodes()
        loadViewIfNeeded()
        reloadOutline()
        restoreSelection(selection)
        DispatchQueue.main.async { [weak self] in self?.focusRootTagDraft() }
    }

    private func focusRootTagDraft(selectAll: Bool = true) {
        guard pendingRootTagDraft != nil else { return }
        for row in 0..<outlineView.numberOfRows where outlineView.item(atRow: row) is SidebarDraftTagNode {
            focusInlineField(atRow: row, selectAll: selectAll)
            return
        }
    }

    /// Starting to edit a field that is already being edited ends that editing first, which
    /// resolves an empty New Tag draft as if the user had finished it; a reload and the command
    /// that started the draft both ask for focus, so a field that has it is left alone.
    private func focusInlineField(atRow row: Int, selectAll: Bool) {
        if let cell = outlineView.view(atColumn: 0, row: row, makeIfNecessary: false) as? NSTableCellView,
           let editor = cell.textField?.currentEditor(),
           view.window?.firstResponder === editor {
            if selectAll { editor.selectAll(nil) }
            return
        }
        outlineView.editColumn(0, row: row, with: nil, select: selectAll)
    }

    @objc private func toggleTagGroup(_ sender: Any?) {
        guard let currentTagGroup = displayedTagGroup else { return }
        if tagGroupExpansionPreference, pendingRootTagDraft != nil {
            view.window?.makeFirstResponder(outlineView)
        }
        tagGroupExpansionPreference.toggle()
        isRestoringExpansion = true
        outlineView.reloadItem(currentTagGroup, reloadChildren: true)
        if tagGroupExpansionPreference {
            outlineView.expandItem(currentTagGroup)
            expandOpenTags(in: currentTagGroup.children)
        }
        isRestoringExpansion = false
        updateTagGroupCell(for: currentTagGroup)
    }

    private var displayedTagGroup: SidebarGroupNode? {
        for row in 0..<outlineView.numberOfRows {
            guard let group = outlineView.item(atRow: row) as? SidebarGroupNode else { continue }
            if group.kind == .tags { return group }
        }
        return nil
    }

    private func updateTagGroupCell(for group: SidebarGroupNode) {
        let row = outlineView.row(forItem: group)
        guard row >= 0,
              let cell = outlineView.view(atColumn: 0, row: row, makeIfNecessary: false)
                as? SidebarTagGroupCellView else { return }
        cell.configure(expanded: tagGroupExpansionPreference)
    }

    @objc private func beginCreatingRootTagFromButton(_ sender: Any?) {
        beginCreatingRootTag()
    }

    @objc private func showTagSortMenu(_ sender: NSButton) {
        let menu = NSMenu(title: String(localized: .tagSortMenu))
        for mode in TagSortMode.allCases {
            let item = NSMenuItem(title: mode.title, action: #selector(selectTagSortMode(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = mode.rawValue
            item.state = mode == tagSortMode ? .on : .off
            menu.addItem(item)
        }
        menu.popUp(positioning: menu.items.first(where: { $0.state == .on }), at: .zero, in: sender)
    }

    @objc private func selectTagSortMode(_ sender: NSMenuItem) {
        guard let rawValue = sender.representedObject as? String,
              let mode = TagSortMode(rawValue: rawValue),
              mode != tagSortMode else { return }
        let selection = selectedItemKeys()
        tagSortMode = mode
        UserDefaults.standard.set(mode.rawValue, forKey: Self.tagSortModeDefaultsKey)
        rebuildNodes()
        reloadOutline()
        restoreSelection(selection)
    }

    @objc private func commitRootTagDraft(_ sender: NSTextField) {
        resolveRootTagDraft(name: sender.stringValue)
    }

    func controlTextDidEndEditing(_ notification: Notification) {
        guard isReloadingOutline == false,
              let field = notification.object as? NSTextField else { return }
        switch field.identifier {
        case SidebarInlineTextField.draftIdentifier:
            resolveRootTagDraft(name: field.stringValue)
        case SidebarInlineTextField.renameIdentifier:
            resolveInlineRename(name: field.stringValue, endEditing: false)
        default:
            break
        }
    }

    func controlTextDidChange(_ notification: Notification) {
        guard let field = notification.object as? NSTextField else { return }
        if field.identifier == SidebarInlineTextField.draftIdentifier {
            pendingRootTagDraft?.name = field.stringValue
            return
        }
        guard field.identifier == SidebarInlineTextField.renameIdentifier else { return }
        inlineRenameName = field.stringValue
        hasEditedInlineRenameName = true
        field.toolTip = nil
        field.textColor = .labelColor
    }

    func control(
        _ control: NSControl,
        textView: NSTextView,
        doCommandBy commandSelector: Selector
    ) -> Bool {
        guard commandSelector == #selector(NSResponder.cancelOperation(_:)),
              let field = control as? NSTextField else { return false }
        switch field.identifier {
        case SidebarInlineTextField.draftIdentifier:
            cancelRootTagDraft()
        case SidebarInlineTextField.renameIdentifier:
            cancelInlineRename()
        default:
            return false
        }
        return true
    }

    private func cancelRootTagDraft() {
        resolveRootTagDraft(name: nil)
    }

    private func resolveRootTagDraft(name: String?) {
        guard pendingRootTagDraft != nil, isResolvingRootTagDraft == false else { return }
        isResolvingRootTagDraft = true
        view.window?.makeFirstResponder(outlineView)
        let selection = selectedItemKeys()
        pendingRootTagDraft = nil
        if deferredOutlineRefresh != nil {
            refreshOutlineIfDeferred()
        } else {
            rebuildNodes()
            reloadOutline()
            restoreSelection(selection)
        }
        isResolvingRootTagDraft = false

        guard let cleanName = name?.trimmingCharacters(in: .whitespacesAndNewlines),
              cleanName.isEmpty == false else { return }
        onCreateTag(cleanName, nil)
    }

    /// Puts a collection's name in an editing field, as right after creating it.
    func beginRenamingCollection(id: String) {
        guard let collection = collections.first(where: { $0.id == id }) else { return }
        beginRenamingCollection(collection)
    }

    private func beginRenamingCollection(_ collection: CollectionRecord) {
        beginInlineRename(.collection(collection.id), currentName: collection.name)
    }

    private func beginRenamingTag(_ tag: TagRecord) {
        tagGroupExpansionPreference = true
        restoreExpansionState()
        beginInlineRename(.tag(tag.id), currentName: tag.name)
    }

    private func beginInlineRename(_ target: SidebarInlineRenameTarget, currentName: String) {
        if pendingRootTagDraft != nil { cancelRootTagDraft() }
        if inlineRenameTarget == target {
            focusInlineRename(selectAll: true)
            return
        }
        guard resolveActiveInlineRenameIfNeeded() else {
            focusInlineRename(selectAll: true)
            return
        }

        inlineRenameTarget = target
        inlineRenameName = currentName
        hasEditedInlineRenameName = false
        if let row = row(for: target) {
            outlineView.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
            outlineView.reloadItem(outlineView.item(atRow: row), reloadChildren: false)
        }
        DispatchQueue.main.async { [weak self] in
            self?.focusInlineRename(selectAll: true)
        }
    }

    @objc private func commitInlineRename(_ sender: NSTextField) {
        resolveInlineRename(name: sender.stringValue, endEditing: true)
    }

    private func resolveInlineRename(name: String, endEditing: Bool) {
        guard let target = inlineRenameTarget, isResolvingInlineRename == false else { return }
        isResolvingInlineRename = true
        inlineRenameName = name
        if endEditing { view.window?.makeFirstResponder(outlineView) }

        guard hasEditedInlineRenameName else {
            finishInlineRename(target)
            return
        }

        let cleanName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard cleanName.isEmpty == false else {
            keepInlineRenameActive(message: emptyNameMessage(for: target))
            return
        }

        switch target {
        case let .collection(collectionID):
            guard let collection = collections.first(where: { $0.id == collectionID }) else {
                finishInlineRename(target)
                return
            }
            let normalizedName = normalizedCollectionName(cleanName)
            let hasDuplicateName = collections.contains { candidate in
                candidate.id != collection.id
                    && normalizedCollectionName(candidate.name) == normalizedName
            }
            guard hasDuplicateName == false else {
                keepInlineRenameActive(message: String(
                    localized: "smartCollection.name.duplicate",
                    defaultValue: "A collection with this name already exists."
                ))
                return
            }
            finishInlineRename(target)
            if cleanName != collection.name { onRenameCollection(collection, cleanName) }

        case let .tag(tagID):
            guard let tag = tags.first(where: { $0.id == tagID }) else {
                finishInlineRename(target)
                return
            }
            let hasSiblingWithSameName = tags.contains { candidate in
                candidate.id != tag.id
                    && candidate.parentID == tag.parentID
                    && candidate.name.compare(
                        cleanName,
                        options: [.caseInsensitive, .diacriticInsensitive]
                    ) == .orderedSame
            }
            guard hasSiblingWithSameName == false else {
                keepInlineRenameActive(message: String(localized: .tagValidationDuplicate))
                return
            }
            finishInlineRename(target)
            if cleanName != tag.name { onRenameTag(tag, cleanName) }
        }
    }

    private func emptyNameMessage(for target: SidebarInlineRenameTarget) -> String {
        switch target {
        case .collection:
            String(localized: "smartCollection.name.empty", defaultValue: "Enter a name.")
        case .tag:
            String(localized: .tagValidationEmpty)
        }
    }

    private func keepInlineRenameActive(message: String) {
        NSSound.beep()
        isResolvingInlineRename = false
        DispatchQueue.main.async { [weak self] in
            guard let self,
                  let field = self.inlineRenameField() else { return }
            field.toolTip = message
            field.textColor = .systemRed
            self.view.window?.makeFirstResponder(field)
            field.selectText(nil)
        }
    }

    private func cancelInlineRename() {
        guard let target = inlineRenameTarget, isResolvingInlineRename == false else { return }
        isResolvingInlineRename = true
        view.window?.makeFirstResponder(outlineView)
        finishInlineRename(target)
    }

    private func resolveActiveInlineRenameIfNeeded() -> Bool {
        guard inlineRenameTarget != nil else { return true }
        guard let field = inlineRenameField() else {
            cancelInlineRename()
            return true
        }
        resolveInlineRename(name: field.stringValue, endEditing: true)
        return inlineRenameTarget == nil
    }

    private func finishInlineRename(_ target: SidebarInlineRenameTarget) {
        clearInlineRenameState()
        if let row = row(for: target) {
            outlineView.reloadItem(outlineView.item(atRow: row), reloadChildren: false)
        }
        refreshOutlineIfDeferred()
    }

    private func clearInlineRenameState() {
        inlineRenameTarget = nil
        inlineRenameName = nil
        hasEditedInlineRenameName = false
        isResolvingInlineRename = false
    }

    /// Library updates, such as counts changing during an import, reload the sidebar; a name being
    /// typed there carries on.
    private func refocusInlineEditingIfNeeded() {
        if pendingRootTagDraft != nil {
            DispatchQueue.main.async { [weak self] in self?.focusRootTagDraft(selectAll: false) }
        } else if inlineRenameTarget != nil {
            DispatchQueue.main.async { [weak self] in self?.focusInlineRename(selectAll: false) }
        }
    }

    private func focusInlineRename(selectAll: Bool) {
        guard let inlineRenameTarget,
              let row = row(for: inlineRenameTarget) else { return }
        focusInlineField(atRow: row, selectAll: selectAll)
    }

    private func inlineRenameField() -> NSTextField? {
        guard let inlineRenameTarget,
              let row = row(for: inlineRenameTarget),
              let cell = outlineView.view(
                atColumn: 0,
                row: row,
                makeIfNecessary: true
              ) as? SidebarItemCellView else { return nil }
        return cell.textField
    }

    private func row(for target: SidebarInlineRenameTarget) -> Int? {
        (0..<outlineView.numberOfRows).first { row in
            switch target {
            case let .collection(collectionID):
                (outlineView.item(atRow: row) as? CollectionNode)?.collection.id == collectionID
            case let .tag(tagID):
                (outlineView.item(atRow: row) as? TagNode)?.tag.id == tagID
            }
        }
    }

    private func visibleTrailingTexts() -> [SidebarSelectionKey: String] {
        guard isViewLoaded else { return [:] }
        var texts: [SidebarSelectionKey: String] = [:]
        for row in 0..<outlineView.numberOfRows {
            guard let item = outlineView.item(atRow: row),
                  let key = selectionKey(for: item),
                  let text = trailingText(for: item) else { continue }
            texts[key] = text
        }
        return texts
    }

    /// Puts the current counts on the visible rows; a count that changed since the previous
    /// texts rolls to its new value instead of being swapped.
    private func showTrailingTexts(rollingFrom previousTexts: [SidebarSelectionKey: String]) {
        let visibleRows = outlineView.rows(in: outlineView.visibleRect)
        for row in visibleRows.location..<(visibleRows.location + visibleRows.length) {
            guard let item = outlineView.item(atRow: row),
                  let rowView = outlineView.rowView(atRow: row, makeIfNecessary: true)
                    as? SidebarCountRowView else { continue }
            let text = trailingText(for: item)
            let previousText = selectionKey(for: item).flatMap { previousTexts[$0] }
            if let roll = CountRoll(from: previousText, to: text) {
                rowView.roll(from: previousText, to: text, direction: roll)
            } else {
                rowView.configure(text: text)
            }
        }
    }

    private func selectedItemKeys() -> Set<SidebarSelectionKey> {
        guard isViewLoaded else { return [] }
        return Set(outlineView.selectedRowIndexes.compactMap { row in
            selectionKey(for: outlineView.item(atRow: row))
        })
    }
    private func restoreSelection(_ selection: Set<SidebarSelectionKey>) {
        guard selection.isEmpty == false else { return }
        let rows = IndexSet((0..<outlineView.numberOfRows).filter { row in
            guard let key = selectionKey(for: outlineView.item(atRow: row)) else { return false }
            return selection.contains(key)
        })
        guard rows.isEmpty == false else { return }
        isRestoringSelection = true
        outlineView.selectRowIndexes(rows, byExtendingSelection: false)
        isRestoringSelection = false
    }
    private func selectionKey(for item: Any?) -> SidebarSelectionKey? {
        if item is ScanResultsNode { return .scanResults }
        if let collection = item as? CollectionNode {
            return .collection(collection.collection.id)
        }
        if let tag = item as? TagNode {
            return .tag(tag.tag.id)
        }
        guard let filter = item as? SidebarFilterNode else { return nil }
        return switch filter.filter {
        case .all: .all
        case .untagged: .untagged
        case .recent: .recent
        case .unavailable: .unavailable
        case .duplicates: .duplicates
        case .tag, .tags, .collection: nil
        }
    }
    private func selectedTag() -> TagRecord? {
        guard outlineView.selectedRow >= 0 else { return nil }
        return (outlineView.item(atRow: outlineView.selectedRow) as? TagNode)?.tag
    }
    private func clickedTag() -> TagRecord? {
        guard outlineView.clickedRow >= 0 else { return nil }
        return (outlineView.item(atRow: outlineView.clickedRow) as? TagNode)?.tag
    }
    private func clickedCollection() -> CollectionRecord? {
        guard outlineView.clickedRow >= 0 else { return nil }
        return (outlineView.item(atRow: outlineView.clickedRow) as? CollectionNode)?.collection
    }
    private var canCreateRootTagFromContextMenu: Bool {
        guard outlineView.clickedRow >= 0 else { return true }
        if let group = outlineView.item(atRow: outlineView.clickedRow) as? SidebarGroupNode {
            return group.kind == .tags
        }
        return outlineView.item(atRow: outlineView.clickedRow) is SidebarPlaceholderNode
    }

    @objc private func createTag() {
        let parent = clickedTag() ?? selectedTag()
        let title = parent == nil
            ? String(localized: .tagCreateTitle)
            : String(localized: .tagCreateChildTitle)
        if let name = prompt(title: title, value: "") {
            onCreateTag(name, parent?.id)
        }
    }
    @objc private func createRootTag() {
        beginCreatingRootTag()
    }
    @objc private func renameCollection(_ sender: NSMenuItem) {
        guard let collection = sender.representedObject as? CollectionRecord else { return }
        beginRenamingCollection(collection)
    }
    @objc private func showCollectionActions(_ sender: NSButton) {
        guard let id = sender.identifier?.rawValue,
              let collection = collections.first(where: { $0.id == id }) else { return }
        let menu = NSMenu()
        let rename = NSMenuItem(
            title: String(localized: "smartCollection.rename.action", defaultValue: "Rename"),
            action: #selector(renameCollection(_:)),
            keyEquivalent: ""
        )
        rename.target = self
        rename.representedObject = collection
        menu.addItem(rename)
        let delete = NSMenuItem(
            title: String(localized: "smartCollection.delete.action", defaultValue: "Delete"),
            action: #selector(deleteCollection(_:)),
            keyEquivalent: ""
        )
        delete.target = self
        delete.representedObject = collection
        menu.addItem(delete)
        menu.addItem(.separator())
        menu.addItem(exportToEditorItem(.collection(collection), hasVideos: collection.videoCount != 0))
        menu.popUp(
            positioning: nil,
            at: NSPoint(x: 0, y: sender.bounds.height + 4),
            in: sender
        )
    }
    @objc private func deleteCollection(_ sender: NSMenuItem) {
        guard let collection = sender.representedObject as? CollectionRecord else { return }
        onDeleteCollection(collection)
    }
    @objc private func renameTag(_ sender: NSMenuItem) {
        guard let context = sender.representedObject as? TagActionContext,
              let tagID = context.tags.first?.id else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self,
                  let tag = self.tags.first(where: { $0.id == tagID }) else { return }
            self.beginRenamingTag(tag)
        }
    }
    @objc private func deleteTag() {
        if outlineView.clickedRow >= 0, outlineView.selectedRowIndexes.contains(outlineView.clickedRow) == false {
            guard let tag = clickedTag() else { return }
            onDeleteTags([tag])
            return
        }
        if case .tags(let tags) = SidebarDeletion(selectedItems: selectedOutlineItems(), allTags: self.tags) {
            onDeleteTags(tags)
        } else if let tag = clickedTag() ?? selectedTag() {
            onDeleteTags([tag])
        }
    }
    private func deleteSelectedItems() -> Bool {
        guard inlineRenameTarget == nil, pendingRootTagDraft == nil,
              let deletion = SidebarDeletion(selectedItems: selectedOutlineItems(), allTags: tags) else { return false }
        switch deletion {
        case .tags(let tags): onDeleteTags(tags)
        case .collection(let collection): onDeleteCollection(collection)
        }
        return true
    }
    /// Return renames the one selected tag or smart collection, as in Finder.
    private func renameSelectedItem() -> Bool {
        guard inlineRenameTarget == nil, pendingRootTagDraft == nil,
              outlineView.selectedRowIndexes.count == 1,
              let item = outlineView.item(atRow: outlineView.selectedRow) else { return false }
        if let collection = (item as? CollectionNode)?.collection {
            beginRenamingCollection(collection)
            return true
        }
        if let tag = (item as? TagNode)?.tag {
            beginRenamingTag(tag)
            return true
        }
        return false
    }

    private func selectedOutlineItems() -> [Any] {
        outlineView.selectedRowIndexes.compactMap { outlineView.item(atRow: $0) }
    }
    @objc private func setColor(_ sender: NSMenuItem) {
        guard let context = sender.representedObject as? TagActionContext else { return }
        onSetColor(context.tags, context.value?.isEmpty == true ? nil : context.value)
    }
    @objc private func mergeTag(_ sender: NSMenuItem) {
        guard let context = sender.representedObject as? TagActionContext, let target = context.target else { return }
        onMergeTags(context.tags, target)
    }
    private func selectedTagsInOutlineOrder() -> [TagRecord] {
        outlineView.selectedRowIndexes.compactMap { (outlineView.item(atRow: $0) as? TagNode)?.tag }
    }

    private func prompt(title: String, value: String) -> String? {
        let alert = NSAlert()
        alert.messageText = title
        let field = NSTextField(string: value)
        field.frame = NSRect(x: 0, y: 0, width: 260, height: 24)
        alert.accessoryView = field
        alert.addButton(withTitle: String(localized: .actionSave))
        alert.addButton(withTitle: String(localized: .actionCancel))
        guard alert.runModal() == .alertFirstButtonReturn else { return nil }
        let result = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        return result.isEmpty ? nil : result
    }

    private func sidebarSymbol(named name: String, description: String) -> NSImage? {
        let configuration = NSImage.SymbolConfiguration(pointSize: 15, weight: .regular)
        return NSImage(systemSymbolName: name, accessibilityDescription: description)?
            .withSymbolConfiguration(configuration)
    }

    private func tagDotSymbol(description: String) -> NSImage? {
        let configuration = NSImage.SymbolConfiguration(pointSize: 8, weight: .regular)
        return NSImage(systemSymbolName: "circle.fill", accessibilityDescription: description)?
            .withSymbolConfiguration(configuration)
    }

    private func makeGroupCell(identifier: NSUserInterfaceItemIdentifier) -> NSTableCellView {
        let cell = NSTableCellView(); cell.identifier = identifier
        let textField = NSTextField(labelWithString: ""); textField.translatesAutoresizingMaskIntoConstraints = false; textField.lineBreakMode = .byTruncatingTail
        cell.addSubview(textField); cell.textField = textField
        NSLayoutConstraint.activate([
            textField.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 2),
            textField.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -4),
            textField.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
        ])
        return cell
    }

    private func makeScanGroupCell(
        identifier: NSUserInterfaceItemIdentifier
    ) -> SidebarScanGroupCellView {
        let cell = SidebarScanGroupCellView()
        cell.identifier = identifier
        return cell
    }

    @objc private func closeScanResults(_ sender: Any?) {
        onCloseScanResults()
    }

    private func makeTagGroupCell(identifier: NSUserInterfaceItemIdentifier) -> SidebarTagGroupCellView {
        let cell = SidebarTagGroupCellView()
        cell.identifier = identifier
        return cell
    }

    private func makeItemCell(identifier: NSUserInterfaceItemIdentifier) -> SidebarItemCellView {
        let cell = SidebarItemCellView(); cell.identifier = identifier
        let imageView = NSImageView(); imageView.translatesAutoresizingMaskIntoConstraints = false; imageView.imageScaling = .scaleProportionallyDown
        let textField = SidebarInlineTextField(); textField.translatesAutoresizingMaskIntoConstraints = false; textField.lineBreakMode = .byTruncatingTail
        textField.isEditable = false; textField.isSelectable = false; textField.isBordered = false; textField.drawsBackground = false
        cell.addSubview(imageView); cell.addSubview(textField); cell.addSubview(cell.collectionActionButton)
        cell.imageView = imageView; cell.textField = textField
        let actionButtonTrailingConstraint = cell.collectionActionButton.trailingAnchor.constraint(
            equalTo: cell.trailingAnchor,
            constant: -SidebarTagGroupCellView.trailingInset
        )
        let actionButtonWidthConstraint = cell.collectionActionButton.widthAnchor.constraint(equalToConstant: 0)
        cell.actionButtonTrailingConstraint = actionButtonTrailingConstraint
        cell.actionButtonWidthConstraint = actionButtonWidthConstraint
        NSLayoutConstraint.activate([
            imageView.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 2),
            imageView.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
            imageView.widthAnchor.constraint(equalToConstant: 16),
            imageView.heightAnchor.constraint(equalToConstant: 16),
            textField.leadingAnchor.constraint(equalTo: imageView.trailingAnchor, constant: 8),
            textField.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
            textField.trailingAnchor.constraint(
                lessThanOrEqualTo: cell.collectionActionButton.leadingAnchor,
                constant: -4
            ),
            actionButtonTrailingConstraint,
            cell.collectionActionButton.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
            actionButtonWidthConstraint,
            cell.collectionActionButton.heightAnchor.constraint(equalToConstant: 22),
        ])
        return cell
    }
}

private enum SidebarSelectionKey: Hashable {
    case scanResults
    case all
    case untagged
    case recent
    case unavailable
    case duplicates
    case collection(String)
    case tag(String)
}

private enum SidebarInlineRenameTarget: Equatable {
    case collection(String)
    case tag(String)
}

@MainActor
private final class SidebarOutlineView: NSOutlineView {
    var onMouseDown: ((NSEvent) -> Void)?
    var onDeleteKey: (() -> Bool)?
    var onRenameKey: (() -> Bool)?
    var canSelectAll: (() -> Bool)?
    var onSelectAll: (() -> Void)?
    /// The row a mouse press started on while AppKit tracks it, or -1.
    private(set) var mouseDownRow = -1

    /// The sidebar never selects all of its rows; Select All goes to the videos instead.
    override func selectAll(_ sender: Any?) {
        guard canSelectAll?() == true else { return NSSound.beep() }
        onSelectAll?()
    }

    override func validateUserInterfaceItem(_ item: any NSValidatedUserInterfaceItem) -> Bool {
        if item.action == #selector(selectAll(_:)) { return canSelectAll?() == true }
        return super.validateUserInterfaceItem(item)
    }

    override func keyDown(with event: NSEvent) {
        if SidebarRenameKey.matches(event), editedRow < 0, onRenameKey?() == true {
            return
        }
        guard SidebarDeleteKey.matches(event) else {
            super.keyDown(with: event)
            return
        }
        if onDeleteKey?() != true { NSSound.beep() }
    }

    override func mouseDown(with event: NSEvent) {
        onMouseDown?(event)
        mouseDownRow = row(at: convert(event.locationInWindow, from: nil))
        defer { mouseDownRow = -1 }
        super.mouseDown(with: event)
    }
}

private final class SidebarItemCellView: NSTableCellView {
    fileprivate var actionButtonTrailingConstraint: NSLayoutConstraint?
    fileprivate var actionButtonWidthConstraint: NSLayoutConstraint?

    let collectionActionButton: NSButton = {
        let description = String(
            localized: "collection.actions",
            defaultValue: "Collection actions"
        )
        let image = NSImage(
            systemSymbolName: "ellipsis",
            accessibilityDescription: description
        )?.withSymbolConfiguration(.init(pointSize: 12, weight: .semibold)) ?? NSImage()
        let button = NSButton(image: image, target: nil, action: nil)
        button.translatesAutoresizingMaskIntoConstraints = false
        button.title = ""
        button.imagePosition = .imageOnly
        button.bezelStyle = .accessoryBarAction
        button.isBordered = false
        button.contentTintColor = .secondaryLabelColor
        button.toolTip = description
        button.setAccessibilityLabel(description)
        button.isHidden = true
        return button
    }()

    func configureTrailingLayout(text: String?, showsActionButton: Bool) {
        actionButtonTrailingConstraint?.constant = -(
            SidebarCountRowView.trailingInset(for: text) + SidebarCountRowView.width(for: text)
        )
        actionButtonWidthConstraint?.constant = showsActionButton ? 22 : 0
    }
}

private final class SidebarCountRowView: NSTableRowView {
    private static let selectedBackgroundClearance: CGFloat = 7

    private let countLabel = NSTextField(labelWithString: "")
    private var countLabelWidth: CGFloat = 0

    override var isSelected: Bool {
        didSet { updateTextColor() }
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        countLabel.font = .systemFont(ofSize: 11)
        countLabel.alignment = .right
        addSubview(countLabel)
        updateTextColor()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func layout() {
        super.layout()
        countLabel.frame = NSRect(
            x: bounds.maxX - Self.trailingInset(for: countLabel.stringValue) - countLabelWidth,
            y: floor((bounds.height - 16) / 2),
            width: countLabelWidth,
            height: 16
        )
    }

    func configure(text: String?) {
        countLabel.stringValue = text ?? ""
        countLabel.isHidden = text == nil
        countLabelWidth = Self.width(for: text)
        needsLayout = true
    }

    static let rollDuration: CFTimeInterval = 0.25

    func roll(from oldText: String?, to newText: String?, direction: CountRoll) {
        configure(text: oldText)
        layoutSubtreeIfNeeded()
        let outgoing = NSTextField(labelWithString: oldText ?? "")
        outgoing.font = countLabel.font
        outgoing.alignment = countLabel.alignment
        outgoing.textColor = countLabel.textColor
        outgoing.frame = countLabel.frame
        outgoing.wantsLayer = true
        addSubview(outgoing)
        configure(text: newText)
        layoutSubtreeIfNeeded()
        countLabel.wantsLayer = true

        // A larger number rises from below and pushes the old one up; a smaller one falls from above.
        let travel = countLabel.frame.height * 0.8
        let below = isFlipped ? travel : -travel
        let entering = direction == .up ? below : -below
        CATransaction.begin()
        CATransaction.setCompletionBlock { outgoing.removeFromSuperview() }
        countLabel.layer?.add(Self.roll(fromY: entering, toY: 0, fromOpacity: 0, toOpacity: 1), forKey: "roll")
        outgoing.layer?.add(Self.roll(fromY: 0, toY: -entering, fromOpacity: 1, toOpacity: 0), forKey: "roll")
        outgoing.layer?.opacity = 0
        CATransaction.commit()
    }

    private static func roll(fromY: CGFloat, toY: CGFloat, fromOpacity: Float, toOpacity: Float) -> CAAnimation {
        let move = CABasicAnimation(keyPath: "transform.translation.y")
        move.fromValue = fromY
        move.toValue = toY
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = fromOpacity
        fade.toValue = toOpacity
        let group = CAAnimationGroup()
        group.animations = [move, fade]
        group.duration = rollDuration
        group.timingFunction = CAMediaTimingFunction(name: .easeOut)
        return group
    }

    static func width(for text: String?) -> CGFloat {
        guard let text, text.isEmpty == false else { return 0 }
        let measurementField = NSTextField(labelWithString: text)
        measurementField.font = .systemFont(ofSize: 11)
        return ceil(measurementField.fittingSize.width) + 1
    }

    static func trailingInset(for text: String?) -> CGFloat {
        guard let text, text.isEmpty == false else {
            return SidebarTagGroupCellView.trailingInset
        }
        return SidebarTagGroupCellView.trailingInset + selectedBackgroundClearance
    }

    private func updateTextColor() {
        countLabel.textColor = isSelected ? .selectedControlTextColor : .secondaryLabelColor
    }
}

private final class SidebarScanGroupCellView: NSTableCellView {
    let closeButton: NSButton = {
        let title = String(
            localized: "scan.sidebar.close",
            defaultValue: "Close Scan Results"
        )
        let image = NSImage(
            systemSymbolName: "xmark",
            accessibilityDescription: title
        )?.withSymbolConfiguration(.init(pointSize: 9, weight: .medium)) ?? NSImage()
        let button = NSButton(image: image, target: nil, action: nil)
        button.translatesAutoresizingMaskIntoConstraints = false
        button.title = ""
        button.imagePosition = .imageOnly
        button.bezelStyle = .accessoryBarAction
        button.isBordered = false
        button.contentTintColor = .secondaryLabelColor
        button.toolTip = title
        button.setAccessibilityLabel(title)
        return button
    }()

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        let titleLabel = NSTextField(labelWithString: String(
            localized: "scan.sidebar.group",
            defaultValue: "Scan Results"
        ))
        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        titleLabel.font = .systemFont(ofSize: 11, weight: .semibold)
        titleLabel.textColor = .secondaryLabelColor
        addSubview(titleLabel)
        addSubview(closeButton)
        NSLayoutConstraint.activate([
            titleLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 2),
            titleLabel.centerYAnchor.constraint(equalTo: centerYAnchor),
            titleLabel.trailingAnchor.constraint(
                lessThanOrEqualTo: closeButton.leadingAnchor,
                constant: -4
            ),
            closeButton.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -9),
            closeButton.centerYAnchor.constraint(equalTo: centerYAnchor),
            closeButton.widthAnchor.constraint(equalToConstant: 24),
            closeButton.heightAnchor.constraint(equalToConstant: 22),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
}

private final class SidebarTagGroupCellView: NSTableCellView {
    static let trailingColumnWidth: CGFloat = 28
    static let trailingInset: CGFloat = 9

    let toggleButton: NSButton = {
        let button = NSButton(title: String(localized: .sidebarTags), target: nil, action: nil)
        button.translatesAutoresizingMaskIntoConstraints = false
        button.isBordered = false
        button.alignment = .left
        button.font = .systemFont(ofSize: 11, weight: .semibold)
        button.contentTintColor = .secondaryLabelColor
        button.imagePosition = .imageTrailing
        button.imageHugsTitle = true
        button.focusRingType = .none
        button.setAccessibilityLabel(String(localized: .accessibilityTagToggle))
        return button
    }()

    let addButton: NSButton = {
        let image = NSImage(
            systemSymbolName: "plus",
            accessibilityDescription: String(localized: .tagActionCreate)
        )?.withSymbolConfiguration(.init(pointSize: 12, weight: .medium)) ?? NSImage()
        let button = NSButton(image: image, target: nil, action: nil)
        button.translatesAutoresizingMaskIntoConstraints = false
        button.title = ""
        button.imagePosition = .imageOnly
        button.bezelStyle = .accessoryBarAction
        button.isBordered = false
        button.contentTintColor = .secondaryLabelColor
        button.toolTip = String(localized: .tagActionCreate)
        button.setAccessibilityLabel(String(localized: .tagActionCreate))
        return button
    }()

    let sortButton: NSButton = {
        let image = NSImage(
            systemSymbolName: "line.3.horizontal.decrease",
            accessibilityDescription: String(localized: .tagActionSort)
        )?.withSymbolConfiguration(.init(pointSize: 12, weight: .medium)) ?? NSImage()
        let button = NSButton(image: image, target: nil, action: nil)
        button.translatesAutoresizingMaskIntoConstraints = false
        button.title = ""
        button.imagePosition = .imageOnly
        button.bezelStyle = .accessoryBarAction
        button.isBordered = false
        button.contentTintColor = .secondaryLabelColor
        return button
    }()

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        addSubview(toggleButton)
        addSubview(sortButton)
        addSubview(addButton)
        NSLayoutConstraint.activate([
            toggleButton.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 2),
            toggleButton.centerYAnchor.constraint(equalTo: centerYAnchor),
            toggleButton.trailingAnchor.constraint(equalTo: sortButton.leadingAnchor, constant: -4),
            sortButton.centerYAnchor.constraint(equalTo: centerYAnchor),
            sortButton.widthAnchor.constraint(equalToConstant: Self.trailingColumnWidth),
            sortButton.heightAnchor.constraint(equalToConstant: 22),
            sortButton.trailingAnchor.constraint(equalTo: addButton.leadingAnchor),
            addButton.trailingAnchor.constraint(
                equalTo: trailingAnchor,
                constant: -Self.trailingInset
            ),
            addButton.centerYAnchor.constraint(equalTo: centerYAnchor),
            addButton.widthAnchor.constraint(equalToConstant: Self.trailingColumnWidth),
            addButton.heightAnchor.constraint(equalToConstant: 22),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func configure(expanded: Bool) {
        let symbolName = expanded ? "chevron.down" : "chevron.right"
        toggleButton.image = NSImage(
            systemSymbolName: symbolName,
            accessibilityDescription: expanded
                ? String(localized: .accessibilityTagCollapse)
                : String(localized: .accessibilityTagExpand)
        )?.withSymbolConfiguration(.init(pointSize: 9, weight: .semibold))
        toggleButton.setAccessibilityLabel(
            expanded
                ? String(localized: .accessibilityTagCollapse)
                : String(localized: .accessibilityTagExpand)
        )
    }
}

private final class SidebarInlineTextField: NSTextField {
    static let draftIdentifier = NSUserInterfaceItemIdentifier("SidebarRootTagDraftField")
    static let renameIdentifier = NSUserInterfaceItemIdentifier("SidebarInlineRenameField")
}

private final class TagActionContext: NSObject {
    let tags: [TagRecord]
    let value: String?
    let target: TagRecord?
    init(tags: [TagRecord], value: String? = nil, target: TagRecord? = nil) {
        self.tags = tags
        self.value = value
        self.target = target
    }
}

/// Updates deferred while a name is typed are applied as one: the selection from before the first
/// of them, quiet only if every one was, and counts rolling if any of them rolled.
private struct DeferredOutlineRefresh {
    let selection: Set<SidebarSelectionKey>
    let quietly: Bool
    let rollsCounts: Bool

    func merged(with later: DeferredOutlineRefresh) -> DeferredOutlineRefresh {
        DeferredOutlineRefresh(
            selection: selection,
            quietly: quietly && later.quietly,
            rollsCounts: rollsCounts || later.rollsCounts
        )
    }
}

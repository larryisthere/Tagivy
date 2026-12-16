import AppKit

/// Settings → Shortcuts: every command with its default and current shortcut. Clicking a shortcut records
/// a new one; Escape cancels and Delete removes it.
@MainActor
final class ShortcutsSettingsViewController: NSViewController, NSTableViewDataSource, NSTableViewDelegate {
    private enum Row {
        case group(title: String, note: String?)
        case command(ShortcutCommand)
    }

    private enum Column {
        static let command = NSUserInterfaceItemIdentifier("command")
        static let defaultShortcut = NSUserInterfaceItemIdentifier("default")
        static let current = NSUserInterfaceItemIdentifier("current")
        static let reset = NSUserInterfaceItemIdentifier("reset")
    }

    private let store: KeyboardShortcutStore
    private let bindingsProvider: () -> ShortcutBindings
    private var bindings: ShortcutBindings
    private var rows: [Row] = []
    private var searchText = ""
    private var keyFilter: KeyShortcut?
    private var showsModifiedOnly = false
    private var recordingCommandID: String?
    private var needsReloadAfterRecording = false
    private var statusResetTask: Task<Void, Never>?

    private let searchField: NSSearchField = {
        let field = NSSearchField()
        let cell = ModeSearchFieldCell(textCell: "")
        cell.isScrollable = true
        cell.wraps = false
        cell.usesSingleLineMode = true
        field.cell = cell
        field.isEditable = true
        field.isBordered = true
        field.isBezeled = true
        return field
    }()
    private let keySearchRecorder = ShortcutRecorderView()
    private let searchModeButton = NSButton()
    private let filterControl = NSSegmentedControl()
    private let tableView = NSTableView()
    private let emptyLabel = NSTextField(labelWithString: "")
    private let statusLabel = NSTextField(labelWithString: "")
    private let restoreButton = NSButton()

    init(store: KeyboardShortcutStore, bindings: @escaping () -> ShortcutBindings) {
        self.store = store
        bindingsProvider = bindings
        self.bindings = bindings()
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func viewDidLayout() {
        super.viewDidLayout()
        fitColumnsToWidth()
    }

    /// The table never scrolls sideways: the Command column takes whatever width the fixed shortcut
    /// columns leave, so the reset buttons at the trailing edge always stay in view. The scroller's
    /// width, which depends on the user's scroll bar setting, is already left out of the clip view.
    private func fitColumnsToWidth() {
        guard let clipView = tableView.enclosingScrollView?.contentView,
              let commandColumn = tableView.tableColumns.first(where: { $0.identifier == Column.command }),
              tableView.numberOfColumns > 0 else { return }
        let leadingInset = tableView.rect(ofColumn: 0).minX
        let usedWidth = tableView.rect(ofColumn: tableView.numberOfColumns - 1).maxX + leadingInset
        let overflow = usedWidth - clipView.bounds.width
        guard abs(overflow) >= 1 else { return }
        commandColumn.width = max(commandColumn.minWidth, commandColumn.width - overflow)
    }

    @objc private func clipViewFrameDidChange() {
        fitColumnsToWidth()
    }

    /// Wider and taller than the other panes: the list of commands is long and its names need room.
    static let paneSize = NSSize(width: 620, height: 600)

    override func loadView() {
        let view = NSView(frame: NSRect(origin: .zero, size: Self.paneSize))
        self.view = view

        searchField.placeholderString = String(localized: "shortcuts.search", defaultValue: "Search Commands")
        searchField.sendsSearchStringImmediately = true
        searchField.target = self
        searchField.action = #selector(searchChanged)

        keySearchRecorder.placeholder = String(localized: "shortcuts.typeShortcut", defaultValue: "Type a Shortcut")
        keySearchRecorder.isSearchField = true
        keySearchRecorder.isHidden = true
        keySearchRecorder.onRecord = { [weak self] shortcut in
            self?.keyFilter = shortcut
            self?.keySearchRecorder.shortcut = shortcut
            self?.reloadRows()
            return true
        }
        keySearchRecorder.onClear = { [weak self] in
            self?.keyFilter = nil
            self?.keySearchRecorder.shortcut = nil
            self?.reloadRows()
        }
        keySearchRecorder.onEndRecording = { [weak self] cancelled in
            if cancelled { self?.setKeySearch(false) }
        }

        // A scope bar under the field picks what it searches: command names, or a shortcut typed into it.
        searchModeButton.isBordered = false
        searchModeButton.imagePosition = .imageOnly
        searchModeButton.contentTintColor = .secondaryLabelColor
        searchModeButton.target = self
        searchModeButton.action = #selector(toggleSearchMode)
        updateSearchModeButton()

        filterControl.segmentStyle = .rounded
        filterControl.segmentCount = 2
        filterControl.setLabel(String(localized: "shortcuts.filter.all", defaultValue: "All"), forSegment: 0)
        filterControl.setLabel(String(localized: "shortcuts.filter.modified", defaultValue: "Modified"), forSegment: 1)
        filterControl.selectedSegment = 0
        filterControl.target = self
        filterControl.action = #selector(filterChanged)

        for (identifier, title, width) in [
            (Column.command, String(localized: "shortcuts.column.command", defaultValue: "Command"), CGFloat(214)),
            (Column.defaultShortcut, String(localized: "shortcuts.column.default", defaultValue: "Default"), 86),
            (Column.current, String(localized: "shortcuts.column.current", defaultValue: "Current"), 110),
            (Column.reset, "", 22),
        ] {
            let column = NSTableColumn(identifier: identifier)
            column.title = title
            column.width = width
            column.minWidth = identifier == Column.reset ? 22 : 60
            column.resizingMask = identifier == Column.command ? .autoresizingMask : []
            tableView.addTableColumn(column)
        }
        tableView.style = .inset
        tableView.usesAlternatingRowBackgroundColors = true
        tableView.allowsColumnReordering = false
        tableView.allowsColumnSelection = false
        tableView.selectionHighlightStyle = .none
        tableView.columnAutoresizingStyle = .firstColumnOnlyAutoresizingStyle
        tableView.rowHeight = 24
        tableView.dataSource = self
        tableView.delegate = self

        let scrollView = NSScrollView()
        scrollView.documentView = tableView
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        // A scroller that shows or hides as the list grows or shrinks changes the room for the columns.
        scrollView.contentView.postsFrameChangedNotifications = true
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(clipViewFrameDidChange),
            name: NSView.frameDidChangeNotification,
            object: scrollView.contentView
        )
        scrollView.borderType = .bezelBorder
        scrollView.autohidesScrollers = true

        emptyLabel.textColor = .secondaryLabelColor
        emptyLabel.alignment = .center
        emptyLabel.isHidden = true

        statusLabel.textColor = .secondaryLabelColor
        statusLabel.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        statusLabel.lineBreakMode = .byTruncatingTail
        statusLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        statusLabel.setContentHuggingPriority(.init(1), for: .horizontal)

        restoreButton.title = String(localized: "shortcuts.restoreAll", defaultValue: "Restore Defaults…")
        restoreButton.bezelStyle = .rounded
        restoreButton.target = self
        restoreButton.action = #selector(restoreAll)

        let searchContainer = NSView()
        for field in [searchField, keySearchRecorder] as [NSView] {
            field.translatesAutoresizingMaskIntoConstraints = false
            searchContainer.addSubview(field)
            NSLayoutConstraint.activate([
                field.leadingAnchor.constraint(equalTo: searchContainer.leadingAnchor),
                field.trailingAnchor.constraint(equalTo: searchContainer.trailingAnchor),
                field.centerYAnchor.constraint(equalTo: searchContainer.centerYAnchor),
            ])
        }
        keySearchRecorder.heightAnchor.constraint(equalTo: searchField.heightAnchor).isActive = true
        searchContainer.heightAnchor.constraint(equalTo: searchField.heightAnchor).isActive = true

        // The icon at the end of the field shows what it searches by, and switches it when clicked.
        searchModeButton.translatesAutoresizingMaskIntoConstraints = false
        searchContainer.addSubview(searchModeButton, positioned: .above, relativeTo: nil)
        NSLayoutConstraint.activate([
            searchModeButton.trailingAnchor.constraint(equalTo: searchContainer.trailingAnchor, constant: -6),
            searchModeButton.centerYAnchor.constraint(equalTo: searchContainer.centerYAnchor),
            searchModeButton.widthAnchor.constraint(equalToConstant: ModeSearchFieldCell.modeButtonWidth - 6),
        ])
        keySearchRecorder.trailingInset = ModeSearchFieldCell.modeButtonWidth + 4

        let topRow = NSStackView(views: [searchContainer, filterControl])
        topRow.orientation = .horizontal
        topRow.spacing = 8
        searchContainer.setContentHuggingPriority(.defaultLow, for: .horizontal)

        let bottomRow = NSStackView(views: [statusLabel, restoreButton])
        bottomRow.orientation = .horizontal
        bottomRow.spacing = 8

        for subview in [topRow, scrollView, bottomRow, emptyLabel] as [NSView] {
            subview.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(subview)
        }
        NSLayoutConstraint.activate([
            view.widthAnchor.constraint(equalToConstant: Self.paneSize.width),
            view.heightAnchor.constraint(equalToConstant: Self.paneSize.height),
            topRow.topAnchor.constraint(equalTo: view.topAnchor, constant: 20),
            topRow.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 20),
            topRow.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -20),
            scrollView.topAnchor.constraint(equalTo: topRow.bottomAnchor, constant: 12),
            scrollView.leadingAnchor.constraint(equalTo: topRow.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: topRow.trailingAnchor),
            bottomRow.topAnchor.constraint(equalTo: scrollView.bottomAnchor, constant: 12),
            bottomRow.leadingAnchor.constraint(equalTo: topRow.leadingAnchor),
            bottomRow.trailingAnchor.constraint(equalTo: topRow.trailingAnchor),
            bottomRow.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -20),
            emptyLabel.centerXAnchor.constraint(equalTo: scrollView.centerXAnchor),
            emptyLabel.centerYAnchor.constraint(equalTo: scrollView.centerYAnchor),
            emptyLabel.widthAnchor.constraint(lessThanOrEqualTo: scrollView.widthAnchor, constant: -40),
        ])
        preferredContentSize = view.frame.size
        reloadRows()
    }

    override func viewWillAppear() {
        super.viewWillAppear()
        reload()
    }

    /// Reads the commands and shortcuts again, after a change here, in the menus or in the tags.
    func reload() {
        bindings = bindingsProvider()
        guard isViewLoaded else { return }
        // Rebuilding the rows would take the recorder away mid-press; reload once recording ends.
        guard recordingCommandID == nil else {
            needsReloadAfterRecording = true
            return
        }
        reloadRows()
    }

    private func reloadRows() {
        let query = searchText.trimmingCharacters(in: .whitespaces)
        var rows: [Row] = []
        var currentGroup: String?
        let tagsGroup = String(localized: "shortcuts.group.tags", defaultValue: "Tags")
        for command in bindings.commands {
            let shortcut = bindings.shortcut(for: command)
            if showsModifiedOnly, shortcut == command.defaultShortcut { continue }
            if !query.isEmpty, command.title.range(of: query, options: [.caseInsensitive, .diacriticInsensitive]) == nil {
                continue
            }
            if let keyFilter, shortcut != keyFilter { continue }
            if command.group != currentGroup {
                currentGroup = command.group
                let note = command.group == tagsGroup
                    ? String(localized: "shortcuts.group.tags.note", defaultValue: "Work in the video grid")
                    : nil
                rows.append(.group(title: command.group, note: note))
            }
            rows.append(.command(command))
        }
        self.rows = rows
        tableView.reloadData()

        emptyLabel.isHidden = !rows.isEmpty
        if let keyFilter {
            emptyLabel.stringValue = String(
                localized: "shortcuts.noKeyMatch",
                defaultValue: "No command uses \(keyFilter.displayString)."
            )
        } else {
            emptyLabel.stringValue = String(localized: "shortcuts.noMatch", defaultValue: "No Matching Commands")
        }
        restoreButton.isEnabled = bindings.commands.contains { bindings.shortcut(for: $0) != $0.defaultShortcut }
        if statusResetTask == nil { showModifiedCount() }
    }

    private func showModifiedCount() {
        let count = bindings.commands.filter { bindings.shortcut(for: $0) != $0.defaultShortcut }.count
        statusLabel.textColor = .secondaryLabelColor
        statusLabel.stringValue = count == 0
            ? ""
            : String(localized: "shortcuts.modifiedCount", defaultValue: "\(count) changed")
    }

    private func showStatus(_ message: String, isError: Bool) {
        statusLabel.stringValue = message
        statusLabel.textColor = isError ? .systemRed : .secondaryLabelColor
        statusResetTask?.cancel()
        statusResetTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(5))
            guard !Task.isCancelled else { return }
            self?.statusResetTask = nil
            self?.showModifiedCount()
        }
    }

    // MARK: Recording

    /// Applies a recorded shortcut, or explains why the command can't have it. Returns whether recording
    /// ends; it goes on after a key that can't be used, so another can be pressed.
    private func record(_ shortcut: KeyShortcut, for command: ShortcutCommand) -> Bool {
        if let owner = bindings.reserved[shortcut] {
            NSSound.beep()
            showStatus(String(
                localized: "shortcuts.reserved",
                defaultValue: "\(shortcut.displayString) is used by “\(owner)” and can’t be changed."
            ), isError: true)
            return false
        }
        if shortcut.isReservedSingleKey {
            NSSound.beep()
            showStatus(String(
                localized: "shortcuts.gridKey",
                defaultValue: "\(shortcut.displayString) is used for browsing the video grid."
            ), isError: true)
            return false
        }
        if bindings.shortcut(for: command) == shortcut { return true }
        if let owner = bindings.command(using: shortcut, except: command.id) {
            confirmReplacement(of: owner, by: command, shortcut: shortcut)
            return true
        }
        store.set([(command, shortcut)])
        noteSingleKey(shortcut, for: command)
        return true
    }

    private func noteSingleKey(_ shortcut: KeyShortcut, for command: ShortcutCommand) {
        guard !shortcut.worksEverywhere, case .menu = command.kind else { return }
        showStatus(String(
            localized: "shortcuts.singleKeyNote",
            defaultValue: "Single-key shortcuts work when the video grid is focused."
        ), isError: false)
    }

    private func confirmReplacement(of owner: ShortcutCommand, by command: ShortcutCommand, shortcut: KeyShortcut) {
        let alert = NSAlert()
        alert.messageText = String(
            localized: "shortcuts.conflict.title",
            defaultValue: "\(shortcut.displayString) is used by “\(owner.title)”."
        )
        alert.informativeText = String(
            localized: "shortcuts.conflict.detail",
            defaultValue: "Replacing it leaves “\(owner.title)” without a shortcut."
        )
        alert.addButton(withTitle: String(localized: "shortcuts.conflict.replace", defaultValue: "Replace"))
        alert.addButton(withTitle: String(localized: "shortcuts.cancel", defaultValue: "Cancel"))
        guard let window = view.window else { return }
        alert.beginSheetModal(for: window) { [weak self] response in
            guard let self, response == .alertFirstButtonReturn else { return }
            store.set([(owner, nil), (command, shortcut)])
            noteSingleKey(shortcut, for: command)
        }
    }

    private func clearShortcut(for command: ShortcutCommand) {
        store.set([(command, nil)])
    }

    @objc private func resetRow(_ sender: NSButton) {
        guard rows.indices.contains(sender.tag), case let .command(command) = rows[sender.tag] else { return }
        var changes: [(ShortcutCommand, KeyShortcut?)] = [(command, command.defaultShortcut)]
        if let shortcut = command.defaultShortcut,
           let owner = bindings.command(using: shortcut, except: command.id) {
            changes.insert((owner, nil), at: 0)
            showStatus(String(
                localized: "shortcuts.removedFrom",
                defaultValue: "\(shortcut.displayString) was removed from “\(owner.title)”."
            ), isError: false)
        }
        store.set(changes)
    }

    @objc private func restoreAll() {
        guard let window = view.window else { return }
        let alert = NSAlert()
        alert.messageText = String(localized: "shortcuts.restoreAll.title", defaultValue: "Restore default shortcuts?")
        if bindings.commands.contains(where: { if case .tag = $0.kind { bindings.shortcut(for: $0) != nil } else { false } }) {
            alert.informativeText = String(
                localized: "shortcuts.restoreAll.detail",
                defaultValue: "Shortcuts for tags are removed."
            )
        }
        alert.addButton(withTitle: String(localized: "shortcuts.restoreAll.confirm", defaultValue: "Restore"))
        alert.addButton(withTitle: String(localized: "shortcuts.cancel", defaultValue: "Cancel"))
        alert.beginSheetModal(for: window) { [weak self] response in
            guard response == .alertFirstButtonReturn else { return }
            self?.store.resetAll()
        }
    }

    // MARK: Search and filter

    /// A row recording a shortcut stops before the rows are rebuilt under it.
    private func endRecordingInRows() {
        if recordingCommandID != nil, let recorder = view.window?.firstResponder as? ShortcutRecorderView,
           recorder !== keySearchRecorder {
            view.window?.makeFirstResponder(nil)
        }
        recordingCommandID = nil
    }

    @objc private func searchChanged() {
        searchText = searchField.stringValue
        reloadRows()
    }

    @objc private func filterChanged() {
        endRecordingInRows()
        showsModifiedOnly = filterControl.selectedSegment == 1
        reloadRows()
    }

    @objc private func toggleSearchMode() {
        setKeySearch(keySearchRecorder.isHidden)
    }

    private var isSearchingByShortcut: Bool { !keySearchRecorder.isHidden }

    private func updateSearchModeButton() {
        let byShortcut = isSearchingByShortcut
        let state = byShortcut
            ? String(localized: "shortcuts.searchingByKey", defaultValue: "Searching by shortcut")
            : String(localized: "shortcuts.searchingByName", defaultValue: "Searching by name")
        let next = byShortcut
            ? String(localized: "shortcuts.searchByName", defaultValue: "Search by Name")
            : String(localized: "shortcuts.searchByKey", defaultValue: "Search by Shortcut")
        searchModeButton.image = NSImage(systemSymbolName: byShortcut ? "keyboard" : "textformat", accessibilityDescription: state)
        searchModeButton.toolTip = next
        searchModeButton.setAccessibilityLabel(String(localized: "shortcuts.searchBy", defaultValue: "Search By"))
        searchModeButton.setAccessibilityValue(state)
    }

    private func setKeySearch(_ on: Bool) {
        searchField.isHidden = on
        keySearchRecorder.isHidden = !on
        keyFilter = nil
        keySearchRecorder.shortcut = nil
        if on {
            searchText = ""
            searchField.stringValue = ""
            keySearchRecorder.beginRecording()
        } else if view.window?.firstResponder === keySearchRecorder {
            view.window?.makeFirstResponder(searchField)
        }
        updateSearchModeButton()
        reloadRows()
    }

    // MARK: Table

    func numberOfRows(in tableView: NSTableView) -> Int { rows.count }

    func tableView(_ tableView: NSTableView, isGroupRow row: Int) -> Bool {
        if case .group = rows[row] { return true }
        return false
    }

    func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool { false }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        switch rows[row] {
        case let .group(title, note):
            return groupView(title: title, note: note)
        case let .command(command):
            switch tableColumn?.identifier {
            case Column.command: return commandView(command)
            case Column.defaultShortcut: return defaultView(command)
            case Column.current: return recorderView(command)
            case Column.reset: return resetView(command, row: row)
            default: return nil
            }
        }
    }

    private func groupView(title: String, note: String?) -> NSView {
        let label = NSTextField(labelWithString: title)
        label.font = .boldSystemFont(ofSize: NSFont.smallSystemFontSize)
        label.textColor = .secondaryLabelColor
        let stack = NSStackView(views: [label])
        stack.orientation = .horizontal
        stack.spacing = 8
        stack.edgeInsets = NSEdgeInsets(top: 0, left: 4, bottom: 0, right: 4)
        // The group row spans the whole table, which can be wider than what is in sight, so the note
        // follows the title instead of sitting at the far edge where it would be cut off.
        if let note {
            let noteLabel = NSTextField(labelWithString: note)
            noteLabel.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
            noteLabel.textColor = .tertiaryLabelColor
            noteLabel.lineBreakMode = .byTruncatingTail
            noteLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            stack.addArrangedSubview(noteLabel)
        }
        return stack
    }

    private func commandView(_ command: ShortcutCommand) -> NSView {
        let label = NSTextField(labelWithString: command.title)
        label.lineBreakMode = .byTruncatingTail
        label.toolTip = command.title
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let stack = NSStackView(views: [label])
        stack.orientation = .horizontal
        stack.spacing = 6
        if case .tag = command.kind {
            let swatch = NSImageView(image: TagColor.menuSwatch(for: command.tagColor, diameter: 9))
            stack.insertArrangedSubview(swatch, at: 0)
        }
        return stack
    }

    private func defaultView(_ command: ShortcutCommand) -> NSView {
        let label = NSTextField(labelWithString: command.defaultShortcut?.displayString
            ?? String(localized: "shortcuts.none", defaultValue: "None"))
        label.textColor = .secondaryLabelColor
        label.lineBreakMode = .byTruncatingTail
        let container = NSView()
        label.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(label)
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 4),
            label.trailingAnchor.constraint(lessThanOrEqualTo: container.trailingAnchor),
            label.centerYAnchor.constraint(equalTo: container.centerYAnchor),
        ])
        return container
    }

    private func recorderView(_ command: ShortcutCommand) -> NSView {
        let recorder = ShortcutRecorderView()
        recorder.placeholder = String(localized: "shortcuts.typeShortcut", defaultValue: "Type a Shortcut")
        recorder.emptyTitle = String(localized: "shortcuts.none", defaultValue: "None")
        recorder.shortcut = bindings.shortcut(for: command)
        recorder.isModified = bindings.shortcut(for: command) != command.defaultShortcut
        recorder.setAccessibilityLabel(command.title)
        recorder.onRecord = { [weak self] shortcut in
            self?.record(shortcut, for: command) ?? true
        }
        recorder.onClear = { [weak self] in self?.clearShortcut(for: command) }
        recorder.onBeginRecording = { [weak self] in self?.recordingCommandID = command.id }
        recorder.onEndRecording = { [weak self] _ in
            guard let self, recordingCommandID == command.id else { return }
            recordingCommandID = nil
            if needsReloadAfterRecording {
                needsReloadAfterRecording = false
                // After the recorder has finished handling its key press.
                DispatchQueue.main.async { [weak self] in
                    guard let self else { return }
                    // Another recorder may have started in the meantime; it reloads when it ends.
                    if recordingCommandID == nil { reloadRows() } else { needsReloadAfterRecording = true }
                }
            }
        }
        return recorder
    }

    private func resetView(_ command: ShortcutCommand, row: Int) -> NSView? {
        guard bindings.shortcut(for: command) != command.defaultShortcut else { return nil }
        let title = String(localized: "shortcuts.restoreDefault", defaultValue: "Restore Default")
        let button = NSButton(
            image: NSImage(systemSymbolName: "arrow.uturn.backward", accessibilityDescription: title) ?? NSImage(),
            target: self,
            action: #selector(resetRow(_:))
        )
        button.isBordered = false
        button.toolTip = title
        button.tag = row
        button.contentTintColor = .secondaryLabelColor
        return button
    }
}

/// Shows a shortcut, and records a new one when clicked: the next key press with its modifiers.
@MainActor
final class ShortcutRecorderView: NSView {
    var shortcut: KeyShortcut? { didSet { updateTitle() } }
    var isModified = false { didSet { updateTitle() } }
    var placeholder = "" { didSet { updateTitle() } }
    var emptyTitle = "" { didSet { updateTitle() } }
    /// The search-by-shortcut field: always drawn as a field, and it keeps recording after each key.
    var isSearchField = false {
        didSet {
            labelLeading.constant = isSearchField ? 10 : 6
            needsDisplay = true
        }
    }

    /// Returns whether recording ends.
    var onRecord: ((KeyShortcut) -> Bool)?
    var onClear: (() -> Void)?
    var onBeginRecording: (() -> Void)?
    /// Called with true when Escape cancelled recording.
    var onEndRecording: ((Bool) -> Void)?

    private let label = NSTextField(labelWithString: "")
    private lazy var labelLeading = label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 6)
    private lazy var labelTrailing = label.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -6)
    /// Room kept free at the end, for a control laid over the field.
    var trailingInset: CGFloat = 6 { didSet { labelTrailing.constant = -trailingInset } }
    private(set) var isRecording = false
    private var pressedModifiers: NSEvent.ModifierFlags = []
    private var isHovered = false

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        label.lineBreakMode = .byTruncatingTail
        label.translatesAutoresizingMaskIntoConstraints = false
        addSubview(label)
        NSLayoutConstraint.activate([
            labelLeading,
            labelTrailing,
            label.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        updateTitle()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var intrinsicContentSize: NSSize { NSSize(width: NSView.noIntrinsicMetric, height: 20) }
    override var acceptsFirstResponder: Bool { true }
    override var focusRingMaskBounds: NSRect { bounds }

    override func drawFocusRingMask() {
        let radius = isSearchField ? bounds.height / 2 : 5
        NSBezierPath(roundedRect: bounds.insetBy(dx: 1, dy: 1), xRadius: radius, yRadius: radius).fill()
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self))
    }

    override func mouseEntered(with event: NSEvent) { isHovered = true; needsDisplay = true }
    override func mouseExited(with event: NSEvent) { isHovered = false; needsDisplay = true }

    override func draw(_ dirtyRect: NSRect) {
        guard isRecording || isHovered || isSearchField else { return }
        // The search-by-shortcut field takes the capsule shape of the search field it stands in for.
        let radius = isSearchField ? bounds.height / 2 : 5
        let path = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: radius, yRadius: radius)
        NSColor.textBackgroundColor.setFill()
        path.fill()
        NSColor.separatorColor.setStroke()
        path.stroke()
    }

    override func mouseDown(with event: NSEvent) {
        if isRecording, !isSearchField {
            endRecording(cancelled: true)
        } else {
            beginRecording()
        }
    }

    override func accessibilityPerformPress() -> Bool {
        beginRecording()
        return true
    }

    func beginRecording() {
        guard let window, window.makeFirstResponder(self) else { return }
        isRecording = true
        pressedModifiers = []
        onBeginRecording?()
        updateTitle()
    }

    private func endRecording(cancelled: Bool) {
        guard isRecording else { return }
        isRecording = false
        pressedModifiers = []
        updateTitle()
        if window?.firstResponder === self { window?.makeFirstResponder(nil) }
        onEndRecording?(cancelled)
    }

    override func resignFirstResponder() -> Bool {
        if isRecording {
            isRecording = false
            pressedModifiers = []
            updateTitle()
            onEndRecording?(false)
        }
        return super.resignFirstResponder()
    }

    override func becomeFirstResponder() -> Bool {
        needsDisplay = true
        return super.becomeFirstResponder()
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard isRecording, window?.firstResponder === self else { return super.performKeyEquivalent(with: event) }
        keyDown(with: event)
        return true
    }

    override func flagsChanged(with event: NSEvent) {
        guard isRecording else { return super.flagsChanged(with: event) }
        pressedModifiers = event.modifierFlags.intersection(KeyShortcut.relevantModifiers)
        updateTitle()
    }

    override func keyDown(with event: NSEvent) {
        guard isRecording else {
            if event.keyCode == 49 || event.keyCode == 36 {
                beginRecording()
            } else {
                super.keyDown(with: event)
            }
            return
        }
        let modifiers = event.modifierFlags.intersection(KeyShortcut.relevantModifiers)
        if modifiers.isEmpty, event.keyCode == 53 {
            endRecording(cancelled: true)
            return
        }
        if modifiers.isEmpty, event.keyCode == 51 || event.keyCode == 117 {
            onClear?()
            if !isSearchField { endRecording(cancelled: false) }
            return
        }
        guard let shortcut = KeyShortcut(event: event) else { return }
        let ends = onRecord?(shortcut) ?? true
        pressedModifiers = []
        if ends, !isSearchField {
            endRecording(cancelled: false)
        } else {
            updateTitle()
        }
    }

    private func updateTitle() {
        let text: String
        let color: NSColor
        if isRecording, !pressedModifiers.isEmpty {
            text = KeyShortcut(key: "", modifiers: pressedModifiers).displayString
            color = .controlAccentColor
        } else if isRecording, !isSearchField || shortcut == nil {
            text = placeholder
            color = .placeholderTextColor
        } else if let shortcut {
            text = shortcut.displayString
            color = isModified ? .controlAccentColor : .labelColor
        } else {
            text = isSearchField ? placeholder : emptyTitle
            color = isSearchField ? .placeholderTextColor : .tertiaryLabelColor
        }
        label.stringValue = text
        label.textColor = color
        label.font = isModified && shortcut != nil && !isRecording
            ? .systemFont(ofSize: NSFont.systemFontSize, weight: .semibold)
            : .systemFont(ofSize: NSFont.systemFontSize)
        setAccessibilityValue(text)
        needsDisplay = true
    }
}

/// A search field that keeps room at its end for the search-mode icon laid over it.
final class ModeSearchFieldCell: NSSearchFieldCell {
    static let modeButtonWidth: CGFloat = 26

    override func searchTextRect(forBounds rect: NSRect) -> NSRect {
        var textRect = super.searchTextRect(forBounds: rect)
        textRect.size.width -= Self.modeButtonWidth
        return textRect
    }

    override func cancelButtonRect(forBounds rect: NSRect) -> NSRect {
        super.cancelButtonRect(forBounds: rect).offsetBy(dx: -Self.modeButtonWidth, dy: 0)
    }

    /// The standard bezel draws a ring outside the field's frame, which makes the field look taller than
    /// the segmented control beside it. This capsule stays inside the frame, as the shortcut field does.
    override func draw(withFrame cellFrame: NSRect, in controlView: NSView) {
        let path = Self.capsule(in: cellFrame.insetBy(dx: 0.5, dy: 0.5))
        NSColor.textBackgroundColor.setFill()
        path.fill()
        NSColor.separatorColor.setStroke()
        path.stroke()
        drawInterior(withFrame: cellFrame, in: controlView)
    }

    override func drawFocusRingMask(withFrame cellFrame: NSRect, in controlView: NSView) {
        Self.capsule(in: cellFrame).fill()
    }

    override func focusRingMaskBounds(forFrame cellFrame: NSRect, in controlView: NSView) -> NSRect {
        cellFrame
    }

    private static func capsule(in rect: NSRect) -> NSBezierPath {
        NSBezierPath(roundedRect: rect, xRadius: rect.height / 2, yRadius: rect.height / 2)
    }
}

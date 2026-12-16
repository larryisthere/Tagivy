import AppKit

/// The list under the toolbar search field: what the typed words can find, in groups.
/// The search field keeps the keyboard; the list only follows it.
@MainActor
final class LibrarySearchSuggestionsController: NSObject, NSTableViewDataSource, NSTableViewDelegate {
    struct Item {
        let suggestion: LibrarySearchSuggestion
        let title: String
        let image: NSImage?
        let tint: NSColor?
        var showsCount = true
    }

    struct Group {
        /// Nil for the first group, which needs no title.
        let title: String?
        let items: [Item]
    }

    private enum Row {
        case header(String)
        case item(Item, countIndex: Int)
    }

    private static let itemHeight: CGFloat = 26
    private static let headerHeight: CGFloat = 22
    private static let maximumVisibleHeight: CGFloat = 420
    private static let minimumWidth: CGFloat = 340
    private static let inset: CGFloat = 6

    /// The highlighted suggestion changed, by keyboard or pointer; nil when the list closes.
    var onHighlight: (LibrarySearchSuggestion?) -> Void = { _ in }
    /// A suggestion was clicked.
    var onChoose: (LibrarySearchSuggestion) -> Void = { _ in }
    /// The list closed, after its highlight was cleared.
    var onHide: () -> Void = {}

    private var rows: [Row] = []
    private var counts: [Int?] = []
    private lazy var panel = makePanel()
    private let tableView = SuggestionTableView()
    private let scrollView = NSScrollView()
    private weak var anchor: NSView?

    var isShown: Bool { panel.parent != nil && panel.isVisible }

    var highlighted: LibrarySearchSuggestion? {
        guard isShown, case let .item(item, _)? = row(at: tableView.selectedRow) else { return nil }
        return item.suggestion
    }

    /// Shows the groups under the view, with the first suggestion highlighted if `highlightsFirst`.
    func show(_ groups: [Group], below anchor: NSView, highlightsFirst: Bool = true) {
        // The table gets its column and data source with the panel.
        _ = panel
        rows = groups.filter { $0.items.isEmpty == false }.flatMap { group -> [Row] in
            (group.title.map { [Row.header($0)] } ?? []) + group.items.map { Row.item($0, countIndex: 0) }
        }
        var countIndex = 0
        rows = rows.map { row in
            guard case let .item(item, _) = row else { return row }
            defer { countIndex += 1 }
            return .item(item, countIndex: countIndex)
        }
        counts = Array(repeating: nil, count: countIndex)
        guard countIndex > 0, let window = anchor.window else {
            hide()
            return
        }
        self.anchor = anchor
        tableView.reloadData()
        place(below: anchor, in: window)
        if panel.parent !== window {
            panel.parent?.removeChildWindow(panel)
            window.addChildWindow(panel, ordered: .above)
        }
        panel.orderFront(nil)
        if highlightsFirst {
            select(rows.firstIndex { if case .item = $0 { true } else { false } })
        } else {
            tableView.deselectAll(nil)
            tableView.scrollRowToVisible(0)
        }
        // Reloading can keep the same row selected for a different suggestion, which posts no change.
        onHighlight(highlighted)
    }

    /// Result counts, in the order of the suggestions shown.
    func setCounts(_ newCounts: [Int?]) {
        guard newCounts.count == counts.count else { return }
        counts = newCounts
        tableView.reloadData(
            forRowIndexes: IndexSet(integersIn: 0..<rows.count),
            columnIndexes: IndexSet(integer: 0)
        )
    }

    func hide() {
        guard panel.parent != nil || panel.isVisible else { return }
        panel.parent?.removeChildWindow(panel)
        panel.orderOut(nil)
        rows = []
        tableView.reloadData()
        onHighlight(nil)
        onHide()
    }

    /// Moves the highlight to the next or previous suggestion, past group titles, stopping at the ends.
    func moveHighlight(by step: Int) {
        guard isShown else { return }
        var index = tableView.selectedRow
        repeat {
            index += step
        } while rows.indices.contains(index) && isHeader(index)
        guard rows.indices.contains(index) else { return }
        select(index)
    }

    private func select(_ index: Int?) {
        guard let index else { return }
        tableView.selectRowIndexes(IndexSet(integer: index), byExtendingSelection: false)
        tableView.scrollRowToVisible(index)
    }

    private func row(at index: Int) -> Row? {
        rows.indices.contains(index) ? rows[index] : nil
    }

    private func isHeader(_ index: Int) -> Bool {
        if case .header = rows[index] { return true }
        return false
    }

    private func place(below anchor: NSView, in window: NSWindow) {
        let anchorFrame = window.convertToScreen(anchor.convert(anchor.bounds, to: nil))
        let height = min(
            rows.indices.reduce(0) { $0 + (isHeader($1) ? Self.headerHeight : Self.itemHeight) } + Self.inset * 2,
            Self.maximumVisibleHeight
        )
        let width = max(anchorFrame.width, Self.minimumWidth)
        var origin = NSPoint(x: anchorFrame.minX, y: anchorFrame.minY - 6 - height)
        if let screen = window.screen?.visibleFrame {
            origin.x = min(max(origin.x, screen.minX), screen.maxX - width)
        }
        panel.setFrame(NSRect(origin: origin, size: NSSize(width: width, height: height)), display: true)
    }

    private func makePanel() -> NSPanel {
        let panel = SuggestionPanel(
            contentRect: NSRect(x: 0, y: 0, width: Self.minimumWidth, height: 100),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: true
        )
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.hidesOnDeactivate = true
        panel.animationBehavior = .utilityWindow

        let background = NSVisualEffectView()
        background.material = .menu
        background.blendingMode = .behindWindow
        background.state = .active
        background.wantsLayer = true
        background.layer?.cornerRadius = 10
        background.layer?.masksToBounds = true
        panel.contentView = background

        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("Suggestion"))
        tableView.addTableColumn(column)
        tableView.headerView = nil
        tableView.style = .plain
        tableView.backgroundColor = .clear
        tableView.intercellSpacing = .zero
        tableView.selectionHighlightStyle = .regular
        tableView.allowsEmptySelection = true
        tableView.refusesFirstResponder = true
        tableView.dataSource = self
        tableView.delegate = self
        tableView.target = self
        tableView.action = #selector(rowClicked)

        scrollView.documentView = tableView
        scrollView.drawsBackground = false
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.contentInsets = NSEdgeInsets(top: Self.inset, left: 0, bottom: Self.inset, right: 0)
        scrollView.automaticallyAdjustsContentInsets = false
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        background.addSubview(scrollView)
        NSLayoutConstraint.activate([
            scrollView.leadingAnchor.constraint(equalTo: background.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: background.trailingAnchor),
            scrollView.topAnchor.constraint(equalTo: background.topAnchor),
            scrollView.bottomAnchor.constraint(equalTo: background.bottomAnchor),
        ])
        return panel
    }

    @objc private func rowClicked() {
        guard case let .item(item, _)? = row(at: tableView.clickedRow) else { return }
        onChoose(item.suggestion)
    }

    // MARK: NSTableViewDataSource, NSTableViewDelegate

    func numberOfRows(in tableView: NSTableView) -> Int { rows.count }

    func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
        isHeader(row) ? Self.headerHeight : Self.itemHeight
    }

    func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool {
        isHeader(row) == false
    }

    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
        SuggestionRowView()
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        switch rows[row] {
        case let .header(title):
            let label = NSTextField(labelWithString: title)
            label.font = .systemFont(ofSize: NSFont.smallSystemFontSize, weight: .semibold)
            label.textColor = .secondaryLabelColor
            return padded(label, leading: 12)
        case let .item(item, countIndex):
            return SuggestionCellView(
                item: item,
                count: item.showsCount && counts.indices.contains(countIndex) ? counts[countIndex] : nil
            )
        }
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        onHighlight(highlighted)
    }

    private func padded(_ label: NSTextField, leading: CGFloat) -> NSView {
        let container = NSView()
        label.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(label)
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: leading),
            label.trailingAnchor.constraint(lessThanOrEqualTo: container.trailingAnchor, constant: -12),
            label.bottomAnchor.constraint(equalTo: container.bottomAnchor, constant: -3),
        ])
        return container
    }
}

/// Never takes the keyboard from the search field.
private final class SuggestionPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

/// A click works on the first press although the list's window is never key.
private final class SuggestionTableView: NSTableView {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

/// The highlighted row uses the accent color, as a menu's does, though its window is not key.
private final class SuggestionRowView: NSTableRowView {
    override var isEmphasized: Bool {
        get { true }
        set {}
    }

    override func drawSelection(in dirtyRect: NSRect) {
        NSColor.selectedContentBackgroundColor.setFill()
        NSBezierPath(roundedRect: bounds.insetBy(dx: 6, dy: 1), xRadius: 5, yRadius: 5).fill()
    }

    override var interiorBackgroundStyle: NSView.BackgroundStyle {
        isSelected ? .emphasized : .normal
    }
}

private final class SuggestionCellView: NSTableCellView {
    init(item: LibrarySearchSuggestionsController.Item, count: Int?) {
        super.init(frame: .zero)
        let icon = NSImageView(image: item.image ?? NSImage())
        icon.contentTintColor = item.tint
        icon.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 13, weight: .regular)
        let title = NSTextField(labelWithString: item.title)
        title.lineBreakMode = .byTruncatingMiddle
        title.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let countLabel = NSTextField(labelWithString: count.map { $0.formatted() } ?? "")
        countLabel.textColor = .secondaryLabelColor
        countLabel.font = .monospacedDigitSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)
        countLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
        imageView = icon
        textField = title
        for view in [icon, title, countLabel] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        NSLayoutConstraint.activate([
            icon.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 14),
            icon.centerYAnchor.constraint(equalTo: centerYAnchor),
            icon.widthAnchor.constraint(equalToConstant: 18),
            title.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 6),
            title.centerYAnchor.constraint(equalTo: centerYAnchor),
            countLabel.leadingAnchor.constraint(greaterThanOrEqualTo: title.trailingAnchor, constant: 8),
            countLabel.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -14),
            countLabel.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
        self.countLabel = countLabel
    }

    private var countLabel: NSTextField?

    override var backgroundStyle: NSView.BackgroundStyle {
        didSet {
            let emphasized = backgroundStyle == .emphasized
            countLabel?.textColor = emphasized ? .alternateSelectedControlTextColor : .secondaryLabelColor
            textField?.textColor = emphasized ? .alternateSelectedControlTextColor : .labelColor
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
}

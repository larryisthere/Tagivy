import AppKit

struct LibraryRuleBarContext {
    let scopeTitle: String?
    let temporarySearch: String
    var rule: LibraryQueryRule
    let presetSort: LibraryVideoSort?
    var defaultSort: LibraryVideoSort = .standard
    let tags: [TagRecord]
    let collection: CollectionRecord?
    let isDirty: Bool
    let canSaveAsSmartCollection: Bool
    var grouping: VideoGroupingPreference

    var hasUserAddedConditions: Bool {
        temporarySearch.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
            || rule.sort != defaultSort
            || ruleWithoutSort.isStandard == false
    }

    private var ruleWithoutSort: LibraryQueryRule {
        var rule = rule
        rule.sort = .standard
        return rule
    }

    var canSaveRuleAsSmartCollection: Bool {
        hasUserAddedConditions && canSaveAsSmartCollection
    }
}

@MainActor
final class LibraryRuleBarViewController: NSViewController, NSPopoverDelegate, NSMenuDelegate {
    var onRuleChanged: ((LibraryQueryRule) -> Void)?
    var onClearTemporarySearch: (() -> Void)?
    var onClearRules: (() -> Void)?
    var onSaveAs: (() -> Void)?
    var onRevert: (() -> Void)?
    var onUpdate: (() -> Void)?
    var onGroupingChanged: ((VideoGroupingPreference) -> Void)?
    /// The codecs of the library's videos, which a codec filter offers.
    var loadVideoCodecTags: (() async -> [String])?

    private var context = LibraryRuleBarContext(
        scopeTitle: nil,
        temporarySearch: "",
        rule: .standard,
        presetSort: nil,
        tags: [],
        collection: nil,
        isDirty: false,
        canSaveAsSmartCollection: true,
        grouping: .standard
    )
    private let chipStack = NSStackView()
    private let actionStack = NSStackView()
    private weak var addFilterButton: NSButton?
    private weak var sortButton: NSButton?
    private weak var groupingButton: NSButton?
    private weak var matchModeButton: NSButton?
    /// The tag conditions' relationship buttons, left to right.
    private var tagOperatorButtons: [NSButton] = []
    /// The chips that open an editor, left to right, with their remove buttons.
    private var editableChips: [(edit: NSButton, remove: NSButton)] = []
    /// The chip whose editor is open.
    private weak var activeEditorAnchor: NSView?
    private var showsNextEditorWithoutAnimation = false

    func refreshShortcutHints() {
        guard isViewLoaded, activePopover == nil else { return }
        render()
    }

    /// The title, with the shortcut of the menu command that does the same, which has none by default.
    private static func toolTip(_ title: String, action: Selector) -> String {
        let shortcut = ShortcutHints.text(for: action, default: "")
        return ToolbarShortcutHint.toolTip(label: title, shortcut: shortcut?.isEmpty == false ? shortcut : nil)
    }

    private static func addFilterToolTip() -> String {
        guard let shortcut = ShortcutHints.text(for: #selector(MainMenuActions.presentAddFilterMenu), default: "⇧⌘F") else {
            return String(localized: "filter.addTooltip", defaultValue: "Add Filter Condition")
        }
        return String(localized: "filter.addShortcutTooltip", defaultValue: "Add Filter Condition (\(shortcut))")
    }
    private var activePopover: NSPopover?
    /// A menu command, which acts once the editor it closed is gone.
    private var actionAfterPopoverCloses: (() -> Void)?
    private weak var activeEditor: LibraryRuleEditorViewController?
    private var videoCodecTags: [String] = []
    private weak var codecSubmenu: NSMenu?

    override func loadView() {
        let root = RuleBarBackgroundView()

        chipStack.translatesAutoresizingMaskIntoConstraints = false
        chipStack.orientation = .horizontal
        chipStack.alignment = .centerY
        chipStack.spacing = 6

        let scrollView = NSScrollView()
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.hasHorizontalScroller = false
        scrollView.hasVerticalScroller = false
        scrollView.autohidesScrollers = true
        scrollView.drawsBackground = false
        scrollView.documentView = chipStack

        actionStack.translatesAutoresizingMaskIntoConstraints = false
        actionStack.orientation = .horizontal
        actionStack.alignment = .centerY
        actionStack.spacing = 2

        let separator = NSBox()
        separator.translatesAutoresizingMaskIntoConstraints = false
        separator.boxType = .separator

        root.addSubview(scrollView)
        root.addSubview(actionStack)
        root.addSubview(separator)
        NSLayoutConstraint.activate([
            scrollView.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 10),
            scrollView.topAnchor.constraint(equalTo: root.topAnchor),
            scrollView.bottomAnchor.constraint(equalTo: separator.topAnchor),
            scrollView.trailingAnchor.constraint(equalTo: actionStack.leadingAnchor, constant: -8),
            chipStack.leadingAnchor.constraint(equalTo: scrollView.contentView.leadingAnchor),
            chipStack.topAnchor.constraint(equalTo: scrollView.contentView.topAnchor),
            chipStack.bottomAnchor.constraint(equalTo: scrollView.contentView.bottomAnchor),
            chipStack.heightAnchor.constraint(equalTo: scrollView.contentView.heightAnchor),
            chipStack.widthAnchor.constraint(greaterThanOrEqualTo: scrollView.contentView.widthAnchor),
            actionStack.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -8),
            actionStack.centerYAnchor.constraint(equalTo: scrollView.centerYAnchor),
            separator.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            separator.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            separator.bottomAnchor.constraint(equalTo: root.bottomAnchor),
        ])
        view = root
        render()
    }

    func configure(_ context: LibraryRuleBarContext) {
        self.context = context
        guard activePopover?.isShown != true else { return }
        if isViewLoaded { render() }
    }

    func popoverDidClose(_ notification: Notification) {
        activePopover = nil
        let rule = context.rule.removingUnboundedRanges()
        if rule != context.rule {
            context.rule = rule
            onRuleChanged?(rule)
        }
        render()
        if let action = actionAfterPopoverCloses {
            actionAfterPopoverCloses = nil
            view.layoutSubtreeIfNeeded()
            DispatchQueue.main.async(execute: action)
        }
    }

    private func render() {
        chipStack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        actionStack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        sortButton = nil
        groupingButton = nil
        matchModeButton = nil
        tagOperatorButtons = []
        editableChips = []

        let heading = NSTextField(labelWithString: context.collection?.name
            ?? String(localized: "filter.heading", defaultValue: "Filter"))
        heading.font = .systemFont(ofSize: 11, weight: .semibold)
        heading.textColor = .secondaryLabelColor
        chipStack.addArrangedSubview(heading)

        var hasPreviousRule = false
        if let scopeTitle = context.scopeTitle {
            addConnectorIfNeeded(hasPreviousRule)
            chipStack.addArrangedSubview(staticChip(
                String(localized: "filter.scope", defaultValue: "Scope: \(scopeTitle)")
            ))
            hasPreviousRule = true
        }
        if context.temporarySearch.isEmpty == false {
            addConnectorIfNeeded(hasPreviousRule)
            chipStack.addArrangedSubview(removableChip(
                String(
                    localized: "filter.filenameContains",
                    defaultValue: "Filename contains “\(context.temporarySearch)”"
                ),
                action: #selector(clearTemporarySearch)
            ))
            hasPreviousRule = true
        }
        if context.rule.requiredTagIDs.isEmpty == false {
            addConnectorIfNeeded(hasPreviousRule)
            chipStack.addArrangedSubview(removableEditableChip(
                requiredTagsLabel(),
                editAction: #selector(editRequiredTags(_:)),
                removeAction: #selector(removeRequiredTags)
            ))
            hasPreviousRule = true
        }
        for (index, condition) in context.rule.requiredConditions.enumerated() {
            addConnectorIfNeeded(hasPreviousRule)
            let conditionView = removableEditableChip(
                conditionLabel(condition),
                tag: index,
                editAction: #selector(editRequiredCondition(_:)),
                removeAction: #selector(removeRequiredCondition(_:)),
                tagOperatorAction: #selector(showRequiredTagOperatorMenu(_:)),
                condition: condition
            )
            chipStack.addArrangedSubview(conditionView)
            hasPreviousRule = true
        }
        for (index, filenameRule) in context.rule.filenameContains.enumerated() {
            addConnectorIfNeeded(hasPreviousRule)
            let filenameView = removableEditableChip(
                String(
                    localized: "filter.filenameContains",
                    defaultValue: "Filename contains “\(filenameRule)”"
                ),
                tag: index,
                editAction: #selector(editFilename(_:)),
                removeAction: #selector(removeFilename(_:))
            )
            chipStack.addArrangedSubview(filenameView)
            hasPreviousRule = true
        }
        if context.rule.conditions.isEmpty == false {
            addConnectorIfNeeded(hasPreviousRule)
            let matchButton = chipButton(matchModeLabel(), style: .plain)
            matchButton.target = self
            matchButton.action = #selector(showMatchModeMenu(_:))
            matchButton.setAccessibilityRole(.popUpButton)
            matchButton.toolTip = Self.toolTip(
                String(localized: "menu.changeMatchCondition", defaultValue: "Change Match Condition"),
                action: #selector(MainMenuActions.changeMatchCondition)
            )
            matchModeButton = matchButton
            chipStack.addArrangedSubview(matchButton)
            for (index, condition) in context.rule.conditions.enumerated() {
                let conditionView = removableEditableChip(
                    conditionLabel(condition),
                    tag: index,
                    editAction: #selector(editCondition(_:)),
                    removeAction: #selector(removeCondition(_:)),
                    tagOperatorAction: #selector(showConditionTagOperatorMenu(_:)),
                    condition: condition
                )
                conditionView.setAccessibilityIdentifier("filter.condition.\(index)")
                chipStack.addArrangedSubview(conditionView)
            }
        }

        let addFilterTitle = String(
            localized: "filter.add",
            defaultValue: "Add Filter Condition"
        )
        let hasVisibleFilterCondition = context.scopeTitle != nil
            || context.temporarySearch.isEmpty == false
            || context.rule.requiredTagIDs.isEmpty == false
            || context.rule.requiredConditions.isEmpty == false
            || context.rule.filenameContains.isEmpty == false
            || context.rule.conditions.isEmpty == false
        let addFilter: NSButton
        if hasVisibleFilterCondition {
            addFilter = actionIconButton(
                symbolName: "line.3.horizontal.decrease.circle",
                title: addFilterTitle,
                action: #selector(showAddFilterMenu(_:))
            )
        } else {
            addFilter = chipButton(addFilterTitle, style: .add)
            addFilter.target = self
            addFilter.action = #selector(showAddFilterMenu(_:))
            addFilter.setAccessibilityLabel(addFilterTitle)
        }
        addFilter.toolTip = Self.addFilterToolTip()
        addFilterButton = addFilter
        chipStack.addArrangedSubview(addFilter)

        let divider = NSBox()
        divider.boxType = .separator
        divider.translatesAutoresizingMaskIntoConstraints = false
        divider.widthAnchor.constraint(equalToConstant: 1).isActive = true
        divider.heightAnchor.constraint(equalToConstant: 22).isActive = true
        chipStack.addArrangedSubview(divider)

        if let presetSort = context.presetSort {
            chipStack.addArrangedSubview(staticChip(sortLabel(presetSort)))
        } else if context.rule.sort == context.defaultSort {
            let addSortTitle = String(localized: "filter.addSort", defaultValue: "Add Sort")
            let addSort = chipButton(addSortTitle, style: .add)
            addSort.target = self
            addSort.action = #selector(showSortMenu(_:))
            addSort.toolTip = Self.toolTip(addSortTitle, action: #selector(MainMenuActions.presentAddSortMenu))
            addSort.setAccessibilityLabel(addSortTitle)
            sortButton = addSort
            chipStack.addArrangedSubview(addSort)
        } else {
            let sortButton = chipButton(sortLabel())
            sortButton.target = self
            sortButton.action = #selector(showSortMenu(_:))
            self.sortButton = sortButton
            chipStack.addArrangedSubview(removableChipView(
                mainButton: sortButton,
                removeAction: #selector(removeSort)
            ))
        }

        let groupingDivider = NSBox()
        groupingDivider.boxType = .separator
        groupingDivider.translatesAutoresizingMaskIntoConstraints = false
        groupingDivider.widthAnchor.constraint(equalToConstant: 1).isActive = true
        groupingDivider.heightAnchor.constraint(equalToConstant: 22).isActive = true
        chipStack.addArrangedSubview(groupingDivider)

        let groupingButton = chipButton(
            groupingLabel(),
            style: context.grouping.key == .none ? .add : .plain
        )
        groupingButton.target = self
        groupingButton.action = #selector(showGroupingMenu(_:))
        groupingButton.toolTip = Self.toolTip(groupingTooltip(), action: #selector(MainMenuActions.presentAddGroupingMenu))
        groupingButton.setAccessibilityLabel(groupingTooltip())
        self.groupingButton = groupingButton
        if context.grouping.key == .none {
            chipStack.addArrangedSubview(groupingButton)
        } else {
            chipStack.addArrangedSubview(removableChipView(
                mainButton: groupingButton,
                removeAction: #selector(removeGrouping),
                appearance: .accent,
                removeTitle: String(localized: "grouping.clear", defaultValue: "Clear Grouping")
            ))
        }

        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        spacer.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        chipStack.addArrangedSubview(spacer)

        renderActions()
    }

    private func renderActions() {
        if context.collection != nil, context.isDirty {
            let status = NSTextField(
                labelWithString: String(localized: "filter.modified", defaultValue: "Rule Modified")
            )
            status.font = .systemFont(ofSize: 11)
            status.textColor = .systemOrange
            actionStack.addArrangedSubview(status)
            actionStack.addArrangedSubview(actionButton(
                String(localized: "filter.revert", defaultValue: "Revert"),
                action: #selector(revertRule)
            ))
            actionStack.addArrangedSubview(actionButton(
                String(localized: "filter.saveAs", defaultValue: "Save As…"),
                action: #selector(saveAs)
            ))
            actionStack.addArrangedSubview(actionButton(
                String(localized: "filter.update", defaultValue: "Update"),
                action: #selector(updateRule)
            ))
        } else if context.collection == nil {
            let clearTitle = String(
                localized: "filter.clearTooltip",
                defaultValue: "Clear search, filters, and sort"
            )
            let clear = actionIconButton(
                symbolName: "xmark.circle",
                title: clearTitle,
                action: #selector(clearRules)
            )
            clear.toolTip = Self.toolTip(clearTitle, action: #selector(MainMenuActions.clearSearchFiltersAndSort))
            clear.isEnabled = context.hasUserAddedConditions
            let saveTitle = String(localized: "action.save", defaultValue: "Save")
            let saveDescription = String(
                localized: "filter.saveSmartCollection",
                defaultValue: "Save as Smart Collection…"
            )
            let save = actionButton(saveTitle, action: #selector(saveAs))
            save.toolTip = saveDescription
            save.setAccessibilityLabel(saveDescription)
            save.isEnabled = context.canSaveRuleAsSmartCollection
            if context.canSaveAsSmartCollection == false {
                save.toolTip = String(
                    localized: "filter.unavailableCannotSave",
                    defaultValue: "Unavailable status cannot be saved as a smart collection."
                )
            }
            actionStack.addArrangedSubview(clear)
            actionStack.addArrangedSubview(save)
        }
    }

    private func chipButton(
        _ title: String,
        style: RuleBarButton.Style = .plain,
        showsMenuIndicator: Bool = false
    ) -> RuleBarButton {
        let button = RuleBarButton(title: title, style: style, showsMenuIndicator: showsMenuIndicator)
        button.setContentHuggingPriority(.required, for: .horizontal)
        return button
    }

    private func actionButton(_ title: String, action: Selector) -> NSButton {
        let button = RuleBarButton(title: title, style: .link)
        button.target = self
        button.action = action
        return button
    }

    private func actionIconButton(
        symbolName: String,
        title: String,
        action: Selector
    ) -> NSButton {
        let image = NSImage(
            systemSymbolName: symbolName,
            accessibilityDescription: title
        ) ?? NSImage()
        let button = RuleBarActionIconButton(image: image)
        button.target = self
        button.action = action
        button.toolTip = title
        button.setAccessibilityLabel(title)
        return button
    }

    private func staticChip(_ title: String) -> NSView {
        let label = NSTextField(labelWithString: title)
        label.font = .systemFont(ofSize: 11)
        label.textColor = .secondaryLabelColor
        return RuleBarChipContainer(contentView: label)
    }

    private func removableChip(_ title: String, action: Selector) -> NSView {
        removableChipView(
            mainButton: chipButton(title),
            removeAction: action
        )
    }

    /// A tag condition splits into its relationship, which pops a menu to switch it in one step, and
    /// its tags, which open the editor.
    private func removableEditableChip(
        _ title: String,
        tag: Int? = nil,
        editAction: Selector,
        removeAction: Selector,
        tagOperatorAction: Selector? = nil,
        condition: LibraryFilterCondition? = nil
    ) -> NSView {
        var relationshipButton: NSButton?
        var buttonTitle = title
        if let tagOperatorAction, case let .tags(tagOperator, tagIDs) = condition {
            let relationship = chipButton(tagOperator.chipTitle, showsMenuIndicator: true)
            if let tag { relationship.tag = tag }
            relationship.target = self
            relationship.action = tagOperatorAction
            relationship.toolTip = Self.toolTip(
                String(localized: "filter.changeRelationship", defaultValue: "Change Relationship"),
                action: #selector(MainMenuActions.changeTagRelationship)
            )
            relationship.setAccessibilityRole(.popUpButton)
            relationship.setAccessibilityLabel(tagOperator.chipTitle)
            relationshipButton = relationship
            tagOperatorButtons.append(relationship)
            buttonTitle = joinedTagNames(tagIDs)
        }
        let button = chipButton(buttonTitle)
        if let tag { button.tag = tag }
        button.target = self
        button.action = editAction
        if relationshipButton != nil {
            button.toolTip = title
            button.setAccessibilityLabel(title)
        }
        let view = removableChipParts(
            leadingButton: relationshipButton,
            mainButton: button,
            removeAction: removeAction,
            tag: tag
        )
        editableChips.append((edit: button, remove: view.remove))
        return view.chip
    }

    private func removableChipView(
        leadingButton: NSButton? = nil,
        mainButton: NSButton,
        removeAction: Selector,
        tag: Int? = nil,
        appearance: RuleBarChipContainer.Appearance = .neutral,
        removeTitle: String = String(localized: "filter.remove", defaultValue: "Remove")
    ) -> NSView {
        removableChipParts(
            leadingButton: leadingButton,
            mainButton: mainButton,
            removeAction: removeAction,
            tag: tag,
            appearance: appearance,
            removeTitle: removeTitle
        ).chip
    }

    private func removableChipParts(
        leadingButton: NSButton? = nil,
        mainButton: NSButton,
        removeAction: Selector,
        tag: Int? = nil,
        appearance: RuleBarChipContainer.Appearance = .neutral,
        removeTitle: String = String(localized: "filter.remove", defaultValue: "Remove")
    ) -> (chip: NSView, remove: NSButton) {
        let remove = RuleBarIconButton(
            image: NSImage(
                systemSymbolName: "xmark",
                accessibilityDescription: removeTitle
            ) ?? NSImage()
        )
        if let tag { remove.tag = tag }
        remove.target = self
        remove.action = removeAction
        remove.toolTip = removeTitle
        remove.setAccessibilityLabel(removeTitle)
        let stack = NSStackView(views: [leadingButton, mainButton, remove].compactMap { $0 })
        stack.orientation = .horizontal
        stack.alignment = .centerY
        stack.spacing = 0
        return (RuleBarChipContainer(contentView: stack, appearance: appearance), remove)
    }

    private func addConnectorIfNeeded(_ needed: Bool) {
        guard needed else { return }
        let label = NSTextField(
            labelWithString: String(localized: "filter.and", defaultValue: "and")
        )
        label.font = .systemFont(ofSize: 11)
        label.textColor = .secondaryLabelColor
        chipStack.addArrangedSubview(label)
    }

    private func tagName(_ id: String) -> String {
        context.tags.first(where: { $0.id == id })?.name
            ?? String(localized: "filter.deletedTag", defaultValue: "Deleted Tag")
    }

    private func requiredTagsLabel() -> String {
        let names = joinedTagNames(context.rule.requiredTagIDs)
        return String(localized: "filter.requiredTags", defaultValue: "Tags include \(names)")
    }

    private func matchModeLabel() -> String {
        context.rule.matchMode == .all
            ? String(localized: "filter.matchAll", defaultValue: "Match All Conditions")
            : String(localized: "filter.matchAny", defaultValue: "Match Any Condition")
    }

    private func conditionLabel(_ condition: LibraryFilterCondition) -> String {
        switch condition {
        case let .tags(tagOperator, tagIDs):
            let names = joinedTagNames(tagIDs)
            switch tagOperator {
            case .all:
                return String(localized: "filter.tagsAll", defaultValue: "Tags include all: \(names)")
            case .any:
                return String(localized: "filter.tagsAny", defaultValue: "Tags include any: \(names)")
            case .exclude:
                return String(localized: "filter.tagsExclude", defaultValue: "Exclude tags: \(names)")
            }
        case .untagged:
            return String(localized: "filter.untagged", defaultValue: "Untagged")
        case let .addedWithinDays(days):
            return String(localized: "filter.addedDays", defaultValue: "Added in last \(days) days")
        case let .createdWithinDays(days):
            return String(localized: "filter.createdDays", defaultValue: "Created in last \(days) days")
        case .durationRange, .fileSizeRange, .resolutionTierRange, .frameRateRange:
            return NumericConditionKind.label(for: condition) ?? ""
        case let .orientation(orientation):
            return orientation.title
        case let .videoCodec(tag):
            let name = VideoCodec.name(tag: tag) ?? tag
            return String(localized: "filter.codecIs", defaultValue: "Codec: \(name)")
        }
    }

    private func joinedTagNames(_ tagIDs: [String]) -> String {
        ListFormatter.localizedString(byJoining: tagIDs.map(tagName))
    }

    private func sortLabel() -> String {
        sortLabel(context.rule.sort)
    }

    private func sortLabel(_ sort: LibraryVideoSort) -> String {
        guard sort != context.defaultSort else {
            return String(localized: "filter.addSort", defaultValue: "Add Sort")
        }
        let key = sort.key.title
        let direction = sort.directionTitle
        return String(localized: "filter.sortSummary", defaultValue: "Sort: \(key) · \(direction)")
    }

    private func groupingLabel() -> String {
        guard context.grouping.key != .none else {
            return String(localized: "grouping.add", defaultValue: "Add Grouping")
        }
        let key = context.grouping.key.title
        return String(localized: "grouping.summary", defaultValue: "Group: \(key)")
    }

    private func groupingTooltip() -> String {
        guard context.grouping.key != .none else {
            return String(localized: "grouping.add", defaultValue: "Add Grouping")
        }
        let key = context.grouping.key.title
        guard context.grouping.key.hasDirection else {
            return String(localized: "grouping.summary", defaultValue: "Group: \(key)")
        }
        let direction = context.grouping.directionTitle
        return String(localized: "grouping.tooltip", defaultValue: "Group by \(key), \(direction)")
    }

    private func mutateRule(_ mutation: (inout LibraryQueryRule) -> Void) {
        activePopover?.close()
        mutation(&context.rule)
        context.rule = context.rule.normalized()
        onRuleChanged?(context.rule)
        render()
    }

    func presentAddFilterMenu() {
        popUpMenu(of: \.addFilterButton) { $0.showAddFilterMenu($1) }
    }

    func presentAddSortMenu() {
        popUpMenu(of: \.sortButton) { $0.showSortMenu($1) }
    }

    func presentAddGroupingMenu() {
        popUpMenu(of: \.groupingButton) { $0.showGroupingMenu($1) }
    }

    /// The relationship menu of the first tag condition; the command's shortcut, pressed again in the menu,
    /// moves on to the next one, left to right.
    func presentTagRelationshipMenu() {
        popUpTagOperatorMenu(at: 0)
    }

    private func popUpTagOperatorMenu(at index: Int) {
        popUpMenu(of: \.tagOperatorButtons, at: index) { _, button in
            _ = button.sendAction(button.action, to: button.target)
        }
    }

    @objc private func showNextTagOperatorMenu(_ sender: NSMenuItem) {
        guard let button = sender.representedObject as? NSButton,
              let index = tagOperatorButtons.firstIndex(where: { $0 === button }) else { return }
        // The menu is still closing; the next one pops up once it is gone.
        DispatchQueue.main.async { [weak self] in
            guard let self, self.tagOperatorButtons.isEmpty == false else { return }
            self.popUpTagOperatorMenu(at: (index + 1) % self.tagOperatorButtons.count)
        }
    }

    var canChangeMatchCondition: Bool {
        isViewLoaded && matchModeButton != nil
    }

    func presentMatchConditionMenu() {
        popUpMenu(of: \.matchModeButton) { $0.showMatchModeMenu($1) }
    }

    var canEditFilterCondition: Bool {
        isViewLoaded && editableChips.isEmpty == false
    }

    /// Opens the first condition's editor, or with one open, the next one's, left to right.
    func editNextFilterCondition() {
        loadViewIfNeeded()
        let next = activeEditorChipIndex.map { $0 + 1 } ?? 0
        let chipCount = editableChips.count
        // Moving from one editor to the next replaces it at once rather than animating out and in.
        if let activePopover {
            activePopover.animates = false
            showsNextEditorWithoutAnimation = true
        }
        afterClosingEditor { [weak self] in
            guard let self else { return }
            defer { self.showsNextEditorWithoutAnimation = false }
            guard self.editableChips.isEmpty == false else { return }
            // Closing drops a range left open at both ends, which moves the chips after it.
            let removedCount = chipCount - self.editableChips.count
            let button = self.editableChips[max(0, next - removedCount) % self.editableChips.count].edit
            guard button.isEnabled else { return }
            button.scrollToVisible(button.bounds)
            _ = button.sendAction(button.action, to: button.target)
        }
    }

    var isEditingFilterCondition: Bool {
        activePopover != nil
    }

    var canRemoveFilterCondition: Bool {
        isViewLoaded && activeEditorChipIndex != nil
    }

    /// Removes the condition whose editor is open.
    func removeEditedFilterCondition() {
        guard let index = activeEditorChipIndex else { return }
        let chipCount = editableChips.count
        afterClosingEditor { [weak self] in
            // Closing drops a range left open at both ends, so the condition can be gone already and the
            // chips after it moved.
            guard let self, self.editableChips.count == chipCount else { return }
            let remove = self.editableChips[index].remove
            _ = remove.sendAction(remove.action, to: remove.target)
        }
    }

    private var activeEditorChipIndex: Int? {
        guard activePopover != nil, let activeEditorAnchor else { return nil }
        return editableChips.firstIndex { $0.edit === activeEditorAnchor }
    }

    func clearSearchFiltersAndSort() {
        guard context.collection == nil, context.hasUserAddedConditions else { return }
        afterClosingEditor { [weak self] in self?.onClearRules?() }
    }

    private func popUpMenu(
        of buttons: KeyPath<LibraryRuleBarViewController, [NSButton]>,
        at index: Int,
        _ show: @escaping (LibraryRuleBarViewController, NSButton) -> Void
    ) {
        loadViewIfNeeded()
        afterClosingEditor { [weak self] in
            guard let self, self[keyPath: buttons].indices.contains(index) else { return }
            let target = self[keyPath: buttons][index]
            guard target.isEnabled else { return }
            target.scrollToVisible(target.bounds)
            show(self, target)
        }
    }

    /// Pops up the menu a rule bar button shows, as a click on it would, scrolling the bar to it first.
    private func popUpMenu(
        of button: KeyPath<LibraryRuleBarViewController, NSButton?>,
        _ show: @escaping (LibraryRuleBarViewController, NSButton) -> Void
    ) {
        loadViewIfNeeded()
        afterClosingEditor { [weak self] in
            guard let self, let target = self[keyPath: button], target.isEnabled else { return }
            target.scrollToVisible(target.bounds)
            show(self, target)
        }
    }

    /// Closing an editor applies it and redraws the bar once its animation ends, so a menu command
    /// acts after that.
    private func afterClosingEditor(_ action: @escaping () -> Void) {
        guard let activePopover else {
            DispatchQueue.main.async(execute: action)
            return
        }
        actionAfterPopoverCloses = action
        activePopover.close()
    }

    @objc private func clearTemporarySearch() {
        onClearTemporarySearch?()
    }

    @objc private func removeRequiredTags() {
        mutateRule { $0.requiredTagIDs = [] }
    }

    @objc private func removeFilename(_ sender: NSButton) {
        mutateRule { rule in
            guard rule.filenameContains.indices.contains(sender.tag) else { return }
            rule.filenameContains.remove(at: sender.tag)
        }
    }

    @objc private func removeRequiredCondition(_ sender: NSButton) {
        mutateRule { rule in
            guard rule.requiredConditions.indices.contains(sender.tag) else { return }
            rule.requiredConditions.remove(at: sender.tag)
        }
    }

    @objc private func removeCondition(_ sender: NSButton) {
        mutateRule { rule in
            guard rule.conditions.indices.contains(sender.tag) else { return }
            rule.conditions.remove(at: sender.tag)
        }
    }

    @objc private func removeSort() {
        let defaultSort = context.defaultSort
        mutateRule { $0.sort = defaultSort }
    }

    @objc private func removeGrouping() {
        context.grouping.select(.none)
        onGroupingChanged?(context.grouping)
        render()
    }

    private var arrangementState: ArrangementMenuState {
        ArrangementMenuState(
            sort: context.presetSort == nil ? context.rule.sort : nil,
            defaultSort: context.defaultSort,
            grouping: context.grouping
        )
    }

    /// The same items as View > Sort By, so the menu bar and the rule bar sort alike.
    @objc private func showSortMenu(_ sender: NSButton) {
        popUpArrangementMenu(ArrangementMenu.sortItems(target: self), under: sender)
    }

    /// The same items as View > Group By.
    @objc private func showGroupingMenu(_ sender: NSButton) {
        popUpArrangementMenu(ArrangementMenu.groupingItems(target: self), under: sender)
    }

    private func popUpArrangementMenu(_ items: [NSMenuItem], under button: NSButton) {
        activePopover?.close()
        let menu = NSMenu()
        menu.autoenablesItems = false
        let state = arrangementState
        for item in items {
            if item.isSeparatorItem == false {
                item.isEnabled = ArrangementMenu.validate(item, state: state)
                // Collection Order appears only where it applies.
                if item.action == #selector(MainMenuActions.sortVideosBy(_:)), item.isEnabled == false { continue }
            }
            menu.addItem(item)
        }
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: button.bounds.maxY + 4), in: button)
    }

    @objc func sortVideosBy(_ sender: NSMenuItem) {
        chooseSort(sender)
    }

    @objc func setVideoSortDirection(_ sender: NSMenuItem) {
        chooseSort(sender)
    }

    private func chooseSort(_ item: NSMenuItem) {
        guard let sort = ArrangementMenu.sort(choosing: item, from: context.rule.sort) else { return }
        mutateRule { $0.sort = sort }
    }

    @objc func groupVideosBy(_ sender: NSMenuItem) {
        chooseGrouping(sender)
    }

    @objc func setVideoGroupingDirection(_ sender: NSMenuItem) {
        chooseGrouping(sender)
    }

    private func chooseGrouping(_ item: NSMenuItem) {
        guard let grouping = ArrangementMenu.grouping(choosing: item, from: context.grouping) else { return }
        context.grouping = grouping
        onGroupingChanged?(grouping)
        render()
    }

    @objc private func showAddFilterMenu(_ sender: NSButton) {
        // Read the library's codecs while the menu is open, so the Codec submenu can list them.
        Task { [weak self] in await self?.refreshVideoCodecTags() }
        let menu = NSMenu()
        menu.autoenablesItems = false
        let entries: [(String, String)] = [
            ("filename", String(localized: "filter.type.filename", defaultValue: "Filename")),
            ("tags", String(localized: "filter.type.tags", defaultValue: "Tags")),
            ("untagged", String(localized: "filter.type.untagged", defaultValue: "Untagged")),
            ("added", String(localized: "filter.type.added", defaultValue: "Date Added")),
            ("created", String(localized: "filter.type.created", defaultValue: "Date Created")),
            ("duration", String(localized: "filter.type.duration", defaultValue: "Duration")),
            ("fileSize", String(localized: "filter.type.fileSize", defaultValue: "File Size")),
            ("resolution", String(localized: "filter.type.resolution", defaultValue: "Resolution")),
            ("orientation", String(localized: "filter.type.orientation", defaultValue: "Orientation")),
            ("codec", String(localized: "filter.type.codec", defaultValue: "Codec")),
            ("frameRate", String(localized: "filter.type.frameRate", defaultValue: "Frame Rate")),
        ]
        for (kind, title) in entries {
            let item = NSMenuItem(title: title, action: #selector(addFilter(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = kind
            // A choice with a few fixed answers offers them in a submenu, so the whole condition can be
            // picked from the keyboard in one menu, the way the arrow keys and Return move through it.
            switch kind {
            case "tags":
                item.isEnabled = context.tags.isEmpty == false
                item.submenu = filterSubmenu(title, choices: LibraryTagConditionOperator.allCases.map {
                    ($0.rawValue, $0.title)
                }, action: #selector(addTagsFilter(_:)))
            case "orientation":
                item.submenu = filterSubmenu(title, choices: VideoOrientation.allCases.map {
                    ($0.rawValue, $0.title)
                }, action: #selector(addOrientationFilter(_:)))
            case "codec":
                let submenu = NSMenu(title: title)
                submenu.autoenablesItems = false
                submenu.delegate = self
                item.submenu = submenu
                codecSubmenu = submenu
            default:
                break
            }
            menu.addItem(item)
        }
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: sender.bounds.height + 4), in: sender)
    }

    private func filterSubmenu(_ title: String, choices: [(String, String)], action: Selector) -> NSMenu {
        let submenu = NSMenu(title: title)
        submenu.autoenablesItems = false
        for (value, choiceTitle) in choices {
            let item = NSMenuItem(title: choiceTitle, action: action, keyEquivalent: "")
            item.target = self
            item.representedObject = value
            submenu.addItem(item)
        }
        return submenu
    }

    /// Lists the codecs when the Codec submenu opens, by then usually read afresh for this menu.
    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        guard videoCodecTags.isEmpty == false else {
            let empty = NSMenuItem(
                title: String(localized: "filter.validation.noCodecs", defaultValue: "No videos have codec information yet."),
                action: nil,
                keyEquivalent: ""
            )
            empty.isEnabled = false
            menu.addItem(empty)
            return
        }
        for tag in videoCodecTags {
            let item = NSMenuItem(
                title: VideoCodec.name(tag: tag) ?? tag,
                action: #selector(addCodecFilter(_:)),
                keyEquivalent: ""
            )
            item.target = self
            item.representedObject = tag
            menu.addItem(item)
        }
    }

    @objc private func addTagsFilter(_ sender: NSMenuItem) {
        guard let rawValue = sender.representedObject as? String,
              let tagOperator = LibraryTagConditionOperator(rawValue: rawValue),
              context.tags.isEmpty == false else { return }
        presentNewConditionEditor(.tags(operator: tagOperator, tagIDs: []))
    }

    @objc private func addOrientationFilter(_ sender: NSMenuItem) {
        guard let rawValue = sender.representedObject as? String,
              let orientation = VideoOrientation(rawValue: rawValue) else { return }
        addConditionWithoutEditor(.orientation(orientation))
    }

    @objc private func addCodecFilter(_ sender: NSMenuItem) {
        guard let tag = sender.representedObject as? String else { return }
        addConditionWithoutEditor(.videoCodec(tag))
    }

    /// A condition with nothing left to choose applies at once, unless the same one is already there.
    private func addConditionWithoutEditor(_ condition: LibraryFilterCondition) {
        var rule = context.rule
        rule.conditions.append(condition)
        guard hasDuplicateCondition(in: rule, editing: .condition(rule.conditions.count - 1)) == false else {
            NSSound.beep()
            return
        }
        mutateRule { $0 = rule }
    }

    private func presentNewConditionEditor(_ condition: LibraryFilterCondition) {
        guard let addFilterButton else { return }
        var editorRule = context.rule
        editorRule.conditions.append(condition)
        presentEditor(
            .condition(editorRule.conditions.count - 1),
            rule: editorRule,
            relativeTo: addFilterButton,
            isNew: true
        )
    }

    @objc private func addFilter(_ sender: NSMenuItem) {
        guard let kind = sender.representedObject as? String else { return }
        let condition: LibraryFilterCondition
        switch kind {
        case "filename":
            guard let addFilterButton else { return }
            var editorRule = context.rule
            editorRule.filenameContains.append("")
            presentEditor(
                .filename(editorRule.filenameContains.count - 1),
                rule: editorRule,
                relativeTo: addFilterButton,
                isNew: true
            )
            return
        case "untagged":
            addConditionWithoutEditor(.untagged)
            return
        case "added":
            condition = NumericConditionKind.addedWithinDays.defaultCondition
        case "created":
            condition = NumericConditionKind.createdWithinDays.defaultCondition
        case "duration":
            condition = NumericConditionKind.duration.defaultCondition
        case "fileSize":
            condition = NumericConditionKind.fileSize.defaultCondition
        case "resolution":
            condition = NumericConditionKind.resolution.defaultCondition
        case "frameRate":
            condition = NumericConditionKind.frameRate.defaultCondition
        default:
            // Tags, Orientation and Codec are chosen in their submenus.
            return
        }
        presentNewConditionEditor(condition)
    }

    @objc private func showRequiredTagOperatorMenu(_ sender: NSButton) {
        showTagOperatorMenu(for: .requiredCondition(sender.tag), under: sender)
    }

    @objc private func showConditionTagOperatorMenu(_ sender: NSButton) {
        showTagOperatorMenu(for: .condition(sender.tag), under: sender)
    }

    private func showTagOperatorMenu(for mode: LibraryRuleEditorViewController.Mode, under button: NSButton) {
        // A click that closes an open editor only closes it, since closing redraws the bar under the click.
        guard activePopover == nil else {
            activePopover?.close()
            return
        }
        guard button.window != nil,
              let condition = context.rule.condition(at: mode),
              case let .tags(current, _) = condition else { return }
        let menu = NSMenu()
        menu.autoenablesItems = false
        for tagOperator in LibraryTagConditionOperator.allCases {
            let item = NSMenuItem(title: tagOperator.title, action: #selector(chooseTagOperator(_:)), keyEquivalent: "")
            item.target = self
            item.state = tagOperator == current ? .on : .off
            item.representedObject = TagOperatorChoice(mode: mode, condition: condition, tagOperator: tagOperator)
            menu.addItem(item)
        }
        if tagOperatorButtons.count > 1,
           let shortcut = ShortcutHints.current?(#selector(MainMenuActions.changeTagRelationship)),
           shortcut.worksEverywhere {
            let next = NSMenuItem(title: "", action: #selector(showNextTagOperatorMenu(_:)), keyEquivalent: shortcut.key)
            next.keyEquivalentModifierMask = shortcut.modifierFlags
            next.target = self
            next.representedObject = button
            next.isHidden = true
            next.allowsKeyEquivalentWhenHidden = true
            menu.addItem(next)
        }
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: button.bounds.maxY + 4), in: button)
    }

    @objc private func chooseTagOperator(_ sender: NSMenuItem) {
        // The rule can change while the menu is open; the choice applies only to the condition it was made for.
        guard let choice = sender.representedObject as? TagOperatorChoice,
              context.rule.condition(at: choice.mode) == choice.condition,
              case let .tags(current, tagIDs) = choice.condition,
              current != choice.tagOperator else { return }
        var rule = context.rule
        rule.setCondition(.tags(operator: choice.tagOperator, tagIDs: tagIDs), at: choice.mode)
        // Switching into a condition that is already there would only repeat it.
        guard hasDuplicateCondition(in: rule, editing: choice.mode) == false else {
            NSSound.beep()
            return
        }
        mutateRule { $0 = rule }
    }

    @objc private func editFilename(_ sender: NSButton) {
        presentEditor(.filename(sender.tag), relativeTo: sender)
    }

    @objc private func editRequiredTags(_ sender: NSButton) {
        presentEditor(.requiredTags, relativeTo: sender)
    }

    @objc private func editRequiredCondition(_ sender: NSButton) {
        presentEditor(.requiredCondition(sender.tag), relativeTo: sender)
    }

    @objc private func showMatchModeMenu(_ sender: NSButton) {
        // A click that closes an open editor only closes it, since closing redraws the bar under the click.
        guard activePopover == nil else {
            activePopover?.close()
            return
        }
        guard sender.window != nil else { return }
        let menu = NSMenu()
        menu.autoenablesItems = false
        for (matchMode, title) in [
            (LibraryFilterMatchMode.all, String(localized: "filter.matchAll", defaultValue: "Match All Conditions")),
            (LibraryFilterMatchMode.any, String(localized: "filter.matchAny", defaultValue: "Match Any Condition")),
        ] {
            let item = NSMenuItem(title: title, action: #selector(chooseMatchMode(_:)), keyEquivalent: "")
            item.target = self
            item.state = context.rule.matchMode == matchMode ? .on : .off
            item.representedObject = matchMode.rawValue
            menu.addItem(item)
        }
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: sender.bounds.maxY + 4), in: sender)
    }

    @objc private func chooseMatchMode(_ sender: NSMenuItem) {
        guard let rawValue = sender.representedObject as? String,
              let matchMode = LibraryFilterMatchMode(rawValue: rawValue),
              matchMode != context.rule.matchMode else { return }
        mutateRule { $0.matchMode = matchMode }
    }

    @objc private func editCondition(_ sender: NSButton) {
        presentEditor(.condition(sender.tag), relativeTo: sender)
    }

    private func presentEditor(
        _ mode: LibraryRuleEditorViewController.Mode,
        rule: LibraryQueryRule? = nil,
        relativeTo view: NSView,
        isNew: Bool = false
    ) {
        activePopover?.close()
        let editorRule = rule ?? context.rule
        let popover = NSPopover()
        let editor = LibraryRuleEditorViewController(
            mode: mode,
            rule: editorRule,
            tags: context.tags,
            videoCodecTags: videoCodecTags,
            isDuplicate: { [weak self] rule in
                self?.hasDuplicateCondition(in: rule, editing: mode) ?? false
            },
            onApply: { [weak self] rule in
                self?.applyEditedRule(rule)
            },
            onClose: { [weak popover] in
                popover?.close()
            }
        )
        popover.behavior = .transient
        popover.delegate = self
        popover.contentViewController = editor
        actionAfterPopoverCloses = nil
        activePopover = popover
        activeEditor = editor
        activeEditorAnchor = view
        popover.animates = showsNextEditorWithoutAnimation == false
        showsNextEditorWithoutAnimation = false
        popover.show(relativeTo: view.bounds, of: view, preferredEdge: .maxY)
        popover.animates = true
        // A new condition that is complete as offered, such as a default duration, filters right away.
        if isNew { editor.applyDraftIfValid() }
        // Codecs can change as videos are added or read; the editor takes the fresh list when it arrives.
        Task { [weak self] in await self?.refreshVideoCodecTags() }
    }

    private func refreshVideoCodecTags() async {
        guard let loadVideoCodecTags else { return }
        let tags = await loadVideoCodecTags()
        guard tags != videoCodecTags else { return }
        videoCodecTags = tags
        activeEditor?.updateVideoCodecTags(tags)
        // The Codec submenu may already be open with the list read before.
        if let codecSubmenu { menuNeedsUpdate(codecSubmenu) }
    }

    /// Edits in the popover filter the library as they happen; closing it keeps the last valid edit.
    private func applyEditedRule(_ rule: LibraryQueryRule) {
        let normalizedRule = rule.normalized()
        guard normalizedRule != context.rule else { return }
        context.rule = normalizedRule
        onRuleChanged?(context.rule)
    }

    private func hasDuplicateCondition(
        in rule: LibraryQueryRule,
        editing mode: LibraryRuleEditorViewController.Mode
    ) -> Bool {
        switch mode {
        case let .filename(index):
            guard rule.filenameContains.indices.contains(index) else { return false }
            let candidate = rule.filenameContains[index]
                .trimmingCharacters(in: .whitespacesAndNewlines)
            return rule.filenameContains.enumerated().contains { otherIndex, value in
                otherIndex != index
                    && value.trimmingCharacters(in: .whitespacesAndNewlines)
                        .caseInsensitiveCompare(candidate) == .orderedSame
            }
        case let .requiredCondition(index):
            guard rule.requiredConditions.indices.contains(index) else { return false }
            let candidate = rule.requiredConditions[index]
            return rule.requiredConditions.enumerated().contains { otherIndex, condition in
                otherIndex != index && conditionsAreEquivalent(condition, candidate)
            }
        case let .condition(index):
            guard rule.conditions.indices.contains(index) else { return false }
            let candidate = rule.conditions[index]
            return rule.conditions.enumerated().contains { otherIndex, condition in
                otherIndex != index && conditionsAreEquivalent(condition, candidate)
            }
        case .requiredTags:
            return false
        }
    }

    private func conditionsAreEquivalent(
        _ lhs: LibraryFilterCondition,
        _ rhs: LibraryFilterCondition
    ) -> Bool {
        switch (lhs, rhs) {
        case let (.tags(lhsOperator, lhsIDs), .tags(rhsOperator, rhsIDs)):
            return lhsOperator == rhsOperator && Set(lhsIDs) == Set(rhsIDs)
        default:
            return lhs == rhs
        }
    }

    @objc private func clearRules() {
        onClearRules?()
    }

    @objc private func saveAs() {
        onSaveAs?()
    }

    @objc private func revertRule() {
        onRevert?()
    }

    @objc private func updateRule() {
        onUpdate?()
    }
}

@MainActor
private final class RuleBarBackgroundView: NSView {
    override var wantsUpdateLayer: Bool { true }

    override func updateLayer() {
        layer?.backgroundColor = NSColor.controlBackgroundColor.cgColor
    }
}

@MainActor
private final class RuleBarButton: NSButton {
    enum Style {
        case plain
        case add
        case link
    }

    private let ruleBarStyle: Style
    private var trackingArea: NSTrackingArea?
    private var isHovered = false

    private let showsMenuIndicator: Bool

    init(title: String, style: Style, showsMenuIndicator: Bool = false) {
        ruleBarStyle = style
        self.showsMenuIndicator = showsMenuIndicator
        super.init(frame: .zero)
        self.title = title
        if showsMenuIndicator {
            image = NSImage(systemSymbolName: "chevron.down", accessibilityDescription: nil)?
                .withSymbolConfiguration(.init(pointSize: 8, weight: .semibold))
            imagePosition = .imageTrailing
            imageHugsTitle = true
        }
        isBordered = false
        bezelStyle = .regularSquare
        controlSize = .small
        font = .systemFont(ofSize: 11)
        wantsLayer = true
        layer?.cornerRadius = 5
        focusRingType = .default
        contentTintColor = style == .plain ? .labelColor : .controlAccentColor
        setContentHuggingPriority(.required, for: .horizontal)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var wantsUpdateLayer: Bool { true }

    override var intrinsicContentSize: NSSize {
        let titleSize = (title as NSString).size(withAttributes: [
            .font: font ?? NSFont.systemFont(ofSize: 11),
        ])
        let indicatorWidth = showsMenuIndicator ? ceil(image?.size.width ?? 0) + 4 : 0
        return NSSize(width: ceil(titleSize.width) + indicatorWidth + 16, height: 27)
    }

    override var isEnabled: Bool {
        didSet {
            alphaValue = isEnabled ? 1 : 0.48
            needsDisplay = true
        }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea {
            removeTrackingArea(trackingArea)
        }
        let trackingArea = NSTrackingArea(
            rect: .zero,
            options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
            owner: self
        )
        addTrackingArea(trackingArea)
        self.trackingArea = trackingArea
    }

    override func mouseEntered(with event: NSEvent) {
        isHovered = true
        needsDisplay = true
    }

    override func mouseExited(with event: NSEvent) {
        isHovered = false
        needsDisplay = true
    }

    override func updateLayer() {
        guard isHovered, isEnabled else {
            layer?.backgroundColor = NSColor.clear.cgColor
            return
        }
        switch ruleBarStyle {
        case .plain:
            layer?.backgroundColor = NSColor.labelColor.withAlphaComponent(0.08).cgColor
        case .add, .link:
            layer?.backgroundColor = NSColor.controlAccentColor.withAlphaComponent(0.10).cgColor
        }
    }
}

@MainActor
private final class RuleBarActionIconButton: NSButton {
    private var trackingArea: NSTrackingArea?
    private var isHovered = false

    init(image: NSImage) {
        super.init(frame: .zero)
        self.image = image
        imageScaling = .scaleProportionallyDown
        symbolConfiguration = .init(pointSize: 13, weight: .regular)
        isBordered = false
        bezelStyle = .regularSquare
        controlSize = .small
        contentTintColor = .controlAccentColor
        wantsLayer = true
        layer?.cornerRadius = 5
        focusRingType = .default
        setContentHuggingPriority(.required, for: .horizontal)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var wantsUpdateLayer: Bool { true }

    override var intrinsicContentSize: NSSize {
        NSSize(width: 28, height: 28)
    }

    override var isEnabled: Bool {
        didSet {
            alphaValue = isEnabled ? 1 : 0.48
            needsDisplay = true
        }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea {
            removeTrackingArea(trackingArea)
        }
        let trackingArea = NSTrackingArea(
            rect: .zero,
            options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
            owner: self
        )
        addTrackingArea(trackingArea)
        self.trackingArea = trackingArea
    }

    override func mouseEntered(with event: NSEvent) {
        isHovered = true
        needsDisplay = true
    }

    override func mouseExited(with event: NSEvent) {
        isHovered = false
        needsDisplay = true
    }

    override func updateLayer() {
        layer?.backgroundColor = isHovered && isEnabled
            ? NSColor.controlAccentColor.withAlphaComponent(0.10).cgColor
            : NSColor.clear.cgColor
    }
}

@MainActor
private final class RuleBarIconButton: NSButton {
    private var trackingArea: NSTrackingArea?
    private var isHovered = false

    init(image: NSImage) {
        super.init(frame: .zero)
        self.image = image
        imageScaling = .scaleProportionallyDown
        symbolConfiguration = .init(pointSize: 8, weight: .medium)
        isBordered = false
        bezelStyle = .regularSquare
        controlSize = .mini
        contentTintColor = .secondaryLabelColor
        wantsLayer = true
        layer?.cornerRadius = 4
        setContentHuggingPriority(.required, for: .horizontal)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var wantsUpdateLayer: Bool { true }

    override var intrinsicContentSize: NSSize {
        NSSize(width: 21, height: 24)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea {
            removeTrackingArea(trackingArea)
        }
        let trackingArea = NSTrackingArea(
            rect: .zero,
            options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
            owner: self
        )
        addTrackingArea(trackingArea)
        self.trackingArea = trackingArea
    }

    override func mouseEntered(with event: NSEvent) {
        isHovered = true
        needsDisplay = true
    }

    override func mouseExited(with event: NSEvent) {
        isHovered = false
        needsDisplay = true
    }

    override func updateLayer() {
        layer?.backgroundColor = isHovered
            ? NSColor.labelColor.withAlphaComponent(0.08).cgColor
            : NSColor.clear.cgColor
    }
}

@MainActor
private final class RuleBarChipContainer: NSView {
    enum Appearance {
        case neutral
        case accent
    }

    private let chipAppearance: Appearance

    init(contentView: NSView, appearance: Appearance = .neutral) {
        chipAppearance = appearance
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 6
        layer?.borderWidth = 1
        contentView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(contentView)

        let isLabel = contentView is NSTextField
        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: 28),
            contentView.leadingAnchor.constraint(equalTo: leadingAnchor, constant: isLabel ? 8 : 0),
            contentView.trailingAnchor.constraint(equalTo: trailingAnchor, constant: isLabel ? -8 : 0),
            contentView.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
        setContentHuggingPriority(.required, for: .horizontal)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var wantsUpdateLayer: Bool { true }

    override func updateLayer() {
        switch chipAppearance {
        case .neutral:
            layer?.borderColor = NSColor.separatorColor.cgColor
            layer?.backgroundColor = NSColor.controlBackgroundColor
                .withAlphaComponent(0.34)
                .cgColor
        case .accent:
            layer?.borderColor = NSColor.controlAccentColor
                .withAlphaComponent(0.42)
                .cgColor
            layer?.backgroundColor = NSColor.controlAccentColor
                .withAlphaComponent(0.10)
                .cgColor
        }
    }
}

@MainActor
private final class LibraryRuleEditorViewController: NSViewController, NSSearchFieldDelegate {
    private static let popoverWidth: CGFloat = 320
    private static let fieldWidth: CGFloat = 292
    private static let maximumPopoverHeight: CGFloat = 320
    private static let maximumTagListHeight: CGFloat = 120

    enum Mode {
        case filename(Int)
        case requiredTags
        case requiredCondition(Int)
        case condition(Int)
    }

    private let mode: Mode
    private var rule: LibraryQueryRule
    private let tags: [TagRecord]
    private var videoCodecTags: [String]
    private let isDuplicate: (LibraryQueryRule) -> Bool
    private let onApply: (LibraryQueryRule) -> Void
    private let onClose: () -> Void
    private weak var validationLabel: NSTextField?
    private var textEndObserver: NSObjectProtocol?
    private weak var tagSearchField: NSSearchField?
    private var tagRows: [TagChoiceRow] = []
    private weak var tagList: NSStackView?
    private var highlightedTagRow: TagChoiceRow? {
        didSet {
            oldValue?.isHighlighted = false
            highlightedTagRow?.isHighlighted = true
            if let highlightedTagRow { highlightedTagRow.scrollToVisible(highlightedTagRow.bounds) }
        }
    }

    init(
        mode: Mode,
        rule: LibraryQueryRule,
        tags: [TagRecord],
        videoCodecTags: [String],
        isDuplicate: @escaping (LibraryQueryRule) -> Bool,
        onApply: @escaping (LibraryQueryRule) -> Void,
        onClose: @escaping () -> Void
    ) {
        self.mode = mode
        self.rule = rule
        self.tags = tags
        self.videoCodecTags = videoCodecTags
        self.isDuplicate = isDuplicate
        self.onApply = onApply
        self.onClose = onClose
        super.init(nibName: nil, bundle: nil)
        preferredContentSize = NSSize(width: Self.popoverWidth, height: 1)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func loadView() {
        let root = RuleEditorRootView()
        root.onClose = { [weak self] in self?.onClose() }
        view = root
        rebuildContent()
    }

    override func viewDidAppear() {
        super.viewDidAppear()
        view.window?.autorecalculatesKeyViewLoop = true
        focusFirstField()
        textEndObserver = NotificationCenter.default.addObserver(
            forName: NSControl.textDidEndEditingNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            let movement = notification.userInfo?["NSTextMovement"] as? Int
            let fieldID = (notification.object as AnyObject?).map(ObjectIdentifier.init)
            MainActor.assumeIsolated {
                guard let self, movement == NSTextMovement.return.rawValue,
                      let fieldID, Self.containsView(withID: fieldID, in: self.view) else { return }
                // Return in any field, such as a range's minimum, closes the editor once the value just typed
                // has been taken.
                DispatchQueue.main.async { [weak self] in self?.onClose() }
            }
        }
    }

    override func viewWillDisappear() {
        super.viewWillDisappear()
        if let textEndObserver {
            NotificationCenter.default.removeObserver(textEndObserver)
            self.textEndObserver = nil
        }
    }

    /// Starts where typing helps: the tag search, the filename, or a number's field. Without one, the
    /// editor itself takes Return and Escape; Tab reaches pop-up menus when Keyboard Navigation is on.
    private func focusFirstField() {
        guard let window = view.window else { return }
        let field = tagSearchField ?? Self.firstEditableField(in: view)
        guard let field else {
            window.makeFirstResponder(view)
            return
        }
        window.makeFirstResponder(field)
        field.selectText(nil)
    }

    private static func containsView(withID id: ObjectIdentifier, in view: NSView) -> Bool {
        view.subviews.contains { ObjectIdentifier($0) == id || containsView(withID: id, in: $0) }
    }

    private static func firstEditableField(in view: NSView) -> NSTextField? {
        for subview in view.subviews where subview.isHidden == false {
            if let field = subview as? NSTextField, field.isEditable, field.isEnabled { return field }
            if let field = firstEditableField(in: subview) { return field }
        }
        return nil
    }

    /// Replaces the editor's content inside the same root view, so the popover keeps its
    /// window and resizes to the new content instead of collapsing around a swapped view.
    private func rebuildContent() {
        if let responder = view.window?.firstResponder as? NSView, responder.isDescendant(of: view) {
            view.window?.makeFirstResponder(nil)
        }
        view.subviews.forEach { $0.removeFromSuperview() }
        highlightedTagRow = nil
        tagRows = []
        tagSearchField = nil
        tagList = nil

        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.distribution = .fill
        stack.spacing = 10
        stack.edgeInsets = NSEdgeInsets(top: 14, left: 14, bottom: 14, right: 14)

        let title = NSTextField(labelWithString: editorTitle)
        title.font = .systemFont(ofSize: 13, weight: .semibold)
        stack.addArrangedSubview(title)

        switch mode {
        case .filename:
            addFilenameEditor(to: stack)
        case .requiredTags:
            addTagCheckboxes(
                selected: Set(rule.requiredTagIDs),
                action: #selector(toggleRequiredTag(_:)),
                to: stack
            )
        case .requiredCondition, .condition:
            addConditionEditor(to: stack)
        }

        let validation = NSTextField(wrappingLabelWithString: "")
        validation.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        validation.textColor = .secondaryLabelColor
        validation.isHidden = true
        validation.widthAnchor.constraint(equalToConstant: Self.fieldWidth).isActive = true
        if reservesValidationSpace {
            validation.heightAnchor.constraint(greaterThanOrEqualToConstant: 13).isActive = true
        }
        stack.addArrangedSubview(validation)
        validationLabel = validation

        let validationMessage = draftValidationMessage
        validation.stringValue = validationMessage ?? ""
        validation.isHidden = validationMessage == nil && reservesValidationSpace == false
        let fittedHeight = ceil(stack.fittingSize.height)

        stack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            stack.topAnchor.constraint(equalTo: view.topAnchor),
        ])
        let bottom = stack.bottomAnchor.constraint(equalTo: view.bottomAnchor)
        bottom.priority = .defaultHigh
        bottom.isActive = true
        preferredContentSize = NSSize(
            width: Self.popoverWidth,
            height: min(Self.maximumPopoverHeight, fittedHeight)
        )
        if view.window != nil {
            DispatchQueue.main.async { [weak self] in self?.focusFirstField() }
        }
    }

    private var editorTitle: String {
        switch mode {
        case .filename:
            String(localized: "filter.editor.filename", defaultValue: "Edit Filename Filter")
        case .requiredTags:
            String(localized: "filter.editor.requiredTags", defaultValue: "Edit Required Tags")
        case .requiredCondition, .condition:
            String(localized: "filter.editor.condition", defaultValue: "Edit Filter")
        }
    }

    /// Editors whose message can appear while typing keep room for it so the popover doesn't jump.
    /// A range editor shows one only for a duplicate, so it keeps its bottom margin even.
    private var reservesValidationSpace: Bool {
        if let editedCondition, NumericConditionKind(editedCondition)?.isRange == true { return false }
        return true
    }

    private func addFilenameEditor(to stack: NSStackView) {
        guard case let .filename(index) = mode,
              rule.filenameContains.indices.contains(index) else { return }
        let field = NSTextField(string: rule.filenameContains[index])
        field.translatesAutoresizingMaskIntoConstraints = false
        field.placeholderString = String(localized: "filter.filenamePlaceholder", defaultValue: "Text in filename")
        field.delegate = self
        addLabeledControl(
            field,
            title: String(localized: "filter.field.text", defaultValue: "Text"),
            to: stack
        )
    }

    private func addTagCheckboxes(
        selected: Set<String>,
        action: Selector,
        to stack: NSStackView
    ) {
        if tags.isEmpty {
            let empty = NSTextField(
                labelWithString: String(localized: "filter.noTags", defaultValue: "No tags available")
            )
            empty.textColor = .secondaryLabelColor
            stack.addArrangedSubview(empty)
            return
        }
        let scroll = NSScrollView()
        scroll.translatesAutoresizingMaskIntoConstraints = false
        scroll.autohidesScrollers = true
        scroll.hasHorizontalScroller = false
        scroll.drawsBackground = false
        scroll.wantsLayer = true
        scroll.layer?.borderWidth = 1
        scroll.layer?.borderColor = NSColor.separatorColor.cgColor
        scroll.layer?.cornerRadius = 6
        scroll.layer?.masksToBounds = true
        let list = FlippedRuleEditorStackView()
        list.orientation = .vertical
        // Rows span the list, also after the search hides and shows them again.
        list.alignment = .width
        list.spacing = 0
        for tag in tags {
            let checkbox = NSButton(
                checkboxWithTitle: tag.name,
                target: self,
                action: action
            )
            checkbox.identifier = NSUserInterfaceItemIdentifier(tag.id)
            checkbox.state = selected.contains(tag.id) ? .on : .off
            let row = TagChoiceRow(checkbox: checkbox, searchKey: LibrarySearchText.fold(tag.name))
            list.addArrangedSubview(row)
            tagRows.append(row)
        }
        tagList = list

        // As in Slack's and Mixpanel's pickers: type to narrow the list, ↑↓ to move, Return to check.
        let search = NSSearchField()
        search.placeholderString = String(localized: "filter.searchTags", defaultValue: "Search Tags")
        search.delegate = self
        search.sendsSearchStringImmediately = true
        search.translatesAutoresizingMaskIntoConstraints = false
        search.controlSize = .small
        search.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        search.widthAnchor.constraint(equalToConstant: Self.fieldWidth).isActive = true
        tagSearchField = search

        let listHeight = ceil(list.fittingSize.height)
        let visibleHeight = min(
            Self.maximumTagListHeight,
            max(24, listHeight)
        )
        list.frame = NSRect(
            x: 6,
            y: 6,
            width: Self.fieldWidth - 18,
            height: max(visibleHeight - 12, listHeight)
        )
        list.autoresizingMask = [.width]
        scroll.documentView = list
        scroll.hasVerticalScroller = listHeight > visibleHeight - 12
        scroll.heightAnchor.constraint(equalToConstant: visibleHeight).isActive = true
        let picker = NSStackView(views: [search, scroll])
        picker.orientation = .vertical
        picker.alignment = .leading
        picker.spacing = 6
        addLabeledControl(
            picker,
            title: String(localized: "filter.field.tags", defaultValue: "Tags"),
            to: stack
        )
    }

    private func filterTagRows(_ text: String) {
        let query = LibrarySearchText.fold(text.trimmingCharacters(in: .whitespaces))
        for row in tagRows {
            row.isHidden = query.isEmpty == false && row.searchKey.contains(query) == false
        }
        if let list = tagList {
            list.layoutSubtreeIfNeeded()
            let visibleHeight = list.enclosingScrollView?.contentSize.height ?? list.frame.height
            list.setFrameSize(NSSize(
                width: list.frame.width,
                height: max(visibleHeight - 12, ceil(list.fittingSize.height))
            ))
        }
        highlightedTagRow = query.isEmpty ? nil : tagRows.first { $0.isHidden == false }
    }

    private func moveTagHighlight(down: Bool) {
        let visible = tagRows.filter { $0.isHidden == false }
        guard visible.isEmpty == false else { return }
        guard let current = highlightedTagRow, let index = visible.firstIndex(where: { $0 === current }) else {
            highlightedTagRow = down ? visible.first : visible.last
            return
        }
        highlightedTagRow = visible[max(0, min(visible.count - 1, index + (down ? 1 : -1)))]
    }

    /// Keys in the tag search: ↑↓ move through the list, Return checks or unchecks the highlighted tag and
    /// selects the text for the next one; with no tag highlighted it closes. Escape clears, then closes.
    private func handleTagSearchCommand(_ commandSelector: Selector, in textView: NSTextView) -> Bool {
        switch commandSelector {
        case #selector(NSResponder.moveDown(_:)):
            moveTagHighlight(down: true)
        case #selector(NSResponder.moveUp(_:)):
            moveTagHighlight(down: false)
        case #selector(NSResponder.insertNewline(_:)):
            guard let row = highlightedTagRow else {
                onClose()
                return true
            }
            row.checkbox.performClick(nil)
            textView.selectAll(nil)
        case #selector(NSResponder.cancelOperation(_:)):
            guard textView.string.isEmpty else {
                textView.string = ""
                filterTagRows("")
                return true
            }
            onClose()
        default:
            return false
        }
        return true
    }

    private func addConditionEditor(to stack: NSStackView) {
        guard let condition = editedCondition else { return }
        let typePopup = NSPopUpButton()
        let types: [(String, String)] = [
            ("tags", String(localized: "filter.type.tags", defaultValue: "Tags")),
            ("untagged", String(localized: "filter.type.untagged", defaultValue: "Untagged")),
            ("added", String(localized: "filter.type.added", defaultValue: "Date Added")),
            ("created", String(localized: "filter.type.created", defaultValue: "Date Created")),
            ("duration", String(localized: "filter.type.duration", defaultValue: "Duration")),
            ("fileSize", String(localized: "filter.type.fileSize", defaultValue: "File Size")),
            ("resolution", String(localized: "filter.type.resolution", defaultValue: "Resolution")),
            ("orientation", String(localized: "filter.type.orientation", defaultValue: "Orientation")),
            ("codec", String(localized: "filter.type.codec", defaultValue: "Codec")),
            ("frameRate", String(localized: "filter.type.frameRate", defaultValue: "Frame Rate")),
        ]
        types.forEach { key, title in
            typePopup.addItem(withTitle: title)
            typePopup.lastItem?.representedObject = key
            if key == "tags", tags.isEmpty, conditionKind(condition) != "tags" {
                typePopup.lastItem?.isEnabled = false
            }
        }
        typePopup.selectItem(at: types.firstIndex { $0.0 == conditionKind(condition) } ?? 0)
        typePopup.target = self
        typePopup.action = #selector(changeConditionType(_:))
        addLabeledControl(
            typePopup,
            title: String(localized: "filter.field.condition", defaultValue: "Condition"),
            to: stack
        )

        switch condition {
        case let .tags(tagOperator, tagIDs):
            let operatorPopup = NSPopUpButton()
            let operators = LibraryTagConditionOperator.allCases.map { ($0, $0.title) }
            operators.forEach { value, title in
                operatorPopup.addItem(withTitle: title)
                operatorPopup.lastItem?.representedObject = value.rawValue
            }
            operatorPopup.selectItem(at: operators.firstIndex { $0.0 == tagOperator } ?? 0)
            operatorPopup.target = self
            operatorPopup.action = #selector(changeTagOperator(_:))
            addLabeledControl(
                operatorPopup,
                title: String(localized: "filter.field.relationship", defaultValue: "Relationship"),
                to: stack
            )
            addTagCheckboxes(
                selected: Set(tagIDs),
                action: #selector(toggleConditionTag(_:)),
                to: stack
            )
        case .untagged:
            break
        case .addedWithinDays, .createdWithinDays, .durationRange, .fileSizeRange,
             .resolutionTierRange, .frameRateRange:
            addNumericEditor(for: condition, to: stack)
        case let .videoCodec(selected):
            let codecPopup = NSPopUpButton()
            // A saved codec stays listed after its videos leave the library.
            let codecs = videoCodecTags.contains(selected) || selected.isEmpty
                ? videoCodecTags
                : videoCodecTags + [selected]
            for tag in codecs {
                codecPopup.addItem(withTitle: VideoCodec.name(tag: tag) ?? tag)
                codecPopup.lastItem?.representedObject = tag
            }
            codecPopup.isEnabled = codecs.isEmpty == false
            codecPopup.selectItem(at: codecs.firstIndex(of: selected) ?? 0)
            codecPopup.target = self
            codecPopup.action = #selector(changeVideoCodec(_:))
            addLabeledControl(
                codecPopup,
                title: String(localized: "filter.type.codec", defaultValue: "Codec"),
                to: stack
            )
        case let .orientation(selected):
            let orientationPopup = NSPopUpButton()
            for orientation in VideoOrientation.allCases {
                orientationPopup.addItem(withTitle: orientation.title)
                orientationPopup.lastItem?.representedObject = orientation.rawValue
            }
            orientationPopup.selectItem(at: VideoOrientation.allCases.firstIndex(of: selected) ?? 0)
            orientationPopup.target = self
            orientationPopup.action = #selector(changeOrientation(_:))
            addLabeledControl(
                orientationPopup,
                title: String(localized: "filter.type.orientation", defaultValue: "Orientation"),
                to: stack
            )
        }
    }

    private func addNumericEditor(for condition: LibraryFilterCondition, to stack: NSStackView) {
        guard let kind = NumericConditionKind(condition) else { return }
        // A field still being edited commits when the content is rebuilt for another type.
        let isStillEdited = { [weak self] in
            self?.editedCondition.flatMap(NumericConditionKind.init) == kind
        }
        if let bounds = NumericConditionKind.bounds(of: condition) {
            let footnote = kind == .resolution
                ? String(
                    localized: "filter.resolution.hint",
                    defaultValue: "Portrait 1080×1920 counts as 1080p, and widescreen 3840×1608 as 4K."
                )
                : nil
            let slider = NumericRangeSlider(kind: kind, min: bounds.min, max: bounds.max, footnote: footnote)
            slider.onChange = { [weak self] low, high in
                guard let self, isStillEdited() else { return }
                setEditedCondition(kind.condition(min: low, max: high))
                draftDidChange()
            }
            addLabeledControl(
                slider,
                title: String(localized: "filter.field.range", defaultValue: "Range"),
                to: stack
            )
        } else if let value = NumericConditionKind.value(of: condition) {
            let slider = NumericConditionSlider(kind: kind, value: value)
            slider.onChange = { [weak self] newValue in
                guard let self, isStillEdited() else { return }
                setEditedCondition(kind.condition(with: newValue))
                draftDidChange()
            }
            addLabeledControl(
                slider,
                title: String(localized: "filter.field.withinLast", defaultValue: "Within last"),
                to: stack
            )
        }
    }

    private func addLabeledControl(
        _ control: NSView,
        title: String,
        to stack: NSStackView
    ) {
        let field = NSStackView()
        field.orientation = .vertical
        field.alignment = .leading
        field.spacing = 4
        let label = NSTextField(labelWithString: title)
        label.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        label.textColor = .secondaryLabelColor
        field.addArrangedSubview(label)
        if let nativeControl = control as? NSControl {
            nativeControl.controlSize = .small
            nativeControl.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        }
        control.widthAnchor.constraint(equalToConstant: Self.fieldWidth).isActive = true
        field.addArrangedSubview(control)
        field.widthAnchor.constraint(equalToConstant: Self.fieldWidth).isActive = true
        stack.addArrangedSubview(field)
    }

    private func conditionKind(_ condition: LibraryFilterCondition) -> String {
        switch condition {
        case .tags: "tags"
        case .untagged: "untagged"
        case .addedWithinDays: "added"
        case .createdWithinDays: "created"
        case .durationRange: "duration"
        case .fileSizeRange: "fileSize"
        case .resolutionTierRange: "resolution"
        case .orientation: "orientation"
        case .videoCodec: "codec"
        case .frameRateRange: "frameRate"
        }
    }

    private var editedConditionLocation: (required: Bool, index: Int)? {
        switch mode {
        case let .requiredCondition(index): (true, index)
        case let .condition(index): (false, index)
        case .filename, .requiredTags: nil
        }
    }

    private var editedCondition: LibraryFilterCondition? {
        guard let location = editedConditionLocation else { return nil }
        let conditions = location.required ? rule.requiredConditions : rule.conditions
        guard conditions.indices.contains(location.index) else { return nil }
        return conditions[location.index]
    }

    private func setEditedCondition(_ condition: LibraryFilterCondition) {
        guard let location = editedConditionLocation else { return }
        if location.required {
            guard rule.requiredConditions.indices.contains(location.index) else { return }
            rule.requiredConditions[location.index] = condition
        } else {
            guard rule.conditions.indices.contains(location.index) else { return }
            rule.conditions[location.index] = condition
        }
    }

    private func draftDidChange(rebuild: Bool = false) {
        if rebuild {
            rebuildContent()
        } else {
            updateValidation()
        }
        applyDraftIfValid()
    }

    func applyDraftIfValid() {
        guard draftValidationMessage == nil else { return }
        onApply(rule)
    }

    private var draftValidationMessage: String? {
        switch mode {
        case let .filename(index):
            guard rule.filenameContains.indices.contains(index),
                  rule.filenameContains[index]
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                    .isEmpty == false else {
                return String(
                    localized: "filter.validation.enterText",
                    defaultValue: "Enter filename text before applying this filter."
                )
            }
        case .requiredTags:
            guard rule.requiredTagIDs.isEmpty == false else {
                return String(
                    localized: "filter.validation.selectTag",
                    defaultValue: "Select at least one tag."
                )
            }
        case .requiredCondition, .condition:
            if case let .tags(_, tagIDs) = editedCondition, tagIDs.isEmpty {
                return String(
                    localized: "filter.validation.selectTag",
                    defaultValue: "Select at least one tag."
                )
            }
            if case .videoCodec("") = editedCondition {
                return String(
                    localized: "filter.validation.noCodecs",
                    defaultValue: "No videos have codec information yet."
                )
            }
        }
        if isDuplicate(rule) {
            return String(
                localized: "filter.validation.duplicate",
                defaultValue: "An identical filter condition already exists."
            )
        }
        return nil
    }

    private func updateValidation() {
        let message = draftValidationMessage
        validationLabel?.stringValue = message ?? ""
        validationLabel?.textColor = .secondaryLabelColor
        validationLabel?.isHidden = message == nil && reservesValidationSpace == false
        if isViewLoaded {
            let fittedHeight = ceil(view.fittingSize.height)
            preferredContentSize = NSSize(
                width: Self.popoverWidth,
                height: min(Self.maximumPopoverHeight, fittedHeight)
            )
        }
    }

    func controlTextDidChange(_ notification: Notification) {
        if let search = notification.object as? NSSearchField, search === tagSearchField {
            filterTagRows(search.stringValue)
            return
        }
        guard case let .filename(index) = mode,
              rule.filenameContains.indices.contains(index),
              let field = notification.object as? NSTextField else { return }
        rule.filenameContains[index] = field.stringValue
        draftDidChange()
    }

    @objc private func toggleRequiredTag(_ sender: NSButton) {
        guard let tagID = sender.identifier?.rawValue else { return }
        var selected = Set(rule.requiredTagIDs)
        if sender.state == .on { selected.insert(tagID) } else { selected.remove(tagID) }
        rule.requiredTagIDs = tags.map(\.id).filter { selected.contains($0) }
        draftDidChange()
    }

    @objc private func changeConditionType(_ sender: NSPopUpButton) {
        guard editedCondition != nil,
              let kind = sender.selectedItem?.representedObject as? String else { return }
        let condition: LibraryFilterCondition
        switch kind {
        case "tags":
            condition = .tags(operator: .all, tagIDs: [])
        case "untagged": condition = .untagged
        case "added": condition = NumericConditionKind.addedWithinDays.defaultCondition
        case "created": condition = NumericConditionKind.createdWithinDays.defaultCondition
        case "duration": condition = NumericConditionKind.duration.defaultCondition
        case "fileSize": condition = NumericConditionKind.fileSize.defaultCondition
        case "resolution": condition = NumericConditionKind.resolution.defaultCondition
        case "orientation": condition = .orientation(.portrait)
        case "codec": condition = .videoCodec(videoCodecTags.first ?? "")
        case "frameRate": condition = NumericConditionKind.frameRate.defaultCondition
        default: return
        }
        setEditedCondition(condition)
        if case .untagged = condition {
            // Nothing left to edit.
            applyDraftIfValid()
            if draftValidationMessage == nil {
                onClose()
                return
            }
        }
        draftDidChange(rebuild: true)
    }

    @objc private func changeOrientation(_ sender: NSPopUpButton) {
        guard case .orientation = editedCondition,
              let rawValue = sender.selectedItem?.representedObject as? String,
              let orientation = VideoOrientation(rawValue: rawValue) else { return }
        setEditedCondition(.orientation(orientation))
        draftDidChange()
    }

    @objc private func changeVideoCodec(_ sender: NSPopUpButton) {
        guard case .videoCodec = editedCondition,
              let tag = sender.selectedItem?.representedObject as? String else { return }
        setEditedCondition(.videoCodec(tag))
        draftDidChange()
    }

    /// Takes the library's codecs read after the editor opened. A codec filter that had none to
    /// offer starts on the first one.
    func updateVideoCodecTags(_ tags: [String]) {
        videoCodecTags = tags
        guard isViewLoaded, case let .videoCodec(selected) = editedCondition else { return }
        if selected.isEmpty, let first = tags.first {
            setEditedCondition(.videoCodec(first))
        }
        draftDidChange(rebuild: true)
    }

    @objc private func changeTagOperator(_ sender: NSPopUpButton) {
        guard case let .tags(_, tagIDs) = editedCondition,
              let rawValue = sender.selectedItem?.representedObject as? String,
              let tagOperator = LibraryTagConditionOperator(rawValue: rawValue) else { return }
        setEditedCondition(.tags(operator: tagOperator, tagIDs: tagIDs))
        draftDidChange()
    }

    @objc private func toggleConditionTag(_ sender: NSButton) {
        guard case let .tags(tagOperator, tagIDs) = editedCondition,
              let tagID = sender.identifier?.rawValue else { return }
        var selected = Set(tagIDs)
        if sender.state == .on {
            selected.insert(tagID)
        } else {
            selected.remove(tagID)
        }
        setEditedCondition(.tags(
            operator: tagOperator,
            tagIDs: tags.map(\.id).filter { selected.contains($0) }
        ))
        draftDidChange()
    }

    override func cancelOperation(_ sender: Any?) {
        onClose()
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        if control === tagSearchField {
            return handleTagSearchCommand(commandSelector, in: textView)
        }
        guard commandSelector == #selector(NSResponder.insertNewline(_:))
            || commandSelector == #selector(NSResponder.cancelOperation(_:)) else { return false }
        onClose()
        return true
    }
}

@MainActor
private final class FlippedRuleEditorStackView: NSStackView {
    override var isFlipped: Bool { true }
}

/// Takes Return and Escape when no field in the editor has focus; without Keyboard Navigation the
/// pop-up menus and checkboxes can't take focus.
@MainActor
private final class RuleEditorRootView: NSView {
    /// Return, Enter and Escape all close it: edits apply as they're made.
    var onClose: (() -> Void)?

    override var acceptsFirstResponder: Bool { true }

    override func keyDown(with event: NSEvent) {
        let closingKeys: Set<UInt16> = [36, 76, 53]
        if closingKeys.contains(event.keyCode), let onClose {
            onClose()
            return
        }
        super.keyDown(with: event)
    }
}

/// A tag's checkbox in the tag picker, with the highlight the arrow keys move.
@MainActor
private final class TagChoiceRow: NSView {
    let checkbox: NSButton
    let searchKey: String
    var isHighlighted = false {
        didSet { needsDisplay = true }
    }

    init(checkbox: NSButton, searchKey: String) {
        self.checkbox = checkbox
        self.searchKey = searchKey
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 4
        checkbox.translatesAutoresizingMaskIntoConstraints = false
        addSubview(checkbox)
        NSLayoutConstraint.activate([
            checkbox.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 4),
            checkbox.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -4),
            checkbox.topAnchor.constraint(equalTo: topAnchor, constant: 2),
            checkbox.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -2),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var wantsUpdateLayer: Bool { true }

    override func updateLayer() {
        layer?.backgroundColor = isHighlighted
            ? NSColor.controlAccentColor.withAlphaComponent(0.16).cgColor
            : NSColor.clear.cgColor
    }
}

private struct TagOperatorChoice {
    let mode: LibraryRuleEditorViewController.Mode
    let condition: LibraryFilterCondition
    let tagOperator: LibraryTagConditionOperator
}

private extension LibraryQueryRule {
    func condition(at mode: LibraryRuleEditorViewController.Mode) -> LibraryFilterCondition? {
        switch mode {
        case let .requiredCondition(index):
            requiredConditions.indices.contains(index) ? requiredConditions[index] : nil
        case let .condition(index):
            conditions.indices.contains(index) ? conditions[index] : nil
        case .filename, .requiredTags:
            nil
        }
    }

    mutating func setCondition(_ condition: LibraryFilterCondition, at mode: LibraryRuleEditorViewController.Mode) {
        switch mode {
        case let .requiredCondition(index) where requiredConditions.indices.contains(index):
            requiredConditions[index] = condition
        case let .condition(index) where conditions.indices.contains(index):
            conditions[index] = condition
        default:
            break
        }
    }
}

extension LibraryTagConditionOperator {
    /// The start of a tag condition's chip, before its tag names.
    var chipTitle: String {
        switch self {
        case .all: String(localized: "filter.tagsRelationship.all", defaultValue: "Tags include all")
        case .any: String(localized: "filter.tagsRelationship.any", defaultValue: "Tags include any")
        case .exclude: String(localized: "filter.tagsRelationship.exclude", defaultValue: "Exclude tags")
        }
    }

    var title: String {
        switch self {
        case .all: String(localized: "filter.operator.all", defaultValue: "Include All")
        case .any: String(localized: "filter.operator.any", defaultValue: "Include Any")
        case .exclude: String(localized: "filter.operator.exclude", defaultValue: "Exclude")
        }
    }
}

extension VideoOrientation {
    var title: String {
        switch self {
        case .landscape: String(localized: "filter.orientation.landscape", defaultValue: "Landscape")
        case .portrait: String(localized: "filter.orientation.portrait", defaultValue: "Portrait")
        case .square: String(localized: "filter.orientation.square", defaultValue: "Square")
        }
    }
}

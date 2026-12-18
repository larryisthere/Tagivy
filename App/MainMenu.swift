import AppKit

/// The commands the main menu sends to the app. Every keyboard shortcut in the library window is one of
/// these menu items, so it can be found in the menu bar; whether it applies right now is decided where the
/// items are validated.
@MainActor
@objc protocol MainMenuActions: AnyObject {
    func showAbout()
    func checkForUpdates()
    func showSettings()

    func importVideos()
    func scanForNewVideos()
    func findDuplicateVideos()
    func mergeAllDuplicateVideos()
    func createRootTag()
    func newCollection()
    func saveAsSmartCollection()

    func undoLastMutation()
    func focusFilenameSearch()
    func presentAddFilterMenu()
    func editFilterCondition()
    func removeFilterCondition()
    func presentAddSortMenu()
    func presentAddGroupingMenu()
    func changeTagRelationship()
    func changeMatchCondition()
    func clearSearchFiltersAndSort()

    func openSelectedVideos()
    func quickLookSelectedVideos()
    func revealSelectedVideos()
    func copySelectedVideoPaths()
    func copySelectedVideoFilenames()
    func addTagsToSelectedVideos()
    func addSelectedVideosToCollection(_ sender: NSMenuItem)
    func removeSelectedVideosFromCollection()
    func exportSelectedVideosToEditor(_ sender: NSMenuItem)
    func removeSelectedVideos()

    func showAllVideos()
    func showRecentVideos()
    func showUntaggedVideos()
    func showUnavailableVideos()
    func zoomInThumbnails()
    func zoomOutThumbnails()
    func resetThumbnailSize()
    func toggleAspectRatioGrid()
    func toggleFileNames()
    func toggleSkimming()
    func sortVideosBy(_ sender: NSMenuItem)
    func setVideoSortDirection(_ sender: NSMenuItem)
    func groupVideosBy(_ sender: NSMenuItem)
    func setVideoGroupingDirection(_ sender: NSMenuItem)
    func expandAllGroups()
    func collapseAllGroups()
    func toggleLibrarySidebar()
    func toggleLibraryInspector()
    func focusLibrarySidebar()
    func focusVideoGrid()
    func focusNextPane()
    func focusPreviousPane()

    func toggleFloatOnTop()
    func showLibraryWindow()

    func openWebsite()
    func reportIssue()
    func openSupportPage()
}

/// Lists the manual collections in Video > Add to Collection each time it opens.
@MainActor
final class CollectionMenuFiller: NSObject, NSMenuDelegate {
    private weak var target: MainMenuActions?

    init(target: MainMenuActions?) {
        self.target = target
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let collections = MainMenu.manualCollections()
        for collection in collections {
            let item = NSMenuItem(
                title: collection.name,
                action: #selector(MainMenuActions.addSelectedVideosToCollection(_:)),
                keyEquivalent: ""
            )
            item.target = target
            item.representedObject = collection.id
            item.image = NSImage(systemSymbolName: "rectangle.stack", accessibilityDescription: nil)
            menu.addItem(item)
        }
        if collections.isEmpty == false { menu.addItem(.separator()) }
        let newItem = NSMenuItem(
            title: String(localized: "collection.new", defaultValue: "New Collection"),
            action: #selector(MainMenuActions.newCollection),
            keyEquivalent: ""
        )
        newItem.target = target
        menu.addItem(newItem)
    }
}

@MainActor
enum MainMenu {
    static var manualCollections: () -> [CollectionRecord] = { [] }

    /// ⌘= for Zoom In, a hidden second key next to the ⌘+ the menu shows.
    static let zoomInAlias = KeyShortcut(key: "=", modifiers: [.command])
    /// ⌘K for Search, a hidden second key next to the ⌘F the menu shows, as in other apps' search.
    static let searchAlias = KeyShortcut(key: "k", modifiers: [.command])
    /// Hidden menu items that give a command a second key while its own shortcut is the default.
    static let hiddenAliases: [Selector: KeyShortcut] = [
        #selector(MainMenuActions.zoomInThumbnails): zoomInAlias,
        #selector(MainMenuActions.focusFilenameSearch): searchAlias,
    ]

    static func make(target: MainMenuActions?, includesCheckForUpdates: Bool) -> NSMenu {
        let mainMenu = NSMenu()
        for submenu in [
            appMenu(target: target, includesCheckForUpdates: includesCheckForUpdates),
            fileMenu(target: target),
            editMenu(target: target),
            videoMenu(target: target),
            viewMenu(target: target),
            windowMenu(target: target),
            helpMenu(target: target),
        ] {
            let item = NSMenuItem()
            item.submenu = submenu
            mainMenu.addItem(item)
        }
        return mainMenu
    }

    /// The Services submenu of the app menu, which AppKit fills with the system's services.
    static func servicesMenu(in mainMenu: NSMenu) -> NSMenu? {
        mainMenu.items.first?.submenu?.items.first { $0.submenu != nil }?.submenu
    }

    /// The Window menu, which AppKit fills with the list of open windows.
    static func windowMenu(in mainMenu: NSMenu) -> NSMenu? {
        mainMenu.items.dropLast().last?.submenu
    }

    /// The Help menu, which AppKit gives a search field for menu commands.
    static func helpMenu(in mainMenu: NSMenu) -> NSMenu? {
        mainMenu.items.last?.submenu
    }

    private static func item(
        _ title: String,
        _ action: Selector,
        _ key: String = "",
        _ modifiers: NSEvent.ModifierFlags = [.command],
        target: AnyObject?
    ) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
        item.keyEquivalentModifierMask = modifiers
        item.target = target
        return item
    }

    private static func submenuItem(_ title: String, _ items: [NSMenuItem]) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        let submenu = NSMenu(title: title)
        items.forEach(submenu.addItem)
        item.submenu = submenu
        return item
    }

    private static func appMenu(target: MainMenuActions?, includesCheckForUpdates: Bool) -> NSMenu {
        let menu = NSMenu(title: AppConfiguration.displayName)
        menu.addItem(item(
            String(localized: .menuAbout(AppConfiguration.displayName)),
            #selector(MainMenuActions.showAbout),
            target: target
        ))
        if includesCheckForUpdates {
            menu.addItem(item(
                String(localized: .menuCheckForUpdates),
                #selector(MainMenuActions.checkForUpdates),
                target: target
            ))
        }
        menu.addItem(.separator())
        menu.addItem(item(
            String(localized: .menuSettings),
            #selector(MainMenuActions.showSettings),
            ",",
            target: target
        ))
        menu.addItem(.separator())
        let services = NSMenuItem(title: String(localized: "menu.services", defaultValue: "Services"), action: nil, keyEquivalent: "")
        services.submenu = NSMenu(title: services.title)
        menu.addItem(services)
        menu.addItem(.separator())
        menu.addItem(item(
            String(localized: "menu.hide", defaultValue: "Hide \(AppConfiguration.displayName)"),
            #selector(NSApplication.hide(_:)),
            "h",
            target: nil
        ))
        menu.addItem(item(
            String(localized: "menu.hideOthers", defaultValue: "Hide Others"),
            #selector(NSApplication.hideOtherApplications(_:)),
            "h", [.command, .option],
            target: nil
        ))
        menu.addItem(item(
            String(localized: "menu.showAll", defaultValue: "Show All"),
            #selector(NSApplication.unhideAllApplications(_:)),
            target: nil
        ))
        menu.addItem(.separator())
        menu.addItem(item(
            String(localized: .menuQuit(AppConfiguration.displayName)),
            #selector(NSApplication.terminate(_:)),
            "q",
            target: nil
        ))
        return menu
    }

    private static func fileMenu(target: MainMenuActions?) -> NSMenu {
        let menu = NSMenu(title: String(localized: .menuFile))
        menu.addItem(item(
            String(localized: .menuFileImport),
            #selector(MainMenuActions.importVideos),
            "i", [.command, .shift],
            target: target
        ))
        menu.addItem(item(
            String(localized: "scan.action", defaultValue: "Scan for New Videos"),
            #selector(MainMenuActions.scanForNewVideos),
            "r",
            target: target
        ))
        menu.addItem(item(
            String(localized: "duplicates.find", defaultValue: "Find Duplicate Videos"),
            #selector(MainMenuActions.findDuplicateVideos),
            target: target
        ))
        menu.addItem(item(
            String(localized: "duplicates.mergeAll", defaultValue: "Merge All Duplicates"),
            #selector(MainMenuActions.mergeAllDuplicateVideos),
            target: target
        ))
        menu.addItem(.separator())
        menu.addItem(item(
            String(localized: .menuFileNewTag),
            #selector(MainMenuActions.createRootTag),
            "n", [.command, .shift],
            target: target
        ))
        // Takes the videos selected in the grid, as New Album does in Photos.
        menu.addItem(item(
            String(localized: "collection.new", defaultValue: "New Collection"),
            #selector(MainMenuActions.newCollection),
            "n",
            target: target
        ))
        menu.addItem(item(
            String(localized: "filter.saveSmartCollection", defaultValue: "Save as Smart Collection…"),
            #selector(MainMenuActions.saveAsSmartCollection),
            "s",
            target: target
        ))
        menu.addItem(.separator())
        menu.addItem(item(
            String(localized: .menuFileCloseWindow),
            #selector(NSWindow.performClose(_:)),
            "w",
            target: nil
        ))
        return menu
    }

    private static func editMenu(target: MainMenuActions?) -> NSMenu {
        let menu = NSMenu(title: String(localized: .menuEdit))
        menu.addItem(item(
            String(localized: .menuUndoLastAction),
            #selector(MainMenuActions.undoLastMutation),
            "z",
            target: target
        ))
        menu.addItem(.separator())
        StandardEditMenu.items().forEach(menu.addItem)
        menu.addItem(.separator())
        menu.addItem(item(
            String(localized: "menu.search", defaultValue: "Search"),
            #selector(MainMenuActions.focusFilenameSearch),
            "f",
            target: target
        ))
        let searchWithCommandK = item(
            String(localized: "menu.search", defaultValue: "Search"),
            #selector(MainMenuActions.focusFilenameSearch),
            "k",
            target: target
        )
        searchWithCommandK.isHidden = true
        searchWithCommandK.allowsKeyEquivalentWhenHidden = true
        menu.addItem(searchWithCommandK)
        menu.addItem(item(
            String(localized: "menu.addFilterCondition", defaultValue: "Add Filter Condition"),
            #selector(MainMenuActions.presentAddFilterMenu),
            "f", [.command, .shift],
            target: target
        ))
        // The rest of the rule bar's controls have no default shortcut; Settings > Shortcuts can give them one.
        menu.addItem(item(
            String(localized: "menu.editFilterCondition", defaultValue: "Edit Filter Condition"),
            #selector(MainMenuActions.editFilterCondition),
            target: target
        ))
        menu.addItem(item(
            String(localized: "menu.removeFilterCondition", defaultValue: "Remove Filter Condition"),
            #selector(MainMenuActions.removeFilterCondition),
            target: target
        ))
        menu.addItem(item(
            String(localized: "filter.addSort", defaultValue: "Add Sort"),
            #selector(MainMenuActions.presentAddSortMenu),
            target: target
        ))
        menu.addItem(item(
            String(localized: "grouping.add", defaultValue: "Add Grouping"),
            #selector(MainMenuActions.presentAddGroupingMenu),
            target: target
        ))
        menu.addItem(item(
            String(localized: "menu.changeTagRelationship", defaultValue: "Change Tag Relationship"),
            #selector(MainMenuActions.changeTagRelationship),
            target: target
        ))
        menu.addItem(item(
            String(localized: "menu.changeMatchCondition", defaultValue: "Change Match Condition"),
            #selector(MainMenuActions.changeMatchCondition),
            target: target
        ))
        menu.addItem(item(
            String(localized: "menu.clearSearchFiltersAndSort", defaultValue: "Clear Search, Filters, and Sort"),
            #selector(MainMenuActions.clearSearchFiltersAndSort),
            target: target
        ))
        return menu
    }

    /// Acts on the videos selected in the grid, like the grid's shortcut menu.
    private static func videoMenu(target: MainMenuActions?) -> NSMenu {
        let menu = NSMenu(title: String(localized: "menu.video", defaultValue: "Video"))
        menu.addItem(item(
            String(localized: .videoActionOpen),
            #selector(MainMenuActions.openSelectedVideos),
            "o",
            target: target
        ))
        menu.addItem(item(
            String(localized: "menu.video.quickLook", defaultValue: "Quick Look"),
            #selector(MainMenuActions.quickLookSelectedVideos),
            "y",
            target: target
        ))
        menu.addItem(item(
            String(localized: .videoActionReveal),
            #selector(MainMenuActions.revealSelectedVideos),
            "r", [.command, .shift],
            target: target
        ))
        menu.addItem(item(
            String(localized: .videoActionCopyPath),
            #selector(MainMenuActions.copySelectedVideoPaths),
            "c", [.command, .option],
            target: target
        ))
        // No default shortcut; Settings > Shortcuts can give it one.
        menu.addItem(item(
            String(localized: .videoActionCopyFilename),
            #selector(MainMenuActions.copySelectedVideoFilenames),
            target: target
        ))
        menu.addItem(.separator())
        menu.addItem(item(
            String(localized: "menu.video.addTags", defaultValue: "Add Tags"),
            #selector(MainMenuActions.addTagsToSelectedVideos),
            "t",
            target: target
        ))
        let addToCollection = NSMenuItem(
            title: String(localized: "collection.addVideos", defaultValue: "Add to Collection"),
            action: nil,
            keyEquivalent: ""
        )
        let collectionMenu = NSMenu(title: addToCollection.title)
        let filler = CollectionMenuFiller(target: target)
        collectionMenu.delegate = filler
        // The menu holds its delegate weakly; the item keeps it.
        addToCollection.representedObject = filler
        addToCollection.submenu = collectionMenu
        menu.addItem(addToCollection)
        menu.addItem(item(
            String(localized: "collection.removeVideos", defaultValue: "Remove from Collection"),
            #selector(MainMenuActions.removeSelectedVideosFromCollection),
            target: target
        ))
        let exportItem = EditorExportMenu.item(
            scope: nil,
            isEnabled: true,
            target: target,
            action: #selector(MainMenuActions.exportSelectedVideosToEditor(_:))
        )
        // Enabled with the selection, through the same validation as the other Video items.
        exportItem.submenu?.autoenablesItems = true
        menu.addItem(exportItem)
        menu.addItem(.separator())
        menu.addItem(item(
            String(localized: .videoRemoveMenuSingle),
            #selector(MainMenuActions.removeSelectedVideos),
            "\u{8}",
            target: target
        ))
        return menu
    }

    private static func viewMenu(target: MainMenuActions?) -> NSMenu {
        let menu = NSMenu(title: String(localized: "menu.view", defaultValue: "View"))
        menu.addItem(item(
            String(localized: .libraryAllVideos),
            #selector(MainMenuActions.showAllVideos),
            "1",
            target: target
        ))
        menu.addItem(item(
            String(localized: .libraryRecent),
            #selector(MainMenuActions.showRecentVideos),
            "2",
            target: target
        ))
        menu.addItem(item(
            String(localized: .libraryUntagged),
            #selector(MainMenuActions.showUntaggedVideos),
            "3",
            target: target
        ))
        menu.addItem(item(
            String(localized: "library.unavailable", defaultValue: "Unavailable Videos"),
            #selector(MainMenuActions.showUnavailableVideos),
            "4",
            target: target
        ))
        menu.addItem(.separator())
        menu.addItem(item(
            String(localized: "menu.view.zoomIn", defaultValue: "Zoom In"),
            #selector(MainMenuActions.zoomInThumbnails),
            "+",
            target: target
        ))
        // ⌘= without Shift also zooms in, as in other Mac apps; the menu shows ⌘+ only.
        let zoomInWithoutShift = item(
            String(localized: "menu.view.zoomIn", defaultValue: "Zoom In"),
            #selector(MainMenuActions.zoomInThumbnails),
            "=",
            target: target
        )
        zoomInWithoutShift.isHidden = true
        zoomInWithoutShift.allowsKeyEquivalentWhenHidden = true
        menu.addItem(zoomInWithoutShift)
        menu.addItem(item(
            String(localized: "menu.view.zoomOut", defaultValue: "Zoom Out"),
            #selector(MainMenuActions.zoomOutThumbnails),
            "-",
            target: target
        ))
        menu.addItem(item(
            String(localized: "menu.view.actualSize", defaultValue: "Actual Size"),
            #selector(MainMenuActions.resetThumbnailSize),
            "0",
            target: target
        ))
        menu.addItem(item(
            String(localized: "menu.view.aspectRatioGrid", defaultValue: "Aspect Ratio Grid"),
            #selector(MainMenuActions.toggleAspectRatioGrid),
            "0", [.command, .option],
            target: target
        ))
        menu.addItem(item(
            String(localized: "menu.view.showFileNames", defaultValue: "Show File Names"),
            #selector(MainMenuActions.toggleFileNames),
            target: target
        ))
        menu.addItem(item(
            String(localized: "menu.view.skimming", defaultValue: "Skimming"),
            #selector(MainMenuActions.toggleSkimming),
            target: target
        ))
        menu.addItem(.separator())
        menu.addItem(submenuItem(
            String(localized: "menu.view.sortBy", defaultValue: "Sort By"),
            ArrangementMenu.sortItems(target: target)
        ))
        menu.addItem(submenuItem(
            String(localized: "menu.view.groupBy", defaultValue: "Group By"),
            ArrangementMenu.groupingItems(target: target)
        ))
        menu.addItem(item(
            String(localized: "menu.view.expandAllGroups", defaultValue: "Expand All Groups"),
            #selector(MainMenuActions.expandAllGroups),
            target: target
        ))
        menu.addItem(item(
            String(localized: "menu.view.collapseAllGroups", defaultValue: "Collapse All Groups"),
            #selector(MainMenuActions.collapseAllGroups),
            target: target
        ))
        menu.addItem(.separator())
        menu.addItem(item(
            String(localized: "menu.view.hideSidebar", defaultValue: "Hide Sidebar"),
            #selector(MainMenuActions.toggleLibrarySidebar),
            "s", [.command, .control],
            target: target
        ))
        menu.addItem(item(
            String(localized: "menu.view.hideInspector", defaultValue: "Hide Inspector"),
            #selector(MainMenuActions.toggleLibraryInspector),
            "i", [.command, .option],
            target: target
        ))
        menu.addItem(.separator())
        // ⌥⌘1 and ⌥⌘2 follow the panes from left to right, next to ⌘1–⌘4 for the sidebar's presets.
        menu.addItem(item(
            String(localized: "menu.view.focusSidebar", defaultValue: "Focus Sidebar"),
            #selector(MainMenuActions.focusLibrarySidebar),
            "1", [.command, .option],
            target: target
        ))
        menu.addItem(item(
            String(localized: "menu.view.focusVideoGrid", defaultValue: "Focus Video Grid"),
            #selector(MainMenuActions.focusVideoGrid),
            "2", [.command, .option],
            target: target
        ))
        // Control-Tab moves between panes even from a text field, where Tab is taken, as in Finder and Xcode.
        menu.addItem(item(
            String(localized: "menu.view.focusNextPane", defaultValue: "Focus Next Pane"),
            #selector(MainMenuActions.focusNextPane),
            "\t", [.control],
            target: target
        ))
        menu.addItem(item(
            String(localized: "menu.view.focusPreviousPane", defaultValue: "Focus Previous Pane"),
            #selector(MainMenuActions.focusPreviousPane),
            "\t", [.control, .shift],
            target: target
        ))
        menu.addItem(.separator())
        // The window gives these two their current title, such as Hide Toolbar or Exit Full Screen.
        menu.addItem(item(
            String(localized: "menu.view.hideToolbar", defaultValue: "Hide Toolbar"),
            #selector(NSWindow.toggleToolbarShown(_:)),
            "t", [.command, .option],
            target: nil
        ))
        menu.addItem(item(
            String(localized: "menu.view.enterFullScreen", defaultValue: "Enter Full Screen"),
            #selector(NSWindow.toggleFullScreen(_:)),
            "f", [.command, .control],
            target: nil
        ))
        return menu
    }

    private static func windowMenu(target: MainMenuActions?) -> NSMenu {
        let menu = NSMenu(title: String(localized: .menuWindow))
        menu.addItem(item(
            String(localized: .menuMinimize),
            #selector(NSWindow.performMiniaturize(_:)),
            "m",
            target: nil
        ))
        menu.addItem(item(
            String(localized: "menu.window.zoom", defaultValue: "Zoom"),
            #selector(NSWindow.performZoom(_:)),
            target: nil
        ))
        menu.addItem(item(
            String(localized: "menu.window.floatOnTop", defaultValue: "Float on Top"),
            #selector(MainMenuActions.toggleFloatOnTop),
            target: target
        ))
        menu.addItem(.separator())
        // Tagivy has one main window; ⌘0 stays with View → Actual Size.
        menu.addItem(item(
            String(localized: "menu.window.showMainWindow", defaultValue: "Show Main Window"),
            #selector(MainMenuActions.showLibraryWindow),
            target: target
        ))
        menu.addItem(.separator())
        menu.addItem(item(
            String(localized: "menu.window.bringAllToFront", defaultValue: "Bring All to Front"),
            #selector(NSApplication.arrangeInFront(_:)),
            target: nil
        ))
        return menu
    }

    private static func helpMenu(target: MainMenuActions?) -> NSMenu {
        let menu = NSMenu(title: String(localized: .menuHelp))
        menu.addItem(item(
            String(localized: .menuHelpWebsite(AppConfiguration.displayName)),
            #selector(MainMenuActions.openWebsite),
            target: target
        ))
        menu.addItem(item(
            String(localized: .menuHelpReportIssue),
            #selector(MainMenuActions.reportIssue),
            target: target
        ))
        menu.addItem(.separator())
        menu.addItem(item(
            String(localized: .menuHelpSupport(AppConfiguration.displayName)),
            #selector(MainMenuActions.openSupportPage),
            target: target
        ))
        return menu
    }
}

/// Return on a selected tag or smart collection in the sidebar starts renaming it, as in Finder.
enum SidebarRenameKey {
    static let returnKeyCode: UInt16 = 36

    static func matches(_ event: NSEvent) -> Bool {
        event.type == .keyDown
            && event.keyCode == returnKeyCode
            && event.modifierFlags.intersection([.command, .control, .option, .shift]).isEmpty
    }
}

/// Home, End, Page Up and Page Down scroll the grid without changing the selection, as in Finder.
/// With Shift they extend the selection instead, to the first or last video or by a page, as Shift
/// with an arrow key does by one video or one row, so every Shift key grows the same range.
enum VideoGridScrollKey: Equatable {
    case top
    case bottom
    case pageUp
    case pageDown
    case left
    case right
    case up
    case down

    static let homeKeyCode: UInt16 = 115
    static let pageUpKeyCode: UInt16 = 116
    static let endKeyCode: UInt16 = 119
    static let pageDownKeyCode: UInt16 = 121
    static let leftArrowKeyCode: UInt16 = 123
    static let rightArrowKeyCode: UInt16 = 124
    static let downArrowKeyCode: UInt16 = 125
    static let upArrowKeyCode: UInt16 = 126

    init?(_ event: NSEvent) {
        guard event.modifierFlags.intersection([.command, .control, .option, .shift]).isEmpty else { return nil }
        self.init(keyDown: event)
    }

    static func selectionExtension(_ event: NSEvent) -> VideoGridScrollKey? {
        guard event.modifierFlags.intersection([.command, .control, .option, .shift]) == .shift else { return nil }
        if let key = VideoGridScrollKey(keyDown: event) { return key }
        guard event.type == .keyDown else { return nil }
        switch event.keyCode {
        case leftArrowKeyCode: return .left
        case rightArrowKeyCode: return .right
        case upArrowKeyCode: return .up
        case downArrowKeyCode: return .down
        default: return nil
        }
    }

    private init?(keyDown event: NSEvent) {
        guard event.type == .keyDown else { return nil }
        switch event.keyCode {
        case Self.homeKeyCode: self = .top
        case Self.endKeyCode: self = .bottom
        case Self.pageUpKeyCode: self = .pageUp
        case Self.pageDownKeyCode: self = .pageDown
        default: return nil
        }
    }

    /// The new distance from the top of the grid. A page keeps `pageOverlap` of the previous view in sight.
    func targetOffset(current: CGFloat, visibleHeight: CGFloat, contentHeight: CGFloat, pageOverlap: CGFloat) -> CGFloat {
        let maximum = max(0, contentHeight - visibleHeight)
        let page = max(visibleHeight - pageOverlap, 1)
        let target: CGFloat
        switch self {
        case .top: target = 0
        case .bottom: target = maximum
        case .pageUp: target = current - page
        case .pageDown: target = current + page
        case .left, .right, .up, .down: target = current
        }
        return min(max(target, 0), maximum)
    }

    /// The position, among `frames` in grid order, that Shift with this key extends the selection
    /// to from the video at `lead`: the first or last video, the one before or after it, or the one
    /// a row or about a page above or below in the same column.
    func selectionTarget(from lead: Int, frames: [NSRect], pageHeight: CGFloat) -> Int? {
        guard frames.indices.contains(lead) else { return nil }
        switch self {
        case .top: return 0
        case .bottom: return frames.count - 1
        case .left: return max(lead - 1, 0)
        case .right: return min(lead + 1, frames.count - 1)
        case .pageUp, .pageDown, .up, .down:
            let leadFrame = frames[lead]
            let distance = self == .pageUp || self == .pageDown ? pageHeight : 0
            let goesDown = self == .pageDown || self == .down
            let targetY = goesDown ? leadFrame.midY + distance : leadFrame.midY - distance
            // The row nearest the target height without going past it, at least one row on; then the
            // nearest column in it. At the first or last row the lead stays where it is.
            let rowYs = Set(frames.map(\.midY))
            let rowY: CGFloat
            if goesDown {
                let below = rowYs.filter { $0 > leadFrame.midY }
                rowY = below.filter { $0 <= targetY }.max() ?? below.min() ?? leadFrame.midY
            } else {
                let above = rowYs.filter { $0 < leadFrame.midY }
                rowY = above.filter { $0 >= targetY }.min() ?? above.max() ?? leadFrame.midY
            }
            let row = frames.indices.filter { frames[$0].midY == rowY }
            return row.min { abs(frames[$0].midX - leadFrame.midX) < abs(frames[$1].midX - leadFrame.midX) }
        }
    }
}

enum LibraryPane: CaseIterable, Equatable {
    case sidebar
    case videoGrid
    case inspector

    /// The pane after (or before) `current` among those that can take focus now, wrapping around.
    /// From outside any pane, the next pane is the first one and the previous pane the last one.
    static func neighbor(of current: LibraryPane?, in available: [LibraryPane], forward: Bool) -> LibraryPane? {
        let ordered = allCases.filter(available.contains)
        guard ordered.isEmpty == false else { return nil }
        guard let current, let index = allCases.firstIndex(of: current) else {
            return forward ? ordered.first : ordered.last
        }
        let candidates = forward
            ? Array(allCases[(index + 1)...]) + Array(allCases[...index])
            : Array(allCases[..<index].reversed()) + Array(allCases[index...].reversed())
        return candidates.first { ordered.contains($0) && $0 != current } ?? ordered.first
    }
}

/// Command-Down Arrow in the grid opens the selected videos, as in Finder.
enum VideoGridOpenKey {
    static let downArrowKeyCode: UInt16 = 125

    static func matches(_ event: NSEvent) -> Bool {
        event.type == .keyDown
            && event.keyCode == downArrowKeyCode
            && event.modifierFlags.intersection([.command, .control, .option, .shift]) == [.command]
    }
}

import AppKit
import XCTest
@testable import Tagivy

@MainActor
final class MainMenuTests: XCTestCase {
    private struct Shortcut: Hashable, CustomStringConvertible {
        let key: String
        let modifiers: NSEvent.ModifierFlags.RawValue

        init(_ key: String, _ modifiers: NSEvent.ModifierFlags) {
            self.key = key
            self.modifiers = modifiers.intersection(.deviceIndependentFlagsMask).rawValue
        }

        var description: String { "\(NSEvent.ModifierFlags(rawValue: modifiers)) \(key.debugDescription)" }
    }

    // An Objective-C exception crashes the app where it is raised instead of being swallowed by AppKit.
    func testAppCrashesOnExceptionsInsteadOfContinuing() {
        XCTAssertTrue(UserDefaults.standard.bool(forKey: "NSApplicationCrashOnExceptions"))
    }

    func testEveryCommandHasItsShortcut() throws {
        let expected: [(Selector, Shortcut)] = [
            (#selector(MainMenuActions.showSettings), Shortcut(",", [.command])),
            (#selector(NSApplication.terminate(_:)), Shortcut("q", [.command])),
            (#selector(NSApplication.hide(_:)), Shortcut("h", [.command])),
            (#selector(NSApplication.hideOtherApplications(_:)), Shortcut("h", [.command, .option])),

            (#selector(MainMenuActions.importVideos), Shortcut("i", [.command, .shift])),
            (#selector(MainMenuActions.scanForNewVideos), Shortcut("r", [.command])),
            (#selector(MainMenuActions.createRootTag), Shortcut("n", [.command, .shift])),
            (#selector(MainMenuActions.newCollection), Shortcut("n", [.command])),
            (#selector(MainMenuActions.saveAsSmartCollection), Shortcut("s", [.command])),
            (#selector(NSWindow.performClose(_:)), Shortcut("w", [.command])),

            (#selector(MainMenuActions.undoLastMutation), Shortcut("z", [.command])),
            (#selector(MainMenuActions.presentAddFilterMenu), Shortcut("f", [.command, .shift])),

            (#selector(MainMenuActions.openSelectedVideos), Shortcut("o", [.command])),
            (#selector(MainMenuActions.quickLookSelectedVideos), Shortcut("y", [.command])),
            (#selector(MainMenuActions.revealSelectedVideos), Shortcut("r", [.command, .shift])),
            (#selector(MainMenuActions.copySelectedVideoPaths), Shortcut("c", [.command, .option])),
            (#selector(MainMenuActions.addTagsToSelectedVideos), Shortcut("t", [.command])),
            (#selector(MainMenuActions.removeSelectedVideos), Shortcut("\u{8}", [.command])),

            (#selector(MainMenuActions.showAllVideos), Shortcut("1", [.command])),
            (#selector(MainMenuActions.showRecentVideos), Shortcut("2", [.command])),
            (#selector(MainMenuActions.showUntaggedVideos), Shortcut("3", [.command])),
            (#selector(MainMenuActions.showUnavailableVideos), Shortcut("4", [.command])),
            (#selector(MainMenuActions.zoomOutThumbnails), Shortcut("-", [.command])),
            (#selector(MainMenuActions.resetThumbnailSize), Shortcut("0", [.command])),
            (#selector(MainMenuActions.toggleLibrarySidebar), Shortcut("s", [.command, .control])),
            (#selector(MainMenuActions.toggleLibraryInspector), Shortcut("i", [.command, .option])),
            (#selector(MainMenuActions.focusLibrarySidebar), Shortcut("1", [.command, .option])),
            (#selector(MainMenuActions.focusVideoGrid), Shortcut("2", [.command, .option])),
            (#selector(MainMenuActions.focusNextPane), Shortcut("\t", [.control])),
            (#selector(MainMenuActions.focusPreviousPane), Shortcut("\t", [.control, .shift])),
            (#selector(NSWindow.toggleToolbarShown(_:)), Shortcut("t", [.command, .option])),
            (#selector(NSWindow.toggleFullScreen(_:)), Shortcut("f", [.command, .control])),

            (#selector(NSWindow.performMiniaturize(_:)), Shortcut("m", [.command])),
        ]
        let items = allItems()
        for (action, shortcut) in expected {
            let matching = items.filter { $0.action == action }
            XCTAssertEqual(matching.count, 1, "\(action)")
            let item = try XCTUnwrap(matching.first, "\(action)")
            XCTAssertEqual(Shortcut(item.keyEquivalent, item.keyEquivalentModifierMask), shortcut, "\(action)")
        }
    }

    // Copy Filename follows Copy Pathname in the Video menu with no shortcut of its own, so
    // Settings > Shortcuts can give it one without taking a key from another command.
    func testCopyFilenameFollowsCopyPathnameWithoutAShortcut() throws {
        let menu = MainMenu.make(target: nil, includesCheckForUpdates: false)
        let videoItems = try XCTUnwrap(menu.items[3].submenu).items
        let pathIndex = try XCTUnwrap(videoItems.firstIndex { $0.action == #selector(MainMenuActions.copySelectedVideoPaths) })
        let filenameItem = videoItems[pathIndex + 1]
        XCTAssertEqual(filenameItem.action, #selector(MainMenuActions.copySelectedVideoFilenames))
        XCTAssertEqual(filenameItem.keyEquivalent, "")
    }

    // The filter bar's other controls follow Add Filter Condition in the Edit menu without a shortcut,
    // so Settings > Shortcuts can give them one without taking a key from another command.
    func testFilterBarControlsFollowAddFilterConditionWithoutShortcuts() throws {
        let menu = MainMenu.make(target: nil, includesCheckForUpdates: false)
        let editItems = try XCTUnwrap(menu.items[2].submenu).items
        let addFilterIndex = try XCTUnwrap(editItems.firstIndex { $0.action == #selector(MainMenuActions.presentAddFilterMenu) })
        let following = editItems[(addFilterIndex + 1)...].prefix(7)
        XCTAssertEqual(following.map(\.action), [
            #selector(MainMenuActions.editFilterCondition),
            #selector(MainMenuActions.removeFilterCondition),
            #selector(MainMenuActions.presentAddSortMenu),
            #selector(MainMenuActions.presentAddGroupingMenu),
            #selector(MainMenuActions.changeTagRelationship),
            #selector(MainMenuActions.changeMatchCondition),
            #selector(MainMenuActions.clearSearchFiltersAndSort),
        ])
        XCTAssertTrue(following.allSatisfy { $0.keyEquivalent.isEmpty })
    }

    // A toolbar button's tooltip names the shortcut of the menu command it runs, if it has one.
    func testToolbarToolTipsNameTheCommandShortcut() {
        XCTAssertEqual(
            ToolbarShortcutHint.toolTip(label: "Aspect Ratio Grid", shortcut: "⌥⌘0"),
            "Aspect Ratio Grid (⌥⌘0)"
        )
        XCTAssertEqual(ToolbarShortcutHint.toolTip(label: "Aspect Ratio Grid", shortcut: nil), "Aspect Ratio Grid")
    }

    // Every toolbar button runs a menu command and its tooltip names that command's shortcut,
    // whose default matches the menu's.
    func testEveryToolbarButtonNamesItsMenuCommandShortcut() throws {
        let (library, items) = makeLibraryToolbarItems()
        let buttonItems = items
            .flatMap { ($0 as? NSToolbarItemGroup)?.subitems ?? [$0] }
            .filter { $0.view is NSButton }
        XCTAssertFalse(buttonItems.isEmpty)
        let menuItems = allItems()
        for item in buttonItems {
            let name = item.itemIdentifier.rawValue
            let hint = try XCTUnwrap(library.toolbarShortcutHints.first { $0.item === item }, "\(name) has no menu command")
            let menuItem = try XCTUnwrap(menuItems.first { $0.action == hint.action && $0.isHidden == false }, name)
            let menuShortcut = KeyShortcut(key: menuItem.keyEquivalent, modifiers: menuItem.keyEquivalentModifierMask)
            XCTAssertEqual(hint.defaultText, menuShortcut.displayString, name)
            let shortcut = ShortcutHints.text(for: hint.action, default: hint.defaultText)
            XCTAssertEqual(item.toolTip, ToolbarShortcutHint.toolTip(label: hint.label, shortcut: shortcut), name)
        }
    }

    // Between the title and the search field, related controls form one group so a narrowing
    // window moves them into the overflow menu together, before anything else. A standalone
    // button there must be listed here on purpose.
    func testToolbarKeepsRelatedControlsTogetherAndOverflowsThemFirst() throws {
        let (_, items) = makeLibraryToolbarItems()
        let ids = items.map(\.itemIdentifier)
        let titleIndex = try XCTUnwrap(ids.firstIndex(of: LibrarySplitViewController.contextTitleItemIdentifier))
        let searchIndex = try XCTUnwrap(ids.firstIndex(of: LibrarySplitViewController.searchItemIdentifier))
        let standaloneButtonsAllowed: Set = [
            LibrarySplitViewController.scanItemIdentifier,
            LibrarySplitViewController.aspectRatioGridItemIdentifier,
        ]
        let spacers: Set<NSToolbarItem.Identifier> = [.flexibleSpace, .space]
        for item in items[(titleIndex + 1)..<searchIndex] where spacers.contains(item.itemIdentifier) == false {
            XCTAssertTrue(
                item is NSToolbarItemGroup || standaloneButtonsAllowed.contains(item.itemIdentifier),
                "\(item.itemIdentifier.rawValue) should join a group of related controls"
            )
        }
        let zoom = try XCTUnwrap(items.first { $0.itemIdentifier == LibrarySplitViewController.zoomItemIdentifier } as? NSToolbarItemGroup)
        let aspectRatioGrid = try XCTUnwrap(items.first { $0.itemIdentifier == LibrarySplitViewController.aspectRatioGridItemIdentifier })
        XCTAssertEqual(ids.firstIndex(of: aspectRatioGrid.itemIdentifier).map { $0 + 1 }, ids.firstIndex(of: zoom.itemIdentifier))
        let firstToOverflow = [aspectRatioGrid, zoom]
        XCTAssertLessThan(aspectRatioGrid.visibilityPriority.rawValue, zoom.visibilityPriority.rawValue)
        for item in items where firstToOverflow.contains(where: { $0 === item }) == false && spacers.contains(item.itemIdentifier) == false {
            XCTAssertGreaterThan(item.visibilityPriority.rawValue, zoom.visibilityPriority.rawValue, item.itemIdentifier.rawValue)
        }
    }

    // macOS 26 insets the hover highlight only for buttons at either end of a group's capsule,
    // so a button in the middle of a group would get a larger highlight than its neighbors.
    func testToolbarGroupsKeepButtonsAtTheirEnds() {
        let (_, items) = makeLibraryToolbarItems()
        for group in items.compactMap({ $0 as? NSToolbarItemGroup }) {
            for item in group.subitems.dropFirst().dropLast() {
                XCTAssertFalse(item.view is NSButton, "\(item.itemIdentifier.rawValue) sits inside \(group.itemIdentifier.rawValue)")
            }
        }
    }

    private func makeLibraryToolbarItems() -> (LibrarySplitViewController, [NSToolbarItem]) {
        let library = LibrarySplitViewController(
            onCancelImport: {},
            onImportDroppedItems: { _, _ in },
            onScanForNewVideos: {},
            onChooseAdditionalScanFolders: {},
            onImportScannedVideos: { _ in },
            onClearScanResults: {},
            onRemoveVideos: { _, completion in completion(false) },
            onRelinkVideos: { _ in },
            onRetryRelinkVideo: { _ in },
            onUndoLastMutation: {},
            onEndVideoRemovalUndo: {},
            onOpenVideo: { _ in },
            onRevealVideos: { _ in },
            onCopyPaths: { _ in },
            onPreviewVideos: { _ in },
            thumbnailURL: { _ in nil },
            resolveVideos: { _ in .empty },
            resolveVideosInScopes: { _ in .empty },
            filePath: { _ in nil },
            offlineSourceName: { _ in nil },
            onQueryChanged: { _, _, _ in },
            onCreateSmartCollection: { _, _, completion in completion(nil) },
            onUpdateCollection: { _, _, _, completion in completion(nil) },
            onDeleteCollection: { _, completion in completion(false) },
            onCreateTag: { _, _ in },
            onRenameTag: { _, _ in },
            onDeleteTags: { _ in },
            onMoveTags: { _, _, _ in },
            onSetTagColor: { _, _ in },
            onMergeTags: { _, _ in },
            onAssignVideos: { _, _ in },
            onAssignTagID: { _, _ in },
            onApplyTagDraft: { _, _, _, completion in completion(false) },
            loadTagStates: { _, completion in completion([:]) }
        )
        library.loadViewIfNeeded()
        let toolbar = NSToolbar(identifier: LibrarySplitViewController.toolbarIdentifier)
        let items = library.toolbarDefaultItemIdentifiers(toolbar).map { identifier in
            library.toolbar(toolbar, itemForItemIdentifier: identifier, willBeInsertedIntoToolbar: true)
                ?? NSToolbarItem(itemIdentifier: identifier)
        }
        return (library, items)
    }

    func testZoomInShowsCommandPlusAndAlsoAnswersCommandEquals() {
        let zoomIn = allItems().filter { $0.action == #selector(MainMenuActions.zoomInThumbnails) }
        let visible = zoomIn.filter { $0.isHidden == false }
        let hidden = zoomIn.filter(\.isHidden)

        XCTAssertEqual(visible.map { Shortcut($0.keyEquivalent, $0.keyEquivalentModifierMask) }, [Shortcut("+", [.command])])
        XCTAssertEqual(hidden.map { Shortcut($0.keyEquivalent, $0.keyEquivalentModifierMask) }, [Shortcut("=", [.command])])
        XCTAssertTrue(hidden.allSatisfy(\.allowsKeyEquivalentWhenHidden))
    }

    func testSearchShowsCommandFAndAlsoAnswersCommandK() {
        let search = allItems().filter { $0.action == #selector(MainMenuActions.focusFilenameSearch) }
        let visible = search.filter { $0.isHidden == false }
        let hidden = search.filter(\.isHidden)

        XCTAssertEqual(visible.map { Shortcut($0.keyEquivalent, $0.keyEquivalentModifierMask) }, [Shortcut("f", [.command])])
        XCTAssertEqual(hidden.map { Shortcut($0.keyEquivalent, $0.keyEquivalentModifierMask) }, [Shortcut("k", [.command])])
        XCTAssertTrue(hidden.allSatisfy(\.allowsKeyEquivalentWhenHidden))
    }

    func testNoTwoMenuItemsShareAShortcut() {
        var seen: [Shortcut: String] = [:]
        for item in allItems() where item.keyEquivalent.isEmpty == false {
            let shortcut = Shortcut(item.keyEquivalent, item.keyEquivalentModifierMask)
            XCTAssertNil(seen[shortcut], "\(shortcut) is used by both \(seen[shortcut] ?? "") and \(item.title)")
            seen[shortcut] = item.title
        }
    }

    func testVideoMenuSitsBetweenEditAndView() {
        let menu = MainMenu.make(target: nil, includesCheckForUpdates: false)
        let firstActions = menu.items.map { $0.submenu?.items.first(where: { $0.action != nil })?.action }

        XCTAssertEqual(firstActions.count, 7)
        XCTAssertEqual(firstActions[2], #selector(MainMenuActions.undoLastMutation))
        XCTAssertEqual(firstActions[3], #selector(MainMenuActions.openSelectedVideos))
        XCTAssertEqual(firstActions[4], #selector(MainMenuActions.showAllVideos))
        XCTAssertTrue(MainMenu.windowMenu(in: menu)?.items.contains {
            $0.action == #selector(NSApplication.arrangeInFront(_:))
        } == true)
    }

    func testAppMenuHasServicesAndHideCommands() throws {
        let menu = MainMenu.make(target: nil, includesCheckForUpdates: false)
        let appItems = try XCTUnwrap(menu.items.first?.submenu).items
        XCTAssertNotNil(MainMenu.servicesMenu(in: menu))
        let actions = appItems.map { $0.submenu == nil ? $0.action : #selector(NSMenu.submenuAction(_:)) }
            .compactMap { $0 }
        XCTAssertEqual(actions, [
            #selector(MainMenuActions.showAbout),
            #selector(MainMenuActions.showSettings),
            #selector(NSMenu.submenuAction(_:)),
            #selector(NSApplication.hide(_:)),
            #selector(NSApplication.hideOtherApplications(_:)),
            #selector(NSApplication.unhideAllApplications(_:)),
            #selector(NSApplication.terminate(_:)),
        ])
    }

    // The Help menu is last, as in other Mac apps, and asks for support only as its final item.
    func testHelpMenuIsLastAndEndsWithSupport() throws {
        let menu = MainMenu.make(target: nil, includesCheckForUpdates: false)
        let helpMenu = try XCTUnwrap(MainMenu.helpMenu(in: menu))
        XCTAssertEqual(helpMenu.title, String(localized: .menuHelp))
        XCTAssertEqual(helpMenu.items.compactMap(\.action), [
            #selector(MainMenuActions.openWebsite),
            #selector(MainMenuActions.reportIssue),
            #selector(MainMenuActions.openSupportPage),
        ])
        XCTAssertTrue(helpMenu.items.allSatisfy { $0.keyEquivalent.isEmpty })
        XCTAssertNotEqual(MainMenu.windowMenu(in: menu), helpMenu)
    }

    func testWebsiteAndSupportPagesOpenInTheAppLanguage() {
        XCTAssertEqual(AppLinks.website(language: "zh-Hans").absoluteString, "https://zhxl.me/zh/tagivy/")
        XCTAssertEqual(AppLinks.website(language: "en").absoluteString, "https://zhxl.me/tagivy/")
        XCTAssertEqual(AppLinks.website(language: "ja").absoluteString, "https://zhxl.me/tagivy/")
        XCTAssertEqual(AppLinks.support(language: "zh-Hans").absoluteString, "https://zhxl.me/zh/tagivy/support/")
        XCTAssertEqual(AppLinks.support(language: "ja").absoluteString, "https://zhxl.me/tagivy/support/")
    }

    func testWindowMenuShowsTheMainWindowWithoutAShortcut() throws {
        let menu = MainMenu.make(target: nil, includesCheckForUpdates: false)
        let item = try XCTUnwrap(MainMenu.windowMenu(in: menu)?.items.first {
            $0.action == #selector(MainMenuActions.showLibraryWindow)
        })
        XCTAssertEqual(item.title, String(localized: "menu.window.showMainWindow", defaultValue: "Show Main Window"))
        // ⌘0 belongs to View → Actual Size.
        XCTAssertEqual(item.keyEquivalent, "")
    }

    func testFloatOnTopIsInTheWindowMenuWithoutAShortcut() throws {
        let menu = MainMenu.make(target: nil, includesCheckForUpdates: false)
        let item = try XCTUnwrap(MainMenu.windowMenu(in: menu)?.items.first {
            $0.action == #selector(MainMenuActions.toggleFloatOnTop)
        })
        XCTAssertEqual(item.keyEquivalent, "")
    }

    // Skimming has no default key, so it can't take a key someone already gave a tag; one can be set in Settings.
    func testSkimmingIsInTheViewMenuWithoutAShortcut() throws {
        let menu = MainMenu.make(target: nil, includesCheckForUpdates: false)
        let viewMenu = try XCTUnwrap(menu.items.first { $0.submenu?.title == String(localized: "menu.view", defaultValue: "View") }?.submenu)
        let item = try XCTUnwrap(viewMenu.items.first { $0.action == #selector(MainMenuActions.toggleSkimming) })
        XCTAssertEqual(item.keyEquivalent, "")
        let catalog = ShortcutCatalog(defaultMenu: menu)
        XCTAssertTrue(catalog.menuCommands.contains {
            $0.id == ShortcutCommand.menuID(action: #selector(MainMenuActions.toggleSkimming), variant: nil)
        })
    }

    func testSidebarShortcutHintsMatchTheViewMenu() {
        let items = allItems()
        let presets: [(LibraryFilter, Selector)] = [
            (.all, #selector(MainMenuActions.showAllVideos)),
            (.recent, #selector(MainMenuActions.showRecentVideos)),
            (.untagged, #selector(MainMenuActions.showUntaggedVideos)),
            (.unavailable, #selector(MainMenuActions.showUnavailableVideos)),
        ]
        for (filter, action) in presets {
            let node = SidebarFilterNode(title: "", systemImageName: "film", filter: filter, videoCount: 1)
            let key = items.first { $0.action == action }?.keyEquivalent ?? ""
            XCTAssertEqual(node.shortcutHint, "⌘\(key)")
        }
    }

    func testReturnWithoutModifiersRenamesInTheSidebar() throws {
        XCTAssertTrue(SidebarRenameKey.matches(try keyEvent(SidebarRenameKey.returnKeyCode)))
        XCTAssertFalse(SidebarRenameKey.matches(try keyEvent(SidebarRenameKey.returnKeyCode, modifiers: .command)))
        XCTAssertFalse(SidebarRenameKey.matches(try keyEvent(SidebarRenameKey.returnKeyCode, modifiers: .option)))
        XCTAssertFalse(SidebarRenameKey.matches(try keyEvent(SidebarDeleteKey.deleteKeyCode)))
    }

    func testCommandDownArrowOpensInTheGrid() throws {
        let code = VideoGridOpenKey.downArrowKeyCode
        // Arrow keys also carry the function and numeric pad flags.
        XCTAssertTrue(VideoGridOpenKey.matches(try keyEvent(code, modifiers: [.command, .function, .numericPad])))
        XCTAssertFalse(VideoGridOpenKey.matches(try keyEvent(code, modifiers: [.function, .numericPad])))
        XCTAssertFalse(VideoGridOpenKey.matches(try keyEvent(code, modifiers: [.command, .shift])))
    }

    func testHomeEndAndPageKeysScrollTheGrid() throws {
        let keys: [(UInt16, VideoGridScrollKey)] = [
            (VideoGridScrollKey.homeKeyCode, .top),
            (VideoGridScrollKey.endKeyCode, .bottom),
            (VideoGridScrollKey.pageUpKeyCode, .pageUp),
            (VideoGridScrollKey.pageDownKeyCode, .pageDown),
        ]
        for (code, key) in keys {
            XCTAssertEqual(VideoGridScrollKey(try keyEvent(code, modifiers: [.function])), key)
            XCTAssertNil(VideoGridScrollKey(try keyEvent(code, modifiers: [.function, .shift])))
            XCTAssertEqual(VideoGridScrollKey.selectionExtension(try keyEvent(code, modifiers: [.function, .shift])), key)
            XCTAssertNil(VideoGridScrollKey.selectionExtension(try keyEvent(code, modifiers: [.function])))
            XCTAssertNil(VideoGridScrollKey.selectionExtension(try keyEvent(code, modifiers: [.function, .shift, .command])))
        }
        XCTAssertNil(VideoGridScrollKey(try keyEvent(VideoGridOpenKey.downArrowKeyCode)))
    }

    func testShiftPageKeysExtendTheSelectionByAPageInTheSameColumn() {
        // Three columns, four rows of 100pt cells, top-down as in a flipped grid.
        let frames = (0..<12).map { NSRect(x: CGFloat($0 % 3) * 100, y: CGFloat($0 / 3) * 100, width: 100, height: 100) }
        XCTAssertEqual(VideoGridScrollKey.top.selectionTarget(from: 7, frames: frames, pageHeight: 250), 0)
        XCTAssertEqual(VideoGridScrollKey.bottom.selectionTarget(from: 1, frames: frames, pageHeight: 250), 11)
        // From the middle of the second row, a 250pt page lands two rows down in the same column.
        XCTAssertEqual(VideoGridScrollKey.pageDown.selectionTarget(from: 4, frames: frames, pageHeight: 250), 10)
        XCTAssertEqual(VideoGridScrollKey.pageUp.selectionTarget(from: 10, frames: frames, pageHeight: 250), 4)
        // A page past either end stops at the last or first row.
        XCTAssertEqual(VideoGridScrollKey.pageDown.selectionTarget(from: 8, frames: frames, pageHeight: 250), 11)
        XCTAssertEqual(VideoGridScrollKey.pageUp.selectionTarget(from: 2, frames: frames, pageHeight: 250), 2)
        // A page shorter than a row still moves one row.
        XCTAssertEqual(VideoGridScrollKey.pageDown.selectionTarget(from: 4, frames: frames, pageHeight: 40), 7)
        XCTAssertEqual(VideoGridScrollKey.pageUp.selectionTarget(from: 4, frames: frames, pageHeight: 40), 1)
    }

    func testShiftArrowKeysExtendTheSameRangeAsShiftPageKeys() throws {
        let keys: [(UInt16, VideoGridScrollKey)] = [
            (VideoGridScrollKey.leftArrowKeyCode, .left),
            (VideoGridScrollKey.rightArrowKeyCode, .right),
            (VideoGridScrollKey.upArrowKeyCode, .up),
            (VideoGridScrollKey.downArrowKeyCode, .down),
        ]
        for (code, key) in keys {
            let arrow: NSEvent.ModifierFlags = [.function, .numericPad]
            XCTAssertEqual(VideoGridScrollKey.selectionExtension(try keyEvent(code, modifiers: arrow.union(.shift))), key)
            // Plain arrows move the selection and don't scroll; Command and Option keep their own meanings.
            XCTAssertNil(VideoGridScrollKey(try keyEvent(code, modifiers: arrow)))
            XCTAssertNil(VideoGridScrollKey.selectionExtension(try keyEvent(code, modifiers: arrow)))
            XCTAssertNil(VideoGridScrollKey.selectionExtension(try keyEvent(code, modifiers: arrow.union([.shift, .command]))))
        }
        let frames = (0..<12).map { NSRect(x: CGFloat($0 % 3) * 100, y: CGFloat($0 / 3) * 100, width: 100, height: 100) }
        XCTAssertEqual(VideoGridScrollKey.right.selectionTarget(from: 4, frames: frames, pageHeight: 250), 5)
        XCTAssertEqual(VideoGridScrollKey.right.selectionTarget(from: 5, frames: frames, pageHeight: 250), 6)
        XCTAssertEqual(VideoGridScrollKey.left.selectionTarget(from: 3, frames: frames, pageHeight: 250), 2)
        XCTAssertEqual(VideoGridScrollKey.down.selectionTarget(from: 4, frames: frames, pageHeight: 250), 7)
        XCTAssertEqual(VideoGridScrollKey.up.selectionTarget(from: 4, frames: frames, pageHeight: 250), 1)
        // At either end the far end stays put.
        XCTAssertEqual(VideoGridScrollKey.left.selectionTarget(from: 0, frames: frames, pageHeight: 250), 0)
        XCTAssertEqual(VideoGridScrollKey.right.selectionTarget(from: 11, frames: frames, pageHeight: 250), 11)
        XCTAssertEqual(VideoGridScrollKey.down.selectionTarget(from: 10, frames: frames, pageHeight: 250), 10)
        XCTAssertEqual(VideoGridScrollKey.up.selectionTarget(from: 1, frames: frames, pageHeight: 250), 1)
    }

    func testGridPageScrollingStaysInsideTheContent() {
        func offset(_ key: VideoGridScrollKey, from current: CGFloat) -> CGFloat {
            key.targetOffset(current: current, visibleHeight: 500, contentHeight: 2000, pageOverlap: 20)
        }
        XCTAssertEqual(offset(.top, from: 900), 0)
        XCTAssertEqual(offset(.bottom, from: 0), 1500)
        XCTAssertEqual(offset(.pageDown, from: 0), 480)
        XCTAssertEqual(offset(.pageDown, from: 1400), 1500)
        XCTAssertEqual(offset(.pageUp, from: 900), 420)
        XCTAssertEqual(offset(.pageUp, from: 100), 0)
        XCTAssertEqual(
            VideoGridScrollKey.bottom.targetOffset(current: 0, visibleHeight: 500, contentHeight: 300, pageOverlap: 0),
            0
        )
    }

    func testControlTabCyclesThroughTheAvailablePanes() {
        let all = LibraryPane.allCases
        XCTAssertEqual(LibraryPane.neighbor(of: .sidebar, in: all, forward: true), .videoGrid)
        XCTAssertEqual(LibraryPane.neighbor(of: .inspector, in: all, forward: true), .sidebar)
        XCTAssertEqual(LibraryPane.neighbor(of: .sidebar, in: all, forward: false), .inspector)
        XCTAssertEqual(LibraryPane.neighbor(of: .videoGrid, in: all, forward: false), .sidebar)
        XCTAssertEqual(LibraryPane.neighbor(of: nil, in: all, forward: true), .sidebar)
        XCTAssertEqual(LibraryPane.neighbor(of: nil, in: all, forward: false), .inspector)
        // A hidden sidebar or an inspector with nothing to focus is skipped.
        XCTAssertEqual(LibraryPane.neighbor(of: .videoGrid, in: [.videoGrid, .inspector], forward: true), .inspector)
        XCTAssertEqual(LibraryPane.neighbor(of: .inspector, in: [.videoGrid, .inspector], forward: true), .videoGrid)
        XCTAssertEqual(LibraryPane.neighbor(of: .sidebar, in: [.videoGrid], forward: true), .videoGrid)
        XCTAssertEqual(LibraryPane.neighbor(of: .videoGrid, in: [.videoGrid], forward: true), .videoGrid)
        XCTAssertNil(LibraryPane.neighbor(of: .videoGrid, in: [], forward: true))
    }

    func testOpeningMoreThanTenVideosAsksFirst() {
        XCTAssertFalse(OpenVideosConfirmation.isNeeded(count: 1))
        XCTAssertFalse(OpenVideosConfirmation.isNeeded(count: 10))
        XCTAssertTrue(OpenVideosConfirmation.isNeeded(count: 11))
    }

    private func allItems() -> [NSMenuItem] {
        func flatten(_ menu: NSMenu) -> [NSMenuItem] {
            menu.items.flatMap { item in [item] + (item.submenu.map(flatten) ?? []) }
        }
        return flatten(MainMenu.make(target: nil, includesCheckForUpdates: true))
    }

    private func keyEvent(_ keyCode: UInt16, modifiers: NSEvent.ModifierFlags = []) throws -> NSEvent {
        try XCTUnwrap(NSEvent.keyEvent(
            with: .keyDown,
            location: .zero,
            modifierFlags: modifiers,
            timestamp: 0,
            windowNumber: 0,
            context: nil,
            characters: "",
            charactersIgnoringModifiers: "",
            isARepeat: false,
            keyCode: keyCode
        ))
    }
}

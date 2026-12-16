import AppKit
import XCTest
@testable import Tagivy

@MainActor
final class ArrangementMenuTests: XCTestCase {
    private func viewSubmenu(_ title: String) throws -> NSMenu {
        let menu = MainMenu.make(target: nil, includesCheckForUpdates: false)
        let viewMenu = try XCTUnwrap(menu.items.first {
            $0.submenu?.title == String(localized: "menu.view", defaultValue: "View")
        }?.submenu)
        return try XCTUnwrap(viewMenu.items.first { $0.title == title }?.submenu)
    }

    private func choice(_ items: [NSMenuItem], _ action: Selector, _ rawValue: String) throws -> NSMenuItem {
        try XCTUnwrap(items.first {
            $0.action == action && ($0.representedObject as? ArrangementMenuChoice)?.rawValue == rawValue
        })
    }

    private func state(
        sort: LibraryVideoSort? = .standard,
        defaultSort: LibraryVideoSort = .standard,
        grouping: VideoGroupingPreference = .standard
    ) -> ArrangementMenuState {
        ArrangementMenuState(sort: sort, defaultSort: defaultSort, grouping: grouping)
    }

    // As in Finder: Sort By ⌃⌥⌘1…, Group By ⌃⌘1…, and ⌃⌘0 for no grouping.
    func testViewMenuSortsAndGroupsWithFinderShortcuts() throws {
        let sortBy = try viewSubmenu(String(localized: "menu.view.sortBy", defaultValue: "Sort By"))
        let sortShortcuts = sortBy.items.filter { $0.action == #selector(MainMenuActions.sortVideosBy(_:)) }.map {
            "\(($0.representedObject as? ArrangementMenuChoice)?.rawValue ?? "") \($0.keyEquivalent)"
        }
        XCTAssertEqual(sortShortcuts, [
            "collectionOrder ", "filename 1", "added 2", "created 3", "modified 4", "duration 5", "fileSize 6", "resolution 7",
        ])
        let filename = try choice(sortBy.items, #selector(MainMenuActions.sortVideosBy(_:)), "filename")
        XCTAssertEqual(filename.keyEquivalentModifierMask, [.control, .option, .command])

        let groupBy = try viewSubmenu(String(localized: "menu.view.groupBy", defaultValue: "Group By"))
        let none = try choice(groupBy.items, #selector(MainMenuActions.groupVideosBy(_:)), "none")
        XCTAssertEqual(none.keyEquivalent, "0")
        XCTAssertEqual(none.keyEquivalentModifierMask, [.control, .command])
        let frameRate = try choice(groupBy.items, #selector(MainMenuActions.groupVideosBy(_:)), "frameRate")
        XCTAssertEqual(frameRate.keyEquivalent, "9")
    }

    // Each sort key, grouping and order is its own command in Settings > Shortcuts.
    func testEachChoiceIsItsOwnShortcutCommand() {
        let catalog = ShortcutCatalog(defaultMenu: MainMenu.make(target: nil, includesCheckForUpdates: false))
        let ids = Set(catalog.menuCommands.map(\.id))
        XCTAssertEqual(ids.count, catalog.menuCommands.count)
        for key in LibraryVideoSortKey.allCases {
            XCTAssertTrue(ids.contains(ShortcutCommand.menuID(action: #selector(MainMenuActions.sortVideosBy(_:)), variant: key.rawValue)))
        }
        for key in VideoGroupingKey.allCases {
            XCTAssertTrue(ids.contains(ShortcutCommand.menuID(action: #selector(MainMenuActions.groupVideosBy(_:)), variant: key.rawValue)))
        }
        for direction in ["ascending", "descending"] {
            XCTAssertTrue(ids.contains(ShortcutCommand.menuID(action: #selector(MainMenuActions.setVideoSortDirection(_:)), variant: direction)))
            XCTAssertTrue(ids.contains(ShortcutCommand.menuID(action: #selector(MainMenuActions.setVideoGroupingDirection(_:)), variant: direction)))
        }
        // Export commands keep the ids saved by earlier versions.
        XCTAssertTrue(ids.contains("menu.exportSelectedVideosToEditor:.fcp7XML"))
    }

    func testAnotherSortKeyStartsInItsUsualOrderAndTheSameKeyKeepsItsOrder() throws {
        let items = ArrangementMenu.sortItems(target: nil, includesShortcuts: false)
        let added = try choice(items, #selector(MainMenuActions.sortVideosBy(_:)), "added")
        let duration = try choice(items, #selector(MainMenuActions.sortVideosBy(_:)), "duration")
        let descending = try choice(items, #selector(MainMenuActions.setVideoSortDirection(_:)), "descending")

        XCTAssertEqual(ArrangementMenu.sort(choosing: added, from: .standard), LibraryVideoSort(key: .added, direction: .descending))
        XCTAssertEqual(ArrangementMenu.sort(choosing: duration, from: .standard), LibraryVideoSort(key: .duration, direction: .ascending))
        let durationDown = LibraryVideoSort(key: .duration, direction: .descending)
        XCTAssertEqual(ArrangementMenu.sort(choosing: duration, from: durationDown), durationDown)
        XCTAssertEqual(ArrangementMenu.sort(choosing: descending, from: .standard), LibraryVideoSort(key: .filename, direction: .descending))
    }

    func testSortItemsFollowTheView() throws {
        let items = ArrangementMenu.sortItems(target: nil, includesShortcuts: false)
        let filename = try choice(items, #selector(MainMenuActions.sortVideosBy(_:)), "filename")
        let collectionOrder = try choice(items, #selector(MainMenuActions.sortVideosBy(_:)), "collectionOrder")
        let ascending = try choice(items, #selector(MainMenuActions.setVideoSortDirection(_:)), "ascending")

        XCTAssertTrue(ArrangementMenu.validate(filename, state: state()))
        XCTAssertEqual(filename.state, .on)
        XCTAssertFalse(ArrangementMenu.validate(collectionOrder, state: state()))
        XCTAssertTrue(ArrangementMenu.validate(collectionOrder, state: state(sort: .collectionOrder, defaultSort: .collectionOrder)))
        XCTAssertEqual(collectionOrder.state, .on)

        XCTAssertTrue(ArrangementMenu.validate(ascending, state: state(sort: LibraryVideoSort(key: .added, direction: .ascending))))
        XCTAssertEqual(ascending.title, String(localized: "filter.sort.oldest", defaultValue: "Oldest First"))
        XCTAssertEqual(ascending.state, .on)

        // Recent keeps its own order, and without a library nothing can be chosen.
        XCTAssertFalse(ArrangementMenu.validate(filename, state: state(sort: nil)))
        XCTAssertFalse(ArrangementMenu.validate(ascending, state: state(sort: nil)))
        XCTAssertFalse(ArrangementMenu.validate(filename, state: nil))
    }

    func testGroupingOrderAppliesOnlyToGroupingsThatHaveOne() throws {
        let items = ArrangementMenu.groupingItems(target: nil, includesShortcuts: false)
        let codec = try choice(items, #selector(MainMenuActions.groupVideosBy(_:)), "codec")
        let descending = try choice(items, #selector(MainMenuActions.setVideoGroupingDirection(_:)), "descending")

        XCTAssertFalse(ArrangementMenu.validate(descending, state: state()))
        XCTAssertFalse(ArrangementMenu.validate(descending, state: state(grouping: VideoGroupingPreference(key: .orientation))))
        let byCodec = try XCTUnwrap(ArrangementMenu.grouping(choosing: codec, from: .standard))
        XCTAssertEqual(byCodec.key, .codec)
        XCTAssertEqual(byCodec.direction, .ascending)
        XCTAssertTrue(ArrangementMenu.validate(descending, state: state(grouping: byCodec)))
        XCTAssertEqual(descending.title, String(localized: "filter.sort.za", defaultValue: "Z to A"))
        XCTAssertEqual(ArrangementMenu.grouping(choosing: descending, from: byCodec)?.direction, .descending)
        XCTAssertNil(ArrangementMenu.grouping(choosing: descending, from: .standard))
    }
}

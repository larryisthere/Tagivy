import AppKit
import XCTest
@testable import Tagivy

@MainActor
final class KeyboardShortcutsTests: XCTestCase {
    private var defaults: UserDefaults!
    private var suiteName: String!

    override func setUp() {
        super.setUp()
        suiteName = "KeyboardShortcutsTests.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suiteName)
        super.tearDown()
    }

    private func makeCatalog() -> ShortcutCatalog {
        ShortcutCatalog(defaultMenu: MainMenu.make(target: nil, includesCheckForUpdates: false))
    }

    private func command(_ action: Selector, in catalog: ShortcutCatalog) throws -> ShortcutCommand {
        try XCTUnwrap(catalog.menuCommands.first { $0.id == ShortcutCommand.menuID(action: action, exportFormat: nil) })
    }

    private func items(in menu: NSMenu) -> [NSMenuItem] {
        menu.items.flatMap { [$0] + ($0.submenu.map(items(in:)) ?? []) }
    }

    func testShortcutDisplayAndStorage() {
        let shortcut = KeyShortcut(key: "k", modifiers: [.command, .shift])
        XCTAssertEqual(shortcut.displayString, "⇧⌘K")
        XCTAssertEqual(KeyShortcut(storedValue: shortcut.storedValue), shortcut)
        XCTAssertEqual(KeyShortcut(key: "+", modifiers: [.command]).displayString, "⌘+")
        XCTAssertEqual(KeyShortcut(key: String(UnicodeScalar(NSF5FunctionKey)!), modifiers: []).displayString, "F5")
        XCTAssertNil(KeyShortcut(storedValue: "garbage"))
    }

    func testSingleKeysWorkOnlyInTheGridAndGridKeysAreReserved() {
        XCTAssertTrue(KeyShortcut(key: "k", modifiers: [.command]).worksEverywhere)
        XCTAssertTrue(KeyShortcut(key: String(UnicodeScalar(NSF5FunctionKey)!), modifiers: []).worksEverywhere)
        XCTAssertFalse(KeyShortcut(key: "1", modifiers: []).worksEverywhere)
        XCTAssertFalse(KeyShortcut(key: "1", modifiers: []).isReservedSingleKey)
        XCTAssertTrue(KeyShortcut(key: " ", modifiers: []).isReservedSingleKey)
        XCTAssertTrue(KeyShortcut(key: String(UnicodeScalar(NSDownArrowFunctionKey)!), modifiers: []).isReservedSingleKey)
        XCTAssertFalse(KeyShortcut(key: String(UnicodeScalar(NSDownArrowFunctionKey)!), modifiers: [.command]).isReservedSingleKey)
    }

    func testCatalogListsMenuCommandsAndReservesStandardOnes() throws {
        let catalog = makeCatalog()
        XCTAssertEqual(
            try command(#selector(MainMenuActions.addTagsToSelectedVideos), in: catalog).defaultShortcut,
            KeyShortcut(key: "t", modifiers: [.command])
        )
        let ids = Set(catalog.menuCommands.map(\.id))
        XCTAssertFalse(ids.contains(ShortcutCommand.menuID(action: #selector(NSWindow.performClose(_:)), exportFormat: nil)))
        XCTAssertFalse(ids.contains(ShortcutCommand.menuID(action: #selector(NSText.copy(_:)), exportFormat: nil)))
        XCTAssertFalse(ids.contains(ShortcutCommand.menuID(action: #selector(NSApplication.terminate(_:)), exportFormat: nil)))
        XCTAssertFalse(ids.contains(ShortcutCommand.menuID(action: #selector(MainMenuActions.undoLastMutation), exportFormat: nil)))
        for format in NLEExportFormat.allCases {
            XCTAssertTrue(ids.contains(ShortcutCommand.menuID(
                action: #selector(MainMenuActions.exportSelectedVideosToEditor(_:)),
                exportFormat: format
            )))
        }
        XCTAssertEqual(ids.count, catalog.menuCommands.count, "Command ids are unique")
        for reserved in [
            KeyShortcut(key: "q", modifiers: [.command]),
            KeyShortcut(key: "w", modifiers: [.command]),
            KeyShortcut(key: ",", modifiers: [.command]),
            KeyShortcut(key: "c", modifiers: [.command]),
            KeyShortcut(key: "m", modifiers: [.command]),
            KeyShortcut(key: String(UnicodeScalar(NSDownArrowFunctionKey)!), modifiers: [.command]),
            KeyShortcut(key: "z", modifiers: [.command]),
            KeyShortcut(key: String(UnicodeScalar(NSLeftArrowFunctionKey)!), modifiers: [.option]),
            KeyShortcut(key: "\u{8}", modifiers: [.option]),
            KeyShortcut(key: "d", modifiers: [.control]),
            KeyShortcut(key: " ", modifiers: [.control, .command]),
        ] {
            XCTAssertNotNil(catalog.reserved[reserved], reserved.displayString)
        }
    }

    func testStoreKeepsOnlyChangesAndRestoresDefaults() throws {
        let catalog = makeCatalog()
        let addTags = try command(#selector(MainMenuActions.addTagsToSelectedVideos), in: catalog)
        let store = KeyboardShortcutStore(defaults: defaults)
        var changes = 0
        store.onChange.append { changes += 1 }

        store.set([(addTags, KeyShortcut(key: "t", modifiers: []))])
        XCTAssertEqual(store.shortcut(for: addTags), KeyShortcut(key: "t", modifiers: []))
        XCTAssertTrue(store.isModified(addTags))
        XCTAssertEqual(KeyboardShortcutStore(defaults: defaults).shortcut(for: addTags), KeyShortcut(key: "t", modifiers: []))

        store.set([(addTags, nil)])
        XCTAssertNil(store.shortcut(for: addTags))
        XCTAssertTrue(store.isModified(addTags))

        store.set([(addTags, addTags.defaultShortcut)])
        XCTAssertFalse(store.isModified(addTags))
        XCTAssertNil(defaults.dictionary(forKey: KeyboardShortcutStore.defaultsKey))

        store.set([(addTags, nil)])
        store.resetAll()
        XCTAssertEqual(store.shortcut(for: addTags), addTags.defaultShortcut)
        XCTAssertEqual(changes, 5)
    }

    func testApplyingPutsShortcutsOnMenusAndLeavesSingleKeysToTheGrid() throws {
        let catalog = makeCatalog()
        let store = KeyboardShortcutStore(defaults: defaults)
        let addTags = try command(#selector(MainMenuActions.addTagsToSelectedVideos), in: catalog)
        let openVideos = try command(#selector(MainMenuActions.openSelectedVideos), in: catalog)
        store.set([
            (addTags, KeyShortcut(key: "t", modifiers: [])),
            (openVideos, KeyShortcut(key: "e", modifiers: [.command, .option])),
        ])
        let menu = MainMenu.make(target: nil, includesCheckForUpdates: false)
        let bindings = ShortcutBindings(catalog: catalog, tags: [], store: store)
        bindings.apply(to: menu)

        let addTagsItem = try XCTUnwrap(items(in: menu).first { $0.action == #selector(MainMenuActions.addTagsToSelectedVideos) })
        XCTAssertEqual(addTagsItem.keyEquivalent, "")
        let openItem = try XCTUnwrap(items(in: menu).first { $0.action == #selector(MainMenuActions.openSelectedVideos) })
        XCTAssertEqual(KeyShortcut(menuItem: openItem), KeyShortcut(key: "e", modifiers: [.command, .option]))
        XCTAssertEqual(bindings.command(using: KeyShortcut(key: "t", modifiers: []))?.id, addTags.id)
        XCTAssertNil(bindings.command(using: KeyShortcut(key: "t", modifiers: [.command])))
    }

    func testZoomInKeepsItsSecondKeyOnlyWhileUnchangedAndUnclaimed() throws {
        let catalog = makeCatalog()
        let store = KeyboardShortcutStore(defaults: defaults)
        let zoomIn = try command(#selector(MainMenuActions.zoomInThumbnails), in: catalog)
        let actualSize = try command(#selector(MainMenuActions.resetThumbnailSize), in: catalog)
        func aliasItem(after change: [(ShortcutCommand, KeyShortcut?)]) throws -> NSMenuItem {
            store.resetAll()
            store.set(change)
            let menu = MainMenu.make(target: nil, includesCheckForUpdates: false)
            ShortcutBindings(catalog: catalog, tags: [], store: store).apply(to: menu)
            return try XCTUnwrap(items(in: menu).first { $0.action == #selector(MainMenuActions.zoomInThumbnails) && $0.isHidden })
        }
        XCTAssertEqual(try aliasItem(after: []).keyEquivalent, "=")
        XCTAssertEqual(try aliasItem(after: [(zoomIn, KeyShortcut(key: "z", modifiers: [.command, .option]))]).keyEquivalent, "")
        XCTAssertEqual(try aliasItem(after: [(actualSize, MainMenu.zoomInAlias)]).keyEquivalent, "")
    }

    func testSearchKeepsCommandKOnlyWhileUnchangedAndUnclaimed() throws {
        let catalog = makeCatalog()
        let store = KeyboardShortcutStore(defaults: defaults)
        let search = try command(#selector(MainMenuActions.focusFilenameSearch), in: catalog)
        let addTags = try command(#selector(MainMenuActions.addTagsToSelectedVideos), in: catalog)
        func aliasItem(after change: [(ShortcutCommand, KeyShortcut?)]) throws -> NSMenuItem {
            store.resetAll()
            store.set(change)
            let menu = MainMenu.make(target: nil, includesCheckForUpdates: false)
            ShortcutBindings(catalog: catalog, tags: [], store: store).apply(to: menu)
            return try XCTUnwrap(items(in: menu).first { $0.action == #selector(MainMenuActions.focusFilenameSearch) && $0.isHidden })
        }
        XCTAssertEqual(try aliasItem(after: []).keyEquivalent, "k")
        XCTAssertEqual(try aliasItem(after: [(search, KeyShortcut(key: "f", modifiers: [.command, .option]))]).keyEquivalent, "")
        // A command someone set to ⌘K keeps it.
        XCTAssertEqual(try aliasItem(after: [(addTags, MainMenu.searchAlias)]).keyEquivalent, "")
    }

    func testAShortcutSomeoneChoseKeepsItsKeyWhenADefaultMovesThere() throws {
        let catalog = makeCatalog()
        let store = KeyboardShortcutStore(defaults: defaults)
        let beach = TagRecord(id: "beach", libraryID: "l", name: "Beach", parentID: nil, color: nil, sortOrder: 0, source: "manual", videoCount: 0)
        let tagCommand = try XCTUnwrap(ShortcutCatalog.tagCommands(for: [beach]).first)
        let addTags = try command(#selector(MainMenuActions.addTagsToSelectedVideos), in: catalog)
        let commandT = KeyShortcut(key: "t", modifiers: [.command])
        XCTAssertEqual(addTags.defaultShortcut, commandT)
        store.set([(tagCommand, commandT)])
        let bindings = ShortcutBindings(catalog: catalog, tags: [beach], store: store)
        XCTAssertEqual(bindings.command(using: commandT)?.id, tagCommand.id)
        XCTAssertNil(bindings.shortcut(for: addTags))
    }

    func testTagCommandsFollowTheTagTree() {
        func tag(_ id: String, _ name: String, parent: String? = nil, order: Int) -> TagRecord {
            TagRecord(id: id, libraryID: "l", name: name, parentID: parent, color: "blue", sortOrder: order, source: "manual", videoCount: 0)
        }
        let commands = ShortcutCatalog.tagCommands(for: [
            tag("b", "Travel", order: 1),
            tag("a", "Beach", order: 0),
            tag("c", "Japan", parent: "b", order: 0),
        ])
        XCTAssertEqual(commands.map(\.title), ["Beach", "Travel", "Travel › Japan"])
        XCTAssertEqual(commands.map(\.id), ["tag.a", "tag.b", "tag.c"])
        XCTAssertEqual(commands.first?.tagColor, .blue)
        XCTAssertTrue(commands.allSatisfy { $0.defaultShortcut == nil })
    }

    private func keyDown(keyCode: UInt16, characters: String, modifiers: NSEvent.ModifierFlags = []) throws -> NSEvent {
        try XCTUnwrap(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: 0, windowNumber: 0,
            context: nil, characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: keyCode
        ))
    }

    func testForwardDeleteAndKeypadEnterAreTheirOwnKeys() throws {
        let forwardDelete = try XCTUnwrap(KeyShortcut(event: keyDown(keyCode: 117, characters: "\u{F728}", modifiers: .command)))
        XCTAssertEqual(forwardDelete, KeyShortcut(key: String(UnicodeScalar(NSDeleteFunctionKey)!), modifiers: [.command]))
        XCTAssertEqual(forwardDelete.displayString, "⌘⌦")
        XCTAssertNotEqual(forwardDelete, KeyShortcut(key: "\u{8}", modifiers: [.command]))

        let keypadEnter = try XCTUnwrap(KeyShortcut(event: keyDown(keyCode: 76, characters: "\u{3}")))
        XCTAssertNotEqual(keypadEnter, KeyShortcut(key: "\r", modifiers: []))
        XCTAssertTrue(keypadEnter.isReservedSingleKey)
    }

    func testRemoveKeepsCommandDeleteOnlyWhileItsShortcutIsTheDefault() throws {
        let catalog = makeCatalog()
        let store = KeyboardShortcutStore(defaults: defaults)
        let remove = try command(#selector(MainMenuActions.removeSelectedVideos), in: catalog)
        XCTAssertTrue(ShortcutBindings(catalog: catalog, tags: [], store: store)
            .usesDefaultShortcut(action: #selector(MainMenuActions.removeSelectedVideos)))
        store.set([(remove, KeyShortcut(key: "r", modifiers: [.command, .option]))])
        XCTAssertEqual(
            ShortcutBindings(catalog: catalog, tags: [], store: store)
                .shortcut(forAction: #selector(MainMenuActions.removeSelectedVideos)),
            KeyShortcut(key: "r", modifiers: [.command, .option])
        )
        store.set([(remove, nil)])
        XCTAssertFalse(ShortcutBindings(catalog: catalog, tags: [], store: store)
            .usesDefaultShortcut(action: #selector(MainMenuActions.removeSelectedVideos)))
    }

    func testATagThatComesBackLosesAShortcutTakenMeanwhile() throws {
        let catalog = makeCatalog()
        let store = KeyboardShortcutStore(defaults: defaults)
        let beach = TagRecord(id: "beach", libraryID: "l", name: "Beach", parentID: nil, color: nil, sortOrder: 0, source: "manual", videoCount: 0)
        let tagCommand = try XCTUnwrap(ShortcutCatalog.tagCommands(for: [beach]).first)
        let addTags = try command(#selector(MainMenuActions.addTagsToSelectedVideos), in: catalog)
        let key = KeyShortcut(key: "b", modifiers: [])
        store.set([(tagCommand, key)])
        // Beach was deleted, Add Tags took B, then the deletion was undone.
        store.set([(addTags, key)])
        let bindings = ShortcutBindings(catalog: catalog, tags: [beach], store: store)
        XCTAssertEqual(bindings.command(using: key)?.id, addTags.id)
        XCTAssertNil(bindings.shortcut(for: tagCommand))
    }
}

import AppKit
import Carbon.HIToolbox

/// A key combination as a menu item holds it: the key equivalent and its modifiers.
///
/// Letters are stored lowercase with Shift as a modifier. For other keys Shift is folded into the
/// character it types, so Shift-Command-= is stored as Command-+, the way the View menu's Zoom In is.
struct KeyShortcut: Hashable, Sendable {
    static let relevantModifiers: NSEvent.ModifierFlags = [.command, .control, .option, .shift]

    let key: String
    let modifierFlags: NSEvent.ModifierFlags

    init(key: String, modifiers: NSEvent.ModifierFlags) {
        self.key = key
        modifierFlags = modifiers.intersection(Self.relevantModifiers)
    }

    static func == (lhs: KeyShortcut, rhs: KeyShortcut) -> Bool {
        lhs.key == rhs.key && lhs.modifierFlags.rawValue == rhs.modifierFlags.rawValue
    }

    func hash(into hasher: inout Hasher) {
        hasher.combine(key)
        hasher.combine(modifierFlags.rawValue)
    }

    /// The shortcut a key press makes, or nil for a press of modifier keys alone.
    init?(event: NSEvent) {
        guard event.type == .keyDown else { return nil }
        let modifiers = event.modifierFlags.intersection(Self.relevantModifiers)
        if let special = Self.specialKeys[event.keyCode] {
            self.init(key: special, modifiers: modifiers)
            return
        }
        // With Command, Control or Option, a key types its character on an ASCII-capable layout, as menu
        // key equivalents do, so on a Russian or Greek layout the Q key is still Command-Q.
        let usesASCIILayout = !modifiers.intersection([.command, .control, .option]).isEmpty
        func character(shifted: Bool) -> String? {
            let typed = event.characters(byApplyingModifiers: shifted ? [.shift] : [])
            // A dead key, such as ^ on a French layout, types nothing until the next key.
            if typed?.isEmpty ?? true {
                return Self.asciiLayoutCharacter(keyCode: event.keyCode, shifted: shifted)
            }
            if usesASCIILayout, let typed, !typed.allSatisfy(\.isASCII) {
                return Self.asciiLayoutCharacter(keyCode: event.keyCode, shifted: shifted) ?? typed
            }
            return typed
        }
        guard let unshifted = character(shifted: false)?.lowercased(), !unshifted.isEmpty else {
            return nil
        }
        if unshifted.rangeOfCharacter(from: .letters) != nil {
            self.init(key: unshifted, modifiers: modifiers)
        } else if modifiers.contains(.shift),
                  let shifted = character(shifted: true), !shifted.isEmpty {
            self.init(key: shifted, modifiers: modifiers.subtracting(.shift))
        } else {
            self.init(key: unshifted, modifiers: modifiers)
        }
    }

    /// The character a key types on the current ASCII-capable keyboard layout.
    private static func asciiLayoutCharacter(keyCode: UInt16, shifted: Bool) -> String? {
        guard let source = TISCopyCurrentASCIICapableKeyboardLayoutInputSource()?.takeRetainedValue(),
              let layoutData = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) else { return nil }
        let data = Unmanaged<CFData>.fromOpaque(layoutData).takeUnretainedValue() as Data
        return data.withUnsafeBytes { bytes -> String? in
            guard let layout = bytes.baseAddress?.assumingMemoryBound(to: UCKeyboardLayout.self) else { return nil }
            var deadKeyState: UInt32 = 0
            var length = 0
            var characters = [UniChar](repeating: 0, count: 4)
            let modifierState = shifted ? UInt32(shiftKey >> 8) & 0xFF : 0
            let status = UCKeyTranslate(
                layout, keyCode, UInt16(kUCKeyActionDisplay), modifierState, UInt32(LMGetKbdType()),
                OptionBits(kUCKeyTranslateNoDeadKeysMask), &deadKeyState, characters.count, &length, &characters
            )
            guard status == noErr, length > 0 else { return nil }
            return String(utf16CodeUnits: characters, count: length)
        }
    }

    /// Keys whose character differs by layout or is a control character, by virtual key code.
    private static let specialKeys: [UInt16: String] = {
        var keys: [UInt16: String] = [
            36: "\r", 76: "\u{3}", 48: "\t", 49: " ", 51: "\u{8}", 53: "\u{1b}",
            117: String(UnicodeScalar(NSDeleteFunctionKey)!),
            123: String(UnicodeScalar(NSLeftArrowFunctionKey)!),
            124: String(UnicodeScalar(NSRightArrowFunctionKey)!),
            125: String(UnicodeScalar(NSDownArrowFunctionKey)!),
            126: String(UnicodeScalar(NSUpArrowFunctionKey)!),
            115: String(UnicodeScalar(NSHomeFunctionKey)!),
            119: String(UnicodeScalar(NSEndFunctionKey)!),
            116: String(UnicodeScalar(NSPageUpFunctionKey)!),
            121: String(UnicodeScalar(NSPageDownFunctionKey)!),
        ]
        let functionKeyCodes: [UInt16] = [122, 120, 99, 118, 96, 97, 98, 100, 101, 109, 103, 111, 105, 107, 113, 106, 64, 79, 80, 90]
        for (index, code) in functionKeyCodes.enumerated() {
            keys[code] = String(UnicodeScalar(NSF1FunctionKey + index)!)
        }
        return keys
    }()

    var isFunctionKey: Bool {
        guard let scalar = key.unicodeScalars.first, key.unicodeScalars.count == 1 else { return false }
        return (NSF1FunctionKey...NSF35FunctionKey).contains(Int(scalar.value))
    }

    /// Whether a menu item can hold the shortcut. A key without Command, Control or Option would take
    /// typing away from text fields, so those shortcuts act only in the video grid.
    var worksEverywhere: Bool {
        !modifierFlags.intersection([.command, .control, .option]).isEmpty || isFunctionKey
    }

    /// Keys the video grid already uses on their own: moving the selection, Quick Look, opening, Tab
    /// to the next pane, Escape, and Delete, which clears a shortcut while recording.
    var isReservedSingleKey: Bool {
        guard !worksEverywhere else { return false }
        let gridKeys: Set<String> = [
            "\r", "\u{3}", "\t", " ", "\u{8}", "\u{1b}", String(UnicodeScalar(NSDeleteFunctionKey)!),
            String(UnicodeScalar(NSLeftArrowFunctionKey)!), String(UnicodeScalar(NSRightArrowFunctionKey)!),
            String(UnicodeScalar(NSDownArrowFunctionKey)!), String(UnicodeScalar(NSUpArrowFunctionKey)!),
            String(UnicodeScalar(NSHomeFunctionKey)!), String(UnicodeScalar(NSEndFunctionKey)!),
            String(UnicodeScalar(NSPageUpFunctionKey)!), String(UnicodeScalar(NSPageDownFunctionKey)!),
        ]
        return gridKeys.contains(key)
    }

    /// The shortcut as menus show it, such as ⇧⌘K.
    var displayString: String {
        var text = ""
        if modifierFlags.contains(.control) { text += "⌃" }
        if modifierFlags.contains(.option) { text += "⌥" }
        if modifierFlags.contains(.shift) { text += "⇧" }
        if modifierFlags.contains(.command) { text += "⌘" }
        return text + keyDisplayName
    }

    private var keyDisplayName: String {
        switch key {
        case "\r": return "↩"
        case "\t": return "⇥"
        case " ": return String(localized: "shortcuts.key.space", defaultValue: "Space")
        case "\u{8}": return "⌫"
        case "\u{3}": return "⌤"
        case "\u{1b}": return "⎋"
        default: break
        }
        if let scalar = key.unicodeScalars.first, key.unicodeScalars.count == 1 {
            switch Int(scalar.value) {
            case NSLeftArrowFunctionKey: return "←"
            case NSRightArrowFunctionKey: return "→"
            case NSUpArrowFunctionKey: return "↑"
            case NSDownArrowFunctionKey: return "↓"
            case NSDeleteFunctionKey: return "⌦"
            case NSHomeFunctionKey: return "↖"
            case NSEndFunctionKey: return "↘"
            case NSPageUpFunctionKey: return "⇞"
            case NSPageDownFunctionKey: return "⇟"
            case NSF1FunctionKey...NSF35FunctionKey: return "F\(Int(scalar.value) - NSF1FunctionKey + 1)"
            default: break
            }
        }
        return key.uppercased()
    }

    /// How the shortcut is saved in user defaults.
    var storedValue: String { "\(modifierFlags.rawValue):\(key)" }

    init?(storedValue: String) {
        guard let separator = storedValue.firstIndex(of: ":"),
              let raw = UInt(storedValue[..<separator]) else { return nil }
        let key = String(storedValue[storedValue.index(after: separator)...])
        guard !key.isEmpty else { return nil }
        self.init(key: key, modifiers: NSEvent.ModifierFlags(rawValue: raw))
    }

    /// The shortcut a menu item has now, or nil when it has none.
    init?(menuItem: NSMenuItem) {
        guard !menuItem.keyEquivalent.isEmpty else { return nil }
        let key = menuItem.keyEquivalent
        var modifiers = menuItem.keyEquivalentModifierMask
        // An uppercase letter as key equivalent implies Shift.
        if key != key.lowercased() {
            modifiers.insert(.shift)
        }
        self.init(key: key.lowercased(), modifiers: modifiers)
    }
}

/// A menu item's represented object that makes it a command of its own among items with the same action.
protocol ShortcutMenuChoice {
    var shortcutVariant: String { get }
}

/// A command that can have a shortcut: a menu item of the main menu, or turning a tag on or off for the
/// videos selected in the grid.
struct ShortcutCommand: Equatable {
    enum Kind: Equatable {
        /// The variant tells apart items that share an action, such as each export format or sort key.
        case menu(action: Selector, variant: String?)
        case tag(id: String)
    }

    let id: String
    let title: String
    let group: String
    let kind: Kind
    let defaultShortcut: KeyShortcut?
    let tagColor: TagColor?

    static func menuID(action: Selector, variant: String?) -> String {
        var id = "menu." + NSStringFromSelector(action)
        if let variant { id += "." + variant }
        return id
    }

    /// The variant of a menu item whose action is shared by several items.
    static func variant(of item: NSMenuItem) -> String? {
        (item.representedObject as? ShortcutMenuChoice)?.shortcutVariant
    }

    static func tagID(_ tagID: String) -> String { "tag." + tagID }
}

/// The commands in the main menu, their default shortcuts, and the shortcuts no command can take.
@MainActor
struct ShortcutCatalog {
    let menuCommands: [ShortcutCommand]
    /// Shortcuts of the standard commands, which keep their keys: Settings, Hide, Quit, Close, Minimize,
    /// Cut, Copy, Paste and Select All, and ⌘` for cycling windows. The value is the command's name.
    let reserved: [KeyShortcut: String]

    /// Commands every Mac app keeps on its standard keys.
    private static let fixedActions: Set<Selector> = [
        #selector(NSWindow.performClose(_:)),
        #selector(NSWindow.performMiniaturize(_:)),
        #selector(NSApplication.arrangeInFront(_:)),
        #selector(NSText.cut(_:)),
        #selector(NSText.copy(_:)),
        #selector(NSText.paste(_:)),
        #selector(NSText.selectAll(_:)),
        // Command-Z also undoes typing in text fields, so it stays with Undo.
        #selector(MainMenuActions.undoLastMutation),
    ]

    /// Reads the commands from a main menu built with the default shortcuts.
    init(defaultMenu: NSMenu) {
        var commands: [ShortcutCommand] = []
        var reserved: [KeyShortcut: String] = [
            KeyShortcut(key: "`", modifiers: [.command]):
                String(localized: "shortcuts.reserved.cycleWindows", defaultValue: "Cycle Through Windows"),
        ]
        // Text fields use these to move, select and delete; a menu command would take them away.
        let arrows = [NSLeftArrowFunctionKey, NSRightArrowFunctionKey, NSUpArrowFunctionKey, NSDownArrowFunctionKey]
            .map { String(UnicodeScalar($0)!) }
        let textEditing = String(localized: "shortcuts.reserved.textEditing", defaultValue: "Text Editing")
        for arrow in arrows {
            for modifiers: NSEvent.ModifierFlags in [[.command], [.option], [.command, .shift], [.option, .shift]] {
                reserved[KeyShortcut(key: arrow, modifiers: modifiers)] = textEditing
            }
        }
        reserved[KeyShortcut(key: "\u{8}", modifiers: [.option])] = textEditing
        // The Control-letter bindings text fields have by default (Emacs-style editing).
        for letter in "abdefhknoptvy" {
            reserved[KeyShortcut(key: String(letter), modifiers: [.control])] = textEditing
        }
        // AppKit adds Emoji & Symbols to the Edit menu after the menu is built.
        reserved[KeyShortcut(key: " ", modifiers: [.control, .command])] =
            String(localized: "shortcuts.reserved.emoji", defaultValue: "Emoji & Symbols")
        reserved.merge([
            // The grid opens the selected videos with Command-Down Arrow, as Finder does.
            KeyShortcut(key: String(UnicodeScalar(NSDownArrowFunctionKey)!), modifiers: [.command]):
                String(localized: .videoActionOpen),
        ]) { _, open in open }
        for (index, topItem) in defaultMenu.items.enumerated() {
            guard let submenu = topItem.submenu else { continue }
            let isAppMenu = index == 0
            Self.collect(
                submenu,
                group: submenu.title,
                titlePrefix: nil,
                isFixed: isAppMenu,
                commands: &commands,
                reserved: &reserved
            )
        }
        menuCommands = commands
        self.reserved = reserved
    }

    private static func collect(
        _ menu: NSMenu,
        group: String,
        titlePrefix: String?,
        isFixed: Bool,
        commands: inout [ShortcutCommand],
        reserved: inout [KeyShortcut: String]
    ) {
        for item in menu.items where !item.isSeparatorItem && !item.isHidden {
            if let submenu = item.submenu {
                if submenu === NSApp?.servicesMenu || submenu.items.isEmpty { continue }
                collect(submenu, group: group, titlePrefix: item.title, isFixed: isFixed, commands: &commands, reserved: &reserved)
                continue
            }
            guard let action = item.action else { continue }
            let title = titlePrefix.map { "\($0) › \(item.title)" } ?? item.title
            if isFixed || fixedActions.contains(action) {
                if let shortcut = KeyShortcut(menuItem: item) { reserved[shortcut] = item.title }
                continue
            }
            let variant = ShortcutCommand.variant(of: item)
            commands.append(ShortcutCommand(
                id: ShortcutCommand.menuID(action: action, variant: variant),
                title: title,
                group: group,
                kind: .menu(action: action, variant: variant),
                defaultShortcut: KeyShortcut(menuItem: item),
                tagColor: nil
            ))
        }
    }

    /// One command per tag, in the order of the sidebar's tag tree, titled with the tag's path.
    static func tagCommands(for tags: [TagRecord]) -> [ShortcutCommand] {
        let group = String(localized: "shortcuts.group.tags", defaultValue: "Tags")
        let children = Dictionary(grouping: tags, by: \.parentID)
        var result: [ShortcutCommand] = []
        func visit(parentID: String?, path: String?) {
            let siblings = (children[parentID] ?? []).sorted {
                $0.sortOrder != $1.sortOrder
                    ? $0.sortOrder < $1.sortOrder
                    : $0.name.localizedStandardCompare($1.name) == .orderedAscending
            }
            for tag in siblings {
                let title = path.map { "\($0) › \(tag.name)" } ?? tag.name
                result.append(ShortcutCommand(
                    id: ShortcutCommand.tagID(tag.id),
                    title: title,
                    group: group,
                    kind: .tag(id: tag.id),
                    defaultShortcut: nil,
                    tagColor: TagColor(storedValue: tag.color)
                ))
                visit(parentID: tag.id, path: title)
            }
        }
        visit(parentID: nil, path: nil)
        return result
    }
}

/// The shortcuts the person changed, saved in user defaults as the command's id and the new shortcut,
/// or an empty string for a command whose shortcut they removed.
@MainActor
final class KeyboardShortcutStore {
    static let defaultsKey = "KeyboardShortcuts"

    private let defaults: UserDefaults
    private var overrides: [String: String]
    /// Called after every change, to update the menus and the Settings pane.
    var onChange: [() -> Void] = []

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        overrides = defaults.dictionary(forKey: Self.defaultsKey) as? [String: String] ?? [:]
    }

    func shortcut(for command: ShortcutCommand) -> KeyShortcut? {
        guard let stored = overrides[command.id] else { return command.defaultShortcut }
        return KeyShortcut(storedValue: stored)
    }

    func isModified(_ command: ShortcutCommand) -> Bool {
        shortcut(for: command) != command.defaultShortcut
    }

    /// Sets the shortcuts of several commands at once, so a replacement is one change.
    func set(_ shortcuts: [(ShortcutCommand, KeyShortcut?)]) {
        for (command, shortcut) in shortcuts {
            if shortcut == command.defaultShortcut {
                overrides[command.id] = nil
            } else {
                overrides[command.id] = shortcut?.storedValue ?? ""
            }
        }
        save()
    }

    func resetAll() {
        overrides = [:]
        save()
    }

    private func save() {
        if overrides.isEmpty {
            defaults.removeObject(forKey: Self.defaultsKey)
        } else {
            defaults.set(overrides, forKey: Self.defaultsKey)
        }
        onChange.forEach { $0() }
    }
}

/// The commands with their current shortcuts, for looking up who holds a key.
@MainActor
struct ShortcutBindings {
    let commands: [ShortcutCommand]
    let reserved: [KeyShortcut: String]
    private let shortcuts: [String: KeyShortcut]

    init(catalog: ShortcutCatalog, tags: [TagRecord], store: KeyboardShortcutStore) {
        commands = catalog.menuCommands + ShortcutCatalog.tagCommands(for: tags)
        reserved = catalog.reserved
        var shortcuts: [String: KeyShortcut] = [:]
        var taken: Set<KeyShortcut> = []
        // A shortcut someone chose wins over a default that a later version gave another command to.
        for isChosen in [true, false] {
            for command in commands where store.isModified(command) == isChosen {
                // A tag that comes back, such as after undoing its deletion, keeps its saved shortcut only
                // if no other command took that key in the meantime.
                guard let shortcut = store.shortcut(for: command), taken.insert(shortcut).inserted else { continue }
                shortcuts[command.id] = shortcut
            }
        }
        self.shortcuts = shortcuts
    }

    func shortcut(for command: ShortcutCommand) -> KeyShortcut? { shortcuts[command.id] }

    func shortcut(forAction action: Selector) -> KeyShortcut? {
        let id = ShortcutCommand.menuID(action: action, variant: nil)
        return commands.first { $0.id == id }.flatMap(shortcut(for:))
    }

    /// Whether the menu command still has its default shortcut.
    func usesDefaultShortcut(action: Selector) -> Bool {
        let id = ShortcutCommand.menuID(action: action, variant: nil)
        guard let command = commands.first(where: { $0.id == id }) else { return true }
        return shortcut(for: command) == command.defaultShortcut
    }

    /// The command that has the shortcut, other than the one given.
    func command(using shortcut: KeyShortcut, except id: String? = nil) -> ShortcutCommand? {
        commands.first { $0.id != id && shortcuts[$0.id] == shortcut }
    }

    /// Sets each main-menu item's key equivalent to its command's shortcut. A shortcut without Command,
    /// Control or Option is left off the menu and handled by the video grid.
    func apply(to mainMenu: NSMenu) {
        let menuCommands = Dictionary(uniqueKeysWithValues: commands.compactMap { command -> (String, ShortcutCommand)? in
            guard case .menu = command.kind else { return nil }
            return (command.id, command)
        })
        apply(to: mainMenu, menuCommands: menuCommands)
    }

    private func apply(to menu: NSMenu, menuCommands: [String: ShortcutCommand]) {
        for item in menu.items {
            if let submenu = item.submenu, submenu !== NSApp?.servicesMenu {
                apply(to: submenu, menuCommands: menuCommands)
            }
            guard let action = item.action else { continue }
            let id = ShortcutCommand.menuID(action: action, variant: ShortcutCommand.variant(of: item))
            guard let command = menuCommands[id] else { continue }
            if item.isHidden, let alias = MainMenu.hiddenAliases[action] {
                // A second key works while its command keeps its default and no other command uses the key.
                let keepsAlias = shortcut(for: command) == command.defaultShortcut
                    && self.command(using: alias) == nil
                set(keepsAlias ? alias : nil, on: item)
                continue
            }
            let shortcut = shortcut(for: command)
            set(shortcut?.worksEverywhere == true ? shortcut : nil, on: item)
        }
    }

    private func set(_ shortcut: KeyShortcut?, on item: NSMenuItem) {
        item.keyEquivalent = shortcut?.key ?? ""
        item.keyEquivalentModifierMask = shortcut?.modifierFlags ?? []
    }

    /// The command a key press in the video grid runs: a tag's, or a menu command's without Command,
    /// Control or Option.
    func gridCommand(for event: NSEvent) -> ShortcutCommand? {
        guard let shortcut = KeyShortcut(event: event),
              let command = command(using: shortcut) else { return nil }
        if case .menu = command.kind, shortcut.worksEverywhere { return nil }
        return command
    }
}

/// Shortcut hints shown outside the menus, such as tooltips, follow the shortcuts set in Settings.
@MainActor
enum ShortcutHints {
    /// The current shortcut of a main-menu command, set by the app once shortcuts are loaded.
    static var current: ((Selector) -> KeyShortcut?)?

    /// The command's shortcut as menus show it, or nil when it has none that works everywhere.
    static func text(for action: Selector, default defaultText: String) -> String? {
        guard let current else { return defaultText }
        return current(action).flatMap { $0.worksEverywhere ? $0.displayString : nil }
    }
}

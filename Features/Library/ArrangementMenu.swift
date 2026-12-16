import AppKit

/// Carries a sort or grouping choice through `NSMenuItem.representedObject`, so each choice is a
/// command of its own in Settings > Shortcuts.
final class ArrangementMenuChoice: NSObject, ShortcutMenuChoice {
    let rawValue: String

    init(_ rawValue: String) {
        self.rawValue = rawValue
    }

    var shortcutVariant: String { rawValue }
}

/// How the grid is sorted and grouped now, for checking and enabling the Sort By and Group By items.
struct ArrangementMenuState: Equatable {
    /// Nil where the view sets its own sort, such as Recent.
    let sort: LibraryVideoSort?
    /// Collection Order where a manual collection is shown, otherwise the standard sort.
    let defaultSort: LibraryVideoSort
    let grouping: VideoGroupingPreference
}

/// View > Sort By and View > Group By, which the rule bar's Add Sort and Add Grouping also show.
/// Like Finder's, Sort By has ⌃⌥⌘1… and Group By has ⌃⌘1…, with ⌃⌘0 for no grouping.
@MainActor
enum ArrangementMenu {
    static let sortKeys: [LibraryVideoSortKey] = [
        .collectionOrder, .filename, .added, .created, .modified, .duration, .fileSize, .resolution,
    ]

    static func sortItems(target: AnyObject?, includesShortcuts: Bool) -> [NSMenuItem] {
        var items: [NSMenuItem] = []
        var number = 1
        for key in sortKeys {
            let item = NSMenuItem(
                title: key.title,
                action: #selector(MainMenuActions.sortVideosBy(_:)),
                keyEquivalent: ""
            )
            // Collection Order exists only in manual collections, so it keeps no number of its own.
            if includesShortcuts, key != .collectionOrder {
                item.keyEquivalent = String(number)
                item.keyEquivalentModifierMask = [.control, .option, .command]
                number += 1
            }
            item.target = target
            item.representedObject = ArrangementMenuChoice(key.rawValue)
            items.append(item)
        }
        items.append(.separator())
        items += LibraryVideoSortDirection.allCases.map { direction in
            let item = NSMenuItem(
                title: direction.genericTitle,
                action: #selector(MainMenuActions.setVideoSortDirection(_:)),
                keyEquivalent: ""
            )
            item.target = target
            item.representedObject = ArrangementMenuChoice(direction.rawValue)
            return item
        }
        return items
    }

    static func groupingItems(target: AnyObject?, includesShortcuts: Bool) -> [NSMenuItem] {
        var items: [NSMenuItem] = []
        for (index, key) in VideoGroupingKey.allCases.enumerated() {
            let item = NSMenuItem(
                title: key.title,
                action: #selector(MainMenuActions.groupVideosBy(_:)),
                keyEquivalent: includesShortcuts ? String(index) : ""
            )
            if includesShortcuts {
                item.keyEquivalentModifierMask = [.control, .command]
            }
            item.target = target
            item.representedObject = ArrangementMenuChoice(key.rawValue)
            items.append(item)
            if key == .none { items.append(.separator()) }
        }
        items.append(.separator())
        items += VideoGroupingDirection.allCases.map { direction in
            let item = NSMenuItem(
                title: direction.genericTitle,
                action: #selector(MainMenuActions.setVideoGroupingDirection(_:)),
                keyEquivalent: ""
            )
            item.target = target
            item.representedObject = ArrangementMenuChoice(direction.rawValue)
            return item
        }
        return items
    }

    /// Checks the current choices, names the order items after the current key, such as Newest First,
    /// and returns whether the item can be chosen.
    static func validate(_ item: NSMenuItem, state: ArrangementMenuState?) -> Bool {
        guard let rawValue = (item.representedObject as? ArrangementMenuChoice)?.rawValue else { return false }
        switch item.action {
        case #selector(MainMenuActions.sortVideosBy(_:)):
            guard let key = LibraryVideoSortKey(rawValue: rawValue) else { return false }
            item.state = state?.sort?.key == key ? .on : .off
            guard let state, state.sort != nil else { return false }
            return key != .collectionOrder || state.defaultSort.key == .collectionOrder
        case #selector(MainMenuActions.setVideoSortDirection(_:)):
            guard let direction = LibraryVideoSortDirection(rawValue: rawValue) else { return false }
            guard let sort = state?.sort else {
                item.title = direction.genericTitle
                item.state = .off
                return false
            }
            item.title = LibraryVideoSort(key: sort.key, direction: direction).directionTitle
            item.state = sort.direction == direction ? .on : .off
            return true
        case #selector(MainMenuActions.groupVideosBy(_:)):
            guard let key = VideoGroupingKey(rawValue: rawValue) else { return false }
            item.state = state?.grouping.key == key ? .on : .off
            return state != nil
        case #selector(MainMenuActions.setVideoGroupingDirection(_:)):
            guard let direction = VideoGroupingDirection(rawValue: rawValue) else { return false }
            guard let grouping = state?.grouping, grouping.key.hasDirection else {
                item.title = direction.genericTitle
                item.state = .off
                return false
            }
            item.title = VideoGroupingPreference(key: grouping.key, direction: direction).directionTitle
            item.state = grouping.direction == direction ? .on : .off
            return true
        default:
            return false
        }
    }

    /// The sort an item of Sort By chooses: another key starts in its usual order, the current key keeps its order.
    static func sort(choosing item: NSMenuItem, from current: LibraryVideoSort) -> LibraryVideoSort? {
        guard let rawValue = (item.representedObject as? ArrangementMenuChoice)?.rawValue else { return nil }
        switch item.action {
        case #selector(MainMenuActions.sortVideosBy(_:)):
            guard let key = LibraryVideoSortKey(rawValue: rawValue) else { return nil }
            return key == current.key ? current : LibraryVideoSort(key: key, direction: key.defaultDirection)
        case #selector(MainMenuActions.setVideoSortDirection(_:)):
            guard let direction = LibraryVideoSortDirection(rawValue: rawValue) else { return nil }
            return LibraryVideoSort(key: current.key, direction: direction)
        default:
            return nil
        }
    }

    /// The grouping an item of Group By chooses; each key comes back in the order last chosen for it.
    static func grouping(choosing item: NSMenuItem, from current: VideoGroupingPreference) -> VideoGroupingPreference? {
        guard let rawValue = (item.representedObject as? ArrangementMenuChoice)?.rawValue else { return nil }
        var grouping = current
        switch item.action {
        case #selector(MainMenuActions.groupVideosBy(_:)):
            guard let key = VideoGroupingKey(rawValue: rawValue) else { return nil }
            grouping.select(key)
        case #selector(MainMenuActions.setVideoGroupingDirection(_:)):
            guard let direction = VideoGroupingDirection(rawValue: rawValue), current.key.hasDirection else { return nil }
            grouping.direction = direction
        default:
            return nil
        }
        return grouping
    }
}

extension LibraryVideoSortKey {
    var title: String {
        switch self {
        case .filename: String(localized: "filter.sort.filename", defaultValue: "Filename")
        case .added: String(localized: "filter.sort.added", defaultValue: "Date Added")
        case .created: String(localized: "filter.sort.created", defaultValue: "Date Created")
        case .modified: String(localized: "filter.sort.modified", defaultValue: "Date Modified")
        case .duration: String(localized: "filter.sort.duration", defaultValue: "Duration")
        case .fileSize: String(localized: "filter.sort.fileSize", defaultValue: "File Size")
        case .resolution: String(localized: "filter.sort.resolution", defaultValue: "Resolution")
        case .collectionOrder: String(localized: "filter.sort.collectionOrder", defaultValue: "Collection Order")
        }
    }

    /// Dates start with the newest; everything else starts at the beginning.
    var defaultDirection: LibraryVideoSortDirection {
        [.added, .created, .modified].contains(self) ? .descending : .ascending
    }
}

extension LibraryVideoSortDirection {
    /// The title before a key is known, as Settings > Shortcuts lists it.
    var genericTitle: String {
        switch self {
        case .ascending: String(localized: "arrangement.ascending", defaultValue: "Ascending")
        case .descending: String(localized: "arrangement.descending", defaultValue: "Descending")
        }
    }
}

extension VideoGroupingDirection {
    var genericTitle: String {
        switch self {
        case .ascending: String(localized: "arrangement.ascending", defaultValue: "Ascending")
        case .descending: String(localized: "arrangement.descending", defaultValue: "Descending")
        }
    }
}

extension LibraryVideoSort {
    var directionTitle: String {
        if key == .collectionOrder {
            return direction == .ascending
                ? String(localized: "filter.sort.firstToLast", defaultValue: "First to Last")
                : String(localized: "filter.sort.lastToFirst", defaultValue: "Last to First")
        }
        if key == .filename {
            return direction == .ascending
                ? String(localized: "filter.sort.az", defaultValue: "A to Z")
                : String(localized: "filter.sort.za", defaultValue: "Z to A")
        }
        if [.added, .created, .modified].contains(key) {
            return direction == .descending
                ? String(localized: "filter.sort.newest", defaultValue: "Newest First")
                : String(localized: "filter.sort.oldest", defaultValue: "Oldest First")
        }
        return direction == .ascending
            ? String(localized: "filter.sort.smallest", defaultValue: "Smallest First")
            : String(localized: "filter.sort.largest", defaultValue: "Largest First")
    }
}

extension VideoGroupingKey {
    var title: String {
        switch self {
        case .none: String(localized: "grouping.none", defaultValue: "No Grouping")
        case .addedDate: String(localized: "filter.sort.added", defaultValue: "Date Added")
        case .createdDate: String(localized: "filter.sort.created", defaultValue: "Date Created")
        case .modifiedDate: String(localized: "filter.sort.modified", defaultValue: "Date Modified")
        case .duration: String(localized: "filter.sort.duration", defaultValue: "Duration")
        case .fileSize: String(localized: "filter.sort.fileSize", defaultValue: "File Size")
        case .resolution: String(localized: "filter.sort.resolution", defaultValue: "Resolution")
        case .orientation: String(localized: "filter.type.orientation", defaultValue: "Orientation")
        case .codec: String(localized: "filter.type.codec", defaultValue: "Codec")
        case .frameRate: String(localized: "filter.type.frameRate", defaultValue: "Frame Rate")
        }
    }
}

extension VideoGroupingPreference {
    var directionTitle: String {
        if key == .codec {
            return direction == .ascending
                ? String(localized: "filter.sort.az", defaultValue: "A to Z")
                : String(localized: "filter.sort.za", defaultValue: "Z to A")
        }
        if [.addedDate, .createdDate, .modifiedDate].contains(key) {
            return direction == .descending
                ? String(localized: "filter.sort.newest", defaultValue: "Newest First")
                : String(localized: "filter.sort.oldest", defaultValue: "Oldest First")
        }
        return direction == .descending
            ? String(localized: "filter.sort.largest", defaultValue: "Largest First")
            : String(localized: "filter.sort.smallest", defaultValue: "Smallest First")
    }
}

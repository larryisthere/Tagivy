import Foundation

/// One word of what someone typed in the search field: a space separates words, quotes keep
/// several words together, and a leading minus asks for videos without it.
struct LibrarySearchTerm: Equatable, Sendable {
    let text: String
    let isExcluded: Bool
    let isQuoted: Bool
    /// The words as typed, with minus and quotes, so a chosen suggestion can take them out of the field.
    let typed: String
}

enum LibrarySearchText {
    /// Words in the search field. A tag name with spaces in it stays one word, so "golden hour drone"
    /// finds the tags Golden Hour and Drone.
    static func terms(in text: String, tagNames: [String] = []) -> [LibrarySearchTerm] {
        let tokens = rawTokens(in: text)
        let names = Set(tagNames.map(fold).filter { $0.contains(" ") })
        let longestName = names.map { $0.split(separator: " ").count }.max() ?? 1
        var terms: [LibrarySearchTerm] = []
        var index = 0
        while index < tokens.count {
            let token = tokens[index]
            let fitting = min(longestName, tokens.count - index)
            if token.isQuoted == false, fitting > 1 {
                let longest = (2...fitting).reversed().first { count in
                    let words = tokens[index..<(index + count)]
                    let isPlain = words.dropFirst().allSatisfy { $0.isQuoted == false && $0.isExcluded == false }
                    return isPlain && names.contains(fold(words.map(\.text).joined(separator: " ")))
                }
                if let longest {
                    let words = tokens[index..<(index + longest)]
                    terms.append(LibrarySearchTerm(
                        text: words.map(\.text).joined(separator: " "),
                        isExcluded: token.isExcluded,
                        isQuoted: false,
                        typed: words.map(\.typed).joined(separator: " ")
                    ))
                    index += longest
                    continue
                }
            }
            terms.append(token)
            index += 1
        }
        return terms
    }

    /// The words a video's filename must all contain, a minus kept as typed: a minus excludes only
    /// once a tag is chosen for its word.
    static func filenameWords(in text: String) -> [String] {
        let words = rawTokens(in: text).map { $0.isExcluded ? String($0.typed.prefix(1)) + $0.text : $0.text }
        // Only marks, such as "-": the marks are what the filename should contain.
        let typed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return words.isEmpty && typed.isEmpty == false ? [typed] : words
    }

    /// The field's text once the given words are used up.
    static func text(_ text: String, removing used: [LibrarySearchTerm], tagNames: [String]) -> String {
        var remaining = used.map(\.typed)
        return terms(in: text, tagNames: tagNames).filter { term in
            guard let index = remaining.firstIndex(of: term.typed) else { return true }
            remaining.remove(at: index)
            return false
        }
        .map(\.typed)
        .joined(separator: " ")
    }

    /// Whether a filename contains a searched word, anywhere in it, ignoring what `fold` ignores and
    /// how its characters are composed.
    static func matches(_ text: String, word: String) -> Bool {
        text.range(of: word, options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive]) != nil
    }

    /// Case, accents and full- or half-width forms don't matter when comparing names.
    static func fold(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
    }

    /// Chinese and Japanese input sources type these for the quote and minus keys.
    private static let quoteMarks: Set<Character> = ["\"", "“", "”", "＂", "「", "」", "『", "』"]
    private static let minusMarks: Set<Character> = ["-", "－"]

    private static func rawTokens(in text: String) -> [LibrarySearchTerm] {
        var tokens: [LibrarySearchTerm] = []
        var scanner = text[...]
        while let start = scanner.firstIndex(where: { $0.isWhitespace == false }) {
            scanner = scanner[start...]
            let isExcluded = scanner.first.map(minusMarks.contains) == true && scanner.count > 1
                && scanner.dropFirst().first?.isWhitespace == false
            let body = isExcluded ? scanner.dropFirst() : scanner
            let token: Substring
            let word: Substring
            let isQuoted = body.first.map(quoteMarks.contains) == true
            if isQuoted {
                let afterQuote = body.dropFirst()
                let close = afterQuote.firstIndex(where: quoteMarks.contains)
                word = afterQuote[..<(close ?? afterQuote.endIndex)]
                token = scanner[..<(close.map { afterQuote.index(after: $0) } ?? afterQuote.endIndex)]
            } else {
                let end = body.firstIndex(where: \.isWhitespace) ?? body.endIndex
                word = body[..<end]
                token = scanner[..<end]
            }
            scanner = scanner[token.endIndex...]
            let trimmed = word.trimmingCharacters(in: .whitespaces)
            // A minus alone is not a word yet: the person is about to type the one it excludes.
            guard trimmed.isEmpty == false, trimmed.count > 1 || trimmed.first.map(minusMarks.contains) != true else { continue }
            tokens.append(LibrarySearchTerm(text: trimmed, isExcluded: isExcluded, isQuoted: isQuoted, typed: String(token)))
        }
        return tokens
    }
}

/// A place the search can go to: a library list such as Untagged, or a collection.
struct LibrarySearchDestination: Equatable, Sendable {
    enum Target: Equatable, Sendable {
        /// A library list or a manual collection.
        case filter(LibraryFilter)
        case smartCollection(id: String)
    }

    let target: Target
    let title: String
}

struct LibrarySearchSuggestion: Equatable, Sendable {
    enum Action: Equatable, Sendable {
        /// Filenames that contain every word in the field.
        case filename
        /// Videos with every included tag and none of the excluded ones.
        case tags(included: [String], excluded: [String])
        case tag(id: String, isExcluded: Bool)
        case goTo(LibrarySearchDestination)
        case clearRecentSearches
    }

    let action: Action
    /// What stays in the search field, as a filename search, once this is chosen.
    let remainingText: String
}

struct LibrarySearchSuggestions: Equatable, Sendable {
    static let maximumTags = 6
    static let maximumDestinations = 4
    static let maximumEmptyFieldDestinations = 6

    /// The filename search, and before it the tags every word names when each word is a tag. With nothing
    /// typed, the recent searches, then a way to clear them.
    var top: [LibrarySearchSuggestion] = []
    var tags: [LibrarySearchSuggestion] = []
    var destinations: [LibrarySearchSuggestion] = []

    var all: [LibrarySearchSuggestion] { top + tags + destinations }
    var isEmpty: Bool { all.isEmpty }

    static let none = LibrarySearchSuggestions()

    init(top: [LibrarySearchSuggestion] = [], tags: [LibrarySearchSuggestion] = [], destinations: [LibrarySearchSuggestion] = []) {
        self.top = top
        self.tags = tags
        self.destinations = destinations
    }

    /// `allowsTag` leaves out a tag choice that would empty the place being browsed, such as excluding
    /// the tag whose videos are shown.
    init(
        text: String,
        tags tagRecords: [TagRecord],
        destinations places: [LibrarySearchDestination],
        allowsTag: (_ tagID: String, _ isExcluded: Bool) -> Bool = { _, _ in true }
    ) {
        let tagNames = tagRecords.map(\.name)
        let terms = LibrarySearchText.terms(in: text, tagNames: tagNames)
        guard terms.isEmpty == false else { return }
        let remaining = { (used: [LibrarySearchTerm]) in
            LibrarySearchText.text(text, removing: used, tagNames: tagNames)
        }

        // Every word in the field also matched as one, so "golden ho" still finds Golden Hour.
        var queries = terms.map { (text: $0.text, isExcluded: $0.isExcluded, used: [$0]) }
        if terms.count > 1, terms.allSatisfy({ $0.isExcluded == false && $0.isQuoted == false }) {
            queries.insert((text: terms.map(\.text).joined(separator: " "), isExcluded: false, used: terms), at: 0)
        }

        var tagSuggestions: [LibrarySearchSuggestion] = []
        var suggestedTags = Set<String>()
        for query in queries {
            for tag in Self.ranked(tagRecords, by: \.name, matching: query.text)
            where allowsTag(tag.id, query.isExcluded) && suggestedTags.insert(tag.id).inserted {
                tagSuggestions.append(LibrarySearchSuggestion(
                    action: .tag(id: tag.id, isExcluded: query.isExcluded),
                    remainingText: remaining(query.used)
                ))
            }
        }
        self.tags = Array(tagSuggestions.prefix(Self.maximumTags))

        var destinationSuggestions: [LibrarySearchSuggestion] = []
        var suggestedPlaces: [LibrarySearchDestination] = []
        for query in queries where query.isExcluded == false {
            for place in Self.ranked(places, by: \.title, matching: query.text) where suggestedPlaces.contains(place) == false {
                suggestedPlaces.append(place)
                destinationSuggestions.append(LibrarySearchSuggestion(action: .goTo(place), remainingText: remaining(query.used)))
            }
        }
        self.destinations = Array(destinationSuggestions.prefix(Self.maximumDestinations))

        if LibrarySearchText.filenameWords(in: text).isEmpty == false {
            top.append(LibrarySearchSuggestion(action: .filename, remainingText: text))
        }
        // Words that each name exactly one tag read as "tags A and B" first, as Gmail reads label words.
        if terms.count > 1 {
            let named = terms.map { term in
                (term: term, tags: tagRecords.filter { LibrarySearchText.fold($0.name) == LibrarySearchText.fold(term.text) })
            }
            if named.allSatisfy({ $0.tags.count == 1 && allowsTag($0.tags[0].id, $0.term.isExcluded) }) {
                let included = named.filter { $0.term.isExcluded == false }.map { $0.tags[0].id }
                let excluded = named.filter { $0.term.isExcluded }.map { $0.tags[0].id }
                top.insert(
                    LibrarySearchSuggestion(action: .tags(included: included, excluded: excluded), remainingText: ""),
                    at: 0
                )
            }
        }
    }

    /// What an empty search field offers: the recent searches that still fit, and places to go to.
    init(
        recentSearches: [LibraryRecentSearch],
        tags tagRecords: [TagRecord],
        destinations places: [LibrarySearchDestination],
        allowsTag: (_ tagID: String, _ isExcluded: Bool) -> Bool = { _, _ in true }
    ) {
        let tagIDs = Set(tagRecords.map(\.id))
        top = recentSearches.compactMap { recent in
            switch recent {
            case let .filename(text):
                return LibrarySearchSuggestion(action: .filename, remainingText: text)
            case let .tags(included, excluded):
                let fits = (included.map { ($0, false) } + excluded.map { ($0, true) }).allSatisfy {
                    tagIDs.contains($0.0) && allowsTag($0.0, $0.1)
                }
                guard fits, included.isEmpty == false || excluded.isEmpty == false else { return nil }
                return LibrarySearchSuggestion(action: .tags(included: included, excluded: excluded), remainingText: "")
            }
        }
        if top.isEmpty == false {
            top.append(LibrarySearchSuggestion(action: .clearRecentSearches, remainingText: ""))
        }
        destinations = places.prefix(Self.maximumEmptyFieldDestinations).map {
            LibrarySearchSuggestion(action: .goTo($0), remainingText: "")
        }
    }

    /// Names that equal the text first, then names that start with it, then names that contain it.
    private static func ranked<Item>(_ items: [Item], by name: KeyPath<Item, String>, matching text: String) -> [Item] {
        let wanted = LibrarySearchText.fold(text)
        guard wanted.isEmpty == false else { return [] }
        return items.compactMap { item -> (rank: Int, item: Item)? in
            let folded = LibrarySearchText.fold(item[keyPath: name])
            if folded == wanted { return (0, item) }
            if folded.hasPrefix(wanted) { return (1, item) }
            if folded.contains(wanted) { return (2, item) }
            return nil
        }
        .enumerated()
        .sorted { ($0.element.rank, $0.offset) < ($1.element.rank, $1.offset) }
        .map(\.element.item)
    }
}

/// A search someone chose, kept so an empty search field can offer it again.
enum LibraryRecentSearch: Codable, Equatable, Sendable {
    case filename(String)
    case tags(included: [String], excluded: [String])

    static let maximumCount = 5

    /// The searches with this one first, each once, at most `maximumCount`.
    static func adding(_ search: LibraryRecentSearch, to searches: [LibraryRecentSearch]) -> [LibraryRecentSearch] {
        Array(([search] + searches.filter { $0 != search }).prefix(maximumCount))
    }
}

/// Recent searches on this Mac. They name tag ids only, so tags that are gone drop out when shown.
@MainActor
final class LibraryRecentSearchStore {
    static let defaultsKey = "LibraryRecentSearches"
    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    var searches: [LibraryRecentSearch] {
        guard let data = defaults.data(forKey: Self.defaultsKey) else { return [] }
        return (try? JSONDecoder().decode([LibraryRecentSearch].self, from: data)) ?? []
    }

    func add(_ search: LibraryRecentSearch) {
        save(LibraryRecentSearch.adding(search, to: searches))
    }

    func clear() {
        defaults.removeObject(forKey: Self.defaultsKey)
    }

    private func save(_ searches: [LibraryRecentSearch]) {
        guard let data = try? JSONEncoder().encode(searches) else { return }
        defaults.set(data, forKey: Self.defaultsKey)
    }
}

extension LibraryQueryRule {
    /// The rule with a tag chosen in the search: kept with the tags already required, or already excluded.
    /// Tag conditions that would contradict it give the tag up; in a rule that matches any of its
    /// conditions, such a condition goes whole, since without the tag it would match more videos, not fewer.
    /// `joiningAny` false keeps it out of a condition that matches any of its tags.
    func addingSearchTag(_ tagID: String, isExcluded: Bool, joiningAny: Bool = true) -> LibraryQueryRule {
        var copy = self
        let contradicts: (LibraryTagConditionOperator) -> Bool = isExcluded ? { $0 != .exclude } : { $0 == .exclude }
        func resolvingContradictions(_ conditions: [LibraryFilterCondition], dropsWhole: Bool) -> [LibraryFilterCondition] {
            conditions.compactMap { condition in
                guard case let .tags(tagOperator, tagIDs) = condition, tagIDs.contains(tagID),
                      contradicts(tagOperator) else { return condition }
                let others = tagIDs.filter { $0 != tagID }
                // Without the tag, "any of" still matches its other tags; other conditions would widen.
                return (dropsWhole && tagOperator != .any) || others.isEmpty ? nil : .tags(operator: tagOperator, tagIDs: others)
            }
        }
        copy.requiredConditions = resolvingContradictions(copy.requiredConditions, dropsWhole: false)
        copy.conditions = resolvingContradictions(copy.conditions, dropsWhole: matchMode == .any)
        if isExcluded { copy.requiredTagIDs.removeAll { $0 == tagID } }

        let joins: (LibraryTagConditionOperator) -> Bool = isExcluded
            ? { $0 == .exclude }
            : { $0 == .all || (joiningAny && $0 == .any) }
        let isAlreadyThere = (isExcluded == false && copy.requiredTagIDs.contains(tagID))
            || copy.requiredConditions.contains { condition in
                guard case let .tags(tagOperator, tagIDs) = condition else { return false }
                return joins(tagOperator) && tagIDs.contains(tagID)
            }
        guard isAlreadyThere == false else { return copy }
        if let index = copy.requiredConditions.firstIndex(where: { condition in
            guard case let .tags(tagOperator, _) = condition else { return false }
            return joins(tagOperator)
        }), case let .tags(tagOperator, tagIDs) = copy.requiredConditions[index] {
            copy.requiredConditions[index] = .tags(operator: tagOperator, tagIDs: tagIDs + [tagID])
        } else {
            copy.requiredConditions.append(.tags(operator: isExcluded ? .exclude : .all, tagIDs: [tagID]))
        }
        return copy
    }
}

/// What the last search added to the conditions, so the next search starts without it. Conditions
/// changed by hand since then belong to whoever changed them and stay.
struct LastSearchConditions: Equatable {
    private var before: LibraryQueryRule?
    private var after: LibraryQueryRule?

    /// The conditions a new search starts from: the current ones without what the last search added,
    /// keeping the current sort.
    func ruleForNewSearch(from current: LibraryQueryRule) -> LibraryQueryRule {
        guard let before, var after else { return current }
        after.sort = current.sort
        guard after.normalized() == current.normalized() else { return current }
        var start = before
        start.sort = current.sort
        return start.normalized()
    }

    mutating func searchEnded(startedFrom start: LibraryQueryRule, endedWith end: LibraryQueryRule) {
        before = start
        after = end
    }

    /// Switching how a condition's tags relate keeps them the last search's to take back; any other
    /// change makes the conditions the user's. Returns whether the last search is still remembered.
    mutating func conditionsChanged(from old: LibraryQueryRule, to new: LibraryQueryRule) -> Bool {
        guard var after else { return false }
        after.sort = old.sort
        guard after.normalized() == old.normalized(),
              Self.withoutTagRelationships(old) == Self.withoutTagRelationships(new) else {
            self = LastSearchConditions()
            return false
        }
        self.after = new
        return true
    }

    private static func withoutTagRelationships(_ rule: LibraryQueryRule) -> LibraryQueryRule {
        var copy = rule.normalized()
        copy.sort = .standard
        let unrelated: (LibraryFilterCondition) -> LibraryFilterCondition = { condition in
            if case let .tags(_, tagIDs) = condition { return .tags(operator: .all, tagIDs: tagIDs) }
            return condition
        }
        copy.requiredConditions = copy.requiredConditions.map(unrelated)
        copy.conditions = copy.conditions.map(unrelated)
        return copy
    }
}

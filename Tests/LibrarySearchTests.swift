import XCTest
@testable import Tagivy

final class LibrarySearchTests: XCTestCase {
    private func tag(_ id: String, _ name: String, parent: String? = nil) -> TagRecord {
        TagRecord(id: id, libraryID: "l", name: name, parentID: parent, color: nil, sortOrder: 0, source: "manual", videoCount: 0)
    }

    private lazy var tags = [
        tag("drone", "Drone"),
        tag("sunset", "Sunset"),
        tag("golden", "Golden Hour"),
        tag("travel", "Travel"),
        tag("beach", "海边", parent: "travel"),
    ]

    private let places = [
        LibrarySearchDestination(target: .filter(.all), title: "All Videos"),
        LibrarySearchDestination(target: .filter(.untagged), title: "Untagged"),
        LibrarySearchDestination(target: .filter(.collection("trip")), title: "Drone Trip"),
        LibrarySearchDestination(target: .smartCollection(id: "long"), title: "Long Clips"),
    ]

    private func suggestions(_ text: String) -> LibrarySearchSuggestions {
        LibrarySearchSuggestions(text: text, tags: tags, destinations: places)
    }

    func testSpacesSeparateWordsQuotesKeepThemAndMinusExcludes() {
        let terms = LibrarySearchText.terms(in: "  sunset \"red car\" -drone - ")
        XCTAssertEqual(terms.map(\.text), ["sunset", "red car", "drone"])
        XCTAssertEqual(terms.map(\.isExcluded), [false, false, true])
        XCTAssertEqual(terms.map(\.isQuoted), [false, true, false])
        // Until a tag is chosen for it, a minus word looks for the minus in filenames too, such as clip-final.
        XCTAssertEqual(LibrarySearchText.filenameWords(in: "  sunset \"red car\" -drone - "), ["sunset", "red car", "-drone"])
        let typedInChinese = LibrarySearchText.terms(in: "“red car” －drone 「夕阳 海边」")
        XCTAssertEqual(typedInChinese.map(\.text), ["red car", "drone", "夕阳 海边"])
        XCTAssertEqual(typedInChinese.map(\.isExcluded), [false, true, false])
        XCTAssertEqual(LibrarySearchText.filenameWords(in: "clip －2023"), ["clip", "－2023"])
        XCTAssertEqual(LibrarySearchText.filenameWords(in: " - "), ["-"])
        XCTAssertEqual(LibrarySearchText.filenameWords(in: "\"unclosed quote"), ["unclosed quote"])
        XCTAssertEqual(LibrarySearchText.filenameWords(in: "a-b"), ["a-b"])
    }

    func testATagNameWithSpacesStaysOneWord() {
        let terms = LibrarySearchText.terms(in: "golden hour drone", tagNames: tags.map(\.name))
        XCTAssertEqual(terms.map(\.text), ["golden hour", "drone"])
        let excluded = LibrarySearchText.terms(in: "-GOLDEN HOUR", tagNames: tags.map(\.name))
        XCTAssertEqual(excluded.map(\.text), ["GOLDEN HOUR"])
        XCTAssertEqual(excluded.map(\.isExcluded), [true])
        XCTAssertEqual(
            LibrarySearchText.text("golden hour drone", removing: [terms[0]], tagNames: tags.map(\.name)),
            "drone"
        )
    }

    func testWordsThatEachNameATagAreOfferedTogetherFirst() {
        let result = suggestions("drone -sunset")
        XCTAssertEqual(result.top.first, LibrarySearchSuggestion(
            action: .tags(included: ["drone"], excluded: ["sunset"]),
            remainingText: ""
        ))
        XCTAssertEqual(result.top.last, LibrarySearchSuggestion(action: .filename, remainingText: "drone -sunset"))
        XCTAssertEqual(result.tags.map(\.action), [.tag(id: "drone", isExcluded: false), .tag(id: "sunset", isExcluded: true)])
        XCTAssertEqual(result.tags.first?.remainingText, "-sunset")
    }

    func testOneWordOffersFilenamesFirstThenTagsThenPlaces() {
        let result = suggestions("dro")
        XCTAssertEqual(result.top.map(\.action), [.filename])
        XCTAssertEqual(result.tags.map(\.action), [.tag(id: "drone", isExcluded: false)])
        XCTAssertEqual(result.destinations.map(\.action), [.goTo(places[2])])
        XCTAssertEqual(result.all.first, result.top.first)
    }

    func testPartOfANameWithSpacesStillFindsTheTag() {
        let result = suggestions("golden ho")
        XCTAssertEqual(result.tags.first, LibrarySearchSuggestion(action: .tag(id: "golden", isExcluded: false), remainingText: ""))
        XCTAssertEqual(result.top.map(\.action), [.filename])
    }

    func testNamesThatEqualTheWordComeBeforeNamesThatContainIt() {
        let tags = [tag("a", "Old Drone"), tag("b", "Drone Shots"), tag("c", "drone")]
        let result = LibrarySearchSuggestions(text: "drone", tags: tags, destinations: [])
        XCTAssertEqual(result.tags.map(\.action), [
            .tag(id: "c", isExcluded: false), .tag(id: "b", isExcluded: false), .tag(id: "a", isExcluded: false),
        ])
    }

    func testListsAreShortAndEmptyTextSuggestsNothing() {
        let many = (0..<20).map { tag("t\($0)", "Clip \($0)") }
        let places = (0..<20).map { LibrarySearchDestination(target: .smartCollection(id: "c\($0)"), title: "Clip set \($0)") }
        let result = LibrarySearchSuggestions(text: "clip", tags: many, destinations: places)
        XCTAssertEqual(result.tags.count, LibrarySearchSuggestions.maximumTags)
        XCTAssertEqual(result.destinations.count, LibrarySearchSuggestions.maximumDestinations)
        XCTAssertTrue(suggestions("   ").isEmpty)
        XCTAssertTrue(suggestions("-").isEmpty)
    }

    func testTagChoicesThePlaceRulesOutAreLeftOut() {
        let result = LibrarySearchSuggestions(text: "drone -sunset", tags: tags, destinations: []) { tagID, isExcluded in
            !(tagID == "sunset" && isExcluded)
        }
        XCTAssertEqual(result.tags.map(\.action), [.tag(id: "drone", isExcluded: false)])
        XCTAssertEqual(result.top.map(\.action), [.filename])
    }

    func testAnEmptyFieldOffersRecentSearchesThatStillFitThenPlaces() {
        let recents: [LibraryRecentSearch] = [
            .filename("beach"),
            .tags(included: ["drone"], excluded: ["sunset"]),
            .tags(included: ["deleted"], excluded: []),
            .tags(included: [], excluded: ["travel"]),
        ]
        let result = LibrarySearchSuggestions(recentSearches: recents, tags: tags, destinations: places) { tagID, isExcluded in
            !(tagID == "travel" && isExcluded)
        }
        XCTAssertEqual(result.top.map(\.action), [
            .filename, .tags(included: ["drone"], excluded: ["sunset"]), .clearRecentSearches,
        ])
        XCTAssertEqual(result.top.first?.remainingText, "beach")
        XCTAssertEqual(result.destinations.map(\.action), places.map { .goTo($0) })
        XCTAssertEqual(LibrarySearchSuggestions(recentSearches: [], tags: tags, destinations: []).isEmpty, true)
    }

    @MainActor
    func testRecentSearchesKeepTheLatestFiveOnce() throws {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "LibrarySearchTests.\(UUID().uuidString)"))
        let store = LibraryRecentSearchStore(defaults: defaults)
        for index in 0..<7 { store.add(.filename("word \(index)")) }
        store.add(.filename("word 4"))
        XCTAssertEqual(store.searches, [
            .filename("word 4"), .filename("word 6"), .filename("word 5"), .filename("word 3"), .filename("word 2"),
        ])
        store.clear()
        XCTAssertEqual(store.searches, [])
    }

    func testWidthAndCaseDoNotMatter() {
        XCTAssertEqual(suggestions("ＤＲＯＮＥ").tags.first?.action, .tag(id: "drone", isExcluded: false))
        XCTAssertEqual(suggestions("海").tags.first?.action, .tag(id: "beach", isExcluded: false))
    }

    func testASearchedTagJoinsTheMatchingTagCondition() {
        var rule = LibraryQueryRule(requiredConditions: [.tags(operator: .any, tagIDs: ["a"])])
        rule = rule.addingSearchTag("b", isExcluded: false)
        XCTAssertEqual(rule.requiredConditions, [.tags(operator: .any, tagIDs: ["a", "b"])])
        rule = rule.addingSearchTag("c", isExcluded: true)
        XCTAssertEqual(rule.requiredConditions, [
            .tags(operator: .any, tagIDs: ["a", "b"]),
            .tags(operator: .exclude, tagIDs: ["c"]),
        ])
        // Excluding a tag that was required moves it, and drops a condition left empty.
        rule = rule.addingSearchTag("a", isExcluded: true).addingSearchTag("b", isExcluded: true)
        XCTAssertEqual(rule.requiredConditions, [.tags(operator: .exclude, tagIDs: ["c", "a", "b"])])
        XCTAssertEqual(
            LibraryQueryRule().addingSearchTag("a", isExcluded: false).requiredConditions,
            [.tags(operator: .all, tagIDs: ["a"])]
        )
        // Tags offered together keep out of a condition that matches any tag.
        XCTAssertEqual(
            LibraryQueryRule(requiredConditions: [.tags(operator: .any, tagIDs: ["x"])])
                .addingSearchTag("a", isExcluded: false, joiningAny: false).requiredConditions,
            [.tags(operator: .any, tagIDs: ["x"]), .tags(operator: .all, tagIDs: ["a"])]
        )
        // A tag condition from Add Filter Condition gives the tag up instead of contradicting it.
        let fromFilterMenu = LibraryQueryRule(requiredTagIDs: ["a"], conditions: [.tags(operator: .exclude, tagIDs: ["a", "b"])])
        let required = fromFilterMenu.addingSearchTag("a", isExcluded: false)
        XCTAssertEqual(required.conditions, [.tags(operator: .exclude, tagIDs: ["b"])])
        XCTAssertEqual(fromFilterMenu.addingSearchTag("a", isExcluded: true).requiredTagIDs, [])
        // A condition that wants any of its tags doesn't contradict one of them being required.
        let anyOf = LibraryQueryRule(conditions: [.tags(operator: .any, tagIDs: ["a", "m"])])
        XCTAssertEqual(anyOf.addingSearchTag("a", isExcluded: false).conditions, anyOf.conditions)
        XCTAssertEqual(anyOf.addingSearchTag("a", isExcluded: true).conditions, [.tags(operator: .any, tagIDs: ["m"])])
        // Tags offered together beside a required any-tag condition leave it as it is.
        let anyRequired = LibraryQueryRule(requiredConditions: [.tags(operator: .any, tagIDs: ["drone", "sunset"])])
        XCTAssertEqual(
            anyRequired.addingSearchTag("drone", isExcluded: false, joiningAny: false)
                .addingSearchTag("beach", isExcluded: false, joiningAny: false).requiredConditions,
            [.tags(operator: .any, tagIDs: ["drone", "sunset"]), .tags(operator: .all, tagIDs: ["drone", "beach"])]
        )
        // Where any condition may match, one that needs the excluded tag goes whole.
        let matchesAny = LibraryQueryRule(matchMode: .any, conditions: [.tags(operator: .all, tagIDs: ["a", "b"]), .untagged])
        XCTAssertEqual(matchesAny.addingSearchTag("a", isExcluded: true).conditions, [.untagged])
        let anyOfWhereAnyMatches = LibraryQueryRule(matchMode: .any, conditions: [.tags(operator: .any, tagIDs: ["a", "m"]), .untagged])
        XCTAssertEqual(
            anyOfWhereAnyMatches.addingSearchTag("a", isExcluded: true).conditions,
            [.tags(operator: .any, tagIDs: ["m"]), .untagged]
        )
    }

    func testANewSearchStartsWithoutWhatTheLastSearchAdded() {
        let byHand = LibraryQueryRule(requiredConditions: [.tags(operator: .any, tagIDs: ["x"])])
        let searched = byHand.addingSearchTag("a", isExcluded: false, joiningAny: false)
        var last = LastSearchConditions()
        XCTAssertEqual(last.ruleForNewSearch(from: searched), searched)

        last.searchEnded(startedFrom: byHand, endedWith: searched)
        XCTAssertEqual(last.ruleForNewSearch(from: searched), byHand)
        // Sorting differently since keeps the new sort.
        var sorted = searched
        sorted.sort = LibraryVideoSort(key: .filename, direction: .descending)
        var expected = byHand
        expected.sort = sorted.sort
        XCTAssertEqual(last.ruleForNewSearch(from: sorted), expected)
        // Changes made since then stay; only the tags the search added leave.
        let edited = searched.addingSearchTag("b", isExcluded: true)
        XCTAssertEqual(
            last.ruleForNewSearch(from: edited),
            byHand.addingSearchTag("b", isExcluded: true).normalized()
        )
    }

    func testASearchContinuedWithTabTakesOnTheLastSearchsTags() {
        let byHand = LibraryQueryRule(requiredConditions: [.tags(operator: .any, tagIDs: ["x"])])
        let searched = byHand.addingSearchTag("a", isExcluded: false, joiningAny: false)
        var last = LastSearchConditions()
        last.searchEnded(startedFrom: byHand, endedWith: searched)

        // Tab after reopening the field adds to what is shown, and starts from what the last search started from.
        let continuedStart = last.ruleForNewSearch(from: searched)
        let continued = searched.addingSearchTag("b", isExcluded: false, joiningAny: false)
        last.searchEnded(startedFrom: continuedStart, endedWith: continued)
        XCTAssertEqual(last.ruleForNewSearch(from: continued), byHand)
    }

    func testANewSearchDropsTheLastSearchsTagsAfterTheirRelationshipChanged() {
        let byHand = LibraryQueryRule(requiredConditions: [.tags(operator: .exclude, tagIDs: ["x"])])
        let searched = byHand.addingSearchTag("a", isExcluded: false).addingSearchTag("b", isExcluded: false)
        var last = LastSearchConditions()
        last.searchEnded(startedFrom: byHand, endedWith: searched)

        var switched = searched
        switched.requiredConditions = switched.requiredConditions.map { condition in
            guard case let .tags(.all, tagIDs) = condition else { return condition }
            return .tags(operator: .any, tagIDs: tagIDs)
        }
        XCTAssertEqual(last.ruleForNewSearch(from: switched), byHand.normalized())
    }
}

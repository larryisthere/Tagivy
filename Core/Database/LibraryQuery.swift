import Foundation

enum LibraryFilterMatchMode: String, Codable, CaseIterable, Sendable {
    case all
    case any
}

enum LibraryTagConditionOperator: String, Codable, CaseIterable, Sendable {
    case all
    case any
    case exclude
}

/// Range cases hold inclusive bounds; a nil bound is open. At least one bound is set.
enum LibraryFilterCondition: Codable, Equatable, Sendable {
    case tags(operator: LibraryTagConditionOperator, tagIDs: [String])
    case untagged
    case addedWithinDays(Int)
    case createdWithinDays(Int)
    case durationRange(min: Double?, max: Double?)
    case fileSizeRange(min: Int64?, max: Int64?)
    case resolutionTierRange(min: Int?, max: Int?)
    case orientation(VideoOrientation)
    /// A video codec, by the sample entry tag of its family's first tag (see `VideoCodec`).
    case videoCodec(String)
    /// Frames per second; 30 also covers 29.97 (see `FrameRate`).
    case frameRateRange(min: Double?, max: Double?)

    /// A range with both ends open, possible only while its editor is open; it filters nothing
    /// and is dropped when the editor closes.
    var isUnboundedRange: Bool {
        switch self {
        case .durationRange(nil, nil), .fileSizeRange(nil, nil), .resolutionTierRange(nil, nil),
             .frameRateRange(nil, nil): true
        default: false
        }
    }

    /// The same condition with range bounds in order (min ≤ max).
    func normalized() -> LibraryFilterCondition {
        switch self {
        case let .durationRange(low, high):
            let bounds = Self.ordered(low, high)
            return .durationRange(min: bounds.min, max: bounds.max)
        case let .fileSizeRange(low, high):
            let bounds = Self.ordered(low, high)
            return .fileSizeRange(min: bounds.min, max: bounds.max)
        case let .resolutionTierRange(low, high):
            let bounds = Self.ordered(low, high)
            return .resolutionTierRange(min: bounds.min, max: bounds.max)
        case let .frameRateRange(low, high):
            let bounds = Self.ordered(low, high)
            return .frameRateRange(min: bounds.min, max: bounds.max)
        case let .videoCodec(tag):
            return .videoCodec(VideoCodec.canonicalTag(for: tag))
        case .tags, .untagged, .addedWithinDays, .createdWithinDays, .orientation:
            return self
        }
    }

    private static func ordered<Value: Comparable>(_ low: Value?, _ high: Value?) -> (min: Value?, max: Value?) {
        guard let low, let high, low > high else { return (low, high) }
        return (high, low)
    }

    /// Mirrors the synthesized coding of every case this enum has had, so the stored JSON
    /// keeps its shape and smart filters saved with a single lower bound still load.
    private enum Stored: Codable {
        case tags(operator: LibraryTagConditionOperator, tagIDs: [String])
        case untagged
        case addedWithinDays(Int)
        case createdWithinDays(Int)
        case durationRange(min: Double?, max: Double?)
        case fileSizeRange(min: Int64?, max: Int64?)
        case resolutionTierRange(min: Int?, max: Int?)
        case orientation(VideoOrientation)
        case videoCodec(String)
        case frameRateRange(min: Double?, max: Double?)
        case durationAtLeast(Double)
        case fileSizeAtLeast(Int64)
        case resolutionWidthAtLeast(Int)
        case resolutionWidthRange(min: Int?, max: Int?)
    }

    init(from decoder: Decoder) throws {
        switch try Stored(from: decoder) {
        case let .tags(tagOperator, tagIDs): self = .tags(operator: tagOperator, tagIDs: tagIDs)
        case .untagged: self = .untagged
        case let .addedWithinDays(days): self = .addedWithinDays(days)
        case let .createdWithinDays(days): self = .createdWithinDays(days)
        case let .durationRange(low, high): self = .durationRange(min: low, max: high)
        case let .fileSizeRange(low, high): self = .fileSizeRange(min: low, max: high)
        case let .resolutionTierRange(low, high): self = .resolutionTierRange(min: low, max: high)
        case let .orientation(orientation): self = .orientation(orientation)
        case let .videoCodec(tag): self = .videoCodec(tag)
        case let .frameRateRange(low, high): self = .frameRateRange(min: low, max: high)
        case let .durationAtLeast(seconds): self = .durationRange(min: seconds, max: nil)
        case let .fileSizeAtLeast(bytes): self = .fileSizeRange(min: bytes, max: nil)
        case let .resolutionWidthAtLeast(width):
            self = .resolutionTierRange(min: ResolutionTier.tier(forLegacyWidth: width), max: nil)
        case let .resolutionWidthRange(low, high):
            self = .resolutionTierRange(
                min: low.map(ResolutionTier.tier(forLegacyWidth:)),
                max: high.map(ResolutionTier.tier(forLegacyWidth:))
            )
        }
        if case let .videoCodec(tag) = self, tag.isEmpty {
            throw DecodingError.dataCorrupted(
                DecodingError.Context(codingPath: decoder.codingPath, debugDescription: "Codec without a tag")
            )
        }
        if isUnboundedRange {
            throw DecodingError.dataCorrupted(
                DecodingError.Context(codingPath: decoder.codingPath, debugDescription: "Range without bounds")
            )
        }
        self = normalized()
    }

    func encode(to encoder: Encoder) throws {
        let stored: Stored = switch self {
        case let .tags(tagOperator, tagIDs): .tags(operator: tagOperator, tagIDs: tagIDs)
        case .untagged: .untagged
        case let .addedWithinDays(days): .addedWithinDays(days)
        case let .createdWithinDays(days): .createdWithinDays(days)
        case let .durationRange(low, high): .durationRange(min: low, max: high)
        case let .fileSizeRange(low, high): .fileSizeRange(min: low, max: high)
        case let .resolutionTierRange(low, high): .resolutionTierRange(min: low, max: high)
        case let .orientation(orientation): .orientation(orientation)
        case let .videoCodec(tag): .videoCodec(tag)
        case let .frameRateRange(low, high): .frameRateRange(min: low, max: high)
        }
        try stored.encode(to: encoder)
    }
}

/// How a video is shown, after its rotation is applied: a phone video recorded upright is
/// portrait even when its frames are stored sideways.
enum VideoOrientation: String, Codable, CaseIterable, Sendable {
    case landscape
    case portrait
    case square

    init?(width: Int?, height: Int?) {
        guard let width, let height, width > 0, height > 0 else { return nil }
        self = width > height ? .landscape : width < height ? .portrait : .square
    }

    /// The same test in SQLite; unknown dimensions match no orientation.
    var sql: String {
        let known = "videos.width > 0 AND videos.height > 0"
        return switch self {
        case .landscape: "\(known) AND videos.width > videos.height"
        case .portrait: "\(known) AND videos.width < videos.height"
        case .square: "\(known) AND videos.width = videos.height"
        }
    }
}

/// A frame's resolution tier: the 16:9 height (720, 1080, 2160 …) of the smallest 16:9 frame
/// that holds it, in either orientation. A portrait 1080×1920 video is 1080p, and a
/// widescreen 3840×1608 video is 4K rather than its 1608-pixel short edge.
enum ResolutionTier {
    static func value(width: Int, height: Int) -> Double {
        max(Double(min(width, height)), Double(max(width, height)) * 9 / 16)
    }

    /// The same value computed by SQLite; NULL when either dimension is unknown.
    static let sql = "MAX(MIN(videos.width, videos.height), MAX(videos.width, videos.height) * 9.0 / 16)"

    static let named = [720, 1080, 1440, 2160, 4320]

    /// What "at most `max`" admits. A named tier covers every frame below the next tier, so a
    /// DCI 4096×2160 frame (2304) is still "≤ 4K"; above the top tier there is no limit (nil).
    /// Any other value is an exact inclusive limit.
    static func upperLimit(forMax max: Int) -> (value: Double, isInclusive: Bool)? {
        guard let index = named.firstIndex(of: max) else { return (Double(max), true) }
        let next = named.index(after: index)
        return next < named.endIndex ? (Double(named[next]), false) : nil
    }

    /// Earlier builds filtered on a 16:9 width; read those as the matching tier.
    static func tier(forLegacyWidth width: Int) -> Int {
        let tiers = [1280: 720, 1920: 1080, 2560: 1440, 3840: 2160, 7680: 4320]
        return tiers[width] ?? Int((Double(width) * 9 / 16).rounded())
    }
}

/// Frame rates as people name them: 30 fps also means the 29.97 fps of NTSC video, and 24 the
/// 23.976 of film transferred to it. Bounds take in those rates and the small drift that
/// variable-frame-rate phone video reports, such as 29.98 or 30.02.
enum FrameRate {
    static let tolerance = 0.05

    /// The lowest rate an "at least `rate`" bound admits.
    static func lowerLimit(forMin rate: Double) -> Double {
        rate * 1000 / 1001 - tolerance
    }

    /// The highest rate an "at most `rate`" bound admits.
    static func upperLimit(forMax rate: Double) -> Double {
        rate + tolerance
    }

    /// The same value in SQLite; NULL when the video's frame rate is unknown.
    static let sql = "CASE WHEN json_valid(videos.media_source_info) "
        + "THEN json_extract(videos.media_source_info, '$.frameRate') END"

    /// Rates from this one up share a group.
    static let groupedHighRate = 120.0

    /// The rate a video is grouped under: the common rate it stands for, as the filter reads it
    /// (29.97 is 30), or else the rate rounded to a whole number.
    static func groupRate(_ rate: Double) -> Double {
        let common: [Double] = [24, 25, 30, 50, 60, groupedHighRate]
        return common.first { rate >= lowerLimit(forMin: $0) && rate <= upperLimit(forMax: $0) } ?? rate.rounded()
    }
}

enum LibraryVideoSortKey: String, Codable, CaseIterable, Sendable {
    case filename
    case added
    case created
    case modified
    case duration
    case fileSize
    case resolution
    case collectionOrder
}

enum LibraryVideoSortDirection: String, Codable, CaseIterable, Sendable {
    case ascending
    case descending
}

struct LibraryVideoSort: Codable, Equatable, Sendable {
    let key: LibraryVideoSortKey
    let direction: LibraryVideoSortDirection

    static let standard = LibraryVideoSort(key: .filename, direction: .ascending)
    static let recentlyAdded = LibraryVideoSort(key: .added, direction: .descending)
    static let collectionOrder = LibraryVideoSort(key: .collectionOrder, direction: .ascending)
}

extension LibraryFilter {
    /// A video someone put in a collection stays there, and visible, after the library loses its file.
    var listsMissingVideos: Bool {
        switch self {
        case .unavailable, .duplicates, .collection: true
        case .all, .untagged, .recent, .tag, .tags: false
        }
    }

    var presetSort: LibraryVideoSort? {
        switch self {
        case .recent: .recentlyAdded
        case .all, .untagged, .unavailable, .duplicates, .tag, .tags, .collection: nil
        }
    }
}

struct LibraryQueryRule: Codable, Equatable, Sendable {
    var requiredTagIDs: [String]
    var requiredConditions: [LibraryFilterCondition]
    var filenameContains: [String]
    var matchMode: LibraryFilterMatchMode
    var conditions: [LibraryFilterCondition]
    var sort: LibraryVideoSort

    init(
        requiredTagIDs: [String] = [],
        requiredConditions: [LibraryFilterCondition] = [],
        filenameContains: [String] = [],
        matchMode: LibraryFilterMatchMode = .all,
        conditions: [LibraryFilterCondition] = [],
        sort: LibraryVideoSort = .standard
    ) {
        self.requiredTagIDs = requiredTagIDs
        self.requiredConditions = requiredConditions
        self.filenameContains = filenameContains
        self.matchMode = matchMode
        self.conditions = conditions
        self.sort = sort
    }

    static let standard = LibraryQueryRule()

    var isStandard: Bool {
        normalized() == .standard
    }

    func normalized() -> LibraryQueryRule {
        var copy = self
        copy.requiredTagIDs = uniqueNonempty(copy.requiredTagIDs)
        copy.requiredConditions = normalizedConditions(copy.requiredConditions)
        copy.filenameContains = uniqueNonempty(
            copy.filenameContains.map {
                $0.trimmingCharacters(in: .whitespacesAndNewlines)
            }
        )
        copy.conditions = normalizedConditions(copy.conditions)
        return copy
    }

    func removingUnboundedRanges() -> LibraryQueryRule {
        var copy = self
        copy.requiredConditions.removeAll(where: \.isUnboundedRange)
        copy.conditions.removeAll(where: \.isUnboundedRange)
        return copy
    }

    var referencedTagIDs: [String] {
        requiredTagIDs + (requiredConditions + conditions).flatMap { condition in
            guard case let .tags(_, tagIDs) = condition else { return [String]() }
            return tagIDs
        }
    }

    private func normalizedConditions(
        _ conditions: [LibraryFilterCondition]
    ) -> [LibraryFilterCondition] {
        conditions.map { condition in
            guard case let .tags(tagOperator, tagIDs) = condition else { return condition.normalized() }
            return .tags(operator: tagOperator, tagIDs: uniqueNonempty(tagIDs))
        }
    }

    private func uniqueNonempty(_ values: [String]) -> [String] {
        var seen = Set<String>()
        return values.filter { value in
            value.isEmpty == false && seen.insert(value).inserted
        }
    }

    private enum CodingKeys: String, CodingKey {
        case requiredTagIDs
        case requiredConditions
        case filenameContains
        case matchMode
        case conditions
        case sort
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        requiredTagIDs = try container.decodeIfPresent([String].self, forKey: .requiredTagIDs) ?? []
        requiredConditions = try container.decodeIfPresent(
            [LibraryFilterCondition].self,
            forKey: .requiredConditions
        ) ?? []
        filenameContains = try container.decodeIfPresent([String].self, forKey: .filenameContains) ?? []
        matchMode = try container.decodeIfPresent(
            LibraryFilterMatchMode.self,
            forKey: .matchMode
        ) ?? .all
        conditions = try container.decodeIfPresent(
            [LibraryFilterCondition].self,
            forKey: .conditions
        ) ?? []
        sort = try container.decodeIfPresent(LibraryVideoSort.self, forKey: .sort) ?? .standard
    }

    func encode(to encoder: Encoder) throws {
        let rule = removingUnboundedRanges()
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(requiredTagIDs, forKey: .requiredTagIDs)
        try container.encode(rule.requiredConditions, forKey: .requiredConditions)
        try container.encode(filenameContains, forKey: .filenameContains)
        try container.encode(matchMode, forKey: .matchMode)
        try container.encode(rule.conditions, forKey: .conditions)
        try container.encode(sort, forKey: .sort)
    }
}

struct LibraryQueryRequest: Equatable, Sendable {
    let baseFilter: LibraryFilter
    let temporaryFilenameSearch: String
    let rule: LibraryQueryRule
}

enum CollectionKind: String, Codable, Sendable {
    /// Videos someone put in it, in the order they put them.
    case manual
    /// Videos that match its saved rule.
    case smart
}

struct CollectionRecord: Codable, Equatable, Identifiable, Sendable {
    let id: String
    let libraryID: String
    var name: String
    var kind: CollectionKind = .smart
    /// Only a smart collection's rule picks its videos.
    var rule: LibraryQueryRule
    let sortOrder: Int
    let createdAt: Date
    var updatedAt: Date
    var videoCount: Int? = nil
}

enum CollectionNaming {
    /// The name itself when no collection has it, otherwise the name followed by the first free number.
    static func uniqueName(_ name: String, existing: [String]) -> String {
        let taken = Set(existing.map(normalizedCollectionName))
        guard taken.contains(normalizedCollectionName(name)) else { return name }
        var number = 2
        while taken.contains(normalizedCollectionName("\(name) \(number)")) { number += 1 }
        return "\(name) \(number)"
    }
}

func normalizedCollectionName(_ name: String) -> String {
    name.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
        .trimmingCharacters(in: .whitespacesAndNewlines)
}

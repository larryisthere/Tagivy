import Foundation

struct MediaSourceInfo: Codable, Equatable, Sendable {
    let containerFormat: String?
    let containerBrand: String?
    let videoCodec: String?
    let videoCodecTag: String?
    let videoProfile: String?
    let frameRate: Double?
    let videoBitRate: Double?
    let bitDepth: Int?
    let colorTransfer: String?
    let colorPrimaries: String?
    let rotationDegrees: Double?
    let audioCodec: String?
    let audioCodecTag: String?
    let audioProfile: String?
    let audioChannels: Int?
    let audioSampleRate: Double?
    let audioBitRate: Double?

    init(
        containerFormat: String? = nil,
        containerBrand: String? = nil,
        videoCodec: String? = nil,
        videoCodecTag: String? = nil,
        videoProfile: String? = nil,
        frameRate: Double? = nil,
        videoBitRate: Double? = nil,
        bitDepth: Int? = nil,
        colorTransfer: String? = nil,
        colorPrimaries: String? = nil,
        rotationDegrees: Double? = nil,
        audioCodec: String? = nil,
        audioCodecTag: String? = nil,
        audioProfile: String? = nil,
        audioChannels: Int? = nil,
        audioSampleRate: Double? = nil,
        audioBitRate: Double? = nil
    ) {
        self.containerFormat = containerFormat
        self.containerBrand = containerBrand
        self.videoCodec = videoCodec
        self.videoCodecTag = videoCodecTag
        self.videoProfile = videoProfile
        self.frameRate = frameRate
        self.videoBitRate = videoBitRate
        self.bitDepth = bitDepth
        self.colorTransfer = colorTransfer
        self.colorPrimaries = colorPrimaries
        self.rotationDegrees = rotationDegrees
        self.audioCodec = audioCodec
        self.audioCodecTag = audioCodecTag
        self.audioProfile = audioProfile
        self.audioChannels = audioChannels
        self.audioSampleRate = audioSampleRate
        self.audioBitRate = audioBitRate
    }
}

struct VideoRecord: Equatable, Identifiable, Sendable {
    enum Availability: String, Sendable {
        case available
        case offline
        case unavailable
    }

    enum UnavailableReason: Sendable {
        case missingFromKnownLocation
        case accessLost
    }

    enum ProcessingStatus: String, Sendable {
        case pending
        case completed
        case failed
    }

    let id: String
    let libraryID: String
    let relativePath: String
    let filename: String
    let fileExtension: String
    let fileSize: Int64
    let creationDate: Date?
    let modificationDate: Date?
    let duration: Double?
    let width: Int?
    let height: Int?
    let thumbnailID: String?
    let metadataStatus: ProcessingStatus
    let thumbnailStatus: ProcessingStatus
    let firstIndexedAt: Date
    let availability: Availability
    let unavailableReason: UnavailableReason?
    let invalidatedAt: Date?
    let mediaSourceInfo: MediaSourceInfo?
    let contentFingerprint: Data?
    let isCloudPlaceholder: Bool
    /// Files of this same content the library knows of; more than one are copies of the video.
    let copyCount: Int
    /// Copies that can't be found where they were, on a drive that is connected.
    let missingCopyCount: Int

    init(
        id: String,
        libraryID: String,
        relativePath: String,
        filename: String,
        fileExtension: String,
        fileSize: Int64,
        creationDate: Date?,
        modificationDate: Date?,
        duration: Double?,
        width: Int?,
        height: Int?,
        thumbnailID: String?,
        metadataStatus: ProcessingStatus,
        thumbnailStatus: ProcessingStatus,
        firstIndexedAt: Date,
        availability: Availability,
        unavailableReason: UnavailableReason? = nil,
        invalidatedAt: Date? = nil,
        mediaSourceInfo: MediaSourceInfo? = nil,
        contentFingerprint: Data? = nil,
        isCloudPlaceholder: Bool = false,
        copyCount: Int = 1,
        missingCopyCount: Int = 0
    ) {
        self.id = id
        self.libraryID = libraryID
        self.relativePath = relativePath
        self.filename = filename
        self.fileExtension = fileExtension
        self.fileSize = fileSize
        self.creationDate = creationDate
        self.modificationDate = modificationDate
        self.duration = duration
        self.width = width
        self.height = height
        self.thumbnailID = thumbnailID
        self.metadataStatus = metadataStatus
        self.thumbnailStatus = thumbnailStatus
        self.firstIndexedAt = firstIndexedAt
        self.availability = availability
        self.unavailableReason = unavailableReason
        self.invalidatedAt = invalidatedAt
        self.mediaSourceInfo = mediaSourceInfo
        self.contentFingerprint = contentFingerprint
        self.isCloudPlaceholder = isCloudPlaceholder
        self.copyCount = copyCount
        self.missingCopyCount = missingCopyCount
    }

    var accessPresentation: VideoThumbnailStatus {
        .init(availability: availability, isCloudPlaceholder: isCloudPlaceholder, unavailableReason: unavailableReason)
    }

    func withAvailability(
        _ availability: Availability,
        unavailableReason: UnavailableReason? = nil,
        isCloudPlaceholder: Bool = false
    ) -> VideoRecord {
        replacing(
            availability: availability,
            unavailableReason: unavailableReason,
            isCloudPlaceholder: isCloudPlaceholder,
            missingCopyCount: missingCopyCount
        )
    }

    func withMissingCopyCount(_ missingCopyCount: Int) -> VideoRecord {
        replacing(
            availability: availability,
            unavailableReason: unavailableReason,
            isCloudPlaceholder: isCloudPlaceholder,
            missingCopyCount: missingCopyCount
        )
    }

    private func replacing(
        availability: Availability,
        unavailableReason: UnavailableReason?,
        isCloudPlaceholder: Bool,
        missingCopyCount: Int
    ) -> VideoRecord {
        VideoRecord(
            id: id,
            libraryID: libraryID,
            relativePath: relativePath,
            filename: filename,
            fileExtension: fileExtension,
            fileSize: fileSize,
            creationDate: creationDate,
            modificationDate: modificationDate,
            duration: duration,
            width: width,
            height: height,
            thumbnailID: thumbnailID,
            metadataStatus: metadataStatus,
            thumbnailStatus: thumbnailStatus,
            firstIndexedAt: firstIndexedAt,
            availability: availability,
            unavailableReason: unavailableReason,
            invalidatedAt: invalidatedAt,
            mediaSourceInfo: mediaSourceInfo,
            contentFingerprint: contentFingerprint,
            isCloudPlaceholder: isCloudPlaceholder,
            copyCount: copyCount,
            missingCopyCount: missingCopyCount
        )
    }
}

enum VideoThumbnailStatus: Equatable {
    case none, cloud, offline, accessNeedsVerification, unavailable

    init(
        availability: VideoRecord.Availability,
        isCloudPlaceholder: Bool,
        unavailableReason: VideoRecord.UnavailableReason? = nil
    ) {
        if isCloudPlaceholder, availability != .offline, unavailableReason != .accessLost {
            self = .cloud
            return
        }
        switch availability {
        case .available: self = .none
        case .offline: self = .offline
        case .unavailable: self = unavailableReason == .accessLost ? .accessNeedsVerification : .unavailable
        }
    }

    var symbol: String? {
        switch self {
        case .none: nil
        case .cloud: "icloud.and.arrow.down"
        case .offline: "externaldrive.badge.exclamationmark"
        case .accessNeedsVerification, .unavailable: "exclamationmark.circle"
        }
    }

    var accessibilityLabel: String? {
        switch self {
        case .none: nil
        case .cloud: String(localized: "video.cloudPlaceholderBadge", defaultValue: "Original not downloaded")
        case .offline: String(localized: .videoOfflineBadge)
        case .accessNeedsVerification: String(localized: "video.accessNeedsVerification", defaultValue: "File access needs verification")
        case .unavailable: String(localized: "video.unavailableBadge", defaultValue: "Unavailable")
        }
    }
}

struct RemovedVideoRecord: Equatable, Sendable {
    let id: String
    let libraryID: String
    let relativePath: String
    let volumeIdentifier: Data?
    let fileResourceIdentifier: Data?
    let contentFingerprint: Data?
    let filename: String
    let fileExtension: String
    let fileSize: Int64
    let creationDate: Date?
    let modificationDate: Date?
    let duration: Double?
    let width: Int?
    let height: Int?
    let thumbnailID: String?
    let metadataStatus: String
    let thumbnailStatus: String
    let availabilityStatus: String
    let firstIndexedAt: Date
    let updatedAt: Date
    let lastSeenScanID: String?
    let finderTagsImportedAt: Date?
    let mediaSourceInfo: MediaSourceInfo?
    let invalidatedAt: Date?

    init(
        id: String,
        libraryID: String,
        relativePath: String,
        volumeIdentifier: Data?,
        fileResourceIdentifier: Data?,
        contentFingerprint: Data? = nil,
        filename: String,
        fileExtension: String,
        fileSize: Int64,
        creationDate: Date?,
        modificationDate: Date?,
        duration: Double?,
        width: Int?,
        height: Int?,
        thumbnailID: String?,
        metadataStatus: String,
        thumbnailStatus: String,
        availabilityStatus: String,
        firstIndexedAt: Date,
        updatedAt: Date,
        lastSeenScanID: String?,
        finderTagsImportedAt: Date?,
        mediaSourceInfo: MediaSourceInfo? = nil,
        invalidatedAt: Date? = nil
    ) {
        self.id = id
        self.libraryID = libraryID
        self.relativePath = relativePath
        self.volumeIdentifier = volumeIdentifier
        self.fileResourceIdentifier = fileResourceIdentifier
        self.contentFingerprint = contentFingerprint
        self.filename = filename
        self.fileExtension = fileExtension
        self.fileSize = fileSize
        self.creationDate = creationDate
        self.modificationDate = modificationDate
        self.duration = duration
        self.width = width
        self.height = height
        self.thumbnailID = thumbnailID
        self.metadataStatus = metadataStatus
        self.thumbnailStatus = thumbnailStatus
        self.availabilityStatus = availabilityStatus
        self.firstIndexedAt = firstIndexedAt
        self.updatedAt = updatedAt
        self.lastSeenScanID = lastSeenScanID
        self.finderTagsImportedAt = finderTagsImportedAt
        self.mediaSourceInfo = mediaSourceInfo
        self.invalidatedAt = invalidatedAt
    }
}

struct RemovedVideoLocation: Equatable, Sendable {
    let videoID: String
    let sourceID: String
    let relativePath: String
    let lastVerifiedAt: Date
    let isAvailable: Bool
    let fallbackPathKey: Data?
    let lastKnownPath: String?
    var requiresRecoveryVerification: Bool = false
    var volumeIdentifier: Data?
    var fileResourceIdentifier: Data?
    var fileSize: Int64?
    var modificationDate: Date?
    var isPrimary = false
}

struct RemovedVideoTagRelation: Equatable, Sendable {
    let videoID: String
    let tagID: String
    let createdAt: Date
}

/// A video's place in a manual collection.
struct CollectionMembership: Equatable, Sendable {
    let collectionID: String
    let videoID: String
    let position: Double
    let addedAt: Date
}

struct VideoRemovalSnapshot: Equatable, Sendable {
    let videos: [RemovedVideoRecord]
    let locations: [RemovedVideoLocation]
    let tagRelations: [RemovedVideoTagRelation]
    let collectionMemberships: [CollectionMembership]
}

/// One file of a video, as Details lists it.
struct VideoCopy: Equatable, Sendable {
    enum Status: Equatable, Sendable {
        case available
        /// On a drive that isn't connected; nothing is wrong.
        case notConnected
        /// Tagivy can no longer open the folder it is in.
        case noAccess
        /// Not where it was, on a drive that is connected.
        case missing
    }

    let videoID: String
    let sourceID: String
    let relativePath: String
    let path: String?
    let isPrimary: Bool
    let status: Status
}

/// What merging one group of duplicates changed, so the merge can be undone.
struct VideoMergeSnapshot: Equatable, Sendable {
    /// The record the group became, with its copies and tags as they were before the merge.
    let survivor: VideoRemovalSnapshot
    /// The group's other records, with the copies and tags they had.
    let merged: VideoRemovalSnapshot

    var survivorID: String? { survivor.videos.first?.id }
}

/// The library's duplicates: records whose files have the same content.
struct DuplicateVideoSummary: Equatable, Sendable {
    /// Each group's record IDs, the one a merge keeps first.
    let groups: [[String]]
    /// Videos whose content Tagivy hasn't read yet, such as ones only on a disconnected drive, so
    /// they can't be compared.
    let uncheckedCount: Int

    var videoCount: Int { groups.reduce(0) { $0 + $1.count } }

    static let empty = DuplicateVideoSummary(groups: [], uncheckedCount: 0)
}

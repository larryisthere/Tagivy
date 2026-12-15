import CryptoKit
import Foundation

func fallbackPathKey(for fileURL: URL) -> Data {
    let normalizedURL = fileURL.standardizedFileURL.absoluteString
    return Data(SHA256.hash(data: Data(normalizedURL.utf8)))
}

func contentFingerprint(for fileURL: URL) throws -> Data {
    let handle = try FileHandle(forReadingFrom: fileURL)
    defer { try? handle.close() }
    var hasher = SHA256()
    while true {
        try Task.checkCancellation()
        guard let chunk = try handle.read(upToCount: 4 * 1_024 * 1_024),
              chunk.isEmpty == false else { break }
        hasher.update(data: chunk)
    }
    return Data(hasher.finalize())
}

struct DiscoveredVideo: Equatable, Sendable {
    let relativePath: String
    let filename: String
    let fileExtension: String
    let fileSize: Int64
    let creationDate: Date?
    let modificationDate: Date?
    let volumeIdentifier: Data?
    let fileResourceIdentifier: Data?
    let contentFingerprint: Data?
    let finderTags: [String]
    let fallbackPathKey: Data?
    let lastKnownPath: String?

    init(
        relativePath: String,
        filename: String,
        fileExtension: String,
        fileSize: Int64,
        creationDate: Date?,
        modificationDate: Date?,
        volumeIdentifier: Data?,
        fileResourceIdentifier: Data?,
        contentFingerprint: Data? = nil,
        finderTags: [String],
        fallbackPathKey: Data? = nil,
        lastKnownPath: String? = nil
    ) {
        self.relativePath = relativePath
        self.filename = filename
        self.fileExtension = fileExtension
        self.fileSize = fileSize
        self.creationDate = creationDate
        self.modificationDate = modificationDate
        self.volumeIdentifier = volumeIdentifier
        self.fileResourceIdentifier = fileResourceIdentifier
        self.contentFingerprint = contentFingerprint
        self.finderTags = finderTags
        self.fallbackPathKey = fallbackPathKey
        self.lastKnownPath = lastKnownPath
    }

    func relativeToRecoveryDirectory(path: String) -> DiscoveredVideo {
        DiscoveredVideo(relativePath: path, filename: self.filename, fileExtension: fileExtension,
            fileSize: fileSize, creationDate: creationDate, modificationDate: modificationDate,
            volumeIdentifier: volumeIdentifier, fileResourceIdentifier: fileResourceIdentifier,
            contentFingerprint: contentFingerprint, finderTags: [], fallbackPathKey: fallbackPathKey,
            lastKnownPath: lastKnownPath)
    }

    func withContentFingerprint(_ fingerprint: Data) -> DiscoveredVideo {
        DiscoveredVideo(
            relativePath: relativePath,
            filename: filename,
            fileExtension: fileExtension,
            fileSize: fileSize,
            creationDate: creationDate,
            modificationDate: modificationDate,
            volumeIdentifier: volumeIdentifier,
            fileResourceIdentifier: fileResourceIdentifier,
            contentFingerprint: fingerprint,
            finderTags: finderTags,
            fallbackPathKey: fallbackPathKey,
            lastKnownPath: lastKnownPath
        )
    }
}

struct ScannedVideoCandidate: Identifiable, Equatable, Sendable {
    let id: String
    let sourceID: String
    let sourceName: String
    let video: DiscoveredVideo
    let fileURL: URL

    init(
        sourceID: String,
        sourceName: String,
        video: DiscoveredVideo,
        fileURL: URL
    ) {
        self.sourceID = sourceID
        self.sourceName = sourceName
        self.video = video
        self.fileURL = fileURL
        id = Self.identifier(sourceID: sourceID, video: video, fileURL: fileURL)
    }

    private static func identifier(
        sourceID: String,
        video: DiscoveredVideo,
        fileURL: URL
    ) -> String {
        var identity = Data()
        if let volumeIdentifier = video.volumeIdentifier,
           let fileResourceIdentifier = video.fileResourceIdentifier {
            identity.append(Data("resource:".utf8))
            identity.append(volumeIdentifier)
            identity.append(fileResourceIdentifier)
        } else if let fallbackPathKey = video.fallbackPathKey {
            identity.append(Data("path:".utf8))
            identity.append(fallbackPathKey)
        } else {
            identity.append(Data("source:\(sourceID):".utf8))
            identity.append(Data(fileURL.standardizedFileURL.absoluteString.utf8))
        }
        return Data(SHA256.hash(data: identity)).base64EncodedString()
    }
}

/// A video to find again in a folder: where its file last was and how big it was.
struct FolderRelinkTarget: Equatable, Sendable {
    let videoID: String
    let lastKnownPath: String
    let fileSize: Int64
}

/// Which file in a chosen folder is each video's, found by name and the folders around it, without
/// reading any file's content.
struct FolderRelinkPlan: Equatable, Sendable {
    /// Video ID → the file found for it, its path relative to the chosen folder.
    let matches: [String: DiscoveredVideo]
    /// Videos whose name and folders match a file of another size.
    let differentSizeVideoIDs: [String]
    /// Videos with no file of their name, or with several equally likely ones.
    let notFoundVideoIDs: [String]

    init(targets: [FolderRelinkTarget], candidates: [DiscoveredVideo]) {
        var candidatesByName: [String: [Int]] = [:]
        for (index, candidate) in candidates.enumerated() {
            candidatesByName[candidate.filename.lowercased(), default: []].append(index)
        }
        var proposals: [(videoID: String, candidate: Int, score: Int)] = []
        var differentSize: [String] = []
        var notFound: [String] = []
        for target in targets {
            let oldComponents = Self.components(target.lastKnownPath)
            guard let name = oldComponents.last,
                  let sameName = candidatesByName[name], sameName.isEmpty == false else {
                notFound.append(target.videoID)
                continue
            }
            let sameSize = sameName.filter { candidates[$0].fileSize == target.fileSize }
            guard sameSize.isEmpty == false else {
                differentSize.append(target.videoID)
                continue
            }
            let scored = sameSize.map { index in
                (index, Self.sharedTrailingCount(oldComponents, Self.components(candidates[index].relativePath)))
            }
            let best = scored.map(\.1).max() ?? 0
            let top = scored.filter { $0.1 == best }
            guard top.count == 1 else {
                notFound.append(target.videoID)
                continue
            }
            proposals.append((target.videoID, top[0].0, best))
        }
        // A file belongs to one video: the one whose folders match it best, and none on a tie.
        var claims: [Int: [(videoID: String, score: Int)]] = [:]
        for proposal in proposals {
            claims[proposal.candidate, default: []].append((proposal.videoID, proposal.score))
        }
        var matches: [String: DiscoveredVideo] = [:]
        for (candidate, claimants) in claims {
            let best = claimants.map(\.score).max() ?? 0
            let winners = claimants.filter { $0.score == best }
            for claimant in claimants {
                if winners.count == 1, claimant.videoID == winners[0].videoID {
                    matches[claimant.videoID] = candidates[candidate]
                } else {
                    notFound.append(claimant.videoID)
                }
            }
        }
        self.matches = matches
        let order = Dictionary(uniqueKeysWithValues: targets.enumerated().map { ($0.element.videoID, $0.offset) })
        differentSizeVideoIDs = differentSize
        notFoundVideoIDs = notFound.sorted { (order[$0] ?? 0) < (order[$1] ?? 0) }
    }

    private static func components(_ path: String) -> [String] {
        path.split(separator: "/").map { $0.lowercased() }
    }

    private static func sharedTrailingCount(_ left: [String], _ right: [String]) -> Int {
        var count = 0
        while count < left.count, count < right.count,
              left[left.count - 1 - count] == right[right.count - 1 - count] {
            count += 1
        }
        return count
    }
}

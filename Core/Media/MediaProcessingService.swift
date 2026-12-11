@preconcurrency import AVFoundation
import CoreMedia
import Darwin
import Foundation
import ImageIO
@preconcurrency import QuickLookThumbnailing
import UniformTypeIdentifiers

struct MediaProcessingResult: Sendable {
    let duration: Double?
    let width: Int?
    let height: Int?
    let thumbnailID: String?
    let generatedThumbnailID: String?
    let metadataStatus: VideoRecord.ProcessingStatus
    let thumbnailStatus: VideoRecord.ProcessingStatus
    let mediaSourceInfo: MediaSourceInfo?
    let contentFingerprint: Data?

    init(
        duration: Double?,
        width: Int?,
        height: Int?,
        thumbnailID: String?,
        metadataStatus: VideoRecord.ProcessingStatus,
        thumbnailStatus: VideoRecord.ProcessingStatus,
        mediaSourceInfo: MediaSourceInfo? = nil,
        contentFingerprint: Data? = nil,
        generatedThumbnailID: String? = nil
    ) {
        self.duration = duration
        self.width = width
        self.height = height
        self.thumbnailID = thumbnailID
        self.generatedThumbnailID = generatedThumbnailID
        self.metadataStatus = metadataStatus
        self.thumbnailStatus = thumbnailStatus
        self.mediaSourceInfo = mediaSourceInfo
        self.contentFingerprint = contentFingerprint
    }
}

struct VideoMediaInspection: Sendable {
    let duration: Double?
    let width: Int?
    let height: Int?
}

/// Cached thumbnails are at most 640 pixels wide. A thumbnail shown wider than that, such as with
/// few columns on a Retina display, gets a sharper frame in one of a few sizes, so resizing the
/// grid does not decode a new frame at every step.
enum SharpThumbnailSize {
    static let cachedPixelWidth = 640
    static let tiers = [960, 1280, 1920, 2560]

    /// The frame size for a thumbnail shown `displayedPixelWidth` pixels wide, or nil when the
    /// cached thumbnail is already sharp enough.
    static func tier(forDisplayedPixelWidth displayedPixelWidth: Double) -> Int? {
        tier(forLongEdge: displayedPixelWidth, shownLongEdge: Double(cachedPixelWidth))
    }

    /// The frame size, by its long edge, for a thumbnail that needs `longEdge` pixels there, or nil
    /// when the image shown, `shownLongEdge` pixels long, is already sharp enough.
    static func tier(forLongEdge longEdge: Double, shownLongEdge: Double) -> Int? {
        guard longEdge > shownLongEdge else { return nil }
        // A portrait thumbnail is cached at less than the cached width on its long edge.
        return ([cachedPixelWidth] + tiers).first { Double($0) >= longEdge } ?? tiers.last
    }
}

/// Skimming: moving the pointer across a thumbnail shows the video at that point, from a few small
/// frames made the first time the pointer rests on it. The frames are saved together as one image
/// next to the video's thumbnail, so the thumbnail cache's size limit, Clear and cleanup cover them.
enum SkimmingFrames {
    static let count = 10
    /// Frame sizes by long edge, so zooming the grid does not make new frames at every step.
    static let pixelSizes = [320, 480, 640, 960]
    private static let fileSuffix = ".skim"

    /// The frame shown with the pointer `x` points from the left of a picture `width` points wide.
    static func index(forX x: CGFloat, width: CGFloat) -> Int {
        guard width > 0, x.isFinite else { return 0 }
        return min(count - 1, max(0, Int((x / width * CGFloat(count)).rounded(.down))))
    }

    /// The ready frame nearest to `index`, preferring the earlier one at equal distance, or nil when
    /// none is ready. Frames that are slow to make, such as from MXF through a media extension, would
    /// otherwise leave gaps where the thumbnail flashes back while the pointer moves.
    static func nearestReady(to index: Int, ready: [Bool]) -> Int? {
        ready.indices.filter { ready[$0] }.min { abs($0 - index) < abs($1 - index) }
    }

    /// Where the frames are taken: the middle of each of `count` equal parts of the video, or nil
    /// for a video without a usable duration.
    static func times(duration: Double?) -> [CMTime]? {
        guard let duration, duration.isFinite, duration > 0 else { return nil }
        return (0..<count).map {
            CMTime(seconds: duration * (Double($0) + 0.5) / Double(count), preferredTimescale: 600)
        }
    }

    /// The frame size, by long edge, for a picture that needs `longEdge` pixels there.
    static func pixelSize(forLongEdge longEdge: Double) -> Int {
        pixelSizes.first { Double($0) >= longEdge } ?? pixelSizes[pixelSizes.count - 1]
    }

    /// Whether frames `framesLongEdge` pixels long serve a picture that needs `pixelSize`: they do
    /// when they are that long, or as long as the video itself, which is never enlarged.
    static func isSharpEnough(framesLongEdge: Int, pixelSize: Int, videoLongEdge: Int?) -> Bool {
        framesLongEdge >= pixelSize || videoLongEdge.map { framesLongEdge >= $0 - 1 } == true
    }

    static func fileName(thumbnailID: String) -> String {
        thumbnailID + fileSuffix
    }

    /// The thumbnail a file of the cache belongs to: its own identifier, or that of the thumbnail
    /// whose skimming frames it holds.
    static func thumbnailID(ofCacheFile url: URL) -> String {
        let name = url.deletingPathExtension().lastPathComponent
        return name.hasSuffix(fileSuffix) ? String(name.dropLast(fileSuffix.count)) : name
    }

    /// The frames side by side in one image, each the size of the first.
    static func strip(from frames: [CGImage]) -> CGImage? {
        guard let first = frames.first, first.width > 0, first.height > 0,
              let context = CGContext(
                data: nil,
                width: first.width * frames.count,
                height: first.height,
                bitsPerComponent: 8,
                bytesPerRow: 0,
                space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
              ) else { return nil }
        context.interpolationQuality = .high
        for (index, frame) in frames.enumerated() {
            context.draw(frame, in: CGRect(x: first.width * index, y: 0, width: first.width, height: first.height))
        }
        return context.makeImage()
    }

    /// The frames of an image made by `strip(from:)`.
    static func frames(fromStrip strip: CGImage) -> [CGImage]? {
        let width = strip.width / count
        guard width > 0, strip.height > 0 else { return nil }
        let frames = (0..<count).compactMap {
            strip.cropping(to: CGRect(x: width * $0, y: 0, width: width, height: strip.height))
        }
        return frames.count == count ? frames : nil
    }
}

/// A skimming frame as it becomes ready.
struct SkimmingFrame: @unchecked Sendable {
    let index: Int
    let image: CGImage
}

actor MediaProcessingService {
    static let defaultMaximumCacheBytes: Int64 = 2 * 1_024 * 1_024 * 1_024

    /// The folder that holds the cached thumbnails.
    nonisolated let thumbnailDirectory: URL
    private let maximumCacheBytes: Int64
    private var lastPrunedAt = Date()

    init(
        fileManager: FileManager = .default,
        cacheDirectory: URL? = nil,
        maximumCacheBytes: Int64 = MediaProcessingService.defaultMaximumCacheBytes
    ) throws {
        let cacheDirectory = try cacheDirectory ?? fileManager.url(
            for: .cachesDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: true
        )
        thumbnailDirectory = cacheDirectory
            .appendingPathComponent(AppConfiguration.bundleIdentifier, isDirectory: true)
            .appendingPathComponent("Thumbnails", isDirectory: true)
        self.maximumCacheBytes = maximumCacheBytes
        try fileManager.createDirectory(at: thumbnailDirectory, withIntermediateDirectories: true)
    }

    func hasLocalMedia(at url: URL) -> Bool {
        !VideoCloudReadiness.isPlaceholder(at: url)
    }

    func needsProcessing(_ video: VideoRecord) -> Bool {
        Self.needsProcessing(video) { FileManager.default.fileExists(atPath: thumbnailURL(for: $0).path) }
    }

    /// The videos of a whole library that need processing, reading the thumbnail cache once
    /// rather than checking a file for each video.
    func videosNeedingProcessing(_ videos: [VideoRecord]) -> [VideoRecord] {
        guard let listing = try? FileManager.default.contentsOfDirectory(atPath: thumbnailDirectory.path) else {
            return videos.filter { needsProcessing($0) }
        }
        let cachedFiles = Set(listing)
        return videos.filter { video in
            Self.needsProcessing(video) { cachedFiles.contains(thumbnailURL(for: $0).lastPathComponent) }
        }
    }

    private static func needsProcessing(_ video: VideoRecord, thumbnailExists: (String) -> Bool) -> Bool {
        if video.contentFingerprint == nil || video.metadataStatus == .pending || video.thumbnailStatus == .pending { return true }
        guard video.thumbnailStatus == .completed, let id = video.thumbnailID else { return false }
        return !thumbnailExists(id)
    }

    func process(video: VideoRecord, fileURL: URL) async -> MediaProcessingResult {
        let asset = AVURLAsset(url: fileURL)
        // A missing JPEG does not invalidate previously established content identity.
        let fingerprint = video.contentFingerprint ?? (try? contentFingerprint(for: fileURL))
        var duration = video.duration
        var width = video.width
        var height = video.height
        var mediaSourceInfo = video.mediaSourceInfo
        var metadataStatus = video.metadataStatus

        if video.metadataStatus != .completed {
            mediaSourceInfo = await loadMediaSourceInfo(asset: asset, fileURL: fileURL)
            do {
                let assetDuration = try await asset.load(.duration)
                if assetDuration.isNumeric {
                    duration = max(0, assetDuration.seconds)
                }
                if let track = try await asset.loadTracks(withMediaType: .video).first {
                    let naturalSize = try await track.load(.naturalSize)
                    let transform = try await track.load(.preferredTransform)
                    let transformedSize = naturalSize.applying(transform)
                    width = Int(abs(transformedSize.width).rounded())
                    height = Int(abs(transformedSize.height).rounded())
                }
                metadataStatus = .completed
            } catch {
                metadataStatus = .failed
            }
        }

        var generatedThumbnailID: String?
        do {
            try Task.checkCancellation()
            var thumbnailID = video.thumbnailID
            let thumbnailExists = thumbnailID.map { FileManager.default.fileExists(atPath: thumbnailURL(for: $0).path) } ?? false
            if video.thumbnailStatus != .completed || !thumbnailExists {
                let image: CGImage
                do {
                    let generator = AVAssetImageGenerator(asset: asset)
                    generator.appliesPreferredTrackTransform = true
                    generator.maximumSize = CGSize(width: SharpThumbnailSize.cachedPixelWidth, height: 360)
                    (image, _) = try await generator.image(at: Self.thumbnailTime(duration: duration))
                } catch is CancellationError {
                    throw CancellationError()
                } catch {
                    logThumbnailFailure(stage: "avfoundation", error: error)
                    do {
                        image = try await generateQuickLookThumbnail(fileURL: fileURL)
                    } catch is CancellationError {
                        throw CancellationError()
                    } catch {
                        logThumbnailFailure(stage: "quicklook", error: error)
                        throw error
                    }
                }
                try Task.checkCancellation()
                let newID = UUID().uuidString
                generatedThumbnailID = newID
                try writeJPEG(image, to: thumbnailURL(for: newID))
                thumbnailID = newID
                if Date().timeIntervalSince(lastPrunedAt) >= 60 {
                    try Self.prune(directory: thumbnailDirectory, maximumBytes: maximumCacheBytes, fileManager: .default)
                    lastPrunedAt = Date()
                }
            }
            return MediaProcessingResult(
                duration: duration,
                width: width,
                height: height,
                thumbnailID: thumbnailID,
                metadataStatus: metadataStatus,
                thumbnailStatus: .completed,
                mediaSourceInfo: mediaSourceInfo,
                contentFingerprint: fingerprint,
                generatedThumbnailID: generatedThumbnailID
            )
        } catch {
            if let generatedThumbnailID { try? FileManager.default.removeItem(at: thumbnailURL(for: generatedThumbnailID)) }
            return MediaProcessingResult(
                duration: duration,
                width: width,
                height: height,
                thumbnailID: nil,
                metadataStatus: metadataStatus,
                thumbnailStatus: .failed,
                mediaSourceInfo: mediaSourceInfo,
                contentFingerprint: fingerprint
            )
        }
    }

    /// The thumbnail frame: one second in, or the start of a shorter video.
    private static func thumbnailTime(duration: Double?) -> CMTime {
        CMTime(seconds: min(max(duration ?? 0, 0), 1), preferredTimescale: 600)
    }

    /// The thumbnail frame at a larger size than the cached one, for thumbnails shown wider than it.
    /// It is kept in memory only, by the caller, so the thumbnail cache on disk does not grow.
    func sharpFrame(fileURL: URL, duration: Double?, maximumPixelSize: Int) async throws -> CGImage {
        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: fileURL))
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: maximumPixelSize, height: maximumPixelSize)
        return try await generator.image(at: Self.thumbnailTime(duration: duration)).image
    }

    nonisolated func skimmingFramesURL(for thumbnailID: String) -> URL {
        thumbnailDirectory.appendingPathComponent(SkimmingFrames.fileName(thumbnailID: thumbnailID))
            .appendingPathExtension("jpg")
    }

    /// The video's skimming frames, each delivered as it is ready: read from the thumbnail cache, or
    /// made from the video and then saved there. Ending the stream early stops making them.
    nonisolated func skimmingFrames(
        fileURL: URL,
        thumbnailID: String,
        duration: Double?,
        pixelSize: Int,
        videoLongEdge: Int?
    ) -> AsyncStream<SkimmingFrame> {
        AsyncStream { continuation in
            let task = Task {
                defer { continuation.finish() }
                if let cached = await self.cachedSkimmingFrames(
                    thumbnailID: thumbnailID, pixelSize: pixelSize, videoLongEdge: videoLongEdge
                ) {
                    for (index, image) in cached.enumerated() {
                        continuation.yield(SkimmingFrame(index: index, image: image))
                    }
                    return
                }
                guard let times = SkimmingFrames.times(duration: duration) else { return }
                let generator = AVAssetImageGenerator(asset: AVURLAsset(url: fileURL))
                generator.appliesPreferredTrackTransform = true
                generator.maximumSize = CGSize(width: pixelSize, height: pixelSize)
                // Any frame within its tenth of the video will do, so the nearest keyframe is used.
                let tolerance = CMTime(seconds: (duration ?? 0) / Double(SkimmingFrames.count) / 2, preferredTimescale: 600)
                generator.requestedTimeToleranceBefore = tolerance
                generator.requestedTimeToleranceAfter = tolerance
                var frames = [CGImage?](repeating: nil, count: times.count)
                await withTaskCancellationHandler {
                    for await result in generator.images(for: times) {
                        guard !Task.isCancelled else { break }
                        guard let index = times.firstIndex(of: result.requestedTime),
                              let image = try? result.image else { continue }
                        frames[index] = image
                        continuation.yield(SkimmingFrame(index: index, image: image))
                    }
                } onCancel: {
                    generator.cancelAllCGImageGeneration()
                }
                let made = frames.compactMap { $0 }
                guard !Task.isCancelled, made.count == times.count else { return }
                await self.saveSkimmingFrames(made, thumbnailID: thumbnailID)
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    private func cachedSkimmingFrames(thumbnailID: String, pixelSize: Int, videoLongEdge: Int?) -> [CGImage]? {
        let url = skimmingFramesURL(for: thumbnailID)
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let strip = CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary),
              let frames = SkimmingFrames.frames(fromStrip: strip),
              let first = frames.first,
              SkimmingFrames.isSharpEnough(
                framesLongEdge: max(first.width, first.height), pixelSize: pixelSize, videoLongEdge: videoLongEdge
              ) else { return nil }
        // Pruning removes the files used longest ago first.
        try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: url.path)
        return frames
    }

    private func saveSkimmingFrames(_ frames: [CGImage], thumbnailID: String) {
        // A thumbnail removed or replaced while the frames were made needs none.
        guard FileManager.default.fileExists(atPath: thumbnailURL(for: thumbnailID).path),
              let strip = SkimmingFrames.strip(from: frames) else { return }
        try? writeJPEG(strip, to: skimmingFramesURL(for: thumbnailID))
        if Date().timeIntervalSince(lastPrunedAt) >= 60 {
            try? Self.prune(directory: thumbnailDirectory, maximumBytes: maximumCacheBytes, fileManager: .default)
            lastPrunedAt = Date()
        }
    }

    func inspectVideo(fileURL: URL) async throws -> VideoMediaInspection {
        let asset = AVURLAsset(url: fileURL)
        guard let track = try await asset.loadTracks(withMediaType: .video).first else {
            throw CocoaError(.fileReadCorruptFile)
        }
        let durationValue = try await asset.load(.duration)
        let duration = durationValue.isNumeric ? max(0, durationValue.seconds) : nil
        let naturalSize = try await track.load(.naturalSize)
        let transform = try await track.load(.preferredTransform)
        let transformedSize = naturalSize.applying(transform)
        let width = Int(abs(transformedSize.width).rounded())
        let height = Int(abs(transformedSize.height).rounded())
        guard width > 0, height > 0 else {
            throw CocoaError(.fileReadCorruptFile)
        }
        return VideoMediaInspection(
            duration: duration,
            width: width,
            height: height
        )
    }

    private func loadMediaSourceInfo(asset: AVAsset, fileURL: URL) async -> MediaSourceInfo {
        let container = containerInfo(fileURL: fileURL)
        let videoTrack = try? await asset.loadTracks(withMediaType: .video).first
        let audioTrack = try? await asset.loadTracks(withMediaType: .audio).first

        var videoDescription: CMFormatDescription?
        var videoTag: String?
        var videoCodec: String?
        var videoProfile: String?
        var bitDepth: Int?
        var colorTransfer: String?
        var colorPrimaries: String?
        var frameRate: Double?
        var videoBitRate: Double?
        var rotationDegrees: Double?

        if let videoTrack {
            videoDescription = try? await videoTrack.load(.formatDescriptions).first
            if let videoDescription {
                videoTag = sampleEntryTag(videoDescription)
                    ?? fourCharacterCode(CMFormatDescriptionGetMediaSubType(videoDescription))
                videoCodec = Self.videoCodecName(tag: videoTag)
                let configuration = videoConfiguration(description: videoDescription, tag: videoTag)
                videoProfile = configuration.profile
                bitDepth = configuration.bitDepth
                colorTransfer = formatDescriptionString(
                    videoDescription,
                    key: kCMFormatDescriptionExtension_TransferFunction
                )
                colorPrimaries = formatDescriptionString(
                    videoDescription,
                    key: kCMFormatDescriptionExtension_ColorPrimaries
                )
            }
            if let value = try? await videoTrack.load(.nominalFrameRate), value > 0 {
                frameRate = Double(value)
            }
            if let value = try? await videoTrack.load(.estimatedDataRate), value > 0 {
                videoBitRate = Double(value)
            }
            if let transform = try? await videoTrack.load(.preferredTransform) {
                rotationDegrees = normalizedRotationDegrees(transform)
            }
        }

        var audioTag: String?
        var audioCodec: String?
        var audioProfile: String?
        var audioChannels: Int?
        var audioSampleRate: Double?
        var audioBitRate: Double?

        if let audioTrack {
            if let audioDescription = try? await audioTrack.load(.formatDescriptions).first {
                audioTag = sampleEntryTag(audioDescription)
                    ?? fourCharacterCode(CMFormatDescriptionGetMediaSubType(audioDescription))
                if let basicDescription = CMAudioFormatDescriptionGetStreamBasicDescription(audioDescription)?.pointee {
                    audioCodec = audioCodecName(formatID: basicDescription.mFormatID, tag: audioTag)
                    audioProfile = audioProfileName(formatID: basicDescription.mFormatID)
                    if basicDescription.mChannelsPerFrame > 0 {
                        audioChannels = Int(basicDescription.mChannelsPerFrame)
                    }
                    if basicDescription.mSampleRate > 0 {
                        audioSampleRate = basicDescription.mSampleRate
                    }
                } else {
                    audioCodec = audioCodecName(formatID: 0, tag: audioTag)
                }
            }
            if let value = try? await audioTrack.load(.estimatedDataRate), value > 0 {
                audioBitRate = Double(value)
            }
        }

        return MediaSourceInfo(
            containerFormat: container.format,
            containerBrand: container.brand,
            videoCodec: videoCodec,
            videoCodecTag: videoTag,
            videoProfile: videoProfile,
            frameRate: frameRate,
            videoBitRate: videoBitRate,
            bitDepth: bitDepth,
            colorTransfer: colorTransfer,
            colorPrimaries: colorPrimaries,
            rotationDegrees: rotationDegrees,
            audioCodec: audioCodec,
            audioCodecTag: audioTag,
            audioProfile: audioProfile,
            audioChannels: audioChannels,
            audioSampleRate: audioSampleRate,
            audioBitRate: audioBitRate
        )
    }

    private func generateQuickLookThumbnail(fileURL: URL) async throws -> CGImage {
        let request = QLThumbnailGenerator.Request(
            fileAt: fileURL,
            size: CGSize(width: 640, height: 360),
            scale: 1,
            representationTypes: .thumbnail
        )
        let representation = try await QLThumbnailGenerator.shared.generateBestRepresentation(for: request)
        return representation.cgImage
    }

    private func logThumbnailFailure(stage: String, error: Error) {
        let error = error as NSError
        AppLogger.library.error(
            "Thumbnail generation failed at \(stage, privacy: .public), domain: \(error.domain, privacy: .public), code: \(error.code, privacy: .public)"
        )
    }

    private func containerInfo(fileURL: URL) -> (format: String?, brand: String?) {
        guard let handle = try? FileHandle(forReadingFrom: fileURL) else { return (nil, nil) }
        defer { try? handle.close() }
        guard let data = try? handle.read(upToCount: 4_096), data.isEmpty == false else {
            return (nil, nil)
        }

        if let brand = isoBaseMediaBrand(in: data) {
            return (brand == "qt  " ? "QuickTime" : "MPEG-4", brand)
        }
        if data.count >= 12,
           String(data: data[0..<4], encoding: .ascii) == "RIFF",
           String(data: data[8..<12], encoding: .ascii) == "AVI " {
            return ("AVI", nil)
        }
        if data.starts(with: [0x1a, 0x45, 0xdf, 0xa3]) {
            let header = String(decoding: data, as: UTF8.self).lowercased()
            if header.contains("webm") { return ("WebM", nil) }
            if header.contains("matroska") { return ("Matroska", nil) }
            return ("Matroska / WebM", nil)
        }
        // An MXF file starts with a header partition pack, after an optional run-in.
        if data.range(of: Data([0x06, 0x0e, 0x2b, 0x34, 0x02, 0x05, 0x01, 0x01, 0x0d, 0x01, 0x02, 0x01, 0x01, 0x02])) != nil {
            return ("MXF", nil)
        }
        return (nil, nil)
    }

    private func isoBaseMediaBrand(in data: Data) -> String? {
        var offset = 0
        while offset + 8 <= data.count {
            let size32 = Int(readUInt32(data, at: offset))
            guard let type = asciiFourCharacterCode(data, offset: offset + 4) else { return nil }
            let headerSize: Int
            let boxSize: Int
            if size32 == 1 {
                guard offset + 16 <= data.count else { return nil }
                let extendedSize = readUInt64(data, at: offset + 8)
                guard extendedSize <= UInt64(Int.max) else { return nil }
                headerSize = 16
                boxSize = Int(extendedSize)
            } else {
                headerSize = 8
                boxSize = size32
            }
            guard boxSize >= headerSize else { return nil }
            if type == "ftyp" {
                guard offset + headerSize + 4 <= data.count else { return nil }
                return asciiFourCharacterCode(data, offset: offset + headerSize)
            }
            if boxSize == 0 || offset + boxSize > data.count { return nil }
            offset += boxSize
        }
        return nil
    }

    private func readUInt32(_ data: Data, at offset: Int) -> UInt32 {
        data[offset..<(offset + 4)].reduce(0) { ($0 << 8) | UInt32($1) }
    }

    private func readUInt64(_ data: Data, at offset: Int) -> UInt64 {
        data[offset..<(offset + 8)].reduce(0) { ($0 << 8) | UInt64($1) }
    }

    private func asciiFourCharacterCode(_ data: Data, offset: Int) -> String? {
        guard offset >= 0, offset + 4 <= data.count else { return nil }
        let bytes = data[offset..<(offset + 4)]
        guard bytes.allSatisfy({ $0 >= 0x20 && $0 <= 0x7e }) else { return nil }
        return String(bytes: bytes, encoding: .ascii)
    }

    private func fourCharacterCode(_ value: FourCharCode) -> String? {
        let bytes: [UInt8] = [
            UInt8((value >> 24) & 0xff),
            UInt8((value >> 16) & 0xff),
            UInt8((value >> 8) & 0xff),
            UInt8(value & 0xff),
        ]
        guard bytes.allSatisfy({ $0 >= 0x20 && $0 <= 0x7e }) else { return nil }
        return String(bytes: bytes, encoding: .ascii)
    }

    private func sampleEntryTag(_ description: CMFormatDescription) -> String? {
        guard let data = CMFormatDescriptionGetExtension(
            description,
            extensionKey: kCMFormatDescriptionExtension_VerbatimISOSampleEntry
        ) as? Data, data.count >= 8 else {
            return nil
        }
        return asciiFourCharacterCode(data, offset: 4)
    }

    /// The readable name of a video codec tag, or the tag itself when it has none. Details looks names
    /// up again, so videos read before a name was added show it too.
    nonisolated static func videoCodecName(tag: String?) -> String? {
        VideoCodec.name(tag: tag)
    }

    private func audioCodecName(formatID: AudioFormatID, tag: String?) -> String? {
        switch formatID {
        case kAudioFormatMPEG4AAC, kAudioFormatMPEG4AAC_HE, kAudioFormatMPEG4AAC_HE_V2,
             kAudioFormatMPEG4AAC_LD, kAudioFormatMPEG4AAC_ELD:
            "AAC"
        case kAudioFormatAC3: "Dolby Digital / AC-3"
        case kAudioFormatEnhancedAC3: "Dolby Digital Plus / E-AC-3"
        case kAudioFormatMPEGLayer3: "MP3"
        case kAudioFormatAppleLossless: "Apple Lossless"
        case kAudioFormatLinearPCM: "Linear PCM"
        default:
            switch tag {
            case "mp4a": "AAC"
            case "ac-3": "Dolby Digital / AC-3"
            case "ec-3": "Dolby Digital Plus / E-AC-3"
            case "Opus": "Opus"
            default: tag
            }
        }
    }

    private func audioProfileName(formatID: AudioFormatID) -> String? {
        switch formatID {
        case kAudioFormatMPEG4AAC_HE: "HE-AAC"
        case kAudioFormatMPEG4AAC_HE_V2: "HE-AAC v2"
        case kAudioFormatMPEG4AAC_LD: "AAC-LD"
        case kAudioFormatMPEG4AAC_ELD: "AAC-ELD"
        case kAudioFormatMPEG4AAC: "AAC-LC"
        default: nil
        }
    }

    private func videoConfiguration(
        description: CMFormatDescription,
        tag: String?
    ) -> (profile: String?, bitDepth: Int?) {
        guard let atoms = CMFormatDescriptionGetExtension(
            description,
            extensionKey: kCMFormatDescriptionExtension_SampleDescriptionExtensionAtoms
        ) as? [String: Any] else {
            return (nil, nil)
        }
        switch tag {
        case "avc1", "avc3":
            guard let data = atoms["avcC"] as? Data, data.count >= 4 else { return (nil, nil) }
            let profileName = switch data[1] {
            case 66: "Baseline"
            case 77: "Main"
            case 88: "Extended"
            case 100: "High"
            case 110: "High 10"
            case 122: "High 4:2:2"
            case 144: "High 4:4:4"
            default: "Profile \(data[1])"
            }
            return ("\(profileName) · Level \(levelDescription(Int(data[3]), divisor: 10))", data[1] == 110 ? 10 : 8)
        case "hvc1", "hev1":
            guard let data = atoms["hvcC"] as? Data, data.count >= 19 else { return (nil, nil) }
            let profileID = data[1] & 0x1f
            let profileName = switch profileID {
            case 1: "Main"
            case 2: "Main 10"
            case 3: "Main Still Picture"
            default: "Profile \(profileID)"
            }
            let bitDepth = 8 + Int(data[17] & 0x07)
            return ("\(profileName) · Level \(levelDescription(Int(data[12]), divisor: 30))", bitDepth)
        case "av01":
            guard let data = atoms["av1C"] as? Data, data.count >= 3 else { return (nil, nil) }
            let profileID = (data[1] >> 5) & 0x07
            let profileName = switch profileID {
            case 0: "Main"
            case 1: "High"
            case 2: "Professional"
            default: "Profile \(profileID)"
            }
            let bitDepth = (data[2] & 0x20) != 0 ? 12 : ((data[2] & 0x40) != 0 ? 10 : 8)
            return (profileName, bitDepth)
        default:
            return (nil, nil)
        }
    }

    private func levelDescription(_ value: Int, divisor: Int) -> String {
        let major = value / divisor
        let remainder = value % divisor
        guard remainder > 0 else { return "\(major).0" }
        let decimal = Int((Double(remainder) / Double(divisor) * 10).rounded())
        return "\(major).\(decimal)"
    }

    private func formatDescriptionString(_ description: CMFormatDescription, key: CFString) -> String? {
        CMFormatDescriptionGetExtension(description, extensionKey: key) as? String
    }

    private func normalizedRotationDegrees(_ transform: CGAffineTransform) -> Double {
        var degrees = atan2(transform.b, transform.a) * 180 / .pi
        degrees.formTruncatingRemainder(dividingBy: 360)
        if degrees < 0 { degrees += 360 }
        let rounded = degrees.rounded()
        return rounded == 360 ? 0 : rounded
    }

    nonisolated func thumbnailURL(for identifier: String) -> URL {
        thumbnailDirectory.appendingPathComponent(identifier).appendingPathExtension("jpg")
    }

    func pruneCache(fileManager: FileManager = .default) throws {
        try Self.prune(
            directory: thumbnailDirectory,
            maximumBytes: maximumCacheBytes,
            fileManager: fileManager
        )
    }

    func removeThumbnails(identifiers: [String], fileManager: FileManager = .default) throws {
        for identifier in Set(identifiers) {
            for url in [thumbnailURL(for: identifier), skimmingFramesURL(for: identifier)]
            where fileManager.fileExists(atPath: url.path) {
                try fileManager.removeItem(at: url)
            }
        }
    }

    /// The size of the cached thumbnails on disk.
    func cacheSize(fileManager: FileManager = .default) throws -> Int64 {
        try fileManager.contentsOfDirectory(
            at: thumbnailDirectory,
            includingPropertiesForKeys: [.totalFileAllocatedSizeKey],
            options: [.skipsHiddenFiles]
        ).reduce(Int64(0)) { total, url in
            total + Int64((try? url.resourceValues(forKeys: [.totalFileAllocatedSizeKey]))?.totalFileAllocatedSize ?? 0)
        }
    }

    /// Removes cached files of thumbnails not in `identifiers`. Files written from `writtenBefore`
    /// on are kept: they can belong to a video whose processing has not been saved yet.
    func removeUnreferencedThumbnails(
        retaining identifiers: Set<String>,
        writtenBefore cutoff: Date? = nil,
        fileManager: FileManager = .default
    ) throws {
        let urls = try fileManager.contentsOfDirectory(
            at: thumbnailDirectory,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        )
        for url in urls where url.pathExtension.lowercased() == "jpg" {
            guard identifiers.contains(SkimmingFrames.thumbnailID(ofCacheFile: url)) == false else { continue }
            if let cutoff {
                guard let written = try? url.resourceValues(forKeys: [.contentModificationDateKey])
                    .contentModificationDate, written < cutoff else { continue }
            }
            try fileManager.removeItem(at: url)
        }
    }

    private static func prune(directory: URL, maximumBytes: Int64, fileManager: FileManager) throws {
        let urls = try fileManager.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.fileSizeKey, .contentModificationDateKey],
            options: [.skipsHiddenFiles]
        )
        var entries = try urls.map { url -> (url: URL, size: Int64, date: Date) in
            let values = try url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
            return (url, Int64(values.fileSize ?? 0), values.contentModificationDate ?? .distantPast)
        }
        var totalBytes = entries.reduce(Int64(0)) { $0 + $1.size }
        guard totalBytes > maximumBytes else { return }
        entries.sort { $0.date < $1.date }
        for entry in entries where totalBytes > maximumBytes {
            try fileManager.removeItem(at: entry.url)
            totalBytes -= entry.size
        }
    }

    private func writeJPEG(_ image: CGImage, to url: URL) throws {
        guard let destination = CGImageDestinationCreateWithURL(
            url as CFURL,
            UTType.jpeg.identifier as CFString,
            1,
            nil
        ) else {
            throw CocoaError(.fileWriteUnknown)
        }
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: 0.82] as CFDictionary)
        guard CGImageDestinationFinalize(destination) else {
            throw CocoaError(.fileWriteUnknown)
        }
    }
}


// Reads URL metadata only; never opens or requests download of the media file.
enum VideoCloudReadiness {
    static func isPlaceholder(at url: URL) -> Bool {
        let values = try? url.resourceValues(forKeys: [.ubiquitousItemDownloadingStatusKey])
        var metadata = stat()
        let dataless = lstat(url.path, &metadata) == 0 && (metadata.st_flags & UInt32(SF_DATALESS)) != 0
        return isPlaceholder(status: values?.ubiquitousItemDownloadingStatus, dataless: dataless)
    }

    static func isPlaceholder(status: URLUbiquitousItemDownloadingStatus?, dataless: Bool) -> Bool {
        dataless || status == .notDownloaded
    }
}

/// Checks many files for cloud placeholders, asking for download status only in folders that sync.
/// The status lookup costs about a tenth of a millisecond per file. A sync service owns whole
/// folders, so once a video present on disk has no download status, its sibling videos have none.
final class CloudPlaceholderProbe {
    private var syncsByFolder: [String: Bool] = [:]

    func isPlaceholder(at url: URL) -> Bool {
        var metadata = stat()
        let exists = lstat(url.path, &metadata) == 0
        if exists, (metadata.st_flags & UInt32(SF_DATALESS)) != 0 { return true }
        let folder = url.deletingLastPathComponent().path
        if exists, syncsByFolder[folder] == false { return false }
        let status = (try? url.resourceValues(forKeys: [.ubiquitousItemDownloadingStatusKey]))?
            .ubiquitousItemDownloadingStatus
        if exists, syncsByFolder[folder] == nil { syncsByFolder[folder] = status != nil }
        return VideoCloudReadiness.isPlaceholder(status: status, dataless: false)
    }
}

/// Video codecs by the sample entry tags that files store them under. Several tags can name one
/// codec, such as avc1 and avc3 for H.264; a codec is known by its first tag.
enum VideoCodec {
    private static let families: [(name: String, tags: [String])] = [
        ("H.264 / AVC", ["avc1", "avc3"]),
        ("HEVC / H.265", ["hvc1", "hev1"]),
        ("AV1", ["av01"]),
        ("VP9", ["vp09"]),
        ("MPEG-4 Visual", ["mp4v"]),
        ("Motion JPEG", ["jpeg", "mjpg"]),
        ("Apple ProRes 4444", ["ap4h"]),
        ("Apple ProRes 422 HQ", ["apch"]),
        ("Apple ProRes 422", ["apcn"]),
        ("Apple ProRes 422 LT", ["apcs"]),
        ("Apple ProRes 422 Proxy", ["apco"]),
        ("MPEG-2 Video", [
            "mp2v", "mpg2", "xdv1", "xdv2", "xdv3", "xdv4", "xdv5", "xdv6", "xdv7", "xdv8", "xdv9", "xdva",
            "xdvb", "xdvc", "xdvd", "xdve", "xdvf", "xd51", "xd52", "xd53", "xd54", "xd55", "xd56", "xd57",
            "xd58", "xd59", "xd5a", "xd5b", "xd5c", "xd5d", "xd5e", "xd5f", "mx3p", "mx4p", "mx5p", "mx3n",
            "mx4n", "mx5n", "hdv1", "hdv2", "hdv3", "hdv5", "hdv6", "hdv7", "hdv8", "hdv9",
        ]),
        ("AVC-Intra", ["ai5p", "ai5q", "ai52", "ai53", "ai55", "ai56", "ai1p", "ai1q", "ai12", "ai13", "ai15", "ai16"]),
        ("Avid DNxHD / DNxHR", ["AVdn", "AVdh"]),
        ("DVCPRO HD", ["dvh5", "dvh6", "dvhp", "dvhq", "dvh2", "dvh3"]),
    ]

    private static let familyByTag: [String: (name: String, tags: [String])] = Dictionary(
        families.flatMap { family in family.tags.map { ($0, family) } },
        uniquingKeysWith: { first, _ in first }
    )

    static func name(tag: String?) -> String? {
        guard let tag else { return nil }
        return familyByTag[tag]?.name ?? tag
    }

    /// The tag a codec is known by: its family's first tag, or the tag itself for codecs without a name.
    static func canonicalTag(for tag: String) -> String {
        familyByTag[tag]?.tags.first ?? tag
    }

    /// Every tag that stores the same codec as `tag`.
    static func tags(matching tag: String) -> [String] {
        familyByTag[tag]?.tags ?? [tag]
    }

    /// The video's codec tag in SQLite; NULL when it is unknown.
    static let sql = "CASE WHEN json_valid(videos.media_source_info) "
        + "THEN json_extract(videos.media_source_info, '$.videoCodecTag') END"
}

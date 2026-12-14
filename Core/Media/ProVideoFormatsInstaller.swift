import AppKit
import Combine
import Foundation

/// Where Apple's Pro Video Formats installer comes from. Tagivy downloads it only when the user
/// clicks Install, and only from Apple.
enum ProVideoFormatsDownload {
    static let supportPageURL = URL(string: "https://support.apple.com/106396")!
    /// The installer the support page linked to when this version of Tagivy was made, used when the
    /// page can't be read. Apple replaces it with each new version.
    static let knownInstallerURL = URL(
        string: "https://updates.cdn-apple.com/2026/macos/093-49977-20260928-24e45874-36c5-4df8-a966-73371cd563b3/ProVideoFormats.dmg"
    )!

    /// Only HTTPS addresses at apple.com or cdn-apple.com.
    static func isAppleURL(_ url: URL) -> Bool {
        guard url.scheme?.lowercased() == "https", let host = url.host?.lowercased() else { return false }
        return ["apple.com", "cdn-apple.com"].contains { host == $0 || host.hasSuffix(".\($0)") }
    }

    /// The first Apple-hosted disk image the support page links to.
    static func installerURL(inSupportPage html: String) -> URL? {
        let pattern = #"https://[^"'\s<>]+\.dmg"#
        guard let expression = try? NSRegularExpression(pattern: pattern) else { return nil }
        let range = NSRange(html.startIndex..., in: html)
        for match in expression.matches(in: html, range: range) {
            guard let matchRange = Range(match.range, in: html),
                  let url = URL(string: String(html[matchRange])),
                  isAppleURL(url) else { continue }
            return url
        }
        return nil
    }
}

/// Downloads Pro Video Formats and opens its disk image, so the user installs it with Apple's
/// installer. Tagivy never installs anything itself.
@MainActor
final class ProVideoFormatsInstaller: ObservableObject {
    enum Phase: Equatable {
        case idle
        case downloading(fraction: Double?)
        case openedInstaller
        case failed
    }

    static let shared = ProVideoFormatsInstaller()

    @Published private(set) var phase = Phase.idle
    private var task: Task<Void, Never>?
    private var diskImage: URL?
    private let defaults: UserDefaults
    static let downloadedDiskImageDefaultsKey = "ProVideoFormatsDownloadedDiskImage"

    /// A download from an earlier run that wasn't installed yet is offered again with Open Installer.
    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        if let path = defaults.string(forKey: Self.downloadedDiskImageDefaultsKey) {
            if FileManager.default.fileExists(atPath: path) {
                diskImage = URL(fileURLWithPath: path)
                phase = .openedInstaller
            } else {
                defaults.removeObject(forKey: Self.downloadedDiskImageDefaultsKey)
            }
        }
    }
    private var generation = 0

    func install() {
        guard task == nil else { return }
        generation += 1
        let current = generation
        forgetDownload()
        phase = .downloading(fraction: nil)
        task = Task { [weak self] in
            let report: @MainActor @Sendable (Double?) -> Void = { fraction in
                guard let self, self.generation == current else { return }
                self.phase = .downloading(fraction: fraction)
            }
            let outcome: Phase
            do {
                let installerURL = await Self.resolveInstallerURL()
                let diskImage: URL
                do {
                    diskImage = try await Self.download(installerURL, progress: report)
                } catch let error where error is CancellationError == false
                    && installerURL != ProVideoFormatsDownload.knownInstallerURL {
                    // The page may link to something that isn't the installer; try the known one.
                    diskImage = try await Self.download(ProVideoFormatsDownload.knownInstallerURL, progress: report)
                }
                try Task.checkCancellation()
                self?.noteDownloaded(diskImage)
                NSWorkspace.shared.open(diskImage)
                outcome = .openedInstaller
            } catch {
                if error is CancellationError == false, (error as? URLError)?.code != .cancelled {
                    AppLogger.library.error(
                        "Pro Video Formats download failed with category: \(String(describing: type(of: error)), privacy: .public)"
                    )
                }
                outcome = Task.isCancelled ? .idle : .failed
            }
            // A cancelled download that finishes unwinding after a new one started leaves it alone.
            guard let self, self.generation == current else { return }
            self.phase = outcome
            self.task = nil
        }
    }

    func noteDownloaded(_ diskImage: URL) {
        self.diskImage = diskImage
        defaults.set(diskImage.path, forKey: Self.downloadedDiskImageDefaultsKey)
        phase = .openedInstaller
    }

    /// The system may clear the temporary folder; then Install is offered again.
    func checkDownloadStillExists() {
        guard phase == .openedInstaller else { return }
        if let diskImage, FileManager.default.fileExists(atPath: diskImage.path) { return }
        forgetDownload()
        phase = .idle
    }

    private func forgetDownload() {
        diskImage = nil
        defaults.removeObject(forKey: Self.downloadedDiskImageDefaultsKey)
    }

    /// Opens the downloaded disk image again, for example after Installer was quit or the disk image
    /// ejected. If the download is gone, Install is offered again.
    func openInstaller(open: (URL) -> Void = { NSWorkspace.shared.open($0) }) {
        guard let diskImage, FileManager.default.fileExists(atPath: diskImage.path) else {
            forgetDownload()
            phase = .idle
            return
        }
        open(diskImage)
    }

    func cancel() {
        generation += 1
        task?.cancel()
        task = nil
        phase = .idle
    }

    /// The installer the support page links to now, or the one known when Tagivy was made.
    private nonisolated static func resolveInstallerURL() async -> URL {
        guard let (data, response) = try? await URLSession.shared.data(from: ProVideoFormatsDownload.supportPageURL),
              let finalURL = response.url, ProVideoFormatsDownload.isAppleURL(finalURL),
              (response as? HTTPURLResponse)?.statusCode == 200,
              let html = String(data: data, encoding: .utf8),
              let url = ProVideoFormatsDownload.installerURL(inSupportPage: html) else {
            return ProVideoFormatsDownload.knownInstallerURL
        }
        return url
    }

    private nonisolated static let folderPrefix = "ProVideoFormats-"

    /// Downloads into a new folder in Tagivy's temporary folder, replacing earlier downloads, and
    /// returns the disk image. URLSession writes the file off the main thread.
    private nonisolated static func download(
        _ url: URL,
        progress: @escaping @MainActor @Sendable (Double?) -> Void
    ) async throws -> URL {
        guard ProVideoFormatsDownload.isAppleURL(url) else { throw URLError(.unsupportedURL) }
        removeEarlierDownloads()
        let delegate = DownloadProgressDelegate(report: progress)
        let (location, response) = try await URLSession.shared.download(from: url, delegate: delegate)
        defer { try? FileManager.default.removeItem(at: location) }
        guard (response as? HTTPURLResponse)?.statusCode == 200,
              let finalURL = response.url, ProVideoFormatsDownload.isAppleURL(finalURL) else {
            throw URLError(.badServerResponse)
        }
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(folderPrefix)\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let destination = folder.appendingPathComponent("ProVideoFormats.dmg")
        try FileManager.default.moveItem(at: location, to: destination)
        return destination
    }

    private nonisolated static func removeEarlierDownloads() {
        let temporary = FileManager.default.temporaryDirectory
        let items = (try? FileManager.default.contentsOfDirectory(at: temporary, includingPropertiesForKeys: nil)) ?? []
        for item in items where item.lastPathComponent.hasPrefix(folderPrefix) {
            try? FileManager.default.removeItem(at: item)
        }
    }
}

/// Reports a download's progress from its task, observed off the main thread.
private final class DownloadProgressDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    private let report: @MainActor @Sendable (Double?) -> Void
    private let lock = NSLock()
    private var observation: NSKeyValueObservation?

    init(report: @escaping @MainActor @Sendable (Double?) -> Void) {
        self.report = report
    }

    func urlSession(_ session: URLSession, didCreateTask task: URLSessionTask) {
        let report = self.report
        let observation = task.progress.observe(\.fractionCompleted) { progress, _ in
            let fraction = progress.totalUnitCount > 0 ? progress.fractionCompleted : nil
            Task { @MainActor in report(fraction) }
        }
        lock.withLock { self.observation = observation }
    }
}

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

    func install() {
        guard task == nil else { return }
        phase = .downloading(fraction: nil)
        task = Task { [weak self] in
            do {
                let installerURL = await Self.resolveInstallerURL()
                let report: @MainActor (Double?) -> Void = { fraction in self?.phase = .downloading(fraction: fraction) }
                let diskImage: URL
                do {
                    diskImage = try await Self.download(installerURL, progress: report)
                } catch let error where error is CancellationError == false
                    && installerURL != ProVideoFormatsDownload.knownInstallerURL {
                    // The page may link to something that isn't the installer; try the known one.
                    diskImage = try await Self.download(ProVideoFormatsDownload.knownInstallerURL, progress: report)
                }
                guard let self, Task.isCancelled == false else { return }
                NSWorkspace.shared.open(diskImage)
                phase = .openedInstaller
            } catch is CancellationError {
                self?.phase = .idle
            } catch {
                AppLogger.library.error(
                    "Pro Video Formats download failed with category: \(String(describing: type(of: error)), privacy: .public)"
                )
                self?.phase = Task.isCancelled ? .idle : .failed
            }
            self?.task = nil
        }
    }

    func cancel() {
        task?.cancel()
        task = nil
        phase = .idle
    }

    /// The installer the support page links to now, or the one known when Tagivy was made.
    private static func resolveInstallerURL() async -> URL {
        guard let (data, response) = try? await URLSession.shared.data(from: ProVideoFormatsDownload.supportPageURL),
              let finalURL = response.url, ProVideoFormatsDownload.isAppleURL(finalURL),
              (response as? HTTPURLResponse)?.statusCode == 200,
              let html = String(data: data, encoding: .utf8),
              let url = ProVideoFormatsDownload.installerURL(inSupportPage: html) else {
            return ProVideoFormatsDownload.knownInstallerURL
        }
        return url
    }

    /// Downloads into a new temporary folder and returns the disk image.
    private static func download(_ url: URL, progress: @escaping @MainActor (Double?) -> Void) async throws -> URL {
        guard ProVideoFormatsDownload.isAppleURL(url) else { throw URLError(.unsupportedURL) }
        let (bytes, response) = try await URLSession.shared.bytes(from: url)
        guard (response as? HTTPURLResponse)?.statusCode == 200,
              let finalURL = response.url, ProVideoFormatsDownload.isAppleURL(finalURL) else {
            throw URLError(.badServerResponse)
        }
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("ProVideoFormats-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let destination = folder.appendingPathComponent("ProVideoFormats.dmg")
        guard FileManager.default.createFile(atPath: destination.path, contents: nil) else {
            throw CocoaError(.fileWriteUnknown)
        }
        let handle = try FileHandle(forWritingTo: destination)
        defer { try? handle.close() }

        let expected = response.expectedContentLength
        var received: Int64 = 0
        var buffer = Data()
        buffer.reserveCapacity(1 << 16)
        for try await byte in bytes {
            buffer.append(byte)
            guard buffer.count >= 1 << 16 else { continue }
            try Task.checkCancellation()
            try handle.write(contentsOf: buffer)
            received += Int64(buffer.count)
            buffer.removeAll(keepingCapacity: true)
            let fraction = expected > 0 ? min(Double(received) / Double(expected), 1) : nil
            await progress(fraction)
        }
        try handle.write(contentsOf: buffer)
        return destination
    }
}

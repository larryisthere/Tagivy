import AppKit
import AVFoundation
import Combine
import MediaToolbox
import UniformTypeIdentifiers
import VideoToolbox

/// Video formats Tagivy imports that macOS may read only through media extensions the user
/// installs. Tagivy decodes none of them itself; it opts in to the extensions and asks AVFoundation.
enum FormatExtensionSupport {
    static let mxfFileExtension = "mxf"

    /// The formats an extension can add, in the order the Formats pane lists them.
    static let addedFileExtensions = ["mxf", "mkv", "webm"]

    /// The formats an extension can add, with the extensions that add each one, the recommended one first.
    static let providersByFileExtension: [String: [FormatExtension]] = [
        "mxf": [.proVideoFormats, .quickLookVideo],
        "mkv": [.quickLookVideo],
        "webm": [.quickLookVideo],
    ]

    /// Lets AVFoundation use installed professional format readers and video decoders: Apple Pro
    /// Video Formats and Media Extensions such as QuickLook Video. Call once, before any media work.
    static func registerProfessionalVideoExtensions() {
        MTRegisterProfessionalVideoWorkflowFormatReaders()
        VTRegisterProfessionalVideoWorkflowVideoDecoders()
    }

    /// The formats in `providersByFileExtension` that AVFoundation can open now.
    static func readableFileExtensions() -> Set<String> {
        let readableTypes = readableContentTypes()
        return Set(providersByFileExtension.keys.filter { fileExtension in
            let type = UTType(filenameExtension: fileExtension)
            return readableTypes.contains { readable in
                if let type, readable.conforms(to: type) { return true }
                return readable.tags[.filenameExtension]?.contains(fileExtension) == true
            }
        })
    }

    private static func readableContentTypes() -> [UTType] {
        if #available(macOS 27.0, *) {
            return AVURLAsset.audiovisualContentTypes
        }
        return AVURLAsset.audiovisualTypes().compactMap { UTType($0.rawValue) }
    }
}

/// A media extension that lets macOS read more video formats.
enum FormatExtension: CaseIterable, Identifiable {
    case proVideoFormats
    case quickLookVideo

    var id: Self { self }

    var name: String {
        switch self {
        case .proVideoFormats:
            String(localized: "settings.formats.proVideoFormats", defaultValue: "Apple Pro Video Formats")
        case .quickLookVideo:
            String(localized: "settings.formats.quickLookVideo", defaultValue: "QuickLook Video")
        }
    }

    /// Who makes it, the formats it adds, and what installing it takes, so the user can tell the two apart.
    var summary: String {
        switch self {
        case .proVideoFormats:
            String(
                localized: "settings.formats.proVideoFormats.summary",
                defaultValue: "Free, from Apple. Adds MXF, used by professional cameras. Installing asks for your Mac password."
            )
        case .quickLookVideo:
            String(
                localized: "settings.formats.quickLookVideo.summary",
                defaultValue: "Open source, by Jonathan Harris: paid on the App Store, free on GitHub. Adds MXF, MKV, and WebM, with previews in Finder. Turn it on once in System Settings after installing."
            )
        }
    }

    /// Where the user gets the extension: Apple's download page, or the Mac App Store.
    var getURL: URL {
        switch self {
        case .proVideoFormats: URL(string: "https://support.apple.com/106396")!
        case .quickLookVideo: URL(string: "macappstore://apps.apple.com/app/id6759566961")!
        }
    }

    /// The free build of QuickLook Video, signed and notarized by its developer, outside the App Store.
    static let quickLookVideoGitHubURL = URL(string: "https://github.com/Marginal/QuickLookVideo/releases/latest")!

    fileprivate static let proVideoPlugInsDirectory = URL(
        fileURLWithPath: "/Library/Video/Professional Video Workflow Plug-Ins",
        isDirectory: true
    )
    fileprivate static let quickLookVideoBundleIdentifier = "uk.org.marginal.qlvideo"

    /// Media Extensions are turned on or off in System Settings > General > Login Items & Extensions.
    static let mediaExtensionsSettingsURL = URL(
        string: "x-apple.systempreferences:com.apple.LoginItems-Settings.extension?ExtensionItems"
    )!

    @MainActor
    fileprivate func isInstalled(fileManager: FileManager, workspace: NSWorkspace) -> Bool {
        switch self {
        case .proVideoFormats:
            let items = (try? fileManager.contentsOfDirectory(
                at: Self.proVideoPlugInsDirectory,
                includingPropertiesForKeys: nil,
                options: [.skipsHiddenFiles]
            )) ?? []
            return items.isEmpty == false
        case .quickLookVideo:
            return workspace.urlForApplication(withBundleIdentifier: Self.quickLookVideoBundleIdentifier) != nil
        }
    }
}

struct FormatExtensionState: Equatable {
    var readableFileExtensions: Set<String>
    var installedExtensions: Set<FormatExtension>

    static let unknown = FormatExtensionState(readableFileExtensions: [], installedExtensions: [])

    init(readableFileExtensions: Set<String>, installedExtensions: Set<FormatExtension>) {
        self.readableFileExtensions = readableFileExtensions
        self.installedExtensions = installedExtensions
    }

    /// The state from what Tagivy detected. Pro Video Formats is found by its plug-in folder, which
    /// may not be visible to Tagivy; when MXF is readable without QuickLook Video, it is installed.
    init(readableFileExtensions: Set<String>, detectedExtensions: Set<FormatExtension>) {
        var installed = detectedExtensions
        if readableFileExtensions.contains(FormatExtensionSupport.mxfFileExtension),
           installed.contains(.quickLookVideo) == false {
            installed.insert(.proVideoFormats)
        }
        self.init(readableFileExtensions: readableFileExtensions, installedExtensions: installed)
    }

    /// Pro Video Formats installed while this copy of Tagivy was running is used after Tagivy reopens.
    func needsReopen(_ formatExtension: FormatExtension) -> Bool {
        formatExtension == .proVideoFormats
            && installedExtensions.contains(formatExtension)
            && readableFileExtensions.contains(FormatExtensionSupport.mxfFileExtension) == false
    }

    /// An installed Media Extension that macOS doesn't use: none of the formats only it adds are readable.
    /// Media Extensions are off until the user turns them on in System Settings.
    func isTurnedOff(_ formatExtension: FormatExtension) -> Bool {
        guard formatExtension == .quickLookVideo, installedExtensions.contains(formatExtension) else { return false }
        let onlyItsFormats = FormatExtensionSupport.providersByFileExtension
            .filter { $0.value == [formatExtension] }
            .keys
        return onlyItsFormats.contains(where: readableFileExtensions.contains) == false
    }

    /// The extensions that would let Tagivy read a video in this format, when it can't read it now.
    func missingProviders(forFileExtension fileExtension: String) -> [FormatExtension] {
        let fileExtension = fileExtension.lowercased()
        guard readableFileExtensions.contains(fileExtension) == false else { return [] }
        return FormatExtensionSupport.providersByFileExtension[fileExtension] ?? []
    }
}

/// Keeps the format status current. Installing or turning on an extension happens in other apps, so
/// the status is checked again whenever Tagivy becomes active.
@MainActor
final class FormatExtensionMonitor: ObservableObject {
    static let shared = FormatExtensionMonitor()

    @Published private(set) var state = FormatExtensionState.unknown
    /// Called with the formats that became readable, including at launch, so videos in those formats
    /// that could not be read before get their thumbnails and media information.
    var onFormatsBecameReadable: ((Set<String>) -> Void)?
    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    func refresh(fileManager: FileManager = .default, workspace: NSWorkspace = .shared) {
        let newState = FormatExtensionState(
            readableFileExtensions: FormatExtensionSupport.readableFileExtensions(),
            detectedExtensions: Set(FormatExtension.allCases.filter {
                $0.isInstalled(fileManager: fileManager, workspace: workspace)
            })
        )
        let newlyReadable = Self.recordReadable(newState.readableFileExtensions, in: defaults)
        if newState != state { state = newState }
        if newlyReadable.isEmpty == false {
            onFormatsBecameReadable?(newlyReadable)
        }
    }

    nonisolated static let readableFormatsDefaultsKey = "ReadableMediaExtensionFormats"

    /// Saves the formats readable now and returns those that weren't readable at the previous check,
    /// in this run or an earlier one. A format is retried once when it becomes readable, so videos
    /// that still fail aren't read again at every launch or activation.
    nonisolated static func recordReadable(_ current: Set<String>, in defaults: UserDefaults) -> Set<String> {
        let previous = defaults.stringArray(forKey: readableFormatsDefaultsKey).map(Set.init)
        if previous != current {
            defaults.set(current.sorted(), forKey: readableFormatsDefaultsKey)
        }
        return newlyReadable(previous: previous, current: current)
    }

    nonisolated static func newlyReadable(previous: Set<String>?, current: Set<String>) -> Set<String> {
        current.subtracting(previous ?? [])
    }
}

/// How the Formats pane describes a format an extension can add.
enum AddedFormat {
    static func name(fileExtension: String) -> String {
        fileExtension == "webm" ? "WebM" : fileExtension.uppercased()
    }

    static func summary(fileExtension: String) -> String {
        switch fileExtension {
        case "mxf":
            String(
                localized: "settings.formats.mxf.summary",
                defaultValue: "Professional camera and broadcast video, such as Sony XDCAM and Canon XF."
            )
        case "mkv":
            String(localized: "settings.formats.mkv.summary", defaultValue: "Common for downloaded video.")
        default:
            String(localized: "settings.formats.webm.summary", defaultValue: "Common for web video.")
        }
    }
}

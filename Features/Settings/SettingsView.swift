import AppKit
import SwiftUI

/// Settings panes, in toolbar order.
enum SettingsPane: String, CaseIterable {
    case general
    case shortcuts
    case importOptions
    case privacy
    case formats
    case updates

    var title: String {
        switch self {
        case .general: String(localized: "settings.general", defaultValue: "General")
        case .shortcuts: String(localized: "settings.shortcuts", defaultValue: "Shortcuts")
        case .importOptions: String(localized: .settingsImport)
        case .privacy: String(localized: .settingsPrivacy)
        case .formats: String(localized: "settings.formats", defaultValue: "Formats")
        case .updates: String(localized: .settingsUpdates)
        }
    }

    var systemImage: String {
        switch self {
        case .general: "gearshape"
        case .shortcuts: "keyboard"
        case .importOptions: "tray.and.arrow.down"
        case .privacy: "hand.raised"
        case .formats: "film.stack"
        case .updates: "arrow.triangle.2.circlepath"
        }
    }

    /// The pane the window opens on: the one last viewed, or the first.
    static func initial(saved: String?, in panes: [SettingsPane]) -> SettingsPane {
        saved.flatMap(SettingsPane.init(rawValue:)).flatMap { panes.contains($0) ? $0 : nil } ?? panes[0]
    }
}

/// A standard Mac settings window: one toolbar button per pane, the window titled after the pane,
/// sized to the pane, not resizable, and reopening on the pane last viewed.
@MainActor
final class SettingsTabViewController: NSTabViewController {
    static let selectedPaneDefaultsKey = "SettingsSelectedPane"
    private let defaults: UserDefaults

    init(panes: [(SettingsPane, NSViewController)], defaults: UserDefaults = .standard) {
        self.defaults = defaults
        super.init(nibName: nil, bundle: nil)
        tabStyle = .toolbar
        canPropagateSelectedChildViewControllerTitle = true
        for (pane, controller) in panes {
            controller.title = pane.title
            let item = NSTabViewItem(viewController: controller)
            item.identifier = pane.rawValue
            item.label = pane.title
            item.image = NSImage(systemSymbolName: pane.systemImage, accessibilityDescription: pane.title)
            addTabViewItem(item)
        }
        let initial = SettingsPane.initial(
            saved: defaults.string(forKey: Self.selectedPaneDefaultsKey),
            in: panes.map(\.0)
        )
        selectedTabViewItemIndex = panes.firstIndex { $0.0 == initial } ?? 0
    }

    func select(_ pane: SettingsPane) {
        guard let index = tabViewItems.firstIndex(where: { $0.identifier as? String == pane.rawValue }) else { return }
        selectedTabViewItemIndex = index
    }

    var selectedPane: SettingsPane? {
        guard tabViewItems.indices.contains(selectedTabViewItemIndex) else { return nil }
        return (tabViewItems[selectedTabViewItemIndex].identifier as? String).flatMap(SettingsPane.init(rawValue:))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func tabView(_ tabView: NSTabView, didSelect tabViewItem: NSTabViewItem?) {
        super.tabView(tabView, didSelect: tabViewItem)
        if let pane = tabViewItem?.identifier as? String {
            defaults.set(pane, forKey: Self.selectedPaneDefaultsKey)
        }
    }
}

/// Every pane has the same width, so only the height changes when switching panes.
enum SettingsPaneLayout {
    static let width: CGFloat = 620
}

private struct SettingsPaneForm<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        Form { content }
            .formStyle(.grouped)
            .scrollDisabled(true)
            .frame(width: SettingsPaneLayout.width)
            .fixedSize(horizontal: false, vertical: true)
    }
}

struct GeneralSettingsView: View {
    @ObservedObject var preferences: PreferencesStore
    @ObservedObject var thumbnailCache: ThumbnailCacheModel
    @State private var confirmsClearingCache = false

    var body: some View {
        SettingsPaneForm {
            Section {
                Picker(String(localized: "settings.appearance", defaultValue: "Appearance"), selection: $preferences.appearance) {
                    ForEach(AppAppearancePreference.allCases) { appearance in
                        Text(appearance.title).tag(appearance)
                    }
                }
            }

            Section {
                LabeledContent {
                    HStack {
                        Button(String(localized: "settings.thumbnailCache.showInFinder", defaultValue: "Show in Finder")) {
                            thumbnailCache.showInFinder()
                        }
                        Button(String(localized: "settings.thumbnailCache.clear", defaultValue: "Clear…")) {
                            confirmsClearingCache = true
                        }
                        .disabled(thumbnailCache.size == 0)
                    }
                } label: {
                    Text(String(localized: "settings.thumbnailCache", defaultValue: "Thumbnail Cache"))
                    Text(thumbnailCache.size.map {
                        ByteCountFormatter.string(fromByteCount: $0, countStyle: .file)
                    } ?? " ")
                }
            }
        }
        .task { await thumbnailCache.refresh() }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { _ in
            Task { await thumbnailCache.refresh() }
        }
        .alert(
            String(localized: "settings.thumbnailCache.clear.title", defaultValue: "Clear the thumbnail cache?"),
            isPresented: $confirmsClearingCache
        ) {
            Button(String(localized: "settings.thumbnailCache.clear.confirm", defaultValue: "Clear"), role: .destructive) {
                Task { await thumbnailCache.clear() }
            }
            Button(String(localized: "settings.thumbnailCache.clear.cancel", defaultValue: "Cancel"), role: .cancel) {}
        } message: {
            Text(String(
                localized: "settings.thumbnailCache.clear.message",
                defaultValue: "Tagivy creates the thumbnails again from your videos. Videos on a disconnected drive or still in iCloud get theirs back when they're available."
            ))
        }
    }
}

/// The size of the thumbnail cache, and clearing it, for the General pane.
@MainActor
final class ThumbnailCacheModel: ObservableObject {
    @Published private(set) var size: Int64?
    private let measure: () async -> Int64?
    private let clearCache: () async -> Void
    private let directory: () -> URL?

    init(
        measure: @escaping () async -> Int64?,
        clear: @escaping () async -> Void,
        directory: @escaping () -> URL?
    ) {
        self.measure = measure
        clearCache = clear
        self.directory = directory
    }

    func refresh() async {
        let size = await measure()
        if self.size != size { self.size = size }
    }

    /// Clears the cache, then follows the size while thumbnails are created again, until it settles.
    /// The first thumbnail can take a while, so an empty cache keeps being checked for up to a minute.
    func clear() async {
        await clearCache()
        var unchangedChecks = 0
        var checks = 0
        while unchangedChecks < 3, checks < 30 {
            let previous = size
            await refresh()
            checks += 1
            unchangedChecks = size == previous && size != 0 ? unchangedChecks + 1 : 0
            try? await Task.sleep(for: .seconds(2))
        }
    }

    func showInFinder() {
        guard let directory = directory() else { return }
        NSWorkspace.shared.activateFileViewerSelecting([directory])
    }
}

struct ImportSettingsView: View {
    @ObservedObject var preferences: PreferencesStore

    var body: some View {
        SettingsPaneForm {
            Section {
                Picker(selection: $preferences.folderImportPreference) {
                    ForEach(FolderImportPreference.allCases) { preference in
                        Text(preference.title).tag(preference)
                    }
                } label: {
                    Text(String(localized: .settingsFolderImportMethod))
                    Text(String(localized: .settingsFolderImportMethodHelp))
                }

                Toggle(isOn: $preferences.includeSelectedFolderAsRootTag) {
                    Text(String(localized: .folderImportIncludeRoot))
                    Text(String(localized: .settingsIncludeSelectedFolderHelp))
                }
                .disabled(preferences.folderImportPreference == .direct)
            }
        }
    }
}

struct PrivacySettingsView: View {
    @ObservedObject var preferences: PreferencesStore
    let setAuthenticationEnabled: (Bool) -> Void

    var body: some View {
        SettingsPaneForm {
            Section {
                Toggle(isOn: Binding(
                    get: { preferences.authenticationEnabled },
                    set: { enabled in setAuthenticationEnabled(enabled) }
                )) {
                    Text(String(localized: .settingsEnableLock))
                    Text(String(localized: .settingsLockNote))
                }

                Picker(String(localized: .settingsIdleLock), selection: $preferences.idleLockInterval) {
                    ForEach(IdleLockInterval.allCases) { interval in
                        Text(interval.title).tag(interval)
                    }
                }
                .disabled(preferences.authenticationEnabled == false)
            }
        }
    }
}

/// The video formats macOS reads only with a media extension, and whether each is supported now,
/// followed by the extensions that add them, with what each adds and how to get it.
struct FormatsSettingsView: View {
    @ObservedObject var monitor: FormatExtensionMonitor
    @ObservedObject var installer: ProVideoFormatsInstaller
    let open: (URL) -> Void

    var body: some View {
        SettingsPaneForm {
            Section(String(localized: "settings.formats.support", defaultValue: "Format Support")) {
                ForEach(FormatExtensionSupport.addedFileExtensions, id: \.self) { fileExtension in
                    formatRow(fileExtension)
                }
            }

            Section(String(localized: "settings.formats.extensions", defaultValue: "Extensions")) {
                ForEach(FormatExtension.allCases) { formatExtension in
                    extensionRow(formatExtension)
                }
            }
        }
        .onAppear {
            monitor.refresh()
            installer.checkDownloadStillExists()
        }
    }

    @ViewBuilder
    private func formatRow(_ fileExtension: String) -> some View {
        let isSupported = monitor.state.readableFileExtensions.contains(fileExtension)
        let providers = (FormatExtensionSupport.providersByFileExtension[fileExtension] ?? []).map(\.name)
        FormatsPaneRow {
            Text(AddedFormat.name(fileExtension: fileExtension))
            FormatsPaneRowDetail(AddedFormat.summary(fileExtension: fileExtension))
            if isSupported == false, let first = providers.first {
                FormatsPaneRowDetail(providers.count > 1
                    ? String(localized: "settings.formats.availableWithEither", defaultValue: "Available with \(first) or \(providers[1])")
                    : String(localized: "settings.formats.availableWith", defaultValue: "Available with \(first)"))
            }
        } trailing: {
            if isSupported {
                FormatsPaneStatus(
                    String(localized: "settings.formats.supported", defaultValue: "Supported"),
                    symbol: "checkmark.circle.fill",
                    color: .green
                )
            } else {
                FormatsPaneStatus(
                    String(localized: "settings.formats.unsupported", defaultValue: "Not supported"),
                    symbol: "minus.circle",
                    color: .secondary
                )
            }
        }
    }

    @ViewBuilder
    private func extensionRow(_ formatExtension: FormatExtension) -> some View {
        FormatsPaneRow {
            Text(formatExtension.name)
            FormatsPaneRowDetail(formatExtension.summary)
            if formatExtension == .quickLookVideo, monitor.state.installedExtensions.contains(formatExtension) == false {
                Button(String(localized: "settings.formats.quickLookVideo.github", defaultValue: "Free Version on GitHub")) {
                    open(FormatExtension.quickLookVideoGitHubURL)
                }
                .buttonStyle(.link)
                .font(.callout)
                .padding(.top, 2)
                .linkPointer()
            }
        } trailing: {
            action(for: formatExtension)
        }
    }

    /// Tagivy downloads Apple's installer and opens it; the user installs with Apple's installer.
    @ViewBuilder
    private var proVideoFormatsInstall: some View {
        switch installer.phase {
        case .idle:
            Button(String(localized: "settings.formats.install", defaultValue: "Install…")) {
                installer.install()
            }
        case let .downloading(fraction):
            HStack(spacing: 8) {
                ProgressView(value: fraction ?? 0)
                    .progressViewStyle(.linear)
                    .frame(width: 90)
                    .accessibilityLabel(String(localized: "settings.formats.downloading", defaultValue: "Downloading"))
                Button(String(localized: "settings.formats.cancel", defaultValue: "Cancel")) {
                    installer.cancel()
                }
            }
        case .openedInstaller:
            // Install it there; this reopens it if its window was closed or the disk image ejected.
            Button(String(localized: "settings.formats.openInstaller", defaultValue: "Open Installer")) {
                installer.openInstaller()
            }
        case .failed:
            VStack(alignment: .trailing, spacing: 2) {
                Button(String(localized: "settings.formats.tryAgain", defaultValue: "Try Again")) {
                    installer.install()
                }
                Text(String(localized: "settings.formats.downloadFailed", defaultValue: "Couldn't download"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    /// Get, Enable, or how far along the extension is.
    @ViewBuilder
    private func action(for formatExtension: FormatExtension) -> some View {
        let state = monitor.state
        if state.installedExtensions.contains(formatExtension) == false, formatExtension == .proVideoFormats {
            proVideoFormatsInstall
        } else if state.installedExtensions.contains(formatExtension) == false {
            Button(String(localized: "settings.formats.get", defaultValue: "Get")) {
                open(formatExtension.getURL)
            }
        } else if state.isTurnedOff(formatExtension) {
            Button(String(localized: "settings.formats.enable", defaultValue: "Enable…")) {
                open(FormatExtension.mediaExtensionsSettingsURL)
            }
        } else if state.needsReopen(formatExtension) {
            Text(String(localized: "settings.formats.reopen", defaultValue: "Available after reopening Tagivy"))
                .foregroundStyle(.secondary)
        } else {
            FormatsPaneStatus(
                String(localized: "settings.formats.installed", defaultValue: "Installed"),
                symbol: "checkmark.circle.fill",
                color: .green
            )
        }
    }
}

/// A row as in System Settings: title and wrapping details on the leading side, and a button or
/// status centered on the trailing side, in the same column for every row.
private struct FormatsPaneRow<Leading: View, Trailing: View>: View {
    @ViewBuilder let leading: Leading
    @ViewBuilder let trailing: Trailing

    var body: some View {
        HStack(alignment: .center, spacing: 16) {
            VStack(alignment: .leading, spacing: 2) { leading }
                .frame(maxWidth: .infinity, alignment: .leading)
            trailing.fixedSize()
        }
    }
}

private struct FormatsPaneRowDetail: View {
    let text: String

    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text)
            .font(.callout)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// A status with its symbol. The symbol repeats the text, so VoiceOver reads the text alone.
private struct FormatsPaneStatus: View {
    let title: String
    let symbol: String
    let color: Color

    init(_ title: String, symbol: String, color: Color) {
        self.title = title
        self.symbol = symbol
        self.color = color
    }

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: symbol)
                .foregroundStyle(color)
                .accessibilityHidden(true)
            Text(title)
                .foregroundStyle(.secondary)
        }
    }
}

private extension View {
    /// Links show the pointing hand, as links do elsewhere in macOS.
    @ViewBuilder
    func linkPointer() -> some View {
        if #available(macOS 15.0, *) {
            pointerStyle(.link)
        } else {
            onHover { inside in
                if inside { NSCursor.pointingHand.push() } else { NSCursor.pop() }
            }
        }
    }
}

struct UpdatesSettingsView: View {
    @ObservedObject var updates: AppUpdateController

    var body: some View {
        SettingsPaneForm {
            Section {
                Toggle(String(localized: .settingsUpdatesCheckAutomatically), isOn: $updates.automaticallyChecksForUpdates)
                Toggle(isOn: $updates.downloadsUpdatesInBackground) {
                    Text(String(localized: .settingsUpdatesDownloadAutomatically))
                    Text(
                        updates.downloadsUpdatesInBackground && updates.automaticallyChecksForUpdates
                            ? String(localized: .settingsUpdatesDownloadAutomaticallyHelp)
                            : String(localized: .settingsUpdatesPromptHelp)
                    )
                }
                .disabled(!updates.automaticallyChecksForUpdates)
                Toggle(isOn: $updates.receivesBetaUpdates) {
                    Text(String(localized: .settingsUpdatesBeta))
                    Text(String(localized: .settingsUpdatesBetaHelp))
                }
            }
            .disabled(!updates.isAvailable)

            Section {
                LabeledContent {
                    Button(updates.menuTitle) {
                        if updates.status.menuCommand == .relaunchToInstall {
                            updates.installUpdate()
                        } else {
                            updates.checkForUpdates()
                        }
                    }
                    .disabled(!updates.canPerformMenuCommand)
                } label: {
                    Text(AppConfiguration.displayName)
                    Text(AppConfiguration.versionDescription)
                }
            }
        }
    }
}

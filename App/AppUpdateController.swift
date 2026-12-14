import AppKit
import Combine
import Sparkle

/// Checks the GitHub appcast, downloads in the background and replaces the app through Sparkle,
/// showing progress in the sidebar instead of Sparkle's standard windows.
@MainActor
final class AppUpdateController: NSObject, ObservableObject {
    static let betaChannel = "beta"
    private static let acknowledgementDuration: Duration = .seconds(4)

    @Published private(set) var status: AppUpdateStatus = .idle

    var onShowLibraryWindow: () -> Void = {}
    var onStatusChange: (AppUpdateStatus) -> Void = { _ in }

    private let preferences: PreferencesStore
    private var updater: SPUUpdater?
    private var flow = AppUpdateFlow() {
        didSet { publish() }
    }
    private var updateFoundReply: ((SPUUserUpdateChoice) -> Void)?
    private var offeredChannel: String?
    private var readyToInstallReply: ((SPUUserUpdateChoice) -> Void)?
    private var cancelDownload: (() -> Void)?
    private var acknowledgement: (() -> Void)?
    private var acknowledgementTask: Task<Void, Never>?

    init(preferences: PreferencesStore) {
        self.preferences = preferences
        super.init()
    }

    /// Development builds never replace themselves; only signed release builds update.
    static var isEnabledInThisBuild: Bool {
        #if DEBUG
        false
        #else
        true
        #endif
    }

    func start() {
        guard Self.isEnabledInThisBuild, updater == nil else { return }
        let updater = SPUUpdater(
            hostBundle: .main,
            applicationBundle: .main,
            userDriver: self,
            delegate: self
        )
        do {
            try updater.start()
        } catch {
            AppLogger.lifecycle.error("Updater failed to start with category: \(String(describing: type(of: error)), privacy: .public)")
            return
        }
        self.updater = updater
        // Sparkle's own background download reports no progress; Tagivy downloads through the user driver instead.
        updater.automaticallyDownloadsUpdates = false
        if updater.automaticallyChecksForUpdates {
            updater.checkForUpdatesInBackground()
        }
    }

    var canCheckForUpdates: Bool {
        guard let updater, status.menuCommand == .checkForUpdates else { return false }
        return updater.canCheckForUpdates
    }

    /// The update item in the app menu and in Settings: what it does, or what the updater is busy with.
    var menuTitle: String {
        switch status.menuCommand {
        case .checkForUpdates: String(localized: .menuCheckForUpdates)
        case .checking: String(localized: .menuCheckingForUpdates)
        case .downloading: String(localized: .menuDownloadingUpdate)
        case .preparing: String(localized: .menuPreparingUpdate)
        case .relaunchToInstall: String(localized: .menuRelaunchToInstallUpdate)
        case .installing: String(localized: .menuInstallingUpdate)
        }
    }

    /// Whether the update item can be chosen now.
    var canPerformMenuCommand: Bool {
        switch status.menuCommand {
        case .checkForUpdates: canCheckForUpdates
        case .relaunchToInstall: true
        default: false
        }
    }

    func checkForUpdates() {
        guard let updater, canCheckForUpdates else { return }
        clearAcknowledgement()
        updater.checkForUpdates()
    }

    /// The sidebar button: download if needed, then install and relaunch without another prompt.
    func installUpdate() {
        guard flow.userChoseToInstall() else { return }
        if let reply = updateFoundReply {
            updateFoundReply = nil
            reply(.install)
        } else if let reply = readyToInstallReply {
            readyToInstallReply = nil
            flow.installing()
            reply(.install)
        }
    }

    var automaticallyChecksForUpdates: Bool {
        get { updater?.automaticallyChecksForUpdates ?? false }
        set {
            objectWillChange.send()
            updater?.automaticallyChecksForUpdates = newValue
        }
    }

    var downloadsUpdatesInBackground: Bool {
        get { preferences.downloadsUpdatesInBackground }
        set {
            objectWillChange.send()
            preferences.downloadsUpdatesInBackground = newValue
        }
    }

    var receivesBetaUpdates: Bool {
        get { preferences.receivesBetaUpdates }
        set {
            objectWillChange.send()
            preferences.receivesBetaUpdates = newValue
            if !newValue { withdrawOfferedBeta() }
            guard let updater, updater.automaticallyChecksForUpdates, newValue else { return }
            updater.checkForUpdatesInBackground()
        }
    }

    var isAvailable: Bool { updater != nil }

    /// A beta not yet installing is dropped when the user stops receiving betas, wherever it is:
    /// offered, downloading, or waiting to install on quit (skipping there cancels the installer
    /// without skipping the version).
    private func withdrawOfferedBeta() {
        guard offeredChannel == Self.betaChannel else { return }
        if let reply = readyToInstallReply {
            resetReplies()
            reply(.skip)
        } else if let reply = updateFoundReply {
            resetReplies()
            reply(.dismiss)
        } else if let cancelDownload {
            resetReplies()
            cancelDownload()
        } else {
            return
        }
        flow.dismissed()
    }

    private func publish() {
        guard status != flow.status else { return }
        status = flow.status
        onStatusChange(status)
        guard status.dismissesAutomatically else { return }
        acknowledgementTask?.cancel()
        acknowledgementTask = Task { [weak self] in
            try? await Task.sleep(for: Self.acknowledgementDuration)
            guard !Task.isCancelled else { return }
            self?.clearAcknowledgement()
        }
    }

    private func clearAcknowledgement() {
        acknowledgementTask?.cancel()
        acknowledgementTask = nil
        let acknowledgement = self.acknowledgement
        self.acknowledgement = nil
        flow.acknowledged()
        acknowledgement?()
    }

    private func resetReplies() {
        updateFoundReply = nil
        readyToInstallReply = nil
        cancelDownload = nil
    }

    /// Downloading on its own must not lead to a password prompt nobody asked for, so updates that
    /// need an administrator to replace the app wait for the user's click instead.
    private var canReplaceAppWithoutAuthorization: Bool {
        let bundle = Bundle.main.bundleURL
        let manager = FileManager.default
        return manager.isWritableFile(atPath: bundle.path)
            && manager.isWritableFile(atPath: bundle.deletingLastPathComponent().path)
    }
}

extension AppUpdateController: SPUUpdaterDelegate {
    func allowedChannels(for updater: SPUUpdater) -> Set<String> {
        preferences.receivesBetaUpdates ? [Self.betaChannel] : []
    }

    // Sparkle checks in the background without calling the user driver until it finds an update.
    func updater(_ updater: SPUUpdater, mayPerform updateCheck: SPUUpdateCheck) throws {
        if updateCheck == .updatesInBackground { flow.backgroundCheckStarted() }
    }

    func updater(_ updater: SPUUpdater, didFinishUpdateCycleFor updateCheck: SPUUpdateCheck, error: (any Error)?) {
        resetReplies()
        let failed = error.map { ($0 as NSError).code != Int(SUError.noUpdateError.rawValue) } ?? false
        flow.cycleFinished(withError: failed)
    }
}

extension AppUpdateController: SPUUserDriver {
    func show(_ request: SPUUpdatePermissionRequest, reply: @escaping (SUUpdatePermissionResponse) -> Void) {
        reply(SUUpdatePermissionResponse(automaticUpdateChecks: true, sendSystemProfile: false))
    }

    func showUserInitiatedUpdateCheck(cancellation: @escaping () -> Void) {
        flow.userCheckStarted()
    }

    func showUpdateFound(with appcastItem: SUAppcastItem, state: SPUUserUpdateState, reply: @escaping (SPUUserUpdateChoice) -> Void) {
        let stage: AppUpdateStage = switch state.stage {
        case .notDownloaded: .notDownloaded
        case .downloaded: .downloaded
        case .installing: .installing
        @unknown default: .notDownloaded
        }
        offeredChannel = appcastItem.channel
        // Like Sparkle's own background download: never for major upgrades or information-only items.
        if !state.userInitiated, stage != .installing, preferences.downloadsUpdatesInBackground,
           updater?.automaticallyChecksForUpdates == true,
           !appcastItem.isMajorUpgrade, !appcastItem.isInformationOnlyUpdate,
           canReplaceAppWithoutAuthorization {
            flow.backgroundInstallAccepted(version: appcastItem.displayVersionString, stage: stage)
            reply(.install)
            return
        }
        updateFoundReply = reply
        flow.updateFound(version: appcastItem.displayVersionString, stage: stage)
    }

    func showUpdateReleaseNotes(with downloadData: SPUDownloadData) {}

    func showUpdateReleaseNotesFailedToDownloadWithError(_ error: any Error) {}

    func showUpdateNotFoundWithError(_ error: any Error, acknowledgement: @escaping () -> Void) {
        resetReplies()
        self.acknowledgement = acknowledgement
        flow.noUpdateFound()
        if flow.status == .idle { clearAcknowledgement() }
    }

    func showUpdaterError(_ error: any Error, acknowledgement: @escaping () -> Void) {
        AppLogger.lifecycle.error("Update failed with code: \((error as NSError).code, privacy: .public)")
        resetReplies()
        self.acknowledgement = acknowledgement
        flow.failed()
        if !flow.status.dismissesAutomatically { clearAcknowledgement() }
    }

    func showDownloadInitiated(cancellation: @escaping () -> Void) {
        cancelDownload = cancellation
        flow.downloadStarted()
    }

    func showDownloadDidReceiveExpectedContentLength(_ expectedContentLength: UInt64) {
        flow.downloadExpectedLength(expectedContentLength)
    }

    func showDownloadDidReceiveData(ofLength length: UInt64) {
        flow.downloadReceived(length)
    }

    func showDownloadDidStartExtractingUpdate() {
        cancelDownload = nil
        flow.extractionStarted()
    }

    func showExtractionReceivedProgress(_ progress: Double) {}

    func showReady(toInstallAndRelaunch reply: @escaping (SPUUserUpdateChoice) -> Void) {
        if flow.readyToInstall() {
            flow.installing()
            reply(.install)
        } else {
            readyToInstallReply = reply
        }
    }

    func showInstallingUpdate(withApplicationTerminated applicationTerminated: Bool, retryTerminatingApplication: @escaping () -> Void) {
        flow.installing()
    }

    func showUpdateInstalledAndRelaunched(_ relaunched: Bool, acknowledgement: @escaping () -> Void) {
        acknowledgement()
    }

    func showUpdateInFocus() {
        onShowLibraryWindow()
    }

    func dismissUpdateInstallation() {
        resetReplies()
        flow.dismissed()
    }
}

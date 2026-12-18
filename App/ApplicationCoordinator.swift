import AppKit
import Combine
import CoreGraphics
import LocalAuthentication
import QuickLook
import QuickLookUI
import SwiftUI

@MainActor
final class ApplicationCoordinator: NSObject, NSMenuItemValidation, MainMenuActions {
    private static let userActivityEventTypes: [CGEventType] = [
        .keyDown,
        .flagsChanged,
        .leftMouseDown,
        .rightMouseDown,
        .otherMouseDown,
        .mouseMoved,
        .leftMouseDragged,
        .rightMouseDragged,
        .otherMouseDragged,
        .scrollWheel,
    ]

    private let preferencesStore: PreferencesStore
    private let updateController: AppUpdateController
    private let updateStatusView = UpdateStatusView()
    private let lockCoordinator: LockCoordinator
    private let databaseStore: DatabaseStore?
    private let windowController = MainWindowController()
    private let quickLookCoordinator = QuickLookPreviewCoordinator()
    private var lockHostingController: NSHostingController<LockView>?
    /// The context the lock screen's Touch ID view shows; nil when Touch ID can't be used.
    private var touchIDContext: LAContext?
    /// The context Touch ID is waiting on right now, if any.
    private var touchIDWaitContext: LAContext?
    private var touchIDInterruptionsInFront = 0
    private var lockScreenMode = LockScreenMode.touchID
    private var passwordRejections = 0
    private var tagDeletionNotice: (undoID: TagMutationUndoID, notice: TransientNotice.ID)?
    private let folderImportMethodPresenter = FolderImportMethodPresenter()
    private let editorExportPresenter = EditorExportPresenter()
    private var privacyShield: NSView?
    private var idleTimer: Timer?
    private var modifierFlagsMonitor: Any?
    private var preferenceSubscriptions: Set<AnyCancellable> = []
    private let shortcutStore = KeyboardShortcutStore()
    /// The commands and default shortcuts, read from a main menu that has not been customized.
    private lazy var shortcutCatalog = ShortcutCatalog(defaultMenu: MainMenu.make(
        target: nil,
        includesCheckForUpdates: AppUpdateController.isEnabledInThisBuild
    ))
    private var libraryTags: [TagRecord] = []
    /// Tags whose shortcut toggle is still being saved, with the selections of presses made meanwhile,
    /// which run in order once it finishes.
    private var pendingTagShortcuts: [String: [[String]]] = [:]
    private var cachedShortcutBindings: ShortcutBindings?
    private weak var shortcutsSettingsController: ShortcutsSettingsViewController?

    private lazy var libraryViewController = LibrarySplitViewController(
        onCancelImport: { [weak self] in self?.libraryAccessCoordinator?.cancelImport() },
        onImportDroppedItems: { [weak self] urls, destination in
            self?.libraryAccessCoordinator?.importDroppedItems(urls, into: destination)
        },
        onScanForNewVideos: { [weak self] in self?.libraryAccessCoordinator?.scanForNewVideos() },
        onChooseAdditionalScanFolders: { [weak self] in
            self?.libraryAccessCoordinator?.chooseAdditionalScanFolders()
        },
        onImportScannedVideos: { [weak self] ids in
            self?.libraryAccessCoordinator?.importScannedVideos(ids: ids)
        },
        onClearScanResults: { [weak self] in
            self?.libraryAccessCoordinator?.clearScanResults()
        },
        onRemoveVideos: { [weak self] videoIDs, completion in
            guard let coordinator = self?.libraryAccessCoordinator else {
                completion(false)
                return
            }
            coordinator.removeVideos(ids: videoIDs, completion: completion)
        },
        onRelinkVideos: { [weak self] videos in
            self?.libraryAccessCoordinator?.relinkVideos(videos)
        },
        onRetryRelinkVideo: { [weak self] videoID in
            self?.libraryAccessCoordinator?.retryRelinkVideo(id: videoID)
        },
        onUndoLastMutation: { [weak self] in self?.libraryAccessCoordinator?.undoLastMutation() },
        onEndVideoRemovalUndo: { [weak self] in
            self?.libraryAccessCoordinator?.discardVideoRemovalUndo()
        },
        onOpenVideo: { [weak self] video in self?.openVideo(video) },
        onRevealVideos: { [weak self] videos in self?.revealVideos(videos) },
        onCopyPaths: { [weak self] videos in self?.copyPaths(videos) },
        onPreviewVideos: { [weak self] videos in self?.previewVideos(videos) },
        thumbnailURL: { [weak self] video in self?.libraryAccessCoordinator?.thumbnailURL(for: video) },
        resolveVideos: { [weak self] videos in
            self?.libraryAccessCoordinator?.resolveVideos(videos) ?? .empty
        },
        resolveVideosInScopes: { [weak self] scopes in
            guard let coordinator = self?.libraryAccessCoordinator else { return .empty }
            return (try? await coordinator.resolveVideos(in: scopes)) ?? .empty
        },
        filePath: { [weak self] video in self?.libraryAccessCoordinator?.displayPath(for: video) },
        offlineSourceName: { [weak self] video in
            self?.libraryAccessCoordinator?.offlineSourceName(for: video)
        },
        onQueryChanged: { [weak self] query, debounceSearch, generation in
            self?.libraryAccessCoordinator?.applyQuery(query, debounceSearch: debounceSearch, generation: generation)
        },
        onCreateSmartCollection: { [weak self] name, rule, completion in
            guard let coordinator = self?.libraryAccessCoordinator else {
                completion(nil)
                return
            }
            coordinator.createSmartCollection(
                name: name,
                rule: rule,
                completion: completion
            )
        },
        onUpdateCollection: { [weak self] id, name, rule, completion in
            guard let coordinator = self?.libraryAccessCoordinator else {
                completion(nil)
                return
            }
            coordinator.updateCollection(
                id: id,
                name: name,
                rule: rule,
                completion: completion
            )
        },
        onDeleteCollection: { [weak self] id, completion in
            guard let coordinator = self?.libraryAccessCoordinator else {
                completion(false)
                return
            }
            coordinator.deleteCollection(
                id: id,
                completion: completion
            )
        },
        onCreateTag: { [weak self] name, parentID in self?.libraryAccessCoordinator?.createTag(name: name, parentID: parentID) },
        onRenameTag: { [weak self] tag, name in self?.libraryAccessCoordinator?.renameTag(tag, name: name) },
        onDeleteTags: { [weak self] tags in self?.deleteTags(tags) },
        onMoveTags: { [weak self] tags, parentID, order in self?.libraryAccessCoordinator?.moveTags(tags, parentID: parentID, sortOrder: order) },
        onSetTagColor: { [weak self] tags, color in self?.libraryAccessCoordinator?.setTagColor(tags, color: color) },
        onMergeTags: { [weak self] sources, target in self?.libraryAccessCoordinator?.mergeTags(sources, into: target) },
        onAssignVideos: { [weak self] tag, videoIDs in self?.libraryAccessCoordinator?.setTagAssignment(tag, videoIDs: videoIDs, enabled: true) },
        onAssignTagID: { [weak self] tagID, videoIDs in self?.libraryAccessCoordinator?.setTagAssignment(tagID: tagID, videoIDs: videoIDs, enabled: true) },
        onApplyTagDraft: { [weak self] creations, assignments, videoIDs, completion in
            guard let coordinator = self?.libraryAccessCoordinator else {
                completion(false)
                return
            }
            coordinator.applyTagDraft(
                creations: creations,
                assignments: assignments,
                videoIDs: videoIDs,
                completion: completion
            )
        },
        loadTagStates: { [weak self] videoIDs, completion in self?.libraryAccessCoordinator?.tagAssignmentStates(videoIDs: videoIDs, completion: completion) }
    )

    private lazy var libraryAccessCoordinator: LibraryAccessCoordinator? = {
        guard let databaseStore else { return nil }
        return LibraryAccessCoordinator(
            database: databaseStore,
            resolveFolderImportMethod: { [weak self] in
                await self?.resolveFolderImportMethod()
            }
        )
    }()

    private lazy var settingsWindowController: NSWindowController = {
        let tabs = SettingsTabViewController(panes: SettingsPane.allCases.map { pane in
            (pane, settingsPaneController(pane))
        })
        let window = NSWindow(contentViewController: tabs)
        window.styleMask = [.titled, .closable]
        window.toolbarStyle = .preference
        window.isReleasedWhenClosed = false
        window.tabbingMode = .disallowed
        window.center()
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(settingsWindowWillClose(_:)),
            name: NSWindow.willCloseNotification,
            object: window
        )
        return NSWindowController(window: window)
    }()

    private func settingsPaneController(_ pane: SettingsPane) -> NSViewController {
        switch pane {
        case .general:
            settingsHostingController(GeneralSettingsView(
                preferences: preferencesStore,
                thumbnailCache: ThumbnailCacheModel(
                    measure: { [weak self] in await self?.libraryAccessCoordinator?.thumbnailCacheSize() },
                    clear: { [weak self] in await self?.libraryAccessCoordinator?.clearThumbnailCache() },
                    directory: { [weak self] in self?.libraryAccessCoordinator?.thumbnailCacheDirectory }
                )
            ))
        case .shortcuts:
            makeShortcutsSettingsController()
        case .importOptions:
            settingsHostingController(ImportSettingsView(preferences: preferencesStore))
        case .privacy:
            settingsHostingController(PrivacySettingsView(
                preferences: preferencesStore,
                setAuthenticationEnabled: { [weak self] enabled in
                    self?.setAuthenticationEnabled(enabled)
                }
            ))
        case .formats:
            settingsHostingController(FormatsSettingsView(
                monitor: FormatExtensionMonitor.shared,
                installer: ProVideoFormatsInstaller.shared,
                open: { NSWorkspace.shared.open($0) }
            ))
        case .updates:
            settingsHostingController(UpdatesSettingsView(updates: updateController))
        }
    }

    private func makeShortcutsSettingsController() -> NSViewController {
        let controller = ShortcutsSettingsViewController(store: shortcutStore) { [unowned self] in
            shortcutBindings()
        }
        shortcutsSettingsController = controller
        return controller
    }

    private func settingsHostingController<Content: View>(_ view: Content) -> NSViewController {
        let controller = NSHostingController(rootView: view)
        controller.sizingOptions = .preferredContentSize
        return controller
    }

    private weak var presentedSettingsWindow: NSWindow?
    private var settingsWasKeyBeforePrivacyHide: Bool?

    override init() {
        let preferencesStore = PreferencesStore()
        self.preferencesStore = preferencesStore
        updateController = AppUpdateController(preferences: preferencesStore)
        lockCoordinator = LockCoordinator(
            isAuthenticationEnabled: preferencesStore.authenticationEnabled
        )

        do {
            databaseStore = try DatabaseStore.makeDefault()
        } catch {
            databaseStore = nil
            AppLogger.database.fault("Database initialization failed with category: \(String(describing: type(of: error)), privacy: .public)")
        }

        super.init()
        registerForPrivacyEvents()
        idleTimer = Timer.scheduledTimer(
            timeInterval: 5,
            target: self,
            selector: #selector(checkIdleLock),
            userInfo: nil,
            repeats: true
        )
    }

    func start() {
        lockCoordinator.onStateChange = { [weak self] state in
            self?.render(lockState: state)
        }
        libraryViewController.sharpThumbnail = { [weak self] video, pixelSize in
            await self?.libraryAccessCoordinator?.sharpThumbnail(for: video, maximumPixelSize: pixelSize)
        }
        libraryViewController.skimmingFrames = { [weak self] video, pixelSize in
            await self?.libraryAccessCoordinator?.skimmingFrames(for: video, pixelSize: pixelSize)
        }
        libraryViewController.captureInfo = { [weak self] video in
            await self?.libraryAccessCoordinator?.captureInfo(for: video)
        }
        libraryViewController.videoCopies = { [weak self] video in
            await self?.libraryAccessCoordinator?.videoCopies(for: video) ?? []
        }
        libraryViewController.onRevealCopy = { [weak self] copy in
            guard let url = self?.libraryAccessCoordinator?.fileURL(for: copy) else { return }
            NSWorkspace.shared.activateFileViewerSelecting([url])
        }
        libraryViewController.onSetPrimaryCopy = { [weak self] copy, completion in
            guard let coordinator = self?.libraryAccessCoordinator else { return completion(false) }
            coordinator.setPrimaryCopy(copy, completion: completion)
        }
        libraryViewController.onRemoveCopy = { [weak self] copy, completion in
            guard let coordinator = self?.libraryAccessCoordinator else { return completion(false) }
            coordinator.removeCopy(copy, completion: completion)
        }
        libraryViewController.countVideos = { [weak self] queries in
            guard let coordinator = self?.libraryAccessCoordinator else { return queries.map { _ in nil } }
            return await coordinator.countVideos(queries)
        }
        libraryViewController.addedFolder = { [weak self] video in
            self?.libraryAccessCoordinator?.addedFolder(for: video)
        }
        libraryViewController.onMergeDuplicates = { [weak self] videoIDs in
            guard let self, lockCoordinator.state == .unlocked,
                  libraryViewController.canMergeAllDuplicateVideos else { return }
            libraryAccessCoordinator?.mergeDuplicateVideos(containing: videoIDs)
        }
        libraryViewController.videoCodecTags = { [weak self] in
            await self?.libraryAccessCoordinator?.videoCodecTags() ?? []
        }
        libraryViewController.recentlyAssignedTagIDs = { [weak self] in
            await self?.libraryAccessCoordinator?.recentlyAssignedTagIDs() ?? []
        }
        libraryViewController.onExportToEditor = { [weak self] scope, format in
            self?.exportToEditor(scope, format: format)
        }
        libraryViewController.onShowFormatsSettings = { [weak self] in
            self?.presentSettings(on: .formats)
        }
        FormatExtensionMonitor.shared.onFormatsBecameReadable = { [weak self] fileExtensions in
            self?.libraryAccessCoordinator?.retryUnreadMedia(fileExtensions: fileExtensions)
        }

        libraryAccessCoordinator?.onVideosChanged = { [weak self] videos, queryGeneration in
            self?.libraryViewController.setVideos(videos, queryGeneration: queryGeneration)
        }
        libraryAccessCoordinator?.onSidebarFilterCountsChanged = { [weak self] counts in
            self?.libraryViewController.setSidebarFilterCounts(counts)
        }
        libraryAccessCoordinator?.onFilterChangedBySystem = { [weak self] filter in
            self?.libraryViewController.setFilterFromSystem(filter)
        }
        libraryAccessCoordinator?.mediaPriorityVideoIDs = { [weak self] in
            self?.libraryViewController.mediaPriorityVideoIDs() ?? []
        }
        libraryAccessCoordinator?.onVideoChanged = { [weak self] video in
            self?.libraryViewController.updateVideo(video)
        }
        libraryAccessCoordinator?.onImportStateChanged = { [weak self] state in
            self?.libraryViewController.setImportState(state)
        }
        libraryAccessCoordinator?.onUndoHistoryChanged = { [weak self] in
            self?.dismissTagDeletionNoticeIfNoLongerUndoable()
        }
        libraryAccessCoordinator?.onScanStateChanged = { [weak self] state in
            self?.libraryViewController.setScanState(state)
        }
        libraryAccessCoordinator?.onTagsChanged = { [weak self] tags in
            guard let self else { return }
            libraryViewController.setTags(tags)
            // Video counts change with every tagging; only the tags themselves change shortcuts.
            let changesCommands = Self.shortcutRelevant(tags) != Self.shortcutRelevant(libraryTags)
            libraryTags = tags
            if changesCommands { shortcutsDidChange() }
        }
        shortcutStore.onChange.append { [weak self] in
            self?.shortcutsDidChange()
        }
        MainMenu.manualCollections = { [weak self] in
            self?.libraryViewController.collectionsToAddSelectionTo ?? []
        }
        libraryViewController.onCreateManualCollection = { [weak self] name, videoIDs, completion in
            guard let coordinator = self?.libraryAccessCoordinator else {
                completion(nil)
                return
            }
            coordinator.createManualCollection(name: name, videoIDs: videoIDs, completion: completion)
        }
        libraryViewController.onAddVideosToCollection = { [weak self] collection, videoIDs in
            self?.addVideos(videoIDs, to: collection)
        }
        libraryViewController.onRemoveVideosFromCollection = { [weak self] collection, videoIDs in
            self?.libraryAccessCoordinator?.removeVideos(videoIDs, fromCollection: collection.id)
        }
        libraryViewController.onGridShortcutKey = { [weak self] event, videoIDs in
            self?.performGridShortcut(event, videoIDs: videoIDs) ?? false
        }
        ShortcutHints.current = { [weak self] action in
            self?.shortcutBindings().shortcut(forAction: action)
        }
        libraryViewController.removeShortcut = { [weak self] in
            self?.shortcutBindings().shortcut(forAction: #selector(MainMenuActions.removeSelectedVideos))
        }
        libraryAccessCoordinator?.onCollectionsChanged = { [weak self] collections in
            self?.libraryViewController.setCollections(collections)
        }
        libraryAccessCoordinator?.onTagAssignmentsChanged = { [weak self] in
            self?.libraryViewController.refreshTagAssignments()
        }
        libraryAccessCoordinator?.onVideoRemovalRestored = { [weak self] videoIDs in
            self?.libraryViewController.showRestoredVideos(videoIDs)
        }
        libraryAccessCoordinator?.onDuplicatesFound = { [weak self] summary in
            self?.showDuplicatesFound(summary)
        }
        libraryAccessCoordinator?.onDuplicatesMerged = { [weak self] _ in
            self?.showDuplicatesMerged()
        }
        libraryAccessCoordinator?.onVideoRemovalUndoDiscarded = { [weak self] in
            self?.libraryViewController.removeVideoRemovalUndoOffer()
        }
        libraryAccessCoordinator?.onError = { [weak self] message in
            self?.libraryViewController.setLibraryError(message)
        }
        libraryAccessCoordinator?.onOperationError = { [weak self] message in
            self?.libraryViewController.setOperationError(message)
        }
        libraryAccessCoordinator?.onOperationStatusChanged = { [weak self] status in
            self?.libraryViewController.setOperationStatus(status)
        }
        libraryAccessCoordinator?.onRelinkingVideosChanged = { [weak self] videoIDs in
            self?.libraryViewController.setRelinkingVideoIDs(videoIDs)
        }

        applyWindowPreferences()
        installMainMenu()
        startUpdates()
        installModifierFlagsMonitor()
        quickLookCoordinator.install(in: windowController.window)
        render(lockState: lockCoordinator.state)
        windowController.placeWindow()
        windowController.window?.makeKeyAndOrderFront(nil)
        libraryAccessCoordinator?.restoreLibrary()
        FormatExtensionMonitor.shared.refresh()
        AppLogger.lifecycle.notice("Application started")
    }

    private func render(lockState: LockState) {
        switch lockState {
        case .unlocked:
            stopTouchID()
            lockHostingController = nil
            lockScreenMode = .touchID
            passwordRejections = 0
            windowController.setRootViewController(libraryViewController)
        case .locked, .authenticating, .failed:
            settingsWasKeyBeforePrivacyHide = nil
            presentedSettingsWindow?.close()
            libraryViewController.setPresetShortcutHintsVisible(false)
            libraryViewController.hideSearchSuggestions()
            quickLookCoordinator.close()
            if !lockCoordinator.canUseTouchID {
                stopTouchID()
                lockScreenMode = .password
            } else if touchIDContext == nil, lockScreenMode == .touchID {
                touchIDContext = LAContext()
            }
            showLockView()
            // After this state change has finished rendering, and after a resign has settled.
            waitForTouchIDAfterUpdate()
        }
    }

    private func showLockView() {
        let view = LockView(
            mode: lockScreenMode,
            touchIDContext: touchIDContext,
            isVerifying: lockCoordinator.state == .authenticating,
            passwordRejections: passwordRejections,
            usePassword: { [weak self] in self?.showPasswordField() },
            submitPassword: { [weak self] password in self?.unlock(withPassword: password) },
            cancelPassword: lockCoordinator.canUseTouchID
                ? { [weak self] in self?.returnToTouchID() }
                : nil
        )
        if let lockHostingController {
            lockHostingController.rootView = view
        } else {
            let controller = NSHostingController(rootView: view)
            lockHostingController = controller
            windowController.setRootViewController(controller)
        }
    }

    /// Like Passwords: while the lock screen is in front, Touch ID waits in the screen itself, so
    /// people only touch the sensor. It stops when the app goes to the background and starts
    /// again when the app is back in front.
    private func waitForTouchIDIfLockScreenIsInFront() {
        guard lockCoordinator.state == .locked || lockCoordinator.state == .failed,
              lockScreenMode == .touchID,
              NSApp.isActive,
              let window = windowController.window,
              window.isKeyWindow,
              !window.isMiniaturized,
              let context = touchIDContext,
              touchIDWaitContext !== context else { return }
        touchIDWaitContext = context

        Task { @MainActor [weak self] in
            guard let self else { return }
            let outcome = await lockCoordinator.unlockWithTouchID(in: context)
            if touchIDWaitContext === context { touchIDWaitContext = nil }
            // Stopped or replaced while waiting: whoever did that decides what comes next.
            guard touchIDContext === context else { return }
            switch outcome {
            case .succeeded:
                touchIDInterruptionsInFront = 0
            case .notRecognized:
                touchIDInterruptionsInFront = 0
                replaceTouchIDContext()
                waitForTouchIDAfterUpdate()
            case .interrupted:
                // Usually the app went to the background; coming back starts a new wait. If it
                // is still in front, try once more instead of leaving only the password.
                replaceTouchIDContext()
                touchIDInterruptionsInFront += 1
                if touchIDInterruptionsInFront <= 1 { waitForTouchIDAfterUpdate() }
            }
        }
    }

    /// Use Password…: the screen turns into a password field, and Touch ID stops.
    private func showPasswordField() {
        stopTouchID()
        lockScreenMode = .password
        showLockView()
    }

    /// Escape in the password field goes back to Touch ID.
    private func returnToTouchID() {
        guard lockCoordinator.state != .authenticating, lockCoordinator.canUseTouchID else { return }
        lockScreenMode = .touchID
        replaceTouchIDContext()
        waitForTouchIDAfterUpdate()
    }

    /// The Touch ID view for a new context exists only after the lock screen's next update, and
    /// Touch ID must not be requested before it does, or macOS shows its dialog instead.
    private func waitForTouchIDAfterUpdate() {
        DispatchQueue.main.async { [weak self] in self?.waitForTouchIDIfLockScreenIsInFront() }
    }

    private func unlock(withPassword password: String) {
        Task { @MainActor [weak self] in
            guard let self else { return }
            let accepted = await lockCoordinator.unlock(withPassword: password)
            guard !accepted, lockCoordinator.state == .failed else { return }
            passwordRejections += 1
            showLockView()
        }
    }

    /// Ends the current Touch ID wait and shows a fresh one that hasn't started yet.
    private func replaceTouchIDContext() {
        guard lockCoordinator.state != .unlocked else { return }
        stopTouchID()
        if !lockCoordinator.canUseTouchID {
            // Locked out after too many tries, for example: the password is what's left.
            lockScreenMode = .password
        } else if lockScreenMode == .touchID {
            touchIDContext = LAContext()
        }
        showLockView()
    }

    private func stopTouchID() {
        touchIDContext?.invalidate()
        touchIDContext = nil
    }

    @objc private func enableNativeFieldUndo(_ notification: Notification) {
        let editor = notification.userInfo?["NSFieldEditor"] as? NSTextView
            ?? (notification.object as? NSTextField)?.currentEditor() as? NSTextView
        editor?.allowsUndo = true
    }

    private func registerForPrivacyEvents() {
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(enableNativeFieldUndo(_:)),
            name: NSControl.textDidBeginEditingNotification,
            object: nil
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(applicationWillResignActive),
            name: NSApplication.willResignActiveNotification,
            object: nil
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(windowDidResignKey),
            name: NSWindow.didResignKeyNotification,
            object: windowController.window
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(windowDidBecomeKey),
            name: NSWindow.didBecomeKeyNotification,
            object: windowController.window
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(applicationDidBecomeActive),
            name: NSApplication.didBecomeActiveNotification,
            object: nil
        )
        NSWorkspace.shared.notificationCenter.addObserver(
            self,
            selector: #selector(workspaceRequiresLock),
            name: NSWorkspace.sessionDidResignActiveNotification,
            object: nil
        )
        NSWorkspace.shared.notificationCenter.addObserver(
            self,
            selector: #selector(workspaceApplicationDidTerminate(_:)),
            name: NSWorkspace.didTerminateApplicationNotification,
            object: nil
        )
        NSWorkspace.shared.notificationCenter.addObserver(
            self,
            selector: #selector(workspaceRequiresLock),
            name: NSWorkspace.screensDidSleepNotification,
            object: nil
        )
        NSWorkspace.shared.notificationCenter.addObserver(
            self,
            selector: #selector(workspaceVolumeAvailabilityChanged(_:)),
            name: NSWorkspace.didMountNotification,
            object: nil
        )
        NSWorkspace.shared.notificationCenter.addObserver(
            self,
            selector: #selector(workspaceVolumeAvailabilityChanged(_:)),
            name: NSWorkspace.didUnmountNotification,
            object: nil
        )
    }

    @objc private func applicationWillResignActive() {
        libraryViewController.setPresetShortcutHintsVisible(false)
        guard lockCoordinator.isAuthenticationEnabled else { return }
        touchIDInterruptionsInFront = 0
        if lockHostingController != nil, touchIDWaitContext != nil { replaceTouchIDContext() }
        if let settings = presentedSettingsWindow, settings.isVisible, !settings.isMiniaturized {
            settingsWasKeyBeforePrivacyHide = settings.isKeyWindow
            settings.orderOut(nil)
        }
        installPrivacyShield()
        if preferencesStore.idleLockInterval == .immediately,
           lockCoordinator.state == .unlocked {
            lockCoordinator.lock()
        }
    }

    /// Installer quitting may have installed Pro Video Formats; the Formats pane shows it right away.
    @objc private func workspaceApplicationDidTerminate(_ notification: Notification) {
        let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
        guard app?.bundleIdentifier == "com.apple.installer" else { return }
        FormatExtensionMonitor.shared.refresh()
    }

    @objc private func applicationDidBecomeActive() {
        render(lockState: lockCoordinator.state)
        removePrivacyShield()
        FormatExtensionMonitor.shared.refresh()
        guard let settingsWasKey = settingsWasKeyBeforePrivacyHide else { return }
        settingsWasKeyBeforePrivacyHide = nil
        guard lockCoordinator.state == .unlocked, let settings = presentedSettingsWindow else { return }
        if !settingsWasKey, let library = windowController.window, library.isKeyWindow {
            settings.order(.below, relativeTo: library.windowNumber)
        } else {
            settings.makeKeyAndOrderFront(nil)
        }
    }

    @objc private func settingsWindowWillClose(_ notification: Notification) {
        settingsWasKeyBeforePrivacyHide = nil
        presentedSettingsWindow = nil
    }

    @objc private func windowDidResignKey() {
        libraryViewController.setPresetShortcutHintsVisible(false)
    }

    @objc private func windowDidBecomeKey() {
        waitForTouchIDIfLockScreenIsInFront()
    }

    private func installModifierFlagsMonitor() {
        guard modifierFlagsMonitor == nil else { return }
        modifierFlagsMonitor = NSEvent.addLocalMonitorForEvents(matching: .flagsChanged) {
            [weak self] event in
            guard let self else { return event }
            // Only ⌘ alone: with ⌥ added, the number keys focus a pane instead of choosing a preset.
            let onlyCommandIsPressed = event.modifierFlags
                .intersection([.command, .option, .control, .shift]) == [.command]
            libraryViewController.setPresetShortcutHintsVisible(onlyCommandIsPressed)
            return event
        }
    }

    @objc private func workspaceRequiresLock() {
        guard lockCoordinator.isAuthenticationEnabled else { return }
        installPrivacyShield()
        lockCoordinator.lock()
    }

    @objc private func workspaceVolumeAvailabilityChanged(_ notification: Notification) {
        libraryAccessCoordinator?.refreshVolumeAvailability(
            interruptMediaProcessing: notification.name == NSWorkspace.didUnmountNotification
        )
    }

    @objc private func checkIdleLock() {
        guard lockCoordinator.isAuthenticationEnabled,
              lockCoordinator.state == .unlocked else { return }
        let interval = preferencesStore.idleLockInterval
        guard interval != .never, interval != .immediately else { return }
        guard let idleSeconds = systemIdleSeconds() else { return }
        if idleSeconds >= Double(interval.rawValue) { lockCoordinator.lock() }
    }

    private func systemIdleSeconds() -> TimeInterval? {
        Self.userActivityEventTypes.lazy
            .map {
                CGEventSource.secondsSinceLastEventType(
                    .combinedSessionState,
                    eventType: $0
                )
            }
            .filter { $0.isFinite && $0 >= 0 }
            .min()
    }

    private func startUpdates() {
        libraryViewController.setSidebarBottomAccessory(updateStatusView)
        updateStatusView.onInstall = { [weak self] in
            self?.updateController.installUpdate()
        }
        updateController.onShowLibraryWindow = { [weak self] in
            self?.showLibraryWindow()
        }
        updateController.onStatusChange = { [weak self] status in
            self?.updateStatusView.render(status)
            // Retitle the update item even while the app menu is open.
            NSApp.mainMenu?.items.first?.submenu?.update()
        }
        updateController.start()
    }

    /// The app menu's update item, which installs instead once an update is ready to relaunch
    /// and reports progress while the updater is busy.
    @objc func checkForUpdates() {
        guard lockCoordinator.state == .unlocked else { return }
        switch updateController.status.menuCommand {
        case .checkForUpdates: updateController.checkForUpdates()
        case .relaunchToInstall: updateController.installUpdate()
        case .checking, .downloading, .preparing, .installing: break
        }
    }

    @objc func showSettings() {
        presentSettings(on: nil)
    }

    /// Opens Settings, on `pane` if given, else on the pane last viewed.
    private func presentSettings(on pane: SettingsPane?) {
        guard lockCoordinator.state == .unlocked else { return }
        if let pane {
            (settingsWindowController.contentViewController as? SettingsTabViewController)?.select(pane)
        }
        settingsWasKeyBeforePrivacyHide = nil
        let controller = settingsWindowController
        presentedSettingsWindow = controller.window
        controller.window?.level = windowController.window?.level ?? .normal
        controller.showWindow(nil)
        controller.window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    @objc func showAbout() {
        let version = AppConfiguration.version
        let centered = NSMutableParagraphStyle()
        centered.alignment = .center
        let font = NSFont.systemFont(ofSize: NSFont.smallSystemFontSize)
        let credits = NSMutableAttributedString(
            string: String(localized: .aboutLocalReadOnly) + "\n",
            attributes: [.font: font, .foregroundColor: NSColor.secondaryLabelColor, .paragraphStyle: centered]
        )
        credits.append(NSAttributedString(
            string: String(localized: .menuHelpSupport(AppConfiguration.displayName)),
            attributes: [.font: font, .link: AppLinks.support(), .paragraphStyle: centered]
        ))
        var options: [NSApplication.AboutPanelOptionKey: Any] = [.credits: credits]
        if let displayVersion = version.displayVersion { options[.applicationVersion] = displayVersion }
        if let build = version.build { options[.version] = build }
        NSApp.orderFrontStandardAboutPanel(options: options)
        NSApp.activate(ignoringOtherApps: true)
    }

    @objc func openWebsite() {
        NSWorkspace.shared.open(AppLinks.website())
    }

    @objc func reportIssue() {
        NSWorkspace.shared.open(AppLinks.issues)
    }

    @objc func openSupportPage() {
        NSWorkspace.shared.open(AppLinks.support())
    }

    @objc func showLibraryWindow() {
        windowController.showWindow(nil)
        guard let window = windowController.window else { return }
        if window.isMiniaturized { window.deminiaturize(nil) }
        window.makeKeyAndOrderFront(nil)
    }

    @objc func importVideos() {
        guard lockCoordinator.state == .unlocked else { return }
        guard let libraryAccessCoordinator else {
            libraryViewController.setLibraryError(String(localized: .errorDatabaseUnavailable))
            return
        }
        libraryAccessCoordinator.importVideos()
    }

    @objc func scanForNewVideos() {
        guard lockCoordinator.state == .unlocked,
              libraryViewController.canScanForNewVideos else { return }
        libraryAccessCoordinator?.scanForNewVideos()
    }

    @objc func findDuplicateVideos() {
        guard lockCoordinator.state == .unlocked,
              libraryViewController.canFindDuplicateVideos else { return }
        libraryAccessCoordinator?.findDuplicateVideos()
    }

    @objc func mergeAllDuplicateVideos() {
        guard lockCoordinator.state == .unlocked,
              libraryViewController.canMergeAllDuplicateVideos else { return }
        libraryAccessCoordinator?.mergeDuplicateVideos()
    }

    private func showDuplicatesFound(_ summary: DuplicateVideoSummary) {
        guard lockCoordinator.state == .unlocked, let window = windowController.window else { return }
        let unchecked = summary.uncheckedCount > 0
            ? String(
                localized: "duplicates.unchecked",
                defaultValue: "Not compared yet: \(summary.uncheckedCount). Connect their drives and look again."
            )
            : nil
        guard summary.groups.isEmpty == false else {
            _ = TransientNotice.show(
                in: window,
                title: String(localized: "duplicates.none", defaultValue: "No Duplicate Videos"),
                detail: unchecked
            )
            return
        }
        libraryViewController.navigateToPreset(.duplicates)
        _ = TransientNotice.show(
            in: window,
            title: String(
                localized: "duplicates.found",
                defaultValue: "Found \(summary.videoCount) Duplicate Videos"
            ),
            detail: unchecked
        )
    }

    private func showDuplicatesMerged() {
        guard lockCoordinator.state == .unlocked, let window = windowController.window else { return }
        _ = TransientNotice.show(
            in: window,
            title: String(localized: "duplicates.merged", defaultValue: "Merged Duplicates"),
            action: TransientNotice.Action(title: String(localized: .actionUndo)) { [weak self] in
                self?.libraryAccessCoordinator?.undoLatestDuplicateMerge()
            }
        )
    }

    private func resolveFolderImportMethod() async -> FolderImportMethod? {
        switch preferencesStore.folderImportPreference {
        case .direct:
            return .direct
        case .folderTags:
            return .folderTags(
                includeSelectedRoot: preferencesStore.includeSelectedFolderAsRootTag
            )
        case .ask:
            guard let window = windowController.window else { return nil }
            guard let decision = await folderImportMethodPresenter.present(
                on: window,
                includeSelectedRootByDefault: preferencesStore.includeSelectedFolderAsRootTag
            ) else {
                return nil
            }
            if decision.remember {
                switch decision.method {
                case .direct:
                    preferencesStore.folderImportPreference = .direct
                case let .folderTags(includeSelectedRoot):
                    preferencesStore.folderImportPreference = .folderTags
                    preferencesStore.includeSelectedFolderAsRootTag = includeSelectedRoot
                }
            }
            return decision.method
        }
    }

    /// Tags are deleted without asking; the notice offers the undo, and goes away once that undo no longer applies.
    private func deleteTags(_ tags: [TagRecord]) {
        guard let coordinator = libraryAccessCoordinator, let firstTag = tags.first else { return }
        coordinator.deleteTags(tags) { [weak self, weak coordinator] undoID in
            guard let self, let window = windowController.window else { return }
            let title = tags.count == 1
                ? String(localized: "tag.deleted.single", defaultValue: "Deleted “\(firstTag.name)”")
                : String(localized: "tag.deleted.multiple", defaultValue: "Deleted \(tags.count) Tags")
            let notice = TransientNotice.show(
                in: window,
                title: title,
                action: TransientNotice.Action(title: String(localized: .actionUndo)) {
                    coordinator?.undoTagMutation(undoID)
                }
            )
            tagDeletionNotice = (undoID, notice)
        }
    }

    private func dismissTagDeletionNoticeIfNoLongerUndoable() {
        guard let pending = tagDeletionNotice,
              libraryAccessCoordinator?.isLatestUndoableTagMutation(pending.undoID) != true else { return }
        TransientNotice.dismiss(pending.notice)
        tagDeletionNotice = nil
    }

    @objc func undoLastMutation() {
        guard lockCoordinator.state == .unlocked else { return }
        LibraryUndoRouting.perform(
            editingText: activeTextEditor != nil,
            textUndo: activeTextEditor?.undoManager,
            isLibraryKey: NSApp.keyWindow === windowController.window
        ) { [weak self] in
            self?.libraryAccessCoordinator?.undoLastMutation()
        }
    }

    private var activeTextEditor: NSTextView? {
        guard let editor = NSApp.keyWindow?.firstResponder as? NSTextView,
              editor.isEditable else { return nil }
        return editor
    }

    /// The library window is in front, unlocked, and its library loaded.
    private var libraryCommandsAvailable: Bool {
        lockCoordinator.state == .unlocked
            && NSApp.keyWindow === windowController.window
            && libraryViewController.canNavigateLibraryPresets
    }

    @objc func toggleLibrarySidebar() {
        guard libraryCommandsAvailable else { return }
        libraryViewController.toggleSidebar()
    }

    @objc func toggleLibraryInspector() {
        guard libraryCommandsAvailable else { return }
        libraryViewController.toggleInspector()
    }

    /// Focus commands also bring the library window forward, for example from the Settings window.
    private var libraryFocusAvailable: Bool {
        lockCoordinator.state == .unlocked && libraryViewController.canNavigateLibraryPresets
    }

    @objc func focusLibrarySidebar() {
        guard libraryFocusAvailable else { return }
        showLibraryWindow()
        libraryViewController.focusSidebar()
    }

    @objc func focusVideoGrid() {
        guard libraryFocusAvailable, libraryViewController.canFocusVideoGrid else { return }
        showLibraryWindow()
        libraryViewController.focusVideoGrid()
    }

    /// Control-Tab moves between controls in other windows such as Settings, so pane focus answers only
    /// while the library window is in front.
    private var paneFocusAvailable: Bool {
        libraryFocusAvailable && windowController.window?.isKeyWindow == true
            && libraryViewController.focusablePanes.isEmpty == false
    }

    @objc func focusNextPane() {
        guard paneFocusAvailable else { return }
        libraryViewController.focusNeighborPane(forward: true)
    }

    @objc func focusPreviousPane() {
        guard paneFocusAvailable else { return }
        libraryViewController.focusNeighborPane(forward: false)
    }

    @objc func toggleFloatOnTop() {
        preferencesStore.floatsMainWindowOnTop.toggle()
    }

    /// Appearance, Float on Top and Skimming take effect at launch, before the window shows, and whenever they change.
    private func applyWindowPreferences() {
        preferencesStore.$appearance
            .sink { appearance in NSApp.appearance = appearance.nsAppearance }
            .store(in: &preferenceSubscriptions)
        preferencesStore.$floatsMainWindowOnTop
            .sink { [weak self] floats in
                guard let self else { return }
                windowController.floatsOnTop = floats
                // Settings and Quick Look opened from a floating window stay in front of it.
                presentedSettingsWindow?.level = windowController.window?.level ?? .normal
                quickLookCoordinator.followHostWindowLevel()
            }
            .store(in: &preferenceSubscriptions)
        preferencesStore.$skimmingEnabled
            .sink { [weak self] enabled in self?.libraryViewController.skimsVideos = enabled }
            .store(in: &preferenceSubscriptions)
    }

    @objc func zoomInThumbnails() {
        guard libraryCommandsAvailable else { return }
        libraryViewController.zoomIn()
    }

    @objc func zoomOutThumbnails() {
        guard libraryCommandsAvailable else { return }
        libraryViewController.zoomOut()
    }

    @objc func resetThumbnailSize() {
        guard libraryCommandsAvailable else { return }
        libraryViewController.resetZoom()
    }

    @objc func toggleAspectRatioGrid() {
        guard libraryCommandsAvailable else { return }
        libraryViewController.toggleAspectRatioGrid()
    }

    @objc func toggleFileNames() {
        guard libraryCommandsAvailable else { return }
        libraryViewController.toggleFileNames()
    }

    @objc func toggleSkimming() {
        preferencesStore.skimmingEnabled.toggle()
    }

    @objc func sortVideosBy(_ sender: NSMenuItem) {
        chooseArrangement(sender)
    }

    @objc func setVideoSortDirection(_ sender: NSMenuItem) {
        chooseArrangement(sender)
    }

    @objc func groupVideosBy(_ sender: NSMenuItem) {
        chooseArrangement(sender)
    }

    @objc func setVideoGroupingDirection(_ sender: NSMenuItem) {
        chooseArrangement(sender)
    }

    private func chooseArrangement(_ item: NSMenuItem) {
        guard libraryCommandsAvailable else { return }
        libraryViewController.chooseArrangement(item)
    }

    @objc func expandAllGroups() {
        guard libraryCommandsAvailable else { return }
        libraryViewController.setAllGroupsExpanded(true)
    }

    @objc func collapseAllGroups() {
        guard libraryCommandsAvailable else { return }
        libraryViewController.setAllGroupsExpanded(false)
    }

    @objc func saveAsSmartCollection() {
        guard libraryCommandsAvailable, databaseStore != nil else { return }
        libraryViewController.saveAsSmartCollection()
    }

    @objc func openSelectedVideos() {
        guard libraryCommandsAvailable else { return }
        libraryViewController.openSelectedVideos()
    }

    @objc func quickLookSelectedVideos() {
        guard lockCoordinator.state == .unlocked else { return }
        if quickLookCoordinator.isVisible {
            quickLookCoordinator.close()
            return
        }
        guard libraryCommandsAvailable else { return }
        libraryViewController.quickLookSelectedVideos()
    }

    @objc func revealSelectedVideos() {
        guard libraryCommandsAvailable else { return }
        libraryViewController.revealSelectedVideos()
    }

    @objc func copySelectedVideoPaths() {
        guard libraryCommandsAvailable else { return }
        libraryViewController.copySelectedVideoPaths()
    }

    @objc func copySelectedVideoFilenames() {
        guard libraryCommandsAvailable else { return }
        libraryViewController.copySelectedVideoFilenames()
    }

    @objc func addTagsToSelectedVideos() {
        guard libraryCommandsAvailable else { return }
        libraryViewController.focusTagInputForSelection()
    }

    @objc func exportSelectedVideosToEditor(_ sender: NSMenuItem) {
        guard libraryCommandsAvailable,
              let choice = sender.representedObject as? NLEExportMenuChoice else { return }
        libraryViewController.exportSelectedVideos(format: choice.format)
    }

    @objc func removeSelectedVideos() {
        guard libraryCommandsAvailable, activeTextEditor == nil else { return }
        libraryViewController.removeSelectedVideos()
    }

    @objc func createRootTag() {
        guard lockCoordinator.state == .unlocked else { return }
        libraryViewController.beginCreatingRootTag()
    }

    @objc func newCollection() {
        guard libraryCommandsAvailable, databaseStore != nil else { return }
        libraryViewController.createCollection()
    }

    @objc func addSelectedVideosToCollection(_ sender: NSMenuItem) {
        guard libraryCommandsAvailable, let collectionID = sender.representedObject as? String else { return }
        libraryViewController.addSelectedVideos(toCollectionID: collectionID)
    }

    @objc func removeSelectedVideosFromCollection() {
        guard libraryCommandsAvailable else { return }
        libraryViewController.removeSelectedVideosFromCollection()
    }

    private func addVideos(_ videoIDs: [String], to collection: CollectionRecord) {
        libraryAccessCoordinator?.addVideos(videoIDs, toCollection: collection.id) { [weak self] outcome in
            guard let self, lockCoordinator.state == .unlocked,
                  let window = windowController.window else { return }
            let title: String
            switch outcome {
            case let .added(added) where added.count == 1:
                title = String(localized: "collection.added.single", defaultValue: "Added to “\(collection.name)”")
            case let .added(added):
                title = String(localized: "collection.added.multiple", defaultValue: "Added \(added.count) videos to “\(collection.name)”")
            case .alreadyIn:
                title = String(localized: "collection.alreadyIn", defaultValue: "Already in “\(collection.name)”")
            case .failed:
                return
            }
            _ = TransientNotice.show(in: window, title: title)
        }
    }

    @objc func focusFilenameSearch() {
        guard lockCoordinator.state == .unlocked else { return }
        libraryViewController.focusFilenameSearch()
    }

    @objc func presentAddFilterMenu() {
        guard lockCoordinator.state == .unlocked else { return }
        libraryViewController.presentAddFilterMenu()
    }

    @objc func presentAddSortMenu() {
        guard lockCoordinator.state == .unlocked else { return }
        libraryViewController.presentAddSortMenu()
    }

    @objc func presentAddGroupingMenu() {
        guard lockCoordinator.state == .unlocked else { return }
        libraryViewController.presentAddGroupingMenu()
    }

    @objc func changeTagRelationship() {
        guard lockCoordinator.state == .unlocked else { return }
        libraryViewController.changeTagRelationship()
    }

    @objc func changeMatchCondition() {
        guard lockCoordinator.state == .unlocked else { return }
        libraryViewController.changeMatchCondition()
    }

    @objc func editFilterCondition() {
        guard lockCoordinator.state == .unlocked else { return }
        libraryViewController.editFilterCondition()
    }

    @objc func removeFilterCondition() {
        guard lockCoordinator.state == .unlocked else { return }
        libraryViewController.removeFilterCondition()
    }

    @objc func clearSearchFiltersAndSort() {
        guard lockCoordinator.state == .unlocked else { return }
        libraryViewController.clearSearchFiltersAndSort()
    }

    @objc func showAllVideos() {
        libraryViewController.navigateToPreset(.all)
    }

    @objc func showUntaggedVideos() {
        libraryViewController.navigateToPreset(.untagged)
    }

    @objc func showRecentVideos() {
        libraryViewController.navigateToPreset(.recent)
    }

    @objc func showUnavailableVideos() {
        libraryViewController.navigateToPreset(.unavailable)
    }

    private func openVideo(_ video: VideoRecord) {
        guard let url = libraryAccessCoordinator?.fileURL(for: video) else { return }
        NSWorkspace.shared.open(url)
    }

    private func revealVideos(_ videos: [VideoRecord]) {
        let urls = videos.compactMap { libraryAccessCoordinator?.fileURL(for: $0) }
        guard urls.isEmpty == false else { return }
        NSWorkspace.shared.activateFileViewerSelecting(urls)
    }

    private func exportToEditor(_ scope: VideoScope, format: NLEExportFormat) {
        guard lockCoordinator.state == .unlocked,
              let coordinator = libraryAccessCoordinator,
              let window = windowController.window else { return }
        let name = EditorExportPresenter.defaultName(for: scope)
        coordinator.nleExportPlan(for: scope, name: name) { [weak self] plan in
            guard let self else { return }
            guard let plan else {
                TransientNotice.show(in: window, title: String(localized: .exportEditorFailedTitle))
                return
            }
            self.editorExportPresenter.present(plan, format: format, on: window)
        }
    }

    /// One path per line when several videos are selected, as Finder copies them.
    private func copyPaths(_ videos: [VideoRecord]) {
        let paths = videos.compactMap { libraryAccessCoordinator?.fileURL(for: $0)?.path }
        guard paths.isEmpty == false else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(paths.joined(separator: "\n"), forType: .string)
    }

    private func previewVideos(_ videos: [VideoRecord]) {
        let urls = videos.compactMap { libraryAccessCoordinator?.fileURL(for: $0) }
        quickLookCoordinator.toggle(urls: urls)
    }

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        let libraryIsKey = NSApp.keyWindow === windowController.window
        if menuItem.action == #selector(importVideos) {
            return lockCoordinator.state == .unlocked && libraryIsKey && databaseStore != nil
        }
        if menuItem.action == #selector(scanForNewVideos) {
            return lockCoordinator.state == .unlocked && libraryIsKey
                && databaseStore != nil
                && libraryViewController.canScanForNewVideos
        }
        if menuItem.action == #selector(findDuplicateVideos) {
            return lockCoordinator.state == .unlocked && libraryIsKey
                && databaseStore != nil
                && libraryViewController.canFindDuplicateVideos
        }
        if menuItem.action == #selector(mergeAllDuplicateVideos) {
            return lockCoordinator.state == .unlocked && libraryIsKey
                && databaseStore != nil
                && libraryViewController.canMergeAllDuplicateVideos
        }
        if menuItem.action == #selector(undoLastMutation) {
            guard lockCoordinator.state == .unlocked else { return false }
            if let editor = activeTextEditor {
                menuItem.title = String(localized: "menu.undoTyping", defaultValue: "Undo Typing")
                return editor.undoManager?.canUndo == true
            }
            menuItem.title = String(localized: .menuUndoLastAction)
            return NSApp.keyWindow === windowController.window
                && libraryAccessCoordinator?.canUndoLastMutation == true
        }
        switch menuItem.action {
        case #selector(toggleLibrarySidebar):
            menuItem.title = libraryViewController.isSidebarCollapsed
                ? String(localized: "menu.view.showSidebar", defaultValue: "Show Sidebar")
                : String(localized: "menu.view.hideSidebar", defaultValue: "Hide Sidebar")
            return libraryCommandsAvailable
        case #selector(toggleLibraryInspector):
            menuItem.title = libraryViewController.isInspectorCollapsed
                ? String(localized: "menu.view.showInspector", defaultValue: "Show Inspector")
                : String(localized: "menu.view.hideInspector", defaultValue: "Hide Inspector")
            return libraryCommandsAvailable
        case #selector(focusLibrarySidebar):
            return libraryFocusAvailable
        case #selector(focusVideoGrid):
            return libraryFocusAvailable && libraryViewController.canFocusVideoGrid
        case #selector(focusNextPane), #selector(focusPreviousPane):
            return paneFocusAvailable
        case #selector(toggleFloatOnTop):
            menuItem.state = preferencesStore.floatsMainWindowOnTop ? .on : .off
            return true
        case #selector(zoomInThumbnails):
            return libraryCommandsAvailable && libraryViewController.canZoomIn
        case #selector(zoomOutThumbnails):
            return libraryCommandsAvailable && libraryViewController.canZoomOut
        case #selector(resetThumbnailSize):
            return libraryCommandsAvailable && libraryViewController.canResetZoom
        case #selector(toggleAspectRatioGrid):
            menuItem.state = libraryViewController.showsAspectRatioGrid ? .on : .off
            return libraryCommandsAvailable
        case #selector(toggleFileNames):
            menuItem.state = libraryViewController.showsFileNames ? .on : .off
            return libraryCommandsAvailable
        case #selector(toggleSkimming):
            menuItem.state = preferencesStore.skimmingEnabled ? .on : .off
            return true
        case #selector(sortVideosBy(_:)), #selector(setVideoSortDirection(_:)),
             #selector(groupVideosBy(_:)), #selector(setVideoGroupingDirection(_:)):
            let state = libraryCommandsAvailable ? libraryViewController.arrangementState : nil
            return ArrangementMenu.validate(menuItem, state: state)
        case #selector(expandAllGroups):
            return libraryCommandsAvailable && libraryViewController.canExpandAllGroups
        case #selector(collapseAllGroups):
            return libraryCommandsAvailable && libraryViewController.canCollapseAllGroups
        case #selector(saveAsSmartCollection):
            return libraryCommandsAvailable && databaseStore != nil
                && libraryViewController.canSaveAsSmartCollection
        case #selector(openSelectedVideos), #selector(revealSelectedVideos),
             #selector(copySelectedVideoPaths):
            return libraryCommandsAvailable && libraryViewController.selectedVideosThatCanBeOpened.isEmpty == false
        case #selector(copySelectedVideoFilenames):
            return libraryCommandsAvailable && libraryViewController.hasSelectedVideos
        case #selector(exportSelectedVideosToEditor(_:)):
            return libraryCommandsAvailable && libraryViewController.selectedVideosThatCanBeExported.isEmpty == false
        case #selector(quickLookSelectedVideos):
            guard lockCoordinator.state == .unlocked else { return false }
            return quickLookCoordinator.isVisible
                || (libraryCommandsAvailable && libraryViewController.canQuickLookSelectedVideos)
        case #selector(addTagsToSelectedVideos):
            return libraryCommandsAvailable && libraryViewController.canFocusTagInputForSelection
        case #selector(newCollection):
            menuItem.title = menuItem.keyEquivalent.isEmpty
                ? String(localized: "collection.new", defaultValue: "New Collection")
                : libraryViewController.newCollectionTitle
            return libraryCommandsAvailable && databaseStore != nil && libraryViewController.canCreateCollection
        case #selector(addSelectedVideosToCollection(_:)):
            return libraryCommandsAvailable && libraryViewController.hasSelectedVideos
        case #selector(removeSelectedVideosFromCollection):
            return libraryCommandsAvailable && libraryViewController.canRemoveSelectedVideosFromCollection
        case #selector(removeSelectedVideos):
            if let title = libraryViewController.removeSelectedVideosTitle {
                menuItem.title = title
            }
            // Command-Delete edits text in a text field, and deletes tags when the sidebar has focus.
            return libraryCommandsAvailable && activeTextEditor == nil
                && libraryViewController.canRemoveSelectedVideos
        default:
            break
        }
        if menuItem.action == #selector(createRootTag) {
            return lockCoordinator.state == .unlocked && libraryIsKey
                && databaseStore != nil
                && libraryViewController.canBeginCreatingRootTag
        }
        if menuItem.action == #selector(focusFilenameSearch) {
            return lockCoordinator.state == .unlocked && libraryIsKey
                && databaseStore != nil
                && libraryViewController.canFocusFilenameSearch
        }
        let ruleCommands: [Selector: Bool] = [
            #selector(presentAddFilterMenu): libraryViewController.canUseRuleCommands,
            #selector(presentAddSortMenu): libraryViewController.canAddSort,
            #selector(presentAddGroupingMenu): libraryViewController.canUseRuleCommands,
            #selector(changeTagRelationship): libraryViewController.canChangeTagRelationship,
            #selector(changeMatchCondition): libraryViewController.canChangeMatchCondition,
            #selector(editFilterCondition): libraryViewController.canEditFilterCondition,
            #selector(removeFilterCondition): libraryViewController.canRemoveFilterCondition,
            #selector(clearSearchFiltersAndSort): libraryViewController.canClearSearchFiltersAndSort,
        ]
        if let action = menuItem.action, let available = ruleCommands[action] {
            // A filter editor's popover can have the keyboard; its commands still apply to the library.
            let libraryOrEditorIsKey = libraryIsKey
                || (libraryViewController.isEditingFilterCondition && NSApp.keyWindow?.parent === windowController.window)
            return lockCoordinator.state == .unlocked && libraryOrEditorIsKey
                && databaseStore != nil
                && available
        }
        let presets: [Selector: LibraryFilter] = [
            #selector(showAllVideos): .all,
            #selector(showRecentVideos): .recent,
            #selector(showUntaggedVideos): .untagged,
            #selector(showUnavailableVideos): .unavailable,
        ]
        if let action = menuItem.action, let preset = presets[action] {
            return lockCoordinator.state == .unlocked && libraryIsKey
                && databaseStore != nil
                && libraryViewController.canNavigateToPreset(preset)
        }
        if menuItem.action == #selector(checkForUpdates) {
            let unlocked = lockCoordinator.state == .unlocked
            menuItem.title = updateController.menuTitle
            return unlocked && updateController.canPerformMenuCommand
        }
        if menuItem.action == #selector(showSettings) {
            return lockCoordinator.state == .unlocked
        }
        return true
    }

    private func setAuthenticationEnabled(_ enabled: Bool) {
        Task {
            let accepted = await lockCoordinator.setAuthenticationEnabled(enabled)
            if accepted {
                preferencesStore.setAuthenticationEnabled(enabled)
                AppLogger.security.notice("Authentication preference changed: \(enabled, privacy: .public)")
            }
        }
    }

    private func installMainMenu() {
        let mainMenu = MainMenu.make(
            target: self,
            includesCheckForUpdates: AppUpdateController.isEnabledInThisBuild
        )
        NSApp.windowsMenu = MainMenu.windowMenu(in: mainMenu)
        NSApp.helpMenu = MainMenu.helpMenu(in: mainMenu)
        NSApp.servicesMenu = MainMenu.servicesMenu(in: mainMenu)
        shortcutBindings().apply(to: mainMenu)
        NSApp.mainMenu = mainMenu
    }

    private static func shortcutRelevant(_ tags: [TagRecord]) -> [String] {
        tags.map { "\($0.id)|\($0.name)|\($0.parentID ?? "")|\($0.color ?? "")|\($0.sortOrder)" }
    }

    /// Built once per change of shortcuts or tags, since the grid asks on every key press.
    private func shortcutBindings() -> ShortcutBindings {
        if let cachedShortcutBindings { return cachedShortcutBindings }
        let bindings = ShortcutBindings(catalog: shortcutCatalog, tags: libraryTags, store: shortcutStore)
        cachedShortcutBindings = bindings
        return bindings
    }

    /// Tags and shortcuts both decide the menu's key equivalents: a tag can own a key the menu would
    /// otherwise use, such as Zoom In's second key.
    private func shortcutsDidChange() {
        cachedShortcutBindings = nil
        if let mainMenu = NSApp.mainMenu { shortcutBindings().apply(to: mainMenu) }
        shortcutsSettingsController?.reload()
        libraryViewController.refreshShortcutHints()
    }

    /// Runs the command whose shortcut works only in the video grid: a tag's, or a menu command set to a
    /// key without Command, Control or Option.
    private func performGridShortcut(_ event: NSEvent, videoIDs selectedVideoIDs: () -> [String]) -> Bool {
        guard lockCoordinator.state == .unlocked else { return false }
        let bindings = shortcutBindings()
        guard let command = bindings.gridCommand(for: event) else {
            // The grid also answers Command-Delete itself; once Remove has another shortcut, that key does nothing.
            if KeyShortcut(event: event) == KeyShortcut(key: "\u{8}", modifiers: [.command]),
               !bindings.usesDefaultShortcut(action: #selector(MainMenuActions.removeSelectedVideos)) {
                NSSound.beep()
                return true
            }
            return false
        }
        switch command.kind {
        case let .tag(tagID):
            // Holding the key down toggles once, not on every repeat.
            guard !event.isARepeat else { return true }
            let videoIDs = selectedVideoIDs()
            guard !videoIDs.isEmpty else {
                NSSound.beep()
                return true
            }
            toggleTagFromShortcut(tagID, videoIDs: videoIDs)
            return true
        case let .menu(action, variant):
            guard let item = Self.menuItem(in: NSApp.mainMenu, action: action, variant: variant),
                  let menu = item.menu else { return false }
            menu.update()
            guard item.isEnabled else {
                NSSound.beep()
                return true
            }
            menu.performActionForItem(at: menu.index(of: item))
            return true
        }
    }

    /// Toggles the tag on the videos. A press while the previous one for the tag is still saving runs
    /// after it, with the selection it was pressed on, so quick presses on different videos all count.
    private func toggleTagFromShortcut(_ tagID: String, videoIDs: [String]) {
        if pendingTagShortcuts[tagID] != nil {
            pendingTagShortcuts[tagID]?.append(videoIDs)
            return
        }
        guard let tag = libraryTags.first(where: { $0.id == tagID }),
              let coordinator = libraryAccessCoordinator else { return }
        pendingTagShortcuts[tagID] = []
        coordinator.toggleTagAssignment(tag, videoIDs: videoIDs) { [weak self] added in
            guard let self else { return }
            var queue = pendingTagShortcuts.removeValue(forKey: tagID) ?? []
            // Locked meanwhile: no tag name over the lock screen, and presses made before it are dropped.
            guard lockCoordinator.state == .unlocked else { return }
            if let added, let window = windowController.window {
                _ = TransientNotice.show(in: window, title: added
                    ? String(localized: "shortcuts.tagAdded", defaultValue: "Added “\(tag.name)”")
                    : String(localized: "shortcuts.tagRemoved", defaultValue: "Removed “\(tag.name)”"))
            }
            guard !queue.isEmpty else { return }
            let next = queue.removeFirst()
            toggleTagFromShortcut(tagID, videoIDs: next)
            pendingTagShortcuts[tagID]?.append(contentsOf: queue)
        }
    }

    private static func menuItem(in menu: NSMenu?, action: Selector, variant: String?) -> NSMenuItem? {
        for item in menu?.items ?? [] {
            if item.action == action, !item.isHidden, ShortcutCommand.variant(of: item) == variant {
                return item
            }
            if let found = menuItem(in: item.submenu, action: action, variant: variant) { return found }
        }
        return nil
    }

    private func installPrivacyShield() {
        guard privacyShield == nil,
              let contentView = windowController.window?.contentView,
              let containerView = contentView.superview else { return }

        let shield = NSVisualEffectView(frame: contentView.convert(contentView.bounds, to: containerView))
        shield.autoresizingMask = [.width, .height]
        shield.material = .windowBackground
        shield.blendingMode = .withinWindow
        shield.state = .active

        let label = NSTextField(labelWithString: AppConfiguration.displayName)
        label.font = .systemFont(ofSize: 15, weight: .medium)
        label.textColor = .secondaryLabelColor
        label.translatesAutoresizingMaskIntoConstraints = false
        shield.addSubview(label)
        NSLayoutConstraint.activate([
            label.centerXAnchor.constraint(equalTo: shield.centerXAnchor),
            label.centerYAnchor.constraint(equalTo: shield.centerYAnchor),
        ])

        containerView.addSubview(shield, positioned: .above, relativeTo: contentView)
        privacyShield = shield
    }

    private func removePrivacyShield() {
        privacyShield?.removeFromSuperview()
        privacyShield = nil
    }
}

/// Cut, Copy, Paste and Select All go to whatever has focus: text fields edit text, and the video grid
/// selects every video it shows. Without these items their shortcuts do nothing anywhere in the app.
@MainActor
enum StandardEditMenu {
    static func items() -> [NSMenuItem] {
        [
            (String(localized: "menu.cut", defaultValue: "Cut"), #selector(NSText.cut(_:)), "x"),
            (String(localized: "menu.copy", defaultValue: "Copy"), #selector(NSText.copy(_:)), "c"),
            (String(localized: "menu.paste", defaultValue: "Paste"), #selector(NSText.paste(_:)), "v"),
            (String(localized: "menu.selectAll", defaultValue: "Select All"), #selector(NSText.selectAll(_:)), "a"),
        ].map { title, action, key in
            NSMenuItem(title: title, action: action, keyEquivalent: key)
        }
    }
}

@MainActor
enum LibraryUndoRouting {
    static func perform(editingText: Bool, textUndo: UndoManager?, isLibraryKey: Bool, catalogUndo: () -> Void) {
        if editingText {
            if textUndo?.canUndo == true { textUndo?.undo() }
        } else if isLibraryKey {
            catalogUndo()
        }
    }
}

@MainActor
private final class QuickLookPreviewCoordinator: NSResponder,
    @preconcurrency QLPreviewPanelDataSource {
    private var previewURLs: [URL] = []
    private weak var activePanel: QLPreviewPanel?
    private weak var hostWindow: NSWindow?
    private var escapeMonitor: Any?

    func install(in window: NSWindow?) {
        guard let window,
              hostWindow !== window else { return }
        if let hostWindow, hostWindow.nextResponder === self {
            hostWindow.nextResponder = nextResponder
        }
        hostWindow = window
        nextResponder = window.nextResponder
        window.nextResponder = self
        if escapeMonitor == nil {
            escapeMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) {
                [weak self] event in
                guard event.keyCode == 53,
                      self?.activePanel?.isVisible == true else { return event }
                self?.close()
                return nil
            }
        }
    }

    var isVisible: Bool { activePanel?.isVisible == true }

    func toggle(urls: [URL]) {
        guard urls.isEmpty == false, let panel = QLPreviewPanel.shared() else { return }
        if panel.isVisible {
            close()
            return
        }

        previewURLs = urls
        activePanel = panel
        panel.updateController()
        panel.makeKeyAndOrderFront(nil)
        followHostWindowLevel()
    }

    private var panelLevelBeforeRaising: NSWindow.Level?

    /// With Float on Top, the library window would cover the panel, even after a click in the window;
    /// the panel then sits one level above it, and goes back to its own level when floating ends.
    func followHostWindowLevel() {
        guard let panel = activePanel, let hostWindow else { return }
        if hostWindow.level.rawValue > NSWindow.Level.normal.rawValue {
            if panelLevelBeforeRaising == nil { panelLevelBeforeRaising = panel.level }
            panel.level = NSWindow.Level(rawValue: hostWindow.level.rawValue + 1)
        } else if let original = panelLevelBeforeRaising {
            panel.level = original
            panelLevelBeforeRaising = nil
        }
    }

    func close() {
        guard let panel = activePanel else {
            previewURLs = []
            return
        }
        panel.orderOut(nil)
        if panel.dataSource === self {
            panel.dataSource = nil
        }
        activePanel = nil
        previewURLs = []
    }

    override func acceptsPreviewPanelControl(_ panel: QLPreviewPanel!) -> Bool {
        previewURLs.isEmpty == false
    }

    override func beginPreviewPanelControl(_ panel: QLPreviewPanel!) {
        activePanel = panel
        panel.dataSource = self
        panel.currentPreviewItemIndex = 0
        panel.reloadData()
    }

    override func endPreviewPanelControl(_ panel: QLPreviewPanel!) {
        if panel.dataSource === self {
            panel.dataSource = nil
        }
        if activePanel === panel {
            activePanel = nil
            previewURLs = []
        }
    }

    func numberOfPreviewItems(in panel: QLPreviewPanel!) -> Int {
        previewURLs.count
    }

    func previewPanel(_ panel: QLPreviewPanel!, previewItemAt index: Int) -> QLPreviewItem! {
        guard previewURLs.indices.contains(index) else { return nil }
        return previewURLs[index] as NSURL
    }
}

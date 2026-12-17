import XCTest
@testable import Tagivy

@MainActor
final class PreferencesStoreTests: XCTestCase {
    func testAuthenticationDefaultsToDisabled() {
        let defaults = makeDefaults()
        let store = PreferencesStore(defaults: defaults)

        XCTAssertFalse(store.authenticationEnabled)
        XCTAssertEqual(store.idleLockInterval, .never)
    }

    func testAuthenticationPreferencePersists() {
        let defaults = makeDefaults()
        let store = PreferencesStore(defaults: defaults)

        store.setAuthenticationEnabled(true)

        XCTAssertTrue(PreferencesStore(defaults: defaults).authenticationEnabled)
    }

    func testIdleLockIntervalPersists() {
        let defaults = makeDefaults()
        let store = PreferencesStore(defaults: defaults)
        store.idleLockInterval = .fiveMinutes

        XCTAssertEqual(PreferencesStore(defaults: defaults).idleLockInterval, .fiveMinutes)
    }

    func testFolderImportPreferencesDefaultAndPersist() {
        let defaults = makeDefaults()
        let store = PreferencesStore(defaults: defaults)

        XCTAssertEqual(store.folderImportPreference, .ask)
        XCTAssertTrue(store.includeSelectedFolderAsRootTag)

        store.folderImportPreference = .folderTags
        store.includeSelectedFolderAsRootTag = false

        let restored = PreferencesStore(defaults: defaults)
        XCTAssertEqual(restored.folderImportPreference, .folderTags)
        XCTAssertFalse(restored.includeSelectedFolderAsRootTag)
    }

    func testUnknownFolderImportPreferenceFallsBackToAsk() {
        let defaults = makeDefaults()
        defaults.set("future-value", forKey: PreferencesStore.Key.folderImportPreference)

        XCTAssertEqual(
            PreferencesStore(defaults: defaults).folderImportPreference,
            .ask
        )
    }

    func testBetaUpdatesDefaultOffInReleaseBuildsAndPersist() {
        let defaults = makeDefaults()
        let store = PreferencesStore(defaults: defaults, isBetaBuild: false)
        XCTAssertFalse(store.receivesBetaUpdates)

        store.receivesBetaUpdates = true

        XCTAssertTrue(PreferencesStore(defaults: defaults, isBetaBuild: false).receivesBetaUpdates)
    }

    func testBetaBuildsReceiveBetasUntilTheUserOptsOut() {
        let defaults = makeDefaults()
        let store = PreferencesStore(defaults: defaults, isBetaBuild: true)
        XCTAssertTrue(store.receivesBetaUpdates)

        store.receivesBetaUpdates = false

        XCTAssertFalse(PreferencesStore(defaults: defaults, isBetaBuild: true).receivesBetaUpdates)
    }

    func testTesterKeepsReceivingBetasAfterUpdatingToARelease() {
        let defaults = makeDefaults()
        _ = PreferencesStore(defaults: defaults, isBetaBuild: true)

        XCTAssertTrue(PreferencesStore(defaults: defaults, isBetaBuild: false).receivesBetaUpdates)
    }

    func testBackgroundUpdateDownloadsDefaultOnAndKeepTheEarlierSparkleChoice() {
        let defaults = makeDefaults()
        let store = PreferencesStore(defaults: defaults)
        XCTAssertTrue(store.downloadsUpdatesInBackground)
        store.downloadsUpdatesInBackground = false
        XCTAssertFalse(PreferencesStore(defaults: defaults).downloadsUpdatesInBackground)

        let earlier = makeDefaults()
        earlier.set(false, forKey: "SUAutomaticallyUpdate")
        XCTAssertFalse(PreferencesStore(defaults: earlier).downloadsUpdatesInBackground)

        let migrated = makeDefaults()
        migrated.set(true, forKey: "SUAutomaticallyUpdate")
        XCTAssertTrue(PreferencesStore(defaults: migrated).downloadsUpdatesInBackground)
        XCTAssertNil(migrated.object(forKey: "SUAutomaticallyUpdate"))
        XCTAssertTrue(PreferencesStore(defaults: migrated).downloadsUpdatesInBackground)
    }

    func testAppearanceDefaultsToAutomaticAndPersists() {
        let defaults = makeDefaults()
        let store = PreferencesStore(defaults: defaults)
        XCTAssertEqual(store.appearance, .automatic)

        store.appearance = .dark
        XCTAssertEqual(PreferencesStore(defaults: defaults).appearance, .dark)

        store.appearance = .light
        XCTAssertEqual(PreferencesStore(defaults: defaults).appearance, .light)
    }

    func testUnknownAppearanceFallsBackToAutomatic() {
        let defaults = makeDefaults()
        defaults.set("sepia", forKey: PreferencesStore.Key.appearance)

        XCTAssertEqual(PreferencesStore(defaults: defaults).appearance, .automatic)
    }

    func testAppearanceMapsToTheAppAppearance() {
        XCTAssertNil(AppAppearancePreference.automatic.nsAppearance)
        XCTAssertEqual(AppAppearancePreference.light.nsAppearance?.name, .aqua)
        XCTAssertEqual(AppAppearancePreference.dark.nsAppearance?.name, .darkAqua)
    }

    func testFloatOnTopDefaultsOffAndPersists() {
        let defaults = makeDefaults()
        let store = PreferencesStore(defaults: defaults)
        XCTAssertFalse(store.floatsMainWindowOnTop)

        store.floatsMainWindowOnTop = true
        XCTAssertTrue(PreferencesStore(defaults: defaults).floatsMainWindowOnTop)

        store.floatsMainWindowOnTop = false
        XCTAssertFalse(PreferencesStore(defaults: defaults).floatsMainWindowOnTop)
    }

    func testSkimmingDefaultsOnAndPersists() {
        let defaults = makeDefaults()
        let store = PreferencesStore(defaults: defaults)
        XCTAssertTrue(store.skimmingEnabled)

        store.skimmingEnabled = false
        XCTAssertFalse(PreferencesStore(defaults: defaults).skimmingEnabled)

        store.skimmingEnabled = true
        XCTAssertTrue(PreferencesStore(defaults: defaults).skimmingEnabled)
    }

    private func makeDefaults() -> UserDefaults {
        let suiteName = "PreferencesStoreTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defaults.removePersistentDomain(forName: suiteName)
        return defaults
    }
}

final class ProductDefaultsTests: XCTestCase {
    func testRecentlyAddedCoversThirtyDays() {
        XCTAssertEqual(LibraryFilter.recentlyAddedInterval, 30 * 24 * 60 * 60)
    }

    func testThumbnailCacheDefaultsToTwoGigabytes() {
        XCTAssertEqual(MediaProcessingService.defaultMaximumCacheBytes, 2 * 1_024 * 1_024 * 1_024)
    }

    @MainActor
    func testVideoGridDefaultsToOneHundredEightyPointThumbnails() throws {
        let suiteName = "ProductDefaultsTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        XCTAssertEqual(VideoGridViewController.defaultGridItemWidth, 180)
        XCTAssertEqual(VideoGridViewController.persistedGridItemWidth(defaults: defaults), 180)
    }
}

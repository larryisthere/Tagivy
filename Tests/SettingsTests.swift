import XCTest
@testable import Tagivy

@MainActor
final class SettingsTests: XCTestCase {
    func testBetaBuildShowsItsBetaNumberAndBuild() {
        let version = AppVersion(info: [
            "CFBundleShortVersionString": "1.0.18",
            "CFBundleVersion": "23",
            AppConfiguration.betaNumberInfoKey: "5",
        ])

        XCTAssertEqual(version.displayVersion, "1.0.18 Beta 5")
        XCTAssertEqual(version.build, "23")
        XCTAssertTrue(version.description.contains("1.0.18 Beta 5"))
        XCTAssertTrue(version.description.contains("23"))
    }

    func testReleaseBuildShowsOnlyItsVersion() {
        for info: [String: Any] in [
            ["CFBundleShortVersionString": "1.0.18", "CFBundleVersion": "24", AppConfiguration.betaNumberInfoKey: ""],
            ["CFBundleShortVersionString": "1.0.18", "CFBundleVersion": "24"],
        ] {
            let version = AppVersion(info: info)
            XCTAssertNil(version.betaNumber)
            XCTAssertEqual(version.displayVersion, "1.0.18")
            XCTAssertFalse(version.description.contains("Beta"))
        }
    }

    func testDevelopmentBuildIsNotABetaBuild() {
        XCTAssertNil(AppConfiguration.version.betaNumber)
        XCTAssertFalse(AppConfiguration.isBetaBuild)
    }

    func testSettingsReopenOnTheLastViewedPane() {
        let defaults = UserDefaults(suiteName: "SettingsTests-\(UUID().uuidString)")!

        let first = makeSettings(defaults: defaults)
        XCTAssertEqual(first.selectedPane, .general)

        _ = first.view
        first.selectedTabViewItemIndex = SettingsPane.allCases.firstIndex(of: .updates)!

        XCTAssertEqual(makeSettings(defaults: defaults).selectedPane, .updates)
    }

    func testUnknownSavedPaneFallsBackToTheFirst() {
        XCTAssertEqual(SettingsPane.initial(saved: "about", in: SettingsPane.allCases), .general)
        XCTAssertEqual(SettingsPane.initial(saved: nil, in: SettingsPane.allCases), .general)
    }

    private func makeSettings(defaults: UserDefaults) -> SettingsTabViewController {
        SettingsTabViewController(
            panes: SettingsPane.allCases.map { pane in
                let controller = NSViewController()
                controller.view = NSView()
                return (pane, controller)
            },
            defaults: defaults
        )
    }

    // Switching panes changes only the window's height, as in other Mac apps' settings.
    func testShortcutsPaneIsAsWideAsTheOtherPanes() {
        let shortcuts = ShortcutsSettingsViewController.paneSize
        XCTAssertEqual(shortcuts.width, SettingsPaneLayout.width)
    }

    func testWindowsOfferNoTabBar() {
        XCTAssertFalse(NSWindow.allowsAutomaticWindowTabbing)
        XCTAssertEqual(MainWindowController().window?.tabbingMode, .disallowed)
    }

    func testFloatOnTopRaisesTheMainWindowLevelAndBack() throws {
        let controller = MainWindowController()
        let window = try XCTUnwrap(controller.window)
        XCTAssertFalse(controller.floatsOnTop)

        controller.floatsOnTop = true
        XCTAssertEqual(window.level, .floating)

        controller.floatsOnTop = false
        XCTAssertEqual(window.level, .normal)
    }

    func testMainWindowReopensWithTheFrameItWasLeftAt() throws {
        // A name of its own, so the app's saved window frame is never touched.
        let autosaveName = "MainWindowTest-\(UUID().uuidString)"
        defer { UserDefaults.standard.removeObject(forKey: "NSWindow Frame \(autosaveName)") }
        let screenFrame = try XCTUnwrap(NSScreen.main?.visibleFrame, "Needs a display, as the app does")
        let leftAt = NSRect(x: screenFrame.minX + 40, y: screenFrame.minY + 30, width: 960, height: 600)

        let first = MainWindowController()
        first.placeWindow(autosaveName: autosaveName)
        try XCTUnwrap(first.window).setFrame(leftAt, display: false)
        try XCTUnwrap(first.window).saveFrame(usingName: autosaveName)
        first.window?.setFrameAutosaveName("")

        let relaunched = MainWindowController()
        relaunched.placeWindow(autosaveName: autosaveName)
        XCTAssertEqual(relaunched.window?.frame, leftAt)
        XCTAssertEqual(relaunched.window?.frameAutosaveName, autosaveName)
        relaunched.window?.setFrameAutosaveName("")
    }
}

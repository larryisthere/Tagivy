import XCTest
@testable import Tagivy

final class AppUpdateFlowTests: XCTestCase {
    func testBackgroundCheckWithoutUpdateOrWithErrorShowsNothing() {
        var flow = AppUpdateFlow()
        flow.noUpdateFound()
        XCTAssertEqual(flow.status, .idle)

        flow.failed()
        XCTAssertEqual(flow.status, .idle)
    }

    func testUserCheckReportsUpToDateThenGoesAway() {
        var flow = AppUpdateFlow()
        flow.userCheckStarted()
        XCTAssertEqual(flow.status, .checking)

        flow.noUpdateFound()
        XCTAssertEqual(flow.status, .upToDate)
        XCTAssertTrue(flow.status.dismissesAutomatically)

        flow.acknowledged()
        XCTAssertEqual(flow.status, .idle)
    }

    func testUserCheckReportsFailure() {
        var flow = AppUpdateFlow()
        flow.userCheckStarted()
        flow.failed()
        XCTAssertEqual(flow.status, .failed)
    }

    func testSilentDownloadOffersRelaunchThatSurvivesSessionEnd() {
        var flow = AppUpdateFlow()
        flow.readyToInstallOnQuit(version: "1.0.19")
        XCTAssertEqual(flow.status, .readyToRelaunch(version: "1.0.19"))

        flow.dismissed(canStillRelaunch: true)
        XCTAssertEqual(flow.status, .readyToRelaunch(version: "1.0.19"))

        XCTAssertTrue(flow.userChoseToInstall())
    }

    func testRelaunchIsNotOfferedOnceSparkleCanNoLongerPerformIt() {
        var flow = AppUpdateFlow()
        flow.updateFound(version: "1.0.19", stage: .downloaded)
        flow.dismissed(canStillRelaunch: false)
        XCTAssertEqual(flow.status, .idle)
    }

    func testFoundUpdateIsOfferedByStage() {
        var flow = AppUpdateFlow()
        flow.updateFound(version: "1.0.19", stage: .notDownloaded)
        XCTAssertEqual(flow.status, .available(version: "1.0.19"))

        flow.updateFound(version: "1.0.19", stage: .downloaded)
        XCTAssertEqual(flow.status, .readyToRelaunch(version: "1.0.19"))

        flow.updateFound(version: "1.0.19", stage: .installing)
        XCTAssertEqual(flow.status, .readyToRelaunch(version: "1.0.19"))
    }

    func testOneClickDownloadsThenInstallsWithoutAskingAgain() {
        var flow = AppUpdateFlow()
        flow.updateFound(version: "1.0.19 Beta 1", stage: .notDownloaded)
        XCTAssertTrue(flow.userChoseToInstall())

        flow.downloadStarted()
        XCTAssertEqual(flow.status, .downloading(version: "1.0.19 Beta 1", fraction: nil))
        flow.downloadExpectedLength(200)
        flow.downloadReceived(50)
        XCTAssertEqual(flow.status, .downloading(version: "1.0.19 Beta 1", fraction: 0.25))
        flow.downloadReceived(500)
        XCTAssertEqual(flow.status, .downloading(version: "1.0.19 Beta 1", fraction: 1))

        flow.extractionStarted()
        XCTAssertEqual(flow.status, .preparing(version: "1.0.19 Beta 1"))
        XCTAssertTrue(flow.readyToInstall())
    }

    func testDownloadReadyWithoutClickWaitsForRelaunchButton() {
        var flow = AppUpdateFlow()
        flow.downloadStarted()
        XCTAssertFalse(flow.readyToInstall())
        XCTAssertEqual(flow.status, .readyToRelaunch(version: ""))
    }

    func testFailedDownloadAfterClickIsReported() {
        var flow = AppUpdateFlow()
        flow.updateFound(version: "1.0.19", stage: .notDownloaded)
        XCTAssertTrue(flow.userChoseToInstall())
        flow.downloadStarted()
        flow.failed()
        XCTAssertEqual(flow.status, .failed)
    }

    func testClickWithNothingToInstallDoesNothing() {
        var flow = AppUpdateFlow()
        XCTAssertFalse(flow.userChoseToInstall())
        flow.userCheckStarted()
        XCTAssertFalse(flow.userChoseToInstall())
    }

    func testAppMenuNamesWhatTheUpdaterIsDoing() {
        let expected: [(AppUpdateStatus, AppUpdateMenuCommand)] = [
            (.idle, .checkForUpdates),
            (.upToDate, .checkForUpdates),
            (.failed, .checkForUpdates),
            (.available(version: "1.0.19"), .checkForUpdates),
            (.checking, .checking),
            (.checkingInBackground, .checking),
            (.downloading(version: "1.0.19", fraction: nil), .downloading),
            (.preparing(version: "1.0.19"), .preparing),
            (.readyToRelaunch(version: "1.0.19"), .relaunchToInstall),
            (.installing, .installing),
        ]
        for (status, command) in expected {
            XCTAssertEqual(status.menuCommand, command, "\(status)")
        }
    }

    func testBackgroundCheckShowsOnlyInTheMenuAndEndsQuietly() {
        var flow = AppUpdateFlow()
        flow.backgroundCheckStarted()
        XCTAssertEqual(flow.status, .checkingInBackground)
        XCTAssertFalse(flow.status.showsInSidebar)

        flow.cycleFinished(withError: false)
        XCTAssertEqual(flow.status, .idle)
    }

    func testSilentBackgroundDownloadIsShownUntilReadyToRelaunch() {
        var flow = AppUpdateFlow()
        flow.backgroundCheckStarted()
        flow.backgroundUpdateFound(version: "1.0.19 Beta 8")
        flow.backgroundDownloadStarted(version: "1.0.19 Beta 8")
        XCTAssertEqual(flow.status, .downloading(version: "1.0.19 Beta 8", fraction: nil))
        XCTAssertTrue(flow.status.showsInSidebar)

        flow.backgroundExtractionStarted()
        XCTAssertEqual(flow.status, .preparing(version: "1.0.19 Beta 8"))

        flow.readyToInstallOnQuit(version: "1.0.19 Beta 8")
        XCTAssertEqual(flow.status, .readyToRelaunch(version: "1.0.19 Beta 8"))
    }

    func testBackgroundDownloadShowsProgressThenWaitsForRelaunch() {
        var flow = AppUpdateFlow()
        flow.backgroundCheckStarted()
        flow.backgroundInstallAccepted(version: "1.0.19 Beta 8", stage: .notDownloaded)
        XCTAssertEqual(flow.status, .downloading(version: "1.0.19 Beta 8", fraction: nil))

        flow.downloadStarted()
        flow.downloadExpectedLength(200)
        flow.downloadReceived(50)
        XCTAssertEqual(flow.status, .downloading(version: "1.0.19 Beta 8", fraction: 0.25))

        flow.extractionStarted()
        XCTAssertEqual(flow.status, .preparing(version: "1.0.19 Beta 8"))

        XCTAssertFalse(flow.readyToInstall())
        XCTAssertEqual(flow.status, .readyToRelaunch(version: "1.0.19 Beta 8"))
        XCTAssertTrue(flow.userChoseToInstall())
    }

    func testAlreadyDownloadedBackgroundUpdateGoesStraightToPreparing() {
        var flow = AppUpdateFlow()
        flow.backgroundInstallAccepted(version: "1.0.19", stage: .downloaded)
        XCTAssertEqual(flow.status, .preparing(version: "1.0.19"))
    }

    func testRelaunchGoesAwayWhenItsCycleEnds() {
        var flow = AppUpdateFlow()
        flow.readyToInstallOnQuit(version: "1.0.19")
        flow.cycleFinished(withError: true)
        XCTAssertEqual(flow.status, .idle)
    }

    func testCycleEndAfterAcknowledgedUserCheckChangesNothing() {
        var flow = AppUpdateFlow()
        flow.userCheckStarted()
        flow.noUpdateFound()
        flow.acknowledged()
        flow.dismissed(canStillRelaunch: false)
        flow.cycleFinished(withError: false)
        XCTAssertEqual(flow.status, .idle)
    }

    func testFailedBackgroundDownloadGoesAwayQuietly() {
        var flow = AppUpdateFlow()
        flow.backgroundCheckStarted()
        flow.backgroundDownloadStarted(version: "1.0.19")
        flow.cycleFinished(withError: true)
        XCTAssertEqual(flow.status, .idle)
    }

    func testFailedInstallAfterRelaunchClickIsReported() {
        var flow = AppUpdateFlow()
        flow.readyToInstallOnQuit(version: "1.0.19")
        XCTAssertTrue(flow.userChoseToInstall())
        flow.installing()
        flow.cycleFinished(withError: true)
        XCTAssertEqual(flow.status, .failed)
    }

    func testBackgroundCallbacksLeaveUserSessionsAlone() {
        var flow = AppUpdateFlow()
        flow.userCheckStarted()
        flow.backgroundDownloadStarted(version: "1.0.19")
        XCTAssertEqual(flow.status, .checking)

        flow.updateFound(version: "1.0.19", stage: .notDownloaded)
        flow.backgroundCheckStarted()
        XCTAssertEqual(flow.status, .available(version: "1.0.19"))
    }
}

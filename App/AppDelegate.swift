import AppKit

@main
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var applicationCoordinator: ApplicationCoordinator?

    static func main() {
        registerExceptionHandling()
        let application = NSApplication.shared
        let delegate = AppDelegate()
        application.delegate = delegate
        application.setActivationPolicy(.regular)
        application.finishLaunching()
        withExtendedLifetime(delegate) {
            application.run()
        }
    }

    /// AppKit otherwise catches an Objective-C exception thrown while handling an event and keeps
    /// running. When the exception unwinds through Swift code, the app is left in a broken state and
    /// crashes later somewhere unrelated, so the crash report no longer shows where the error was.
    /// Crashing at the exception keeps the report pointing at the code that raised it.
    private static func registerExceptionHandling() {
        UserDefaults.standard.register(defaults: ["NSApplicationCrashOnExceptions": true])
    }

    func applicationWillFinishLaunching(_ notification: Notification) {
        // Tagivy windows have no tabs, so the View menu should not offer Show Tab Bar.
        NSWindow.allowsAutomaticWindowTabbing = false
        FormatExtensionSupport.registerProfessionalVideoExtensions()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        if ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil {
            return
        }
        let coordinator = ApplicationCoordinator()
        applicationCoordinator = coordinator
        coordinator.start()

        NSApp.activate(ignoringOtherApps: true)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        true
    }

    func applicationShouldSaveApplicationState(_ app: NSApplication) -> Bool {
        false
    }

    func applicationShouldRestoreApplicationState(_ app: NSApplication) -> Bool {
        false
    }
}

import Foundation
import LocalAuthentication
import OpenDirectory

/// How a Touch ID request shown inside the lock screen ended.
enum TouchIDOutcome: Equatable, Sendable {
    case succeeded
    /// The finger wasn't recognized enough times that the request ended; a new one can start now.
    case notRecognized
    /// The request was stopped (the app went to the background, the password field took over, or
    /// Touch ID became unavailable); a new one starts when the lock screen is in front again.
    case interrupted
}

protocol Authenticating: Sendable {
    /// Asks with the system dialog: Touch ID, or the login password.
    func authenticate() async -> Bool
    /// Waits for a finger on the sensor without a system dialog. `context` must be the context of
    /// an LAAuthenticationView in the lock screen, which is where macOS then takes Touch ID.
    @MainActor func authenticateWithTouchID(in context: LAContext) async -> TouchIDOutcome
    /// Checks the password typed in the lock screen against the current user's login password.
    func verifyLoginPassword(_ password: String) async -> Bool
    /// Whether Touch ID can be offered right now: enrolled, not locked out, and not closed away
    /// in clamshell mode.
    func canUseTouchID() -> Bool
}

struct AuthenticationService: Authenticating {
    func authenticate() async -> Bool {
        let context = LAContext()
        context.localizedCancelTitle = String(localized: .authenticationCancel)

        do {
            return try await context.evaluatePolicy(
                .deviceOwnerAuthentication,
                localizedReason: String(localized: .authenticationReason)
            )
        } catch {
            return false
        }
    }

    @MainActor
    func authenticateWithTouchID(in context: LAContext) async -> TouchIDOutcome {
        do {
            let succeeded = try await context.evaluatePolicy(
                .deviceOwnerAuthenticationWithBiometrics,
                localizedReason: String(localized: .authenticationReason)
            )
            return succeeded ? .succeeded : .notRecognized
        } catch let error as LAError where error.code == .authenticationFailed {
            return .notRecognized
        } catch {
            return .interrupted
        }
    }

    func verifyLoginPassword(_ password: String) async -> Bool {
        await Task.detached(priority: .userInitiated) {
            do {
                let node = try ODNode(session: ODSession.default(), type: ODNodeType(kODNodeTypeAuthentication))
                let record = try node.record(withRecordType: kODRecordTypeUsers, name: NSUserName(), attributes: nil)
                try record.verifyPassword(password)
                return true
            } catch {
                let code = (error as NSError).code
                AppLogger.security.notice("Lock screen password not accepted, code \(code, privacy: .public)")
                return false
            }
        }.value
    }

    func canUseTouchID() -> Bool {
        let context = LAContext()
        return context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: nil)
            && context.biometryType == .touchID
    }
}

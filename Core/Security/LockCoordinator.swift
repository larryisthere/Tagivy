import Foundation
import LocalAuthentication

enum LockState: Equatable {
    case locked
    case authenticating
    case unlocked
    case failed
}

@MainActor
final class LockCoordinator {
    private let authenticationService: any Authenticating
    private var authenticationRevision = 0

    private(set) var isAuthenticationEnabled: Bool

    private(set) var state: LockState {
        didSet { onStateChange?(state) }
    }

    var onStateChange: ((LockState) -> Void)?

    init(
        isAuthenticationEnabled: Bool,
        authenticationService: any Authenticating = AuthenticationService()
    ) {
        self.isAuthenticationEnabled = isAuthenticationEnabled
        self.authenticationService = authenticationService
        state = isAuthenticationEnabled ? .locked : .unlocked
    }

    var canUseTouchID: Bool { authenticationService.canUseTouchID() }

    /// Unlocks with the login password typed in the lock screen. Returns false when the password
    /// wasn't accepted, or when a newer lock or unlock superseded this one.
    @discardableResult
    func unlock(withPassword password: String) async -> Bool {
        guard isAuthenticationEnabled else {
            state = .unlocked
            return true
        }
        guard state != .authenticating else { return false }
        authenticationRevision += 1
        let revision = authenticationRevision
        state = .authenticating

        let accepted: Bool
        switch await authenticationService.verifyLoginPassword(password) {
        case .accepted: accepted = true
        case .rejected: accepted = false
        // Never leave people without a way in: the system dialog can still check the password.
        case .unavailable: accepted = await authenticationService.authenticate()
        }
        guard authenticationRevision == revision, state == .authenticating else { return false }
        state = accepted ? .unlocked : .failed
        return accepted
    }

    /// Unlocks when the finger on the sensor is recognized. The lock screen stays as it is while
    /// Touch ID waits, so Use Password… remains available.
    @discardableResult
    func unlockWithTouchID(in context: LAContext) async -> TouchIDOutcome {
        guard isAuthenticationEnabled, state == .locked || state == .failed else { return .interrupted }
        let revision = authenticationRevision
        let outcome = await authenticationService.authenticateWithTouchID(in: context)
        guard authenticationRevision == revision, state == .locked || state == .failed else {
            return .interrupted
        }
        if outcome == .succeeded { state = .unlocked }
        return outcome
    }

    func lock() {
        guard isAuthenticationEnabled else { return }
        authenticationRevision += 1
        guard state != .locked else { return }
        state = .locked
    }

    func setAuthenticationEnabled(_ enabled: Bool) async -> Bool {
        if enabled == false {
            authenticationRevision += 1
            isAuthenticationEnabled = false
            state = .unlocked
            return true
        }

        guard isAuthenticationEnabled == false else { return true }
        authenticationRevision += 1
        let revision = authenticationRevision
        state = .authenticating
        let authenticated = await authenticationService.authenticate()
        guard authenticationRevision == revision, state == .authenticating else { return false }
        isAuthenticationEnabled = authenticated
        state = .unlocked
        return authenticated
    }
}

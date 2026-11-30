import LocalAuthentication
import Security

enum AuthenticationMethod: Sendable {
    /// Touch ID when the Mac can use it, with the login password as the system's own fallback.
    case touchIDOrPassword
    /// The login password prompt alone, for people who chose "Use Password…".
    case password
}

protocol Authenticating: Sendable {
    func authenticate(using method: AuthenticationMethod) async -> Bool
    /// Whether Touch ID can be offered right now: enrolled, and not closed away in clamshell mode.
    func canUseTouchID() -> Bool
}

extension Authenticating {
    func authenticate() async -> Bool {
        await authenticate(using: .touchIDOrPassword)
    }
}

struct AuthenticationService: Authenticating {
    func authenticate(using method: AuthenticationMethod) async -> Bool {
        let context = LAContext()
        context.localizedCancelTitle = String(localized: .authenticationCancel)
        let reason = String(localized: .authenticationReason)

        do {
            switch method {
            case .touchIDOrPassword:
                return try await context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason)
            case .password:
                guard let accessControl = SecAccessControlCreateWithFlags(
                    nil,
                    kSecAttrAccessibleWhenUnlockedThisDeviceOnly,
                    .devicePasscode,
                    nil
                ) else {
                    return try await context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason)
                }
                return try await context.evaluateAccessControl(
                    accessControl,
                    operation: .useItem,
                    localizedReason: reason
                )
            }
        } catch {
            return false
        }
    }

    func canUseTouchID() -> Bool {
        let context = LAContext()
        return context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: nil)
            && context.biometryType == .touchID
    }
}

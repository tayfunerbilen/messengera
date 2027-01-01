import LocalAuthentication

/// What this iPhone asks for before something dangerous. iPhone Duo has Touch ID, so no text names Face ID by itself.
@MainActor
enum Biometry {
    private static var type = read()

    /// "Face ID", "Touch ID", or "Passcode" when neither is set up.
    static var name: String {
        switch type {
        case .faceID: "Face ID"
        case .touchID: "Touch ID"
        default: String(localized: "Passcode")
        }
    }
    static var symbol: String {
        switch type {
        case .faceID: "faceid"
        case .touchID: "touchid"
        default: "lock.fill"
        }
    }

    /// The user may have set it up or turned it off in the settings of iOS meanwhile.
    static func refresh() { type = read() }

    private static func read() -> LABiometryType {
        let context = LAContext()
        var error: NSError?
        let isReady = context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: &error)
        // Locked after too many tries, it is still the way to approve.
        return isReady || error?.code == LAError.biometryLockout.rawValue ? context.biometryType : .none
    }
}

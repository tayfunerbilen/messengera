import CryptoKit
import EraCore
import Foundation
import LocalAuthentication

enum KeyError: Error, Equatable {
    case biometryUnavailable, cancelled, notRecognized, biometryChanged, locked, failed

    var message: String {
        switch self {
        case .biometryUnavailable: String(localized: "To approve this, set up Face ID or Touch ID on your iPhone.")
        case .cancelled: ""
        case .notRecognized: String(localized: "That wasn't recognized. Try again.")
        case .biometryChanged: String(localized: "Face ID or Touch ID has changed on this iPhone. Connect your Mac again.")
        case .locked: String(localized: "Unlock your iPhone with your passcode, then try again.")
        case .failed: String(localized: "Couldn't send your answer. Try again.")
        }
    }
}

/// The two signing keys of this phone. Private keys never leave the Secure Enclave; the simulator has none and uses software keys.
struct DeviceKeys: Codable, Sendable, Equatable {
    /// x9.63 public keys, base64, as sent in `PhoneHello`.
    let tapKey: String
    let biometricKey: String
    /// Encrypted by the Secure Enclave, useless on any other device.
    private let tapBlob: Data
    private let biometricBlob: Data

    private static let account = "device-keys"

    static func load() -> DeviceKeys? { try? read() }
    /// Throws when the keychain is not readable yet.
    static func read() throws -> DeviceKeys? { try Keychain.read(account).flatMap { try? EraJSON.decode(DeviceKeys.self, from: $0) } }
    static func delete() { Keychain.delete(account) }

    func save() throws { try Keychain.set(EraJSON.encode(self), for: Self.account) }

    /// New keys, not stored yet: a failed pairing must not replace the ones in use.
    static func create() throws -> DeviceKeys {
        #if targetEnvironment(simulator)
        let tap = P256.Signing.PrivateKey(), bio = P256.Signing.PrivateKey()
        let keys = DeviceKeys(tapKey: tap.publicKey.x963Representation.base64EncodedString(),
                              biometricKey: bio.publicKey.x963Representation.base64EncodedString(),
                              tapBlob: tap.rawRepresentation, biometricBlob: bio.rawRepresentation)
        #else
        guard LAContext().canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: nil) else { throw KeyError.biometryUnavailable }
        func key(_ flags: SecAccessControlCreateFlags) throws -> SecureEnclave.P256.Signing.PrivateKey {
            guard let access = SecAccessControlCreateWithFlags(nil, kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly, flags, nil)
            else { throw KeyError.failed }
            return try SecureEnclave.P256.Signing.PrivateKey(accessControl: access)
        }
        let tap = try key(.privateKeyUsage), bio = try key([.privateKeyUsage, .biometryCurrentSet])
        let keys = DeviceKeys(tapKey: tap.publicKey.x963Representation.base64EncodedString(),
                              biometricKey: bio.publicKey.x963Representation.base64EncodedString(),
                              tapBlob: tap.dataRepresentation, biometricBlob: bio.dataRepresentation)
        #endif
        return keys
    }

    /// Fills in `signature`. For `.biometric` this shows Face ID with `reason`.
    func sign(_ decision: Decision, reason: String) async throws(KeyError) -> Decision {
        var d = decision
        let payload = d.signingPayload
        guard !payload.isEmpty else { throw .failed }
        switch d.channel {
        case .tap:
            guard let s = try? Self.signature(payload, blob: tapBlob, context: nil) else { throw .failed }
            d.signature = s
        case .biometric:
            let context = LAContext()
            context.localizedFallbackTitle = ""
            context.localizedCancelTitle = String(localized: "Cancel")
            do {
                try await context.evaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, localizedReason: reason)
            } catch {
                throw Self.reason(error)
            }
            // Face ID passed, so a refusal here means the enrolled faces are not the ones of the pairing.
            guard let s = try? Self.signature(payload, blob: biometricBlob, context: context) else { throw .biometryChanged }
            d.signature = s
        }
        return d
    }

    private static func signature(_ payload: Data, blob: Data, context: LAContext?) throws -> String {
        #if targetEnvironment(simulator)
        let key = try P256.Signing.PrivateKey(rawRepresentation: blob)
        #else
        let key = try SecureEnclave.P256.Signing.PrivateKey(dataRepresentation: blob, authenticationContext: context)
        #endif
        return try key.signature(for: payload).derRepresentation.base64EncodedString()
    }

    private static func reason(_ error: Error) -> KeyError {
        switch (error as? LAError)?.code {
        case .userCancel, .appCancel, .systemCancel, .userFallback: .cancelled
        case .authenticationFailed: .notRecognized
        case .biometryNotAvailable, .biometryNotEnrolled, .passcodeNotSet: .biometryUnavailable
        case .biometryLockout: .locked
        default: .failed
        }
    }
}

import EraCore
import Foundation
import Security

/// macOS keeps its permissions per signature. An ad hoc signature is a new one with every build, so every update would ask again.
/// With the identity of a developer on this Mac the program stays the same one.
enum Signing {
    static let identifier = LaunchAgent.label

    struct Identity: Equatable {
        /// SHA-1 of the certificate, which is what `codesign` takes.
        var hash: String
        var name: String
    }
    /// The first is bound to the team, so it also outlives a new certificate.
    static let kinds = ["Developer ID Application", "Apple Development"]

    /// From `security find-identity -v -p codesigning`. Certificates for the App Store cannot sign what runs here.
    static func identities(in list: String) -> [Identity] {
        list.split(separator: "\n").compactMap { line in
            guard let m = line.firstMatch(of: /^\s*\d+\)\s+([0-9A-F]{40})\s+"(.+)"/), kinds.contains(where: { m.2.hasPrefix($0 + ":") }) else { return nil }
            return Identity(hash: String(m.1), name: String(m.2))
        }
    }

    /// The one that signed the installed program, if it is still there: a change would cost the permissions.
    static func choose(_ all: [Identity], current: String?) -> Identity? {
        func rank(_ i: Identity) -> Int { i.name == current ? 0 : 1 + (kinds.firstIndex { i.name.hasPrefix($0) } ?? kinds.count) }
        return all.min { (rank($0), $0.name, $0.hash) < (rank($1), $1.name, $1.hash) }
    }

    /// Nil when the program carries no certificate or was changed since.
    static func signer(of program: URL) -> String? {
        var code: SecStaticCode?, info: CFDictionary?
        guard SecStaticCodeCreateWithPath(program as CFURL, [], &code) == errSecSuccess, let code,
              SecStaticCodeCheckValidity(code, [], nil) == errSecSuccess,
              SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess,
              let info = info as? [CFString: Any], info[kSecCodeInfoIdentifier] as? String == identifier,
              let leaf = (info[kSecCodeInfoCertificates] as? [SecCertificate])?.first else { return nil }
        var name: CFString?
        SecCertificateCopyCommonName(leaf, &name)
        return name as String?
    }

    /// Signs the file, which has to be a copy that may be spoiled. False: use the unsigned one. It never asks and never takes long.
    static func sign(_ file: URL, like installed: URL?) async -> Bool {
        guard isKeychainOpen() else { return false }
        let list = await Tools.run("/usr/bin/security", ["find-identity", "-v", "-p", "codesigning"], timeout: 10)
        guard list.status == 0, let identity = choose(identities(in: String(decoding: list.out, as: UTF8.self)), current: installed.flatMap(signer)) else { return false }
        // Without a time stamp it needs no internet.
        let signed = await Tools.run("/usr/bin/codesign", ["--force", "--identifier", identifier, "--timestamp=none", "--sign", identity.hash, file.path], timeout: 10)
        guard signed.status == 0, !signed.timedOut, signer(of: file) == identity.name else { return false }
        return await Tools.run(file.path, ["version"], timeout: 10).status == 0
    }

    /// `codesign` would raise a window for the password of a closed keychain and wait for it.
    private static func isKeychainOpen() -> Bool {
        // Deprecated together with all file keychains, but nothing else tells without asking.
        typealias Status = @convention(c) (UnsafeRawPointer?, UnsafeMutablePointer<UInt32>) -> OSStatus
        guard let f = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "SecKeychainGetStatus") else { return false }
        var status: UInt32 = 0
        return unsafeBitCast(f, to: Status.self)(nil, &status) == errSecSuccess && status & 1 != 0
    }
}

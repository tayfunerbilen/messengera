import EraCore
import Foundation

/// Which Apple push server this build's tokens belong to. Decided by the signing profile, not by the build configuration.
enum PushEnvironment {
    static let current: PhoneHello.PushEnvironment = {
        #if targetEnvironment(simulator)
        return .sandbox
        #else
        guard let url = Bundle.main.url(forResource: "embedded", withExtension: "mobileprovision"), let d = try? Data(contentsOf: url)
        else { return .production }  // App Store and TestFlight builds carry no profile.
        return parse(profile: d)
        #endif
    }()

    /// A profile is a signed container with a readable property list inside.
    static func parse(profile: Data) -> PhoneHello.PushEnvironment {
        guard let a = profile.range(of: Data("<plist".utf8)), let b = profile.range(of: Data("</plist>".utf8)), a.lowerBound < b.lowerBound,
              let p = try? PropertyListSerialization.propertyList(from: profile[a.lowerBound..<b.upperBound], format: nil) as? [String: Any],
              let e = p["Entitlements"] as? [String: Any] else { return .production }
        return e["aps-environment"] as? String == "development" ? .sandbox : .production
    }
}

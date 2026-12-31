import EraCore
import Foundation

/// A simulator of this Mac, as Xcode knows it.
public struct Simulator: Sendable, Hashable {
    public var udid: String
    public var name: String
    public var isBooted: Bool
    public init(udid: String, name: String, isBooted: Bool) { self.udid = udid; self.name = name; self.isBooted = isBooted }

    static func all() async -> [Simulator]? {
        // Without it macOS would ask whoever sits at the Mac to install the developer tools.
        guard await Tools.run("/usr/bin/xcode-select", ["-p"], timeout: 5).status == 0 else { return nil }
        let r = await Tools.run("/usr/bin/xcrun", ["simctl", "list", "devices", "-j"], timeout: 15)
        return r.status == 0 ? read(r.out) : nil
    }

    static func read(_ data: Data) -> [Simulator]? {
        struct Listing: Decodable {
            struct Device: Decodable { var udid, name, state: String; var isAvailable: Bool? }
            var devices: [String: [Device]]
        }
        return (try? JSONDecoder().decode(Listing.self, from: data))?.devices.values.joined().filter { $0.isAvailable != false }
            .map { Simulator(udid: $0.udid, name: $0.name, isBooted: $0.state == "Booted") }
    }
}

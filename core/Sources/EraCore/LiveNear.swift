import Foundation
import Network
#if os(macOS)
import SystemConfiguration
#endif

/// The short way for live pictures: while both devices are in the same network, straight from the Mac to the phone. Over the relay a packet that the radio loses is asked for again
/// from far away, and a small hole becomes a long one. The phone connects to the Mac, never the other way round. What goes over it is sealed as for the relay, and the Mac says nothing
/// to a caller that has not sent a frame which only the paired phone can seal.
enum LiveNear {
    static let queue = DispatchQueue(label: "live.near", qos: .userInteractive)
    /// The confirmations of the phone are small.
    static let maxAnswer = 256

    private static var parameters: NWParameters {
        let tcp = NWProtocolTCP.Options()
        tcp.noDelay = true
        tcp.connectionTimeout = 5
        let p = NWParameters(tls: nil, tcp: tcp)
        p.serviceClass = .interactiveVideo
        return p
    }

    /// Nil when nothing can be opened. Otherwise it is open at `port`.
    static func listen(_ take: @escaping @Sendable (NWConnection) -> Void) async -> (listener: NWListener, port: UInt16)? {
        guard let l = try? NWListener(using: parameters) else { return nil }
        let (states, state) = AsyncStream.makeStream(of: NWListener.State.self)
        l.stateUpdateHandler = { state.yield($0) }
        l.newConnectionHandler = take
        l.start(queue: queue)
        let late = Task { try await Task.sleep(for: .seconds(1)); state.finish() }
        defer { late.cancel() }
        for await s in states {
            switch s {
            case .ready: if let p = l.port?.rawValue { return (l, p) }
            case .failed, .cancelled: return nil
            default: continue
            }
        }
        l.cancel()
        return nil
    }

    /// The first of these addresses that answers; the ones behind it get their turn only when it does not do so at once. iOS asks the user once whether the app may reach devices in the network; until then nothing does.
    static func connect(_ hosts: [String], _ port: UInt16) async -> NWConnection? {
        guard let port = NWEndpoint.Port(rawValue: port) else { return nil }
        return await withTaskGroup(of: NWConnection?.self) { group in
            for (i, h) in hosts.enumerated() {
                group.addTask {
                    if i > 0, (try? await Task.sleep(for: .milliseconds(500 * i))) == nil { return nil }
                    let p = parameters
                    p.prohibitedInterfaceTypes = [.cellular]
                    let c = NWConnection(host: NWEndpoint.Host(h), port: port, using: p)
                    return await opened(c, within: .seconds(6)) ? c : nil
                }
            }
            var found: NWConnection?
            for await c in group {
                guard let c else { continue }
                if found == nil { found = c; group.cancelAll() } else { c.cancel() }
            }
            return found
        }
    }

    static func opened(_ c: NWConnection, within time: Duration) async -> Bool {
        let (states, state) = AsyncStream.makeStream(of: NWConnection.State.self)
        c.stateUpdateHandler = { state.yield($0) }
        c.start(queue: queue)
        let late = Task { try await Task.sleep(for: time); state.finish() }
        defer { late.cancel() }
        for await s in states {
            switch s {
            case .ready: return true
            case .failed, .cancelled: return false
            default: continue
            }
        }
        // Too late, or nobody waits for it any more.
        c.cancel()
        return false
    }

    /// On this way every frame stands behind its length.
    static func send(_ frame: Data, over c: NWConnection) {
        var d = withUnsafeBytes(of: UInt32(frame.count).bigEndian) { Data($0) }
        d.append(frame)
        c.send(content: d, completion: .contentProcessed { _ in })
    }

    /// Nil: it is over, or this is not one of ours.
    static func next(from c: NWConnection, atMost limit: Int) async -> Data? {
        guard let head = await read(4, c) else { return nil }
        let count = head.reduce(0) { $0 << 8 | Int($1) }
        guard count > 0, count <= limit else { return nil }
        return await read(count, c)
    }

    private static func read(_ count: Int, _ c: NWConnection) async -> Data? {
        await withCheckedContinuation { done in
            c.receive(minimumIncompleteLength: count, maximumLength: count) { d, _, _, _ in done.resume(returning: d?.count == count ? d : nil) }
        }
    }

    /// Where this device can be reached in its own network: cable and Wi-Fi, no tunnels, nothing that the world can reach. Cable first: over the Wi-Fi of the Mac every picture would go
    /// through the same air twice, and come late far more often.
    static func addresses() -> [String] {
        var first: UnsafeMutablePointer<ifaddrs>?, found: [String] = [], last: [String] = []
        guard getifaddrs(&first) == 0 else { return [] }
        defer { freeifaddrs(first) }
        let radio = wireless()
        var next = first
        while let i = next?.pointee {
            next = i.ifa_next
            guard let a = i.ifa_addr, a.pointee.sa_family == sa_family_t(AF_INET), i.ifa_flags & UInt32(IFF_UP | IFF_RUNNING) == UInt32(IFF_UP | IFF_RUNNING),
                  String(cString: i.ifa_name).hasPrefix("en") else { continue }
            let ip = a.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { UInt32(bigEndian: $0.pointee.sin_addr.s_addr) }
            let b = [24, 16, 8, 0].map { Int(ip >> UInt32($0) & 255) }
            guard isPrivate(b) else { continue }
            let host = b.map(String.init).joined(separator: ".")
            if radio.contains(String(cString: i.ifa_name)) { last.append(host) } else { found.append(host) }
        }
        return Array((found + last).prefix(4))
    }

    private static func wireless() -> Set<String> {
        #if os(macOS)
        let all = SCNetworkInterfaceCopyAll() as? [SCNetworkInterface] ?? []
        return Set(all.filter { SCNetworkInterfaceGetInterfaceType($0) == kSCNetworkInterfaceTypeIEEE80211 }.compactMap { SCNetworkInterfaceGetBSDName($0) as String? })
        #else
        return []
        #endif
    }

    static func isPrivate(_ b: [Int]) -> Bool { b[0] == 10 || b[0] == 192 && b[1] == 168 || b[0] == 172 && (16...31).contains(b[1]) }

    /// What the Mac names is only ever an address in a home or an office.
    static func isPrivate(_ host: String) -> Bool {
        let b = host.split(separator: ".", omittingEmptySubsequences: false).compactMap { Int($0) }
        return b.count == 4 && b.allSatisfy { (0...255).contains($0) } && isPrivate(b)
    }
}

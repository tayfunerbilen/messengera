import Darwin
import Foundation

/// Which pages may be shown: only those that this Mac serves itself, and none of Messengera's own.
enum BrowserAddress {
    /// That of the relay, unless told otherwise.
    private static let relayPort = 8787

    /// As a session names it: "localhost:5173", "http://127.0.0.1:3000/shop". Nil: no page of this Mac.
    static func page(_ given: String) -> URL? {
        let s = given.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty, var c = URLComponents(string: s.contains("://") ? s : "http://" + s) else { return nil }
        // Dev servers print the address on which they listen, which is none to go to.
        if ["0.0.0.0", "[::]"].contains(c.host) { c.host = "localhost" }
        c.user = nil; c.password = nil
        c.host = c.host?.lowercased()
        if c.path.isEmpty { c.path = "/" }
        guard let url = c.url, isLocal(url) else { return nil }
        return url
    }

    static func isLocal(_ url: URL) -> Bool {
        guard ["http", "https"].contains(url.scheme?.lowercased()), let host = url.host(percentEncoded: false)?.lowercased() else { return false }
        return ["localhost", "127.0.0.1", "::1"].contains(host) || host.hasSuffix(".localhost")
    }

    static func port(_ url: URL) -> Int { url.port ?? (url.scheme?.lowercased() == "https" ? 443 : 80) }

    /// "localhost:5173"
    static func name(_ url: URL) -> String { (url.host() ?? "") + (url.port.map { ":\($0)" } ?? "") }

    /// Whatever the server is called: the same server on the same port.
    static func isSameSite(_ a: URL, _ b: URL) -> Bool {
        func host(_ u: URL) -> String { let h = u.host()?.lowercased() ?? ""; return h.hasSuffix(".localhost") ? h : "localhost" }
        return a.scheme?.lowercased() == b.scheme?.lowercased() && port(a) == port(b) && host(a) == host(b)
    }

    /// `relay`: the address of the relay, which may run on this Mac too. `service`: the process of the service.
    static func isAllowed(_ url: URL, relay: String?, service: Int32) -> Bool {
        guard isLocal(url) else { return false }
        let wanted = port(url)
        if wanted == relayPort { return false }
        if let r = relay.flatMap(URL.init(string:)), isLocal(r), port(r) == wanted { return false }
        return !ports(of: service).contains(wanted)
    }

    /// A page of the same site as `home`, from its path. Nil when it leads elsewhere.
    static func page(_ path: String, of home: URL) -> URL? {
        let p = path.trimmingCharacters(in: .whitespacesAndNewlines)
        let isWhole = ["/", "?", "#", "http://", "https://"].contains(where: p.hasPrefix)
        guard !p.isEmpty, !p.contains("\\"), let url = URL(string: isWhole ? p : "/" + p, relativeTo: home)?.absoluteURL,
              url.scheme == home.scheme, url.host() == home.host(), url.port == home.port, url.user() == nil else { return nil }
        return url
    }

    /// What comes after the server, as `page(_:of:)` takes it.
    static func inside(_ url: URL) -> String {
        let c = URLComponents(url: url, resolvingAgainstBaseURL: true)
        return (c.map(\.percentEncodedPath) ?? "/") + (c?.percentEncodedQuery.map { "?" + $0 } ?? "") + (c?.percentEncodedFragment.map { "#" + $0 } ?? "")
    }

    /// Where it is, without what a query or an anchor may hold.
    static func path(_ url: URL) -> String {
        guard let c = URLComponents(url: url, resolvingAgainstBaseURL: true) else { return "/" }
        let names = (c.queryItems ?? []).map(\.name)
        var s = (c.path.isEmpty ? "/" : c.path) + (names.isEmpty ? "" : "?" + names.joined(separator: "&"))
        // "#/settings": the pages of an app that has only one.
        if let f = c.fragment, f.hasPrefix("/") || f.hasPrefix("!/") { s += "#" + f.prefix { $0 != "?" } }
        return s
    }

    /// Something listens there.
    static func answers(_ url: URL) async -> Bool {
        let port = UInt16(truncatingIfNeeded: port(url))
        return await withCheckedContinuation { c in DispatchQueue.global().async { c.resume(returning: connects(AF_INET, port) || connects(AF_INET6, port)) } }
    }

    private static func connects(_ family: Int32, _ port: UInt16) -> Bool {
        let s = socket(family, SOCK_STREAM, 0)
        guard s >= 0 else { return false }
        defer { close(s) }
        _ = fcntl(s, F_SETFL, O_NONBLOCK)
        func begin<T>(_ address: T) -> Int32 {
            withUnsafePointer(to: address) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(s, $0, socklen_t(MemoryLayout<T>.size)) } }
        }
        let r = family == AF_INET
            ? begin(sockaddr_in(sin_len: UInt8(MemoryLayout<sockaddr_in>.size), sin_family: sa_family_t(AF_INET), sin_port: port.bigEndian, sin_addr: in_addr(s_addr: UInt32(0x7f00_0001).bigEndian), sin_zero: (0, 0, 0, 0, 0, 0, 0, 0)))
            : begin(sockaddr_in6(sin6_len: UInt8(MemoryLayout<sockaddr_in6>.size), sin6_family: sa_family_t(AF_INET6), sin6_port: port.bigEndian, sin6_flowinfo: 0, sin6_addr: in6addr_loopback, sin6_scope_id: 0))
        if r == 0 { return true }
        guard errno == EINPROGRESS else { return false }
        var p = pollfd(fd: s, events: Int16(POLLOUT), revents: 0), problem: Int32 = 0, size = socklen_t(MemoryLayout<Int32>.size)
        return poll(&p, 1, 500) == 1 && getsockopt(s, SOL_SOCKET, SO_ERROR, &problem, &size) == 0 && problem == 0
    }

    /// On which the service and its helpers listen, such as the one that understands speech. What a session has started is no child of the service, but of Claude.
    private static func ports(of service: Int32) -> Set<Int> {
        guard program(service) == "era" else { return [] }
        var children = [Int32](repeating: 0, count: 256)
        let count = proc_listchildpids(service, &children, Int32(children.count * MemoryLayout<Int32>.size))
        return ([service] + children.prefix(max(0, Int(count)))).reduce(into: []) { $0.formUnion(listening($1)) }
    }

    private static func program(_ id: Int32) -> String {
        var path = [UInt8](repeating: 0, count: Int(MAXPATHLEN))
        let count = proc_pidpath(id, &path, UInt32(path.count))
        return (String(decoding: path.prefix(max(0, Int(count))), as: UTF8.self) as NSString).lastPathComponent
    }

    private static func listening(_ id: Int32) -> [Int] {
        let one = MemoryLayout<proc_fdinfo>.size, size = proc_pidinfo(id, PROC_PIDLISTFDS, 0, nil, 0)
        guard size > 0 else { return [] }
        var files = [proc_fdinfo](repeating: proc_fdinfo(), count: Int(size) / one)
        let filled = proc_pidinfo(id, PROC_PIDLISTFDS, 0, &files, size)
        return files.prefix(max(0, Int(filled) / one)).filter { $0.proc_fdtype == UInt32(PROX_FDTYPE_SOCKET) }.compactMap { f in
            var s = socket_fdinfo()
            let size = Int32(MemoryLayout<socket_fdinfo>.size)
            guard proc_pidfdinfo(id, f.proc_fd, PROC_PIDFDSOCKETINFO, &s, size) == size, s.psi.soi_kind == SOCKINFO_TCP, s.psi.soi_proto.pri_tcp.tcpsi_state == TSI_S_LISTEN else { return nil }
            return Int(UInt16(bigEndian: UInt16(truncatingIfNeeded: s.psi.soi_proto.pri_tcp.tcpsi_ini.insi_lport)))
        }
    }
}

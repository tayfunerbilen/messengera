import CoreMedia
import EraCore
import Foundation
import VideoToolbox

/// `era dev-live`: the live picture without a phone and without the service, over a relay that it starts itself.
actor DevLive {
    static let help = """
    era dev-live <simulator name or udid | page such as localhost:5173 | path of a Mac app | test> [seconds] [file.h264] [--leave <second>] [--broken <second>] [--silent <second>] [--acts <act,act>] [--line <kbit>] [--way <ms>] [--uneven <ms>] [--stall <ms>] [--relay-folder <folder>] [--own-relay] [--near]

    Test tool. Runs `era live-helper` against a relay of its own (bun), receives and confirms the pictures as the phone does,
    and tells how fast they came. Every picture is decoded. The file can be played with: ffplay <file>

      --leave    the phone goes away at this second, and comes back 3 s later
      --broken   the phone says at this second that it cannot decode any more
      --silent   the phone confirms nothing for 12 s from this second on
      --line     the phone hangs on a line that carries so many kilobits a second,
      --way      that takes so long there and back,
      --uneven   and up to so much longer now and then
      --stall    and from which nothing comes for so long every four seconds
      --own-relay  over the relay that the service uses, in a room of its own that is deleted afterwards
      --near     and straight to this Mac once it can, as for a phone in the same network
      --acts     moves the screen meanwhile, from the second second on, in the words of `era dev-hands`
    """

    private struct Picture { var arrived, taken: Millis; var shown, wait: Double; var bytes: Int; var isKey: Bool }

    private let began = ContinuousClock.now
    private let file: FileHandle?
    private let decoder = DevDecoder()
    private var pictures: [Picture] = []
    private var number: UInt64 = 0
    /// Since when a key frame has been waited for, and why.
    private var missing: (since: Millis, why: String)? = (.now, "start")
    private var failure: LiveProblem?
    private var isSilent = false
    private var line: (bits: Double, way: Double, uneven: Double, stall: Double)?
    /// Until when the line is busy with what is in it. Voice would stand behind that.
    private var busyUntil = 0.0
    private var playout = LivePlayout()

    private let isNear: Bool
    private init(file: FileHandle?, isNear: Bool, line: (bits: Double, way: Double, uneven: Double, stall: Double)?) { self.isNear = isNear; self.file = file; self.line = line }

    static func run(_ args: [String]) async throws -> Int32 {
        if args.isEmpty || args.contains("--help") { Terminal.out(help); return 0 }
        let o = try Options(args, values: ["leave", "broken", "silent", "acts", "line", "way", "uneven", "stall", "relay-folder"], flags: ["own-relay", "near"])
        guard let name = o.words.first, o.words.count <= 3 else { throw EraFailure(help) }
        let target = try await target(name), seconds = o.words.count > 1 ? Double(o.words[1]) ?? 10 : 10
        var file: FileHandle?
        if o.words.count > 2 {
            FileManager.default.createFile(atPath: o.words[2], contents: nil)
            file = try FileHandle(forWritingTo: URL(fileURLWithPath: o.words[2]))
        }
        let relay: any DevRelay = o.has("own-relay") ? try OwnRelay() : try await LocalRelay(folder: o["relay-folder"])
        defer { relay.stop() }
        let url = relay.url, room = try await RelayClient.createRoom(relay: url, secret: relay.secret), key = SecureChannel.newRootKey().base64url
        let config = RelayConfig(relay: url, room: room.room, token: room.macToken, rootKey: key)
        do {
            let code = try await measure(o, target, seconds, file, config, room, key)
            try await RelayClient.deleteRoom(config)
            return code
        } catch {
            try? await RelayClient.deleteRoom(config)
            throw error
        }
    }

    private protocol DevRelay { var url: String { get }; var secret: String { get }; func stop() }

    /// The one that the service uses, in a room that is gone afterwards: the way that the pictures really go.
    private struct OwnRelay: DevRelay {
        let url, secret: String
        init() throws {
            let (c, s) = try SettingsStore(home: .current).load()
            guard let url = c.relay, let secret = s.relaySecret else { throw EraFailure("no relay is set up") }
            (self.url, self.secret) = (url, secret)
        }
        func stop() {}
    }

    private final class LocalRelay: DevRelay {
        let url: String, secret = SecureChannel.newRootKey().base64url
        private let process = Process(), data = FileManager.default.temporaryDirectory.appendingPathComponent("era-live-\(UUID().uuidString)")
        init(folder: String?) async throws {
            guard let bun = Tools.find("bun", configured: nil) else { throw EraFailure("bun is missing") }
            let out = Pipe()
            process.executableURL = URL(fileURLWithPath: bun)
            process.arguments = ["src/main.ts"]
            process.currentDirectoryURL = folder.map { URL(fileURLWithPath: $0) } ?? URL(fileURLWithPath: #filePath).appendingPathComponent("../../../../relay").standardizedFileURL
            process.environment = ["ERA_RELAY_SECRET": secret, "PORT": "0", "ERA_DATA_DIR": data.path, "PATH": "/usr/bin:/bin", "HOME": NSHomeDirectory()]
            process.standardOutput = out
            try process.run()
            var port: String?
            for try await l in out.fileHandleForReading.bytes.lines { if let r = l.range(of: "listening port=") { port = String(l[r.upperBound...]); break } }
            guard let port else { process.terminate(); throw EraFailure("the relay did not start") }
            url = "http://127.0.0.1:\(port)"
        }
        func stop() {
            process.terminate(); process.waitUntilExit()
            try? FileManager.default.removeItem(at: data)
        }
    }

    private static func measure(_ o: Options, _ target: LiveTarget, _ seconds: Double, _ file: FileHandle?, _ config: RelayConfig, _ room: RelayClient.NewRoom, _ key: String) async throws -> Int32 {
        let url = config.relay
        let stream = UUID().uuidString
        let mac = try LiveSocket.Address(config, stream: stream)
        let phone = try await LiveSocket.Address(RelayClient.claim(PairingCode(relay: url, room: room.room, code: room.code, key: key, macName: "")), stream: stream)
        let line = (bits: (o["line"].flatMap(Double.init) ?? 1_000_000) * 1000, way: o["way"].flatMap(Double.init) ?? 0, uneven: o["uneven"].flatMap(Double.init) ?? 0, stall: o["stall"].flatMap(Double.init) ?? 0)
        return try await DevLive(file: file, isNear: o.has("near"), line: o["line"] ?? o["way"] ?? o["uneven"] ?? o["stall"] == nil ? nil : line).measure(target, seconds, mac: mac, phone: phone, leave: o["leave"].flatMap(Double.init), broken: o["broken"].flatMap(Double.init), silent: o["silent"].flatMap(Double.init), acts: o["acts"].map { $0.split(separator: ",").map(String.init) } ?? [])
    }

    static func target(_ name: String) async throws -> LiveTarget {
        if name == "test" { return .test }
        if name.hasPrefix("/") {
            guard case .app(let a) = await MacApp.find(name) else { throw EraFailure("This app cannot be shown: \(name)") }
            return .app(path: a.path, name: a.name)
        }
        if let url = BrowserAddress.page(name), name.contains(":") { return .browser(url: url, name: BrowserAddress.name(url)) }
        if UUID(uuidString: name) != nil { return .simulator(udid: name, name: name, app: nil) }
        struct List: Decodable { struct Device: Decodable { var name, udid: String }; var devices: [String: [Device]] }
        let r = await Tools.run("/usr/bin/xcrun", ["simctl", "list", "devices", "booted", "-j"], timeout: 20)
        guard let d = try? JSONDecoder().decode(List.self, from: r.out).devices.values.joined().first(where: { $0.name == name }) else { throw EraFailure("\(name) is not switched on") }
        return .simulator(udid: d.udid, name: name, app: nil)
    }

    private func say(_ s: String) { Terminal.out(String(format: "%6.2f s  %@", (ContinuousClock.now - began) / .seconds(1), s)) }

    private func measure(_ target: LiveTarget, _ seconds: Double, mac: LiveSocket.Address, phone: LiveSocket.Address, leave: Double?, broken: Double?, silent: Double?, acts: [String]) async throws -> Int32 {
        let show = LiveHelper().show(target, to: mac)
        let news = Task { for await n in show.news { self.heard(n) } }
        let moves = Task {
            guard !acts.isEmpty, (try? await Task.sleep(for: .seconds(2))) != nil else { return }
            guard let hands = show.hands else { return say("it can only be looked at") }
            for a in acts where !Task.isCancelled { _ = await DevHands.perform(a, hands, isQuiet: true) }
        }
        defer { moves.cancel() }
        var socket = try listen(phone)
        await socket.start()
        var isBrokenDue = broken != nil, isLeaveDue = leave != nil
        let end = began + .seconds(seconds)
        while failure == nil, ContinuousClock.now < end {
            try await Task.sleep(for: .milliseconds(20))
            let t = (ContinuousClock.now - began) / .seconds(1)
            if isBrokenDue, t >= broken! {
                isBrokenDue = false
                say("the phone asks for a key frame"); missing = (.now, "broken")
                await socket.send(.seen(number, isBroken: true))
            }
            if let silent, isSilent != (silent..<(silent + 12)).contains(t) {
                isSilent.toggle()
                say(isSilent ? "the phone falls silent after picture \(number)" : "the phone confirms again, at picture \(number)")
            }
            if isLeaveDue, t >= leave! {
                isLeaveDue = false
                say("the phone leaves"); await socket.stop()
                let before = pictures.count
                try await Task.sleep(for: .seconds(3))
                say("the phone comes back, \(pictures.count - before) pictures meanwhile"); missing = (.now, "back"); decoder.reset()
                socket = try listen(phone)
                await socket.start()
            }
        }
        let stopping = ContinuousClock.now
        await show.stop()
        say(String(format: "stopped in %.0f ms", (ContinuousClock.now - stopping) / .milliseconds(1)))
        await socket.stop()
        await news.value
        try? file?.close()
        report()
        return failure == nil && !pictures.isEmpty ? 0 : 1
    }

    private func heard(_ n: LiveNews) {
        switch n {
        case .ready: say("the helper is ready")
        case .failed(let p): say("failed: \(p.rawValue)"); failure = p
        }
    }

    private func listen(_ address: LiveSocket.Address) throws -> LiveSocket {
        let socket = try LiveSocket(address, role: .phone, usesNear: isNear)
        Task { for await e in socket.events { await self.received(e, from: socket) } }
        return socket
    }

    private func received(_ e: LiveSocket.Event, from socket: LiveSocket) async {
        switch e {
        case .peer(let isThere): say(isThere ? "the Mac is there" : "the Mac is not there")
        case .lost: say("the connection was lost")
        case .refused(let status): say("the relay refuses the phone: \(status)")
        case .packet(.video(let units, let sets, let at), let n):
            number = n
            let real = Date().timeIntervalSince1970 * 1000
            var came = real, queue = 0.0
            if let line {
                busyUntil = max(busyUntil, real) + Double(units.count * 8) / line.bits * 1000
                queue = busyUntil - real
                came = busyUntil + line.way / 2 + (Int.random(in: 0..<4) == 0 ? Double.random(in: 0...line.uneven) : 0)
                let phase = came.truncatingRemainder(dividingBy: 4_000)
                if phase < line.stall { came += line.stall - phase }
                if !isSilent {
                    let back = came - real + line.way / 2
                    Task { try? await Task.sleep(for: .milliseconds(back)); await socket.send(.seen(n, isBroken: false)) }
                }
            } else if !isSilent { await socket.send(.seen(n, isBroken: false)) }
            let now = Millis(came)
            if !sets.isEmpty {
                let what = missing.map { "\($0.why), after \(now - $0.since) ms" } ?? "not asked for"
                say("key frame \(n): \(what), \(units.count) bytes")
                missing = nil
            }
            guard pictures.contains(where: \.isKey) || !sets.isEmpty else { return }
            pictures.append(Picture(arrived: now, taken: Millis(at), shown: playout.due(at: at, now: came), wait: queue, bytes: units.count, isKey: !sets.isEmpty))
            if let problem = decoder.decode(units, sets: sets) { say("picture \(n) cannot be decoded: \(problem)") }
            write(units, sets: sets)
        case .packet: return
        }
    }

    /// As a file wants it: a start code in front of every unit instead of its length.
    private func write(_ units: Data, sets: [Data]) {
        let code = Data([0, 0, 0, 1])
        var d = sets.reduce(into: Data()) { $0 += code + $1 }, rest = units[...]
        while rest.count > 4 {
            let n = rest.prefix(4).reduce(0) { $0 << 8 | Int($1) }
            d += code + rest.dropFirst(4).prefix(n)
            rest = rest.dropFirst(4 + n)
        }
        try? file?.write(contentsOf: d)
    }

    private func report() {
        guard let first = pictures.first, let last = pictures.last else { return say("no picture") }
        let delays = pictures.map { $0.arrived - $0.taken }.sorted(), bytes = pictures.reduce(0) { $0 + $1.bytes }, time = Double(last.arrived - first.arrived) / 1000
        let gaps = zip(pictures.dropFirst(), pictures).map { $0.arrived - $1.arrived }
        say("\(pictures.count) pictures, \(pictures.count(where: \.isKey)) key frames, \(decoder.count) decoded, \(decoder.size)")
        say(String(format: "%.1f pictures a second, %d KB, %.0f kbit/s, longest gap %d ms", time > 0 ? Double(pictures.count - 1) / time : 0, bytes / 1000, time > 0 ? Double(bytes) * 8 / 1000 / time : 0, gaps.max() ?? 0))
        let steps = zip(pictures.dropFirst(), pictures).map { $0.shown - $1.shown }, busy = pictures.map(\.wait).sorted()
        let late = pictures.count { Double($0.arrived) > $0.shown + 1 }
        say(String(format: "shown %.0f ms after capture, %.0f%% in even steps, %d too late", zip(pictures, pictures.map(\.shown)).map { $1 - Double($0.taken) }.sorted()[pictures.count / 2],
                   Double(steps.count { abs($0 - 1000 / 60) < 2.5 }) * 100 / Double(max(steps.count, 1)), late))
        if line != nil { say(String(format: "voice would wait %.0f ms in the middle, %.0f ms for the slow ones, %.0f ms at most", busy[busy.count / 2], busy[busy.count * 95 / 100], busy.last!)) }
        say("from capture to arrival: \(delays[delays.count / 2]) ms in the middle, \(delays[delays.count * 95 / 100]) ms for the slow ones, \(delays.last!) ms at most")
    }
}

/// Decodes like the phone, to see that nothing is missing.
private final class DevDecoder {
    private var format: CMVideoFormatDescription?
    private var session: VTDecompressionSession?
    private(set) var count = 0
    private(set) var size = ""

    func reset() { format = nil; session = nil }

    func decode(_ units: Data, sets: [Data]) -> String? {
        if sets.count == 2 {
            session = nil
            sets[0].withUnsafeBytes { a in sets[1].withUnsafeBytes { b in
                let starts = [a.bindMemory(to: UInt8.self).baseAddress!, b.bindMemory(to: UInt8.self).baseAddress!]
                _ = CMVideoFormatDescriptionCreateFromH264ParameterSets(allocator: nil, parameterSetCount: 2, parameterSetPointers: starts, parameterSetSizes: [a.count, b.count],
                                                                       nalUnitHeaderLength: 4, formatDescriptionOut: &format)
            } }
            if let format {
                let d = CMVideoFormatDescriptionGetDimensions(format)
                size = "\(d.width)x\(d.height)"
                VTDecompressionSessionCreate(allocator: nil, formatDescription: format, decoderSpecification: nil, imageBufferAttributes: nil, outputCallback: nil, decompressionSessionOut: &session)
            }
        }
        guard let session, let format else { return "no key frame yet" }
        var sample: CMSampleBuffer?
        guard let block = try? CMBlockBuffer(length: units.count), (try? units.withUnsafeBytes { try block.replaceDataBytes(with: $0) }) != nil,
              CMSampleBufferCreateReady(allocator: nil, dataBuffer: block, formatDescription: format, sampleCount: 1, sampleTimingEntryCount: 0, sampleTimingArray: nil,
                                        sampleSizeEntryCount: 1, sampleSizeArray: [units.count], sampleBufferOut: &sample) == 0, let sample else { return "no sample" }
        let status = Box<OSStatus>(0)
        // Not asynchronous, so the handler has run when this returns.
        let s = VTDecompressionSessionDecodeFrame(session, sampleBuffer: sample, flags: [], infoFlagsOut: nil) { r, _, image, _, _ in
            status.value = r == 0 && image == nil ? -1 : r
        }
        guard s == 0, status.value == 0 else { return "\(s) \(status.value)" }
        count += 1
        return nil
    }
}

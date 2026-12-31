import EraCore
import EraVoice
import Foundation
import os

/// `era dev-look <session id> <question>…`: asks as in a call, but in writing. It runs inside the service, so it shows what the service may read, and how long it takes.
extension CLI {
    func devLook(_ args: [String]) throws {
        guard let id = args.first, args.count > 1 else { throw EraFailure("era dev-look <session id> <question>…") }
        let r = try client.call("dev-look", JSONValue(encoding: Service.LookArgs(sessionId: id, questions: Array(args.dropFirst()))))
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .withoutEscapingSlashes, .sortedKeys]
        Terminal.out(String(decoding: try e.encode(r), as: UTF8.self))
    }
}

extension Service {
    func tryLook(_ questions: [String], in session: String) async throws -> [JSONValue] {
        guard let place = lookPlace(session) else { throw EraFailure("Unknown session") }
        let voice = config.voice(home: home), looker = ClaudeLooker(claudePath: voice.claudePath, model: voice.quickModel, place: place)
        @Sendable func ms(_ t: ContinuousClock.Instant) -> JSONValue { .int(Int64((ContinuousClock.now - t) / .milliseconds(1))) }
        var began = ContinuousClock.now
        await looker.prepare()
        var out: [JSONValue] = [.object(["prepareMs": ms(began), "folders": .array(await place.folders(await place.story(ClaudeLooker.all)).map { .string($0) })])]
        for q in questions {
            // They speak about two and a half words a second.
            let words = q.split(separator: " ")
            for n in stride(from: 2, to: words.count, by: 2) {
                await looker.overhear(words.prefix(n).joined(separator: " "), said: [])
                try? await Task.sleep(for: .milliseconds(800))
            }
            await looker.overhear(q, said: [])
            began = .now
            let opening = Opening(), first = OSAllocatedUnfairLock<JSONValue>(initialState: .null)
            opening.then { [began] _ in let t = ms(began); first.withLock { $0 = t } }
            do {
                let f = try await looker.look(q, said: ["User: \(q)"], opening: opening)
                out.append(.object(["question": .string(q), "found": .bool(f.isFound), "answer": .string(f.answer), "firstMs": first.withLock { $0 }, "lookMs": ms(began)]))
            } catch { out.append(.object(["question": .string(q), "problem": .string("\(error)"), "lookMs": ms(began)])) }
        }
        await looker.close()
        return out
    }
}

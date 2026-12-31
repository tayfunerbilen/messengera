import EraCore
import Foundation

/// What was understood from one recording.
public enum Heard: Sendable, Equatable {
    case text(String)
    case silence
    /// Something was recorded, but the text cannot be trusted.
    case unclear
}

public protocol Transcriber: Sendable {
    /// Loads what is slow to load the first time. Optional.
    func prepare() async
    func transcribe(wav: URL, terms: [String]) async throws -> Heard
}

public extension Transcriber { func prepare() async {} }

/// Asks the warm server, if there is one, and otherwise runs `whisper-cli` once per recording.
public struct WhisperTranscriber: Transcriber {
    public var whisperPath: String
    public var modelPath: String
    public var timeout: TimeInterval
    public var server: WhisperServer?

    public init(whisperPath: String, modelPath: String, timeout: TimeInterval = 25, server: WhisperServer? = nil) {
        self.whisperPath = whisperPath; self.modelPath = modelPath; self.timeout = timeout; self.server = server
    }

    /// Written like the text we want back: Whisper copies spelling and punctuation from its prompt.
    static var vocabulary: String {
        tx("A developer is talking. Commit it, commits, push, build, branch, main, pull request, merge, deploy, API, env, backend, frontend, migration, production, staging, component, refactor, header, footer, localhost, logs.",
           tr: turkishVocabulary)
    }
    private static let turkishVocabulary = "Yazılımcı konuşuyor. Commit'i, commit'ler, push, build, branch'i, main'e, pull request, merge, deploy, API, env, backend, frontend, "
        + "migration, production'a, staging'e, component, refactor, header, footer, local'de, log'lar."

    /// Brings the model into the file cache, so the first real answer is not the slow one.
    public func prepare() async {
        if let server { return await server.prepare(whisperPath: whisperPath, modelPath: modelPath) }
        let wav = FileManager.default.temporaryDirectory.appendingPathComponent("era-warm-\(UUID().uuidString).wav")
        defer { try? FileManager.default.removeItem(at: wav) }
        guard (try? Wave.write([Int16](repeating: 0, count: 8000), to: wav)) != nil else { return }
        _ = try? await run(wav, prompt: "")
    }

    public func transcribe(wav: URL, terms: [String]) async throws -> Heard {
        guard try Wave.hasSpeech(wav) else { return .silence }
        let prompt = Self.prompt(terms: terms)
        let heard = Self.judge(try await run(wav, prompt: prompt), prompt: prompt, terms: terms)
        // With "Mehmet" in the prompt, a short "evet" comes back as that name; without it, it does not.
        // When the second run fails, the first one still counts.
        guard case .text(let text) = heard, Self.isOnlyTerms(text, terms),
              case .text(let plain) = Self.judge((try? await run(wav, prompt: Self.vocabulary)) ?? "", prompt: Self.vocabulary),
              YesNo.match(plain) != .other else { return heard }
        return .text(plain)
    }

    static func isOnlyTerms(_ text: String, _ terms: [String]) -> Bool {
        Set(Text.words(text)).isSubset(of: Text.words(terms.joined(separator: " ")))
    }

    private func run(_ wav: URL, prompt: String) async throws -> String {
        // A recording takes the server a fraction of a second. When it does not answer in a few, `whisper-cli` still has time.
        if let server, let text = try? await server.text(of: wav, prompt: prompt, timeout: 6) { return text }
        try Task.checkCancellation()
        return try await Tool.run(whisperPath, ["-m", modelPath, "-l", Language.current.rawValue, "-nt", "--no-prints", "-t", "8", "--prompt", prompt, wav.path], timeout: timeout)
    }

    static func prompt(terms: [String]) -> String {
        // The general words stay last: Whisper weighs the end of the prompt most.
        terms.isEmpty ? vocabulary : "\(terms.joined(separator: ", ")). \(vocabulary)"
    }

    // MARK: Judging the text

    static func judge(_ raw: String, prompt: String, terms: [String] = []) -> Heard {
        // "[Müzik]", "(gülüşmeler)", "*alkış*" describe sounds.
        let text = Text.trimmed(Text.replace(Text.replace(raw, "\\[[^\\]]*\\]|\\([^)]*\\)|\\*[^*]*\\*|♪", " "), "\\s+", " "))
        let words = Text.words(text)
        if words.isEmpty { return Text.trimmed(raw).isEmpty ? .silence : .unclear }
        if isHallucination(words) || isEcho(words, of: prompt) || isLooping(words) { return .unclear }
        return .text(repairTerms(text, context: terms.joined(separator: " ")))
    }

    /// Sentences Whisper invents from noise; they come from subtitles in its training data.
    private static let inventions = [
        "altyazi", "alt yazi", "izlediginiz icin tesekkur", "dinlediginiz icin tesekkur", "abone ol", "abone olmayi", "begen butonu", "kanalima", "videoyu begen",
        "bir sonraki videoda", "sonraki videoda gorus", "gorusmek uzere", "hosca kalin", "hoscakalin", "sesli betimleme", "ceviri ve altyazi", "seslendiren",
        "thanks for watching", "thank you for watching", "subtitles by", "amara org",
    ]
    private static let englishInventions = [
        "please subscribe", "like and subscribe", "subscribe to my channel", "subscribe to the channel", "forget to subscribe", "in the next video", "in the next one", "see you next video", "captions by", "transcribed by", "transcription by", "subtitles made by",
        "thanks for listening", "thank you for listening", "copyright", "www",
    ]
    /// Harmless as part of an answer, meaningless alone.
    private static let emptyAlone: Set<String> = ["tesekkurler", "tesekkur ederim", "sagolun", "mk", "m k", "altyazi m k", "you", "thank you", "bye"]
    private static let englishEmptyAlone = emptyAlone.union(["thank you very much", "thank you so much", "thank you thank you", "bye bye", "so", "the", "oh", "a"])

    private static func isHallucination(_ words: [String]) -> Bool {
        let joined = words.joined(separator: " ")
        if Language.current == .en, englishEmptyAlone.contains(joined) || words.count <= 12 && englishInventions.contains(where: { joined.contains($0) }) { return true }
        // "Abone ol'a bas" and "Alt yazıyı aç" are about what they look at. The subtitles say "basmayı unutmayın".
        if words.count > 1, words.count <= 8, let last = words.last, Text.matches(last, "^(bas|dokun|tikla|ac|kapat|goster|gizle|ekle|kaldir|buyut|kucult|degistir|duzelt|yap)$") { return false }
        return emptyAlone.contains(joined) || inventions.contains { joined.contains($0) } && words.count <= 12
    }

    private static func isEcho(_ words: [String], of prompt: String) -> Bool {
        if words.starts(with: ["yazilimci", "konusuyor"]) || words.starts(with: ["a", "developer", "is", "talking"]) { return true }
        // Four words in exactly the prompt's order are nobody's answer.
        guard words.count >= 4 else { return false }
        return " \(Text.words(prompt).joined(separator: " ")) ".contains(" \(words.joined(separator: " ")) ")
    }

    /// The decoder got stuck: "evet evet evet evet evet evet".
    private static func isLooping(_ words: [String]) -> Bool {
        words.count >= 6 && Set(words).count * 3 <= words.count
    }

    /// Fixes English terms that Whisper writes the Turkish way.
    static func repairTerms(_ text: String, context: String = "") -> String {
        // In English these are words of their own.
        if Language.current == .en { return Text.replace(text, "\\b([Cc])omit(s|ted|ting)?\\b", "$1ommit$2") }
        var t = text
        // "komite" is also a Turkish word, so it needs something about version control nearby.
        let folded = Text.folded(t + " " + context)
        let isAboutGit = Text.matches(folded, "\\b(commit|push|pus|branch|brenc|main|merge|git|at|atma|atalim|geri al\\w*|son|pull|squash|amend)\\b")
        t = Text.replace(t, "(?i)\\bkomm?it(?!e)(['’]?)(\\w*)", "commit'$2")
        if isAboutGit { t = Text.replace(t, "(?i)\\b(komite|comite|committee|commite)\\b", "commit") }
        t = Text.replace(t, "\\bcommit'(?!\\w)", "commit")
        t = Text.replace(t, "(?i)\\b(brenç|brench|branç)(['’]?)(\\w*)", "branch'$3")
        t = Text.replace(t, "\\bbranch'(?!\\w)", "branch")
        t = Text.replace(t, "(?i)\\bpu[şs]\\s+(et\\w*|yap\\w*|la\\w*)", "push $1")
        t = Text.replace(t, "(?i)\\b(mörç|merç|mörc)\\b", "merge")
        t = Text.replace(t, "(?i)\\b(bild|buyult|büyült)\\s+al(\\w*)", "build al$2")
        if let first = t.first, first.isLowercase, text.first?.isUppercase == true { t = first.uppercased() + t.dropFirst() }
        return t
    }
}

/// Words of the request that help Whisper: names, file names, English terms. Never anything that looks like a key.
enum Vocabulary {
    static func terms(for request: EraRequest) -> [String] {
        let sources = [request.sessionName, request.title, request.prompt, request.summary]
            + request.choices.map(\.label) + request.questions.flatMap { [$0.id] + $0.choices.map(\.label) }
        var seen = Set(Text.words(WhisperTranscriber.vocabulary)), out: [String] = []
        for source in sources {
            for sentence in Text.sentences(Text.speakable(source, limit: 1000)) {
                let words = sentence.split(whereSeparator: \.isWhitespace).map { $0.trimmingCharacters(in: CharacterSet(charactersIn: ".,;:!?()[]\"“”'’")) }
                for (i, w) in words.enumerated() {
                    guard isTerm(w, isFirst: i == 0), seen.insert(Text.folded(w)).inserted else { continue }
                    out.append(w)
                    if out.count == 14 { return out }
                }
            }
        }
        return out
    }

    private static func isTerm(_ w: String, isFirst: Bool) -> Bool {
        guard (3...24).contains(w.count) else { return false }
        // A long mix of letters and digits may be a token or an id.
        if w.count > 11, w.contains(where: \.isNumber) { return false }
        let hasCapital = w.first!.isUppercase && !isFirst
        let isCompound = w.dropFirst().contains { $0.isUppercase } || Text.matches(w, "^\\w+[._-]\\w+$")
        if Language.current == .en { return (hasCapital || isCompound) && !w.contains(where: { "'’".contains($0) }) }
        // Between Turkish words.
        let isEnglish = Text.matches(w.lowercased(), "[wxq]|sh|th|ck|oo|ee")
        return hasCapital || isCompound || isEnglish
    }
}

/// The little we need from a WAV file.
public enum Wave {
    struct Unreadable: Error {}

    /// Samples of a 16-bit mono PCM file.
    public static func samples(of file: Data) -> [Int16]? { try? samples(in: Data(file)) }
    static func samples(_ url: URL) throws -> [Int16] { try samples(in: Data(contentsOf: url)) }
    private static func samples(in d: Data) throws -> [Int16] {
        guard d.count > 44, d.prefix(4) == Data("RIFF".utf8), d[8..<12] == Data("WAVE".utf8) else { throw Unreadable() }
        func u32(_ o: Int) -> Int { Int(d[o]) | Int(d[o + 1]) << 8 | Int(d[o + 2]) << 16 | Int(d[o + 3]) << 24 }
        var o = 12
        while o + 8 <= d.count {
            let size = u32(o + 4)
            if d[o..<o + 4] == Data("data".utf8) {
                let end = min(d.count, o + 8 + size)
                return stride(from: o + 8, to: end - 1, by: 2).map { Int16(bitPattern: UInt16(d[$0]) | UInt16(d[$0 + 1]) << 8) }
            }
            o += 8 + size + size % 2
        }
        throw Unreadable()
    }

    /// Loudness (0…1) of each 30 ms.
    static func levels(_ s: [Int16]) -> [Double] {
        stride(from: 0, to: s.count, by: 480).map { start in
            let part = s[start..<min(start + 480, s.count)]
            let sum = part.reduce(0.0) { $0 + pow(Double($1) / 32768, 2) }
            return (sum / Double(part.count)).squareRoot()
        }
    }

    /// Careful on purpose: only recordings with nothing in them are called silent, the rest is Whisper's job.
    static func hasSpeech(_ url: URL) throws -> Bool {
        // 0.004 is about -48 dBFS. A word lasts at least 120 ms.
        levels(try samples(url)).filter { $0 > 0.004 }.count >= 4
    }

    /// Whisper listens to 30 s at a time, so nothing is lost when a long talk is written down in parts of that length.
    public static let part = 16_000 * 28
    /// Where the next part of a long talk ends: in the middle of the longest rest near its end. Nil: there is not enough for a part yet.
    /// `parts`: so many of them are wanted in one.
    public static func cut(_ s: [Int16], from start: Int, parts: Int = 1) -> Int? {
        let length = part * parts, rest = 6_400, step = 480
        guard s.count - start >= length + 16_000 else { return nil }
        let first = start + length / 2, energies = levels(Array(s[first..<(start + length)])).map { $0 * $0 }
        let n = rest / step
        guard energies.count > n else { return nil }
        var sum = energies[..<n].reduce(0, +), best = (sum, 0)
        for i in n..<energies.count {
            sum += energies[i] - energies[i - n]
            // The later of two that are as quiet.
            if sum <= best.0 * 1.05 { best = (min(sum, best.0), i - n + 1) }
        }
        return first + best.1 * step + rest / 2
    }

    static func write(_ s: [Int16], to url: URL) throws { try data(s).write(to: url) }

    /// A whole WAV file: 16 kHz, mono, 16-bit.
    public static func data(_ s: [Int16]) -> Data {
        var d = Data(capacity: 44 + s.count * 2)
        func u32(_ v: Int) { withUnsafeBytes(of: UInt32(v).littleEndian) { d.append(contentsOf: $0) } }
        func u16(_ v: Int) { withUnsafeBytes(of: UInt16(v).littleEndian) { d.append(contentsOf: $0) } }
        d.append(Data("RIFF".utf8)); u32(36 + s.count * 2); d.append(Data("WAVEfmt ".utf8))
        u32(16); u16(1); u16(1); u32(16000); u32(32000); u16(2); u16(16)
        d.append(Data("data".utf8)); u32(s.count * 2)
        // Every Mac is little endian.
        s.withUnsafeBytes { d.append(contentsOf: $0) }
        return d
    }
}

/// Runs a program and returns what it printed. Its error output is dropped.
enum Tool {
    enum Failure: Error { case timeout, exit(Int32) }

    static func run(_ path: String, _ arguments: [String], timeout: TimeInterval) async throws -> String {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: path)
        p.arguments = arguments
        p.standardInput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        let out = Pipe()
        p.standardOutput = out
        let running = Running(p)
        try p.run()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { done in
                DispatchQueue.global().asyncAfter(deadline: .now() + timeout) { running.kill(timedOut: true) }
                DispatchQueue.global(qos: .userInitiated).async {
                    let data = out.fileHandleForReading.readDataToEndOfFile()
                    let status = running.wait()
                    if running.timedOut { done.resume(throwing: Failure.timeout) } else if status != 0 { done.resume(throwing: Failure.exit(status)) } else {
                        done.resume(returning: String(decoding: data, as: UTF8.self))
                    }
                }
            }
        } onCancel: { running.kill(timedOut: false) }
    }

    private final class Running: @unchecked Sendable {
        private let process: Process
        private let lock = NSLock()
        private var expired = false
        private let ended = DispatchSemaphore(value: 0)
        /// `waitUntilExit` can miss the exit and block forever on a queue's thread, the handler does not.
        init(_ p: Process) {
            process = p
            p.terminationHandler = { [ended] _ in ended.signal() }
        }
        var timedOut: Bool { lock.withLock { expired } }
        func wait() -> Int32 { ended.wait(); return process.terminationStatus }
        func kill(timedOut: Bool) {
            guard process.isRunning else { return }
            if timedOut { lock.withLock { expired = true } }
            Darwin.kill(process.processIdentifier, SIGKILL)
        }
    }
}

import EraCore
import Foundation

/// Makes speech on the Mac.
public protocol SpeechMaker: Sendable {
    /// Empty while the model is not installed.
    var voices: [MacVoice] { get }
    /// Loads the model, so that the first sentence is not the slow one.
    func prepare()
    /// `VoiceCodec` packets, about a second of sound each. A new text stops the one before.
    func speak(_ text: String, voice: String) -> AsyncThrowingStream<Data, Error>
}

/// Runs `worker.py` while it is needed and for some minutes after that, because the model takes over 1 GB of memory.
final class VoiceWorker: SpeechMaker, @unchecked Sendable {
    enum Failure: Error { case notInstalled, ended, refused }

    private let home: EraHome
    private let log: EraLog
    // Everything below is touched on `q` only.
    private let q = DispatchQueue(label: "era.voice")
    private var process: Process?
    private var input: FileHandle?
    private var buffer = Data()
    private var lastId: UInt32 = 0
    private var job: Job?
    private var restTimer: DispatchWorkItem?

    private struct Job {
        let id: UInt32
        let encoder: VoiceEncoder
        let out: AsyncThrowingStream<Data, Error>.Continuation
    }

    private static let restAfter = 600.0

    init(home: EraHome, log: EraLog) { self.home = home; self.log = log }

    var voices: [MacVoice] { VoiceModel.isInstalled(home) ? VoiceModel.voices : [] }

    func prepare() { q.async { _ = self.wake() } }

    func speak(_ text: String, voice: String) -> AsyncThrowingStream<Data, Error> {
        AsyncThrowingStream { out in
            q.async {
                self.finish(Failure.ended)
                guard self.wake(), let encoder = VoiceEncoder() else { return out.finish(throwing: Failure.notInstalled) }
                self.lastId += 1
                let id = self.lastId
                self.job = Job(id: id, encoder: encoder, out: out)
                self.tell(["id": id, "voice": voice, "text": text])
                out.onTermination = { reason in
                    guard case .cancelled = reason else { return }
                    self.q.async {
                        guard self.job?.id == id else { return }
                        self.job = nil
                        self.tell(["id": id, "voice": voice, "text": ""])
                    }
                }
            }
        }
    }

    private func finish(_ error: Error?) {
        let j = job
        job = nil
        j?.out.finish(throwing: error)
    }

    private func tell(_ line: [String: Any]) {
        guard var d = try? JSONSerialization.data(withJSONObject: line) else { return }
        d.append(0x0a)
        do { try input?.write(contentsOf: d) } catch { gone(process) }
    }

    /// Starts the worker unless it runs, and puts off its rest.
    private func wake() -> Bool {
        restTimer?.cancel()
        let rest = DispatchWorkItem { [weak self] in self?.rest() }
        restTimer = rest
        q.asyncAfter(deadline: .now() + Self.restAfter, execute: rest)
        if process?.isRunning == true { return true }
        guard VoiceModel.isInstalled(home) else { return false }
        do { try Data(VoiceWorkerScript.text.utf8).write(to: VoiceModel.script(home), options: .atomic) } catch { return false }
        let p = Process(), i = Pipe(), o = Pipe()
        p.executableURL = VoiceModel.python(home)
        // Isolated: neither the environment nor the current folder decides what is imported.
        p.arguments = ["-I", VoiceModel.script(home).path, home.voice.path]
        p.environment = ["PATH": "/usr/bin:/bin", "HOME": NSHomeDirectory(), "HF_HUB_OFFLINE": "1"]
        p.currentDirectoryURL = home.voice
        p.standardInput = i
        p.standardOutput = o
        p.standardError = FileHandle.nullDevice
        p.terminationHandler = { [weak self] ended in self?.q.async { [weak self] in self?.gone(ended) } }
        o.fileHandleForReading.readabilityHandler = { [weak self] h in
            let d = h.availableData
            if d.isEmpty { h.readabilityHandler = nil } else { self?.q.async { [weak self] in self?.received(d, from: p) } }
        }
        do { try p.run() } catch {
            log.write("the voice could not start: \(error.localizedDescription)")
            return false
        }
        buffer = Data()
        process = p
        input = i.fileHandleForWriting
        return true
    }

    private func rest() {
        guard job == nil else { return }
        // The worker ends with its input.
        try? input?.close()
        input = nil
        process = nil
    }

    private func gone(_ p: Process?) {
        guard let p, process === p else { return }
        log.write("the voice ended by itself")
        process = nil
        input = nil
        finish(Failure.ended)
    }

    private func received(_ d: Data, from p: Process) {
        guard process === p else { return }
        buffer.append(d)
        while buffer.count >= 9 {
            func u32(_ o: Int) -> UInt32 { (0..<4).reduce(0) { $0 | UInt32(buffer[buffer.startIndex + o + $1]) << (8 * UInt32($1)) } }
            let id = u32(0), kind = buffer[buffer.startIndex + 4], n = Int(u32(5))
            guard buffer.count >= 9 + n else { return }
            let start = buffer.startIndex + 9
            let content = Data(buffer[start..<(start + n)])
            buffer.removeFirst(9 + n)
            guard let job, job.id == id else { continue }
            switch kind {
            case VoiceWorkerScript.audio:
                let packets = job.encoder.encode(content)
                if !packets.isEmpty { job.out.yield(packets) }
            case VoiceWorkerScript.end:
                let packets = job.encoder.encode(Data(), isLast: true)
                if !packets.isEmpty { job.out.yield(packets) }
                finish(nil)
            default: finish(Failure.refused)
            }
        }
    }
}

import EraCore
import Foundation

/// Turns one sentence at a time into sound. A new one replaces the one before. Used on one queue only.
protocol SoundEngine: AnyObject {
    var isInstalled: Bool { get }
    var isAwake: Bool { get }
    /// Id of the sentence, kind of the frame (`VoiceWorkerScript`) and its content.
    var received: ((UInt32, UInt8, Data) -> Void)? { get set }
    var ended: (() -> Void)? { get set }
    func wake() -> Bool
    func rest()
    /// An empty text only stops.
    func make(id: UInt32, voice: String, text: String)
}

/// `worker.py`, running.
final class VoiceProcess: SoundEngine, @unchecked Sendable {
    private let home: EraHome
    private let log: EraLog
    private let q: DispatchQueue
    private var process: Process?
    private var input: FileHandle?
    private var buffer = Data()
    /// After a crash the GPU is left alone until the service starts again.
    private var usesGPU = true
    var received: ((UInt32, UInt8, Data) -> Void)?
    var ended: (() -> Void)?

    init(home: EraHome, log: EraLog, queue: DispatchQueue) { self.home = home; self.log = log; q = queue }

    var isInstalled: Bool { VoiceModel.isInstalled(home) }
    var isAwake: Bool { process?.isRunning == true }

    func wake() -> Bool {
        if isAwake { return true }
        guard isInstalled else { return false }
        do { try Data(VoiceWorkerScript.text.utf8).write(to: VoiceModel.script(home), options: .atomic) } catch { return false }
        let p = Process(), i = Pipe(), o = Pipe()
        p.executableURL = VoiceModel.python(home)
        // Isolated: neither the environment nor the current folder decides what is imported.
        p.arguments = ["-I", VoiceModel.script(home).path, home.voice.path] + (usesGPU ? [] : ["cpu"])
        p.environment = ["PATH": "/usr/bin:/bin", "HOME": NSHomeDirectory(), "HF_HUB_OFFLINE": "1"]
        p.currentDirectoryURL = home.voice
        p.standardInput = i
        p.standardOutput = o
        p.standardError = FileHandle.nullDevice
        p.terminationHandler = { [weak self] ended in self?.q.async { [weak self] in self?.gone(ended) } }
        o.fileHandleForReading.readabilityHandler = { [weak self] h in
            let d = h.availableData
            if d.isEmpty { h.readabilityHandler = nil } else { self?.q.async { [weak self] in self?.read(d, from: p) } }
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

    /// The worker ends with its input.
    func rest() {
        try? input?.close()
        input = nil
        process = nil
    }

    func make(id: UInt32, voice: String, text: String) {
        guard var d = try? JSONSerialization.data(withJSONObject: ["id": id, "voice": voice, "text": text] as [String: Any]) else { return }
        d.append(0x0a)
        do { try input?.write(contentsOf: d) } catch { gone(process) }
    }

    private func gone(_ p: Process?) {
        guard let p, process === p else { return }
        log.write("the voice ended by itself")
        usesGPU = false
        process = nil
        input = nil
        ended?()
    }

    private func read(_ d: Data, from p: Process) {
        guard process === p else { return }
        buffer.append(d)
        while buffer.count >= 9 {
            func u32(_ o: Int) -> UInt32 { (0..<4).reduce(0) { $0 | UInt32(buffer[buffer.startIndex + o + $1]) << (8 * UInt32($1)) } }
            let id = u32(0), kind = buffer[buffer.startIndex + 4], n = Int(u32(5))
            guard buffer.count >= 9 + n else { return }
            let start = buffer.startIndex + 9
            let content = Data(buffer[start..<(start + n)])
            buffer.removeFirst(9 + n)
            if kind == VoiceWorkerScript.ready {
                log.write("the voice is ready (\(String(decoding: content, as: UTF8.self)))")
            } else {
                received?(id, kind, content)
            }
        }
    }
}

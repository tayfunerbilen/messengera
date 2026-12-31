import EraCore
import Foundation

/// Turns one sentence at a time into sound. A new one replaces the one before. Used on one queue only.
protocol SoundEngine: AnyObject {
    /// Of every model that is installed, in all languages.
    var voices: [MacVoice] { get }
    /// Ready for this voice.
    func isAwake(_ voice: String) -> Bool
    /// Id of the sentence, kind of the frame (`VoiceWorkerScript`) and its content.
    var received: ((UInt32, UInt8, Data) -> Void)? { get set }
    var ended: (() -> Void)? { get set }
    /// Only one model is loaded at a time: another one ends it, and `ended` is called.
    func wake(_ voice: String) -> Bool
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
    private var model: VoiceModel?
    /// After a crash of a model the GPU is left alone until the service starts again.
    private var offGPU: Set<String> = []
    var received: ((UInt32, UInt8, Data) -> Void)?
    var ended: (() -> Void)?

    init(home: EraHome, log: EraLog, queue: DispatchQueue) { self.home = home; self.log = log; q = queue }

    var voices: [MacVoice] { VoiceModel.installed(home).flatMap(\.voices) }
    func isAwake(_ voice: String) -> Bool { process?.isRunning == true && model?.voices.contains { $0.id == voice } == true }

    func wake(_ voice: String) -> Bool {
        if isAwake(voice) { return true }
        guard let m = VoiceModel.of(voice: voice), m.isInstalled(home) else { return false }
        do { try Data(m.script.utf8).write(to: m.scriptFile(home), options: .atomic) } catch { return false }
        if process != nil {
            rest()
            ended?()
        }
        let folder = m.home(home), p = Process(), i = Pipe(), o = Pipe()
        p.executableURL = m.python(home)
        // Isolated: neither the environment nor the current folder decides what is imported.
        p.arguments = ["-I", m.scriptFile(home).path, folder.path] + (offGPU.contains(m.id) ? ["cpu"] : [])
        p.environment = ["PATH": "/usr/bin:/bin", "HOME": NSHomeDirectory(), "HF_HUB_OFFLINE": "1"]
        p.currentDirectoryURL = folder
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
        model = m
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
        if let model { offGPU.insert(model.id) }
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

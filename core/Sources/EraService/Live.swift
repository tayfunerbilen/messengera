import EraCore
import EraVoice
import Foundation

public extension Dependencies {
    /// The real conversation, risk policy and question detector.
    static var live: Dependencies {
        let whisper = WhisperServer()
        var d = Dependencies(
            makeConversation: { EraVoice.makeConversation(request: $0, history: $1, config: $2, whisper: whisper, place: $3) },
            assessRisk: { i in
                RiskPolicy.assess(kind: i.kind, toolName: i.toolName, toolInput: i.toolInput.flatMap { try? String(decoding: EraJSON.encode($0), as: UTF8.self) },
                                  detail: i.detail, prompt: i.prompt, summary: i.summary, requested: i.requested)
            },
            needsAnswer: { QuestionDetector.needsAnswer($0) })
        d.ownName = NSFullUserName().split(separator: " ").first.map(String.init)
        d.warmUp = { c in Task { await whisper.prepare(whisperPath: c.whisperPath, modelPath: c.modelPath) } }
        d.coolDown = { await whisper.stop() }
        d.opening = { EraVoice.opening(of: $0) }
        d.makeSpeaker = { VoiceWorker(home: $0, log: $1) }
        d.liveStage = LiveHelper()
        return d
    }
}

import Foundation

/// A second opinion on a recording. It never decides anything: the model compares both transcripts and works out garbled words.
public protocol SecondEar: Sendable {
    /// Nil when nothing was understood, or when it does not work.
    func hear(wav: URL) async -> String?
}

/// Only for calls in Turkish: runs the small `ear` program (core/Tools/ear), which holds tinyasr with its Turkish model. On our recordings it is weaker than Whisper,
/// but it takes 0.1 s and its mistakes are other ones: with both transcripts the model understood 47 of 50 test sentences in noise and quiet instead of 44.
public struct TinyEar: SecondEar {
    static let model = "tr-az.tzf", vad = "silero_vad.onnx", program = "ear"
    private let folder: URL
    var timeout: TimeInterval = 5

    /// Nil when it is not installed.
    public init?(folder: URL) {
        guard Self.isInstalled(in: folder) else { return nil }
        self.folder = folder
    }

    public static func isInstalled(in folder: URL) -> Bool {
        [program, model, vad].allSatisfy { FileManager.default.fileExists(atPath: folder.appendingPathComponent($0).path) }
    }

    static let vocabulary = "commit push build branch main pull request merge deploy API env backend frontend migration production staging component refactor header footer"

    public func hear(wav: URL) async -> String? {
        func path(_ name: String) -> String { folder.appendingPathComponent(name).path }
        guard let text = try? await Tool.run(path(Self.program), [path(Self.model), path(Self.vad), Self.vocabulary, wav.path], timeout: timeout) else { return nil }
        let clean = Text.trimmed(Text.replace(text, "\\s+", " "))
        return clean.isEmpty || clean.count > 4_000 ? nil : clean
    }
}

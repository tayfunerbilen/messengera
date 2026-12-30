import EraCore
import Foundation

/// yazgı-tts-1 by Erkam Kavak (Apache-2.0): a small Turkish model that runs on this Mac.
enum VoiceModel {
    /// In the order in which the user hears them in the list.
    static let voices: [MacVoice] = (1...4).flatMap { n in
        [MacVoice(id: "female-0\(n)", name: "Yazgı \(2 * n - 1)", isFemale: true), MacVoice(id: "male-0\(n)", name: "Yazgı \(2 * n)", isFemale: false)]
    }

    private static let source = "https://huggingface.co/erkamk/yazgi-tts-1/resolve/744c2a5101cc53c482fcc9a6202287b359d55017/"
    private static let wheel = "dist/yazgi_tts-0.1.0-py3-none-any.whl"
    private static let files: [(path: String, checksum: String)] = [
        (wheel, "69aa6de7812dee43cf1f1a51fe62823b4a8fb270befd37920e3e16c13fb92c23"),
        ("LICENSE", "cfc7749b96f63bd31c3c42b5c471bf756814053e847c10f3eb003417bc523d30"),
        ("voices/female-01.npz", "c5bb96636f771ff121f5609c32369b8b38fefa4933c56c658521b9bb3aa6c70d"),
        ("voices/female-02.npz", "ebf6aa7355a23d69f52a987e0b6decc264ec8dc7f6f9ea74fb95ca7142b82331"),
        ("voices/female-03.npz", "f92303a09a4bca707ac5a2b48aa297d8846195d9f163e684d2f2db6d41b64370"),
        ("voices/female-04.npz", "c62fb8bd84795741c9cacc36b383472821dec6b3edb86f6df30cfceaf6036fc4"),
        ("voices/male-01.npz", "96e402930b217eb699efff754ac4382e431994c74e75c3a970e9d80e64a14354"),
        ("voices/male-02.npz", "50d4c31331c8390d7400cc763dda66c03245ca051602ab72ea02645c37244135"),
        ("voices/male-03.npz", "82256e9062d8915a59302c3b307014c635cc3c9ae5404c6b8623cc3abb36f19d"),
        ("voices/male-04.npz", "e939c9d178ae17eae841b2bbc84fd20ef5188ed6b7e388f670a265d481a04242"),
        ("model.pt", "ba8acbd3831062a5ed8a7bd0822fc21f6c97bbb9c7992df7afd20958a2fd3041"),
        ("codec.pt", "34bb58a62d31341a800ec57569036c044bb8882693a4990fa6675c1d0787c70b"),
    ]
    private static let packages = ["torch==2.16.0", "numpy==2.6.0", "soundfile==0.14.0", "normalizer-tr==0.7.0"]

    static func python(_ h: EraHome) -> URL { h.voice.appendingPathComponent("env/bin/python") }
    static func script(_ h: EraHome) -> URL { h.voice.appendingPathComponent("worker.py") }
    /// Written last, so a broken installation does not count.
    private static func mark(_ h: EraHome) -> URL { h.voice.appendingPathComponent("installed") }
    static func isInstalled(_ h: EraHome) -> Bool { FileManager.default.fileExists(atPath: mark(h).path) }

    /// Keeps files that are already there and whole.
    static func install(_ h: EraHome, say: @escaping @Sendable (String) -> Void) async throws {
        guard let uv = Tools.find("uv", configured: nil) else { throw EraFailure("Bunun için uv gerekiyor. Kurmak için: brew install uv") }
        try h.prepare()
        try? FileManager.default.removeItem(at: mark(h))
        for f in files {
            let target = h.voice.appendingPathComponent(f.path)
            if (try? WhisperModel.sha256(of: target)) == f.checksum { continue }
            say("İniyor: \(f.path)")
            try await WhisperModel.download(from: URL(string: source + f.path)!, to: target, checksum: f.checksum) { _, _ in }
        }
        say("Python ortamı hazırlanıyor…")
        try await run(uv, ["venv", "--quiet", "--allow-existing", "--python", "3.12", h.voice.appendingPathComponent("env").path])
        try await run(uv, ["pip", "install", "--quiet", "--python", python(h).path] + packages)
        try await run(uv, ["pip", "install", "--quiet", "--no-deps", "--python", python(h).path, h.voice.appendingPathComponent(wheel).path])
        try Data().write(to: mark(h))
    }

    static func remove(_ h: EraHome) throws {
        guard FileManager.default.fileExists(atPath: h.voice.path) else { return }
        try FileManager.default.removeItem(at: h.voice)
    }

    private static func run(_ uv: String, _ arguments: [String]) async throws {
        let o = await Tools.run(uv, arguments, timeout: 900)
        guard o.status == 0 else { throw EraFailure("Kurulum adımı başarısız: uv \(arguments.prefix(2).joined(separator: " "))\n\(String(decoding: o.err.suffix(600), as: UTF8.self))") }
    }
}

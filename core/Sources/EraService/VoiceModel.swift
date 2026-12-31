import EraCore
import Foundation

/// A model that speaks on this Mac, in a folder and a Python of its own. All of them are small and open, and may be used for anything.
struct VoiceModel: Sendable {
    struct File: Sendable { let path, source, checksum: String }

    /// For the command line: "phonon".
    let id: String
    let name: String
    let language: Language
    let license: String
    /// What is downloaded, with the Python packages.
    let megabytes: Int
    /// In the order in which the user hears them in the list.
    let voices: [MacVoice]
    /// Inside `voice/`. The first model lies in that folder itself.
    let folder: String?
    let files: [File]
    let packages: [String]
    /// Paths of files that are Python packages themselves.
    let wheels: [String]
    let script: String

    /// The first one of a language is its default.
    static let all = [yazgi, phonon, kokoro]

    static func standard(_ l: Language) -> VoiceModel { all.first { $0.language == l } ?? phonon }
    static func of(voice id: String) -> VoiceModel? { all.first { $0.voices.contains { $0.id == id } } }
    static func installed(_ h: EraHome) -> [VoiceModel] { all.filter { $0.isInstalled(h) } }

    /// yazgı-tts-1 by Erkam Kavak.
    static let yazgi = VoiceModel(
        id: "yazgi", name: "Yazgı", language: .tr, license: "Apache 2.0", megabytes: 1300,
        voices: (1...4).flatMap { n in
            [MacVoice(id: "female-0\(n)", name: "Yazgı \(2 * n - 1)", isFemale: true), MacVoice(id: "male-0\(n)", name: "Yazgı \(2 * n)", isFemale: false)]
        },
        folder: nil,
        files: files("https://huggingface.co/erkamk/yazgi-tts-1/resolve/744c2a5101cc53c482fcc9a6202287b359d55017/", [
            ("dist/yazgi_tts-0.1.0-py3-none-any.whl", "69aa6de7812dee43cf1f1a51fe62823b4a8fb270befd37920e3e16c13fb92c23"),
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
        ]),
        packages: ["torch==2.16.0", "numpy==2.6.0", "soundfile==0.14.0", "normalizer-tr==0.7.0"],
        wheels: ["dist/yazgi_tts-0.1.0-py3-none-any.whl"],
        script: VoiceWorkerScript.yazgi)

    /// Phonon 31M by Gradium, after Pocket TTS by Kyutai. It reads letters, so it needs no dictionary of sounds.
    static let phonon = VoiceModel(
        id: "phonon", name: "Phonon", language: .en, license: "Apache 2.0", megabytes: 90,
        voices: [
            voice("phonon", "Harper", isFemale: true), voice("phonon", "Easton", isFemale: false),
            voice("phonon", "Hadley", isFemale: true), voice("phonon", "Miles", isFemale: false),
            voice("phonon", "Everly", isFemale: true), voice("phonon", "Preston", isFemale: false),
            voice("phonon", "Tilly", isFemale: true, isBritish: true), voice("phonon", "Toby", isFemale: false, isBritish: true),
        ],
        folder: "phonon",
        files: files("https://huggingface.co/gradium/phonon-31m-en/resolve/a924866d9e6e2ad91fc3c797d3ef28587f021026/", [
            ("LICENSE", "c71d239df91726fc519c6eb72d318ec65820627232b2f796219e87dcf35d0ab4"),
            ("config.json", "b5d0f88353638370d94035b7d73d7d6577c0554d78f8d7ecfd40490aae39ae85"),
            ("tokenizer.json", "691a00068fa7b989f2f3e5ae5daa2d1a5bb319f2d5360deafcfb19a8bb6e7936"),
            ("model.q8.gguf", "a7d9aad2cd6dc66473f24a08bc6d2939030ef4d751ef82349361fbef3272dbae"),
        ]) + files("https://huggingface.co/gradium/phonon-voices/resolve/6eb682034a8b7ddf8b0cc14664975b93f1bcb403/", [
            ("voices/harper.safetensors", "voices/4SZHfMpw-p46Ywgs.safetensors", "6b3da6e2d796a20c51af892c482bd6509fb88267a221aff83c870843dee2a123"),
            ("voices/easton.safetensors", "voices/LMDIYE0Oa377Qh6Z.safetensors", "45c582673cb20edb04ddcca2b5a8865ddfb0a82599efadb269021e87d20fbdd4"),
            ("voices/hadley.safetensors", "voices/bXwrkHhURL1VFJdG.safetensors", "a879938aa9a2df0a8220bdadef88137929f71e887bd91e7db205bd5fa11661d2"),
            ("voices/miles.safetensors", "voices/d9XCyhjo4JhkHF1d.safetensors", "eab20e4f159b48cfbc01b1885804e24f681f80e7a64f909182763a4e3361bee8"),
            ("voices/everly.safetensors", "voices/vjFyp2BcCyTlUmYb.safetensors", "958ea94da14f46dd48c7f64adac11ed2ad2aa45f7ccd165dfebab5272664402e"),
            ("voices/preston.safetensors", "voices/qIxlZ7Ei8KvWlyQH.safetensors", "6e04b84d3ae8751b22bca0a4f63936f9cb648f4f2182b2d0788071ea1c0b68a1"),
            ("voices/tilly.safetensors", "voices/4rdlkbxRv4m3UQTW.safetensors", "1825368996affd46d115dc77a8e3b0b07dbc375e86109f8e3db44897d842c079"),
            ("voices/toby.safetensors", "voices/dME3IWyZBvmh1n1q.safetensors", "09ab315c7f4b72b4d71e66cb756184cedfb1f14d222d096e115bf95bfe7b29dc"),
        ]),
        packages: ["ptts==0.10.2", "numpy==2.6.0"],
        wheels: [],
        script: VoiceWorkerScript.phonon)

    /// Kokoro 82M by hexgrad, as the ONNX community packed it. Its dictionary has no espeak-ng (GPL) behind it: `guess` in the worker reads what is missing there.
    static let kokoro = VoiceModel(
        id: "kokoro", name: "Kokoro", language: .en, license: "Apache 2.0", megabytes: 160,
        voices: [
            voice("kokoro", "Heart", isFemale: true), voice("kokoro", "Michael", isFemale: false),
            voice("kokoro", "Bella", isFemale: true), voice("kokoro", "Emma", isFemale: true, isBritish: true),
        ],
        folder: "kokoro",
        files: files("https://huggingface.co/onnx-community/Kokoro-82M-v1.0-ONNX/resolve/1939ad2a8e416c0acfeecc08a694d14ef25f2231/", [
            ("tokenizer.json", "tokenizer.json", "77a02c8e164413299b4b4c403b14f8e0e1c1b727db4d46a09d6327b861060a34"),
            ("voices/heart.bin", "voices/af_heart.bin", "d583ccff3cdca2f7fae535cb998ac07e9fcb90f09737b9a41fa2734ec44a8f0b"),
            ("voices/michael.bin", "voices/am_michael.bin", "1d1f21dd8da39c30705cd4c75d039d265e9bc4a2a93ed09bc9e1b1225eb95ba1"),
            ("voices/bella.bin", "voices/af_bella.bin", "f69d836209b78eb8c66e75e3cda491e26ea838a3674257e9d4e5703cbaf55c8b"),
            ("voices/emma.bin", "voices/bf_emma.bin", "669fe0647f9dd04fcab92f1439a40eeb4c8b4ab1f82e4996fe3d918ce4a63b73"),
            ("model.onnx", "onnx/model_quantized.onnx", "fbae9257e1e05ffc727e951ef9b9c98418e6d79f1c9b6b13bd59f5c9028a1478"),
        ]) + files("https://github.com/explosion/spacy-models/releases/download/en_core_web_sm-3.8.0/", [
            ("dist/en_core_web_sm-3.8.0-py3-none-any.whl", "en_core_web_sm-3.8.0-py3-none-any.whl", "1932429db727d4bff3deed6b34cfc05df17794f4a52eeb26cf8928f7c1a0fb85"),
        ]),
        // All that spaCy brings along as well: a newer one of them has stopped it before.
        packages: """
            addict==2.4.0 annotated-doc==0.0.7 annotated-types==0.9.0 anyio==4.17.0 blis==1.3.4 catalogue==2.0.10 certifi==2026.11.20 charset-normalizer==3.5.3
            click==8.5.1 cloudpathlib==0.26.0 confection==1.3.4 cymem==2.0.16 docopt==0.6.2 flatbuffers==26.12.11 h11==0.16.0 httpcore2==2.18.4 httpx2==2.18.4
            idna==3.22 jinja2==3.1.6 markdown-it-py==4.4.0 markupsafe==3.0.4 mdurl==0.1.2 misaki==0.9.4 murmurhash==1.0.16 num2words==0.5.14 numpy==2.6.0
            onnxruntime==1.32.0 packaging==26.4 preshed==3.0.16 protobuf==7.37.1 pydantic==2.14.4 pydantic-core==2.50.5 pygments==2.21.1 regex==2026.12.32
            requests==2.34.2 rich==15.0.0 setuptools==84.2.1 shellingham==1.5.4 smart-open==10.1.0 spacy==3.8.21 spacy-legacy==3.0.12 spacy-loggers==1.0.5
            srsly==2.5.6 thinc==10.0.0 tqdm==4.70.2 truststore==0.10.5 typer==0.35.0 typing-extensions==4.16.0 typing-inspection==0.4.5 urllib3==2.8.1
            wasabi==1.1.3 weasel==1.1.0 wrapt==2.5.2
            """.split(whereSeparator: \.isWhitespace).map(String.init),
        wheels: ["dist/en_core_web_sm-3.8.0-py3-none-any.whl"],
        script: VoiceWorkerScript.kokoro)

    private static func voice(_ model: String, _ name: String, isFemale: Bool, isBritish: Bool = false) -> MacVoice {
        MacVoice(id: "en-\(model)-\(name.lowercased())", name: isBritish ? "\(name) (British)" : name, isFemale: isFemale, language: .en)
    }

    private static func files(_ source: String, _ list: [(path: String, name: String, checksum: String)]) -> [File] {
        list.map { File(path: $0.path, source: source + $0.name, checksum: $0.checksum) }
    }
    private static func files(_ source: String, _ list: [(path: String, checksum: String)]) -> [File] { files(source, list.map { ($0.path, $0.path, $0.checksum) }) }

    // MARK: On this Mac

    func home(_ h: EraHome) -> URL { folder.map { h.voice.appendingPathComponent($0) } ?? h.voice }
    func python(_ h: EraHome) -> URL { home(h).appendingPathComponent("env/bin/python") }
    func scriptFile(_ h: EraHome) -> URL { home(h).appendingPathComponent("worker.py") }
    /// Written last, so a broken installation does not count.
    private func mark(_ h: EraHome) -> URL { home(h).appendingPathComponent("installed") }
    func isInstalled(_ h: EraHome) -> Bool { FileManager.default.fileExists(atPath: mark(h).path) }

    /// Keeps files that are already there and whole.
    func install(_ h: EraHome, say: @escaping @Sendable (String) -> Void) async throws {
        guard let uv = Tools.find("uv", configured: nil) else { throw EraFailure(tx("This needs uv. To install it: brew install uv", tr: "Bunun için uv gerekiyor. Kurmak için: brew install uv")) }
        try h.prepare()
        try? FileManager.default.removeItem(at: mark(h))
        for f in files {
            let target = home(h).appendingPathComponent(f.path)
            if (try? WhisperModel.sha256(of: target)) == f.checksum { continue }
            say(tx("Downloading: \(f.path)", tr: "İniyor: \(f.path)"))
            try await WhisperModel.download(from: URL(string: f.source)!, to: target, checksum: f.checksum) { _, _ in }
        }
        say(tx("Setting up Python…", tr: "Python ortamı hazırlanıyor…"))
        try await run(uv, ["venv", "--quiet", "--allow-existing", "--python", "3.12", home(h).appendingPathComponent("env").path])
        try await run(uv, ["pip", "install", "--quiet", "--python", python(h).path] + packages)
        for w in wheels { try await run(uv, ["pip", "install", "--quiet", "--no-deps", "--python", python(h).path, home(h).appendingPathComponent(w).path]) }
        try Data().write(to: mark(h))
    }

    func remove(_ h: EraHome) throws {
        let fm = FileManager.default
        guard fm.fileExists(atPath: home(h).path) else { return }
        if folder != nil { try fm.removeItem(at: home(h)) }
        // The other models live inside the folder of the first one.
        let others = Set(Self.all.compactMap(\.folder))
        let rest = (try? fm.contentsOfDirectory(atPath: h.voice.path)) ?? []
        if folder == nil { for f in rest where !others.contains(f) { try fm.removeItem(at: h.voice.appendingPathComponent(f)) } }
        if (try? fm.contentsOfDirectory(atPath: h.voice.path))?.isEmpty == true { try fm.removeItem(at: h.voice) }
    }

    private func run(_ uv: String, _ arguments: [String]) async throws {
        let o = await Tools.run(uv, arguments, timeout: 900)
        guard o.status == 0 else {
            let step = "uv \(arguments.prefix(2).joined(separator: " "))\n\(String(decoding: o.err.suffix(600), as: UTF8.self))"
            throw EraFailure(tx("This step of the installation failed: \(step)", tr: "Kurulum adımı başarısız: \(step)"))
        }
    }
}

import EraCore
import Foundation

/// `era voice`
extension CLI {
    static var voiceHelp: String {
        tx("""
        era voice list             Shows the voices for this Mac, their size and what is installed
        era voice install [name]   Downloads and installs voices, by default those for the language of your phone. Needs uv.
        era voice remove [name]    Deletes them. Your phone then speaks with its own voice.
        era voice status           Shows if voices are installed
        """, tr: """
        era voice list             Bu Mac'e kurulabilen sesleri, boyutlarını ve kurulu olanları gösterir
        era voice install [ad]     Sesleri indirir ve kurar; ad vermezsen telefonunun dilindekileri. uv gerekir.
        era voice remove [ad]      Sesleri siler; telefon kendi sesiyle konuşur
        era voice status           Kurulu mu, gösterir
        """)
    }

    func voice(_ args: [String]) async throws {
        let standard = VoiceModel.standard(phoneLanguage), installed = VoiceModel.installed(home)
        switch args.first {
        case "install" where args.count < 3:
            let m = try args.count == 2 ? Self.model(args[1]) : standard
            try await m.install(home) { Terminal.out($0) }
            Terminal.out(tx("The voices are ready. Choose one on your phone in Settings > Voice.", tr: "Sesler hazır. Telefonda Ayarlar > Ses ekranından seçebilirsin."))
        case "remove" where args.count < 3:
            if args.count == 1, installed.count > 1 {
                let names = installed.map(\.id).joined(separator: ", ")
                throw EraFailure(tx("Which ones? Installed: \(names)", tr: "Hangileri? Kurulu olanlar: \(names)"))
            }
            try (args.count == 2 ? Self.model(args[1]) : installed.first ?? standard).remove(home)
            Terminal.out(tx("The voices are deleted.", tr: "Sesler silindi."))
        case "list" where args.count == 1:
            for m in VoiceModel.all { Terminal.out(Self.line(m, isInstalled: installed.contains { $0.id == m.id })) }
        case "status", nil:
            if let m = installed.first(where: { $0.language == standard.language }) { return Terminal.out(tx("The \(m.name) voices are installed.", tr: "\(m.name) sesleri kurulu.")) }
            Terminal.out(tx("The \(standard.name) voices aren't installed. To install them: era voice install", tr: "\(standard.name) sesleri kurulu değil. Kurmak için: era voice install"))
        case "render" where args.count == 3 || args.count == 4:
            try await render(into: args[1], sentences: args[2], voice: args.count == 4 ? args[3] : nil)
        default: throw EraFailure(tx("Usage: era voice list | install [name] | remove [name] | status", tr: "Kullanım: era voice list | install [ad] | remove [ad] | status"))
        }
    }

    /// As the service follows it.
    private var phoneLanguage: Language {
        guard let d = try? Data(contentsOf: home.state), let s = try? EraJSON.decode(ServiceState.self, from: d), let p = s.phone else { return .current }
        return p.hello.language ?? .tr
    }

    private static func model(_ id: String) throws -> VoiceModel {
        if let m = VoiceModel.all.first(where: { $0.id == id.lowercased() }) { return m }
        let names = VoiceModel.all.map(\.id).joined(separator: ", ")
        throw EraFailure(tx("There are no voices called \(id). You can choose from: \(names)", tr: "\(id) diye bir ses yok. Seçebileceklerin: \(names)"))
    }

    private static func line(_ m: VoiceModel, isInstalled: Bool) -> String {
        let language = m.language == .tr ? tx("Turkish", tr: "Türkçe") : tx("English", tr: "İngilizce")
        let size = m.megabytes < 1000 ? "\(m.megabytes) MB" : "\((Double(m.megabytes) / 1000).formatted(.number.precision(.fractionLength(1)).locale(Language.current.locale))) GB"
        let count = tx("\(m.voices.count) voices", tr: "\(m.voices.count) ses")
        let state = isInstalled ? tx("installed", tr: "kurulu") : tx("not installed", tr: "kurulu değil")
        let columns = [(m.id, 8), (language, 11), (count, 10), (size, 8), (m.license, 12)].map { $0.0.padding(toLength: $0.1, withPad: " ", startingAt: 0) }
        return "\(isInstalled ? "✓" : " ") \(columns.joined())\(state)\(m.id == VoiceModel.standard(m.language).id ? "" : tx(", an alternative", tr: ", seçenek"))"
    }

    /// For developers: the sound of the sentences that the app says by itself, one file per voice of the installed models that speak the current language.
    private func render(into folder: String, sentences: String, voice only: String?) async throws {
        let lines = try String(contentsOfFile: sentences, encoding: .utf8).split(separator: "\n").map(String.init)
        let worker = VoiceWorker(home: home, log: EraLog(url: home.log))
        let voices = worker.voices.filter { only == nil || $0.id == only }
        guard !voices.isEmpty else { throw EraFailure(tx("No such voice is installed for this language.", tr: "Bu dilde kurulu böyle bir ses yok.")) }
        for v in voices {
            var all: [String: Data] = [:]
            for text in lines {
                var sound = Data()
                for try await d in worker.speak(text, voice: v.id) { sound.append(d.audio) }
                all[VoiceCodec.key(text)] = sound
            }
            let file = URL(fileURLWithPath: folder).appendingPathComponent("speech-\(v.id).json")
            let e = JSONEncoder()
            e.outputFormatting = .sortedKeys
            try e.encode(all).write(to: file)
            Terminal.out("\(file.lastPathComponent): \(all.values.map(\.count).reduce(0, +) / 1024) KB")
        }
    }
}

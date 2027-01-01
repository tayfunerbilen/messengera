import AVFoundation
import EraCore
import Foundation

struct VoiceOption: Identifiable, Equatable, Sendable {
    enum Quality: Int, Comparable, Sendable {
        case standard = 1, enhanced = 2, premium = 3
        static func < (a: Self, b: Self) -> Bool { a.rawValue < b.rawValue }
        fileprivate var label: String {
            switch self {
            case .standard: String(localized: "Standard")
            case .enhanced: String(localized: "Enhanced")
            case .premium: String(localized: "Premium")
            }
        }
    }
    var id: String
    var name: String
    var quality: Quality
    /// What tells it from the others.
    var label: String

    init(id: String, name: String, quality: Quality, label: String? = nil) {
        self.id = id
        self.name = name
        self.quality = quality
        self.label = label ?? quality.label
    }
}

enum Voices {
    static let voiceKey = "voice.id"
    static let rateKey = "voice.rate"
    /// Names of the voices the user went to download.
    private static let wantedKey = "voice.wanted"
    /// What Apple offers. No app can ask for this list or start a download.
    static var better: [String] { Language.current == .tr ? ["Yelda", "Cem"] : ["Ava", "Zoe"] }

    /// The better voices that are not on this phone yet.
    static func missing(from voices: [VoiceOption]) -> [String] {
        better.filter { name in !voices.contains { $0.name == name && $0.quality > .standard } }
    }

    static func want(_ names: [String], defaults: UserDefaults = .standard) { defaults.set(names, forKey: wantedKey) }

    /// Chooses the voice the user wanted as soon as it is there.
    @discardableResult
    static func adoptWanted(from voices: [VoiceOption], defaults: UserDefaults = .standard) -> Bool {
        guard let names = defaults.stringArray(forKey: wantedKey), let v = voices.first(where: { names.contains($0.name) && $0.quality > .standard }) else { return false }
        defaults.set(v.id, forKey: voiceKey)
        defaults.removeObject(forKey: wantedKey)
        return true
    }

    // MARK: Voices of the Mac

    /// `[MacVoice]` as the Mac last sent them, in every language.
    static let macVoicesKey = "voice.mac"
    /// Marks a `MacVoice.id` under `voiceKey`.
    static let macPrefix = "mac:"

    /// Those that speak the language of the app. An older Mac has only Turkish ones and does not say so.
    static func macVoices(_ data: Data?) -> [MacVoice] { kept(data).filter { ($0.language ?? .tr) == .current } }
    private static func kept(_ data: Data?) -> [MacVoice] { data.flatMap { try? JSONDecoder().decode([MacVoice].self, from: $0) } ?? [] }
    static func keep(_ voices: [MacVoice], _ defaults: UserDefaults = .standard) {
        guard voices != kept(defaults.data(forKey: macVoicesKey)) else { return }
        defaults.set(try? JSONEncoder().encode(voices), forKey: macVoicesKey)
    }

    /// Nil also for a voice of another language: the app was switched since.
    static func chosenMacVoice(_ defaults: UserDefaults = .standard) -> String? {
        guard let id = defaults.string(forKey: voiceKey), id.hasPrefix(macPrefix) else { return nil }
        let voice = String(id.dropFirst(macPrefix.count))
        return macVoices(defaults.data(forKey: macVoicesKey)).contains { $0.id == voice } ? voice : nil
    }

    /// Sentences that the phone says by itself come with the app in every voice of the Mac.
    static func recorded(_ text: String, _ defaults: UserDefaults = .standard) -> SpeechFeed? {
        chosenMacVoice(defaults).flatMap { recording(text, voice: $0) }.map(SpeechFeed.init(whole:))
    }
    static func recording(_ text: String, voice: String) -> Data? {
        guard let u = Bundle.main.url(forResource: "speech-\(voice)", withExtension: "json"), let d = try? Data(contentsOf: u) else { return nil }
        return (try? JSONDecoder().decode([String: Data].self, from: d))?[VoiceCodec.key(text)]
    }

    static func speed(_ defaults: UserDefaults = .standard) -> Double {
        min(max(defaults.object(forKey: rateKey) as? Double ?? 1, rates.lowerBound), rates.upperBound)
    }

    static let rates = 0.8...1.4

    /// The voices of the iPhone for the language of the app.
    static func ofPhone() -> [VoiceOption] {
        let isTurkish = Language.current == .tr
        // English comes in many accents: the American one, which also has the best voices, and that of the user.
        let accents = [Language.current.tag, "en-\(Locale.current.region?.identifier ?? "")"]
        return AVSpeechSynthesisVoice.speechVoices()
            .filter { !$0.voiceTraits.contains(.isNoveltyVoice) && (isTurkish ? $0.language.hasPrefix("tr") : accents.contains($0.language) && !isMachine($0)) }
            .map { v in
                // System names carry the quality in parentheses, which has its own label here.
                let name = v.name.components(separatedBy: " (")[0]
                return VoiceOption(id: v.identifier, name: name, quality: v.quality == .premium ? .premium : v.quality == .enhanced ? .enhanced : .standard)
            }
            .sorted { ($1.quality, $0.name) < ($0.quality, $1.name) }
    }

    /// Eddy, Flo, Fred and the like: old voices for those who listen very fast. By name they would come before the others.
    private static func isMachine(_ v: AVSpeechSynthesisVoice) -> Bool { v.identifier.contains(".eloquence.") || v.identifier.contains(".speech.synthesis.") }

    /// The chosen voice, or the best one if none is chosen or it was removed from the phone.
    static func selected(from voices: [VoiceOption], id: String?) -> VoiceOption? {
        voices.first { $0.id == id } ?? voices.first
    }

    static func utterance(_ text: String, defaults: UserDefaults = .standard) -> AVSpeechUtterance {
        let u = AVSpeechUtterance(string: text)
        let voices = ofPhone()
        adoptWanted(from: voices, defaults: defaults)
        let id = selected(from: voices, id: defaults.string(forKey: voiceKey))?.id
        u.voice = id.flatMap(AVSpeechSynthesisVoice.init(identifier:)) ?? AVSpeechSynthesisVoice(language: Language.current.tag)
        u.rate = AVSpeechUtteranceDefaultSpeechRate * Float(speed(defaults))
        return u
    }
}

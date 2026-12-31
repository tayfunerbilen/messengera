import AVFoundation
import EraCore
import Foundation
import Testing
import UIKit
@testable import EraMessenger

/// Reads the catalogs and lists from the folder of the project, which the simulator can see.
private let project = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()

/// True in either language. `EnglishTests` has what is only true in English.
@Suite struct LanguageTests {
    private struct Catalog: Decodable {
        struct Entry: Decodable { var localizations: [String: Unit]?, shouldTranslate: Bool?, extractionState: String? }
        struct Unit: Decodable { var stringUnit: Text?, stringSet: Phrases?, variations: [String: [String: Unit]]? }
        struct Text: Decodable { var state: String, value: String }
        struct Phrases: Decodable { var state: String, values: [String] }
        var strings: [String: Entry]
    }

    private static func texts(_ u: Catalog.Unit?) -> [(state: String, value: String)] {
        guard let u else { return [] }
        return (u.stringUnit.map { [($0.state, $0.value)] } ?? []) + (u.stringSet.map { s in s.values.map { (s.state, $0) } } ?? [])
            + (u.variations ?? [:]).values.flatMap { $0.values.flatMap(texts) }
    }
    /// "%2$@ %1$lld" and "%lld %@" take the same values.
    private static func values(_ s: String) -> [String] {
        s.matches(of: /%(?:(\d)\$)?(lld|@)|\$\{\w+\}/).enumerated().map { i, m in "\(m.1.map(String.init) ?? (m.2 == nil ? "" : "\(i + 1)"))\(m.2 ?? m.0)" }.sorted()
    }

    /// `Tools/strings.py --check` also compares with the code.
    @Test(arguments: ["EraMessenger/Resources/Localizable", "EraMessenger/Resources/InfoPlist", "EraMessenger/Resources/AppShortcuts", "Shared/Shared"])
    func everyTextIsTranslated(name: String) throws {
        let strings = try JSONDecoder().decode(Catalog.self, from: Data(contentsOf: project.appending(path: name + ".xcstrings"))).strings
        #expect(!strings.isEmpty)
        for (key, s) in strings where s.shouldTranslate != false {
            #expect(s.extractionState != "stale", "\(key) is not used")
            let tr = Self.texts(s.localizations?["tr"])
            #expect(!tr.isEmpty && tr.allSatisfy { $0.state == "translated" && !$0.value.isEmpty }, "no Turkish for \(key)")
            if s.localizations?["tr"]?.stringSet == nil { for t in tr { #expect(Self.values(t.value) == Self.values(key), "\(key) and \(t.value) take different values") } }
        }
    }

    @Test func theListOfFixedSentencesIsComplete() throws {
        let list = try String(contentsOf: project.appending(path: "Tools/speech.\(Language.ofApp).txt"), encoding: .utf8)
        #expect(OwnSpeech.all == list.split(separator: "\n").map(String.init))
    }

    @Test func everyVoiceOfThisLanguageHasThem() throws {
        let files = try #require(Bundle.main.urls(forResourcesWithExtension: "json", subdirectory: nil)).map { $0.deletingPathExtension().lastPathComponent }.filter { $0.hasPrefix("speech-") }
        for voice in files.map({ String($0.dropFirst("speech-".count)) }) where voice.hasPrefix("en-") == (Language.ofApp == .en) {
            for t in OwnSpeech.all { #expect(Voices.recording(t, voice: voice) != nil, "\(voice): \(t)") }
        }
    }

    @Test func theAppFollowsThePhone() { #expect(Language.process == .ofApp && Bundle.main.preferredLocalizations.first == Language.process.rawValue) }

    @Test func onlyVoicesOfTheLanguageAreShown() throws {
        let suite = "voices-\(UUID())", defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let voices = [MacVoice(id: "female-01", name: "Yazgı 1", isFemale: true), MacVoice(id: "en-female-01", name: "Emma", isFemale: true, language: .en)]
        Voices.keep(voices, defaults)
        let data = defaults.data(forKey: Voices.macVoicesKey)
        defaults.set(Voices.macPrefix + "female-01", forKey: Voices.voiceKey)
        Language.$override.withValue(.tr) {
            #expect(Voices.macVoices(data) == [voices[0]] && Voices.chosenMacVoice(defaults) == "female-01")
        }
        Language.$override.withValue(.en) {
            #expect(Voices.macVoices(data) == [voices[1]] && Voices.chosenMacVoice(defaults) == nil, "the choice belongs to the other language")
            #expect(Voices.ofPhone().allSatisfy { AVSpeechVoice.language(of: $0.id)?.hasPrefix("en") == true })
        }
    }
}

/// `xcodebuild test … -testLanguage en -testRegion US -only-testing:EraMessengerTests/EnglishTests -only-testing:EraMessengerTests/LanguageTests`
@Suite(.enabled(if: Language.ofApp == .en)) struct EnglishTests {
    private let day = Calendar.current.startOfDay(for: .now)
    private func at(_ h: Int, _ m: Int = 0, days: Int = 0) -> Millis { Millis(Calendar.current.date(byAdding: .minute, value: days * 1440 + h * 60 + m, to: day)!.timeIntervalSince1970 * 1000) }
    /// The system puts a narrow space before "PM".
    private func plain(_ s: String) -> String { s.replacing(/[\u{202F}\u{A0}]/, with: " ") }

    @Test func timesAndDates() {
        #expect(plain(When.time(at(15, 5))) == "3:05 PM" && plain(When.time(at(0))) == "12:00 AM")
        #expect(plain(When.moment(at(15), now: at(8))) == "at 3:00 PM")
        let friday = at(9, days: 2)
        #expect(plain(When.moment(friday, now: at(8))) == "on \(friday.date.formatted(.dateTime.weekday(.wide).locale(Locale(identifier: "en_US")))) at 9:00 AM")
        #expect(plain(When.moment(at(9, days: 7), now: at(8))).wholeMatch(of: /on [A-Z][a-z]+ \d+ at 9:00 AM/) != nil, "the day of the week could mean today")
    }

    @Test func oneAndMany() {
        #expect(String(localized: "\(1) unread messages") == "1 unread message" && String(localized: "\(3) unread messages") == "3 unread messages")
        #expect(ChangeCount.spoken(1, 7) == "1 line added, 7 lines removed")
        #expect(CallTime.short(45) == "45 sec" && CallTime.short(130) == "2 min" && CallTime.short(3_900) == "1 hr 5 min")
        #expect(UsageLimit.words(47.8) == "47%")
    }

    @Test func aChatSaysWhatGoesOn() {
        let session = SessionInfo(id: "s", name: "Billing", project: "billing-api", isEnabled: true, isOnline: true)
        #expect(ChatStatus(problem: nil, session: session, live: nil).header == "online")
        #expect(ChatStatus(problem: .noNetwork, session: session, live: nil).header == "no internet")
        #expect(ChatStatus.withoutNow("Right now: Run the tests") == "Run the tests" && ChatStatus.withoutNow("Şu an: Testler") == "Testler", "the Mac may still write in the other language")
    }

    @Test func theButtonSaysNoLessThanItDoes() {
        func r(_ kind: RequestKind, _ risk: Risk) -> EraRequest {
            EraRequest(id: "r", sessionId: "s", sessionName: "Billing", kind: kind, risk: risk, title: "", summary: "", prompt: "", yesLabel: risk == .high ? "Yes, go" : nil, expiresAt: .now + 60_000)
        }
        #expect(r(.permission, .medium).yesTitle == "Allow" && r(.call, .low).yesTitle == "Yes")
        #expect(r(.permission, .high).yesTitle == "Approve" && r(.permission, .high).words(for: r(.permission, .high).decision(.allow)) == "I approve")
    }

    /// Texts in places with one line, on the narrowest iPhone.
    @Test func nothingIsCutOff() {
        func width(_ s: String, _ style: UIFont.TextStyle, _ weight: UIFont.Weight = .regular) -> CGFloat {
            (s as NSString).size(withAttributes: [.font: UIFont.systemFont(ofSize: UIFont.preferredFont(forTextStyle: style, compatibleWith: UITraitCollection(preferredContentSizeCategory: .large)).pointSize, weight: weight)]).width
        }
        for s in ["Speaker", "Message", "Mute", "End", "Cancel", "Call again"] { #expect(width(String(localized: .init(stringLiteral: s)), .subheadline) < 375 / 4 - 8, "\(s)") }
        // Between the button that leads back and the one that calls, beside the picture.
        for s in ["needs permission on your Mac", "waiting for your answer", "waiting for you on your Mac", "working in the background", "closed on your Mac"] {
            #expect(width(String(localized: .init(stringLiteral: s)), .caption1) < 375 - 2 * 64 - 60, "\(s)")
        }
        for s in ["Yes", "Allow", "Approve"] { #expect(width(String(localized: .init(stringLiteral: s)), .body, .semibold) < 110, "\(s)") }
        #expect(width(UsageLimit.day(at(23, 59, days: 1)), .subheadline) < 200)
    }
}

private enum AVSpeechVoice {
    static func language(of id: String) -> String? { AVSpeechSynthesisVoice(identifier: id)?.language }
}

import EraCore
import Foundation

extension Language {
    /// The translation that iOS chose for this app when it started: from the languages of the iPhone, or what was chosen here or on the app's page in the settings of iOS.
    static var ofApp: Language { best(of: Bundle.main.preferredLocalizations) }

    /// From the next start of the app on. The settings of iOS write the same.
    func choose(_ defaults: UserDefaults = .standard) { defaults.set([rawValue], forKey: "AppleLanguages") }

    /// As its speakers call it.
    var ownName: String { self == .tr ? "Türkçe" : "English" }

    /// Its translations, for the notifications: iOS does not tell them which language was chosen for the app.
    var texts: Bundle { Bundle.main.path(forResource: rawValue, ofType: "lproj").flatMap(Bundle.init(path:)) ?? .main }

    /// For dates and numbers. In English it depends on the region of the iPhone whether it is 2:05 PM or 14:05.
    static var formats: Locale {
        current == .en && Locale.current.language.languageCode == .english ? .current : current.locale
    }
}

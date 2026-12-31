import EraCore
import Foundation

extension Language {
    /// The translation that iOS chose for this app, from the languages of the iPhone or from the app's own page in Settings.
    static var ofApp: Language { best(of: Bundle.main.preferredLocalizations) }

    /// For dates and numbers. In English it depends on the region of the iPhone whether it is 2:05 PM or 14:05.
    static var formats: Locale {
        current == .en && Locale.current.language.languageCode == .english ? .current : current.locale
    }
}

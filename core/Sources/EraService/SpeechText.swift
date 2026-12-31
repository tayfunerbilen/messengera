import EraCore
import Foundation

/// A sentence of a text that is spoken. Sentences are made one by one, so that a kept one fits into any text.
struct SpeechPart: Equatable {
    /// What the model reads.
    let text: String
    /// So many Characters of the whole text are over at its end.
    let end: Int

    static func split(_ text: String, _ language: Language = .tr) -> [SpeechPart] {
        let c = Array(text)
        var parts: [SpeechPart] = [], start = 0, i = 0
        func add(_ end: Int) {
            let t = spoken(String(c[start..<end]))
            if t.contains(where: { $0.isLetter || $0.isNumber }) { parts.append(SpeechPart(text: t, end: end)) }
            start = end
        }
        while i < c.count {
            guard marks.contains(c[i]) else { i += 1; continue }
            let mark = i
            while i < c.count, marks.contains(c[i]) || closing.contains(c[i]) { i += 1 }
            guard i < c.count, c[i].isWhitespace, let next = c[i...].first(where: { !$0.isWhitespace }), !next.isLowercase else { continue }
            if c[mark] == ".", !endsSentence(c[start..<mark], language) { continue }
            add(i)
        }
        add(c.count)
        if let last = parts.popLast() { parts.append(SpeechPart(text: last.text, end: c.count)) }
        return parts
    }

    private static let marks: Set<Character> = [".", "!", "?", "…"], closing: Set<Character> = ["\"", "'", "”", "’", "»", ")"]
    private static let shortTurkish: Set<String> = ["dr", "doç", "prof", "av", "sn", "yrd", "vb", "vs", "örn", "bkz", "no", "tel"]
    /// Not "no" and "etc": a sentence can end with them.
    private static let shortEnglish: Set<String> = ["mr", "mrs", "ms", "dr", "prof", "st", "jr", "sr", "vs", "e.g", "i.e", "approx", "inc", "ltd"]

    /// "Dr. Ahmet", "A. Yılmaz" and the number of a list item go on.
    private static func endsSentence(_ before: ArraySlice<Character>, _ language: Language) -> Bool {
        let words = String(before).split(whereSeparator: \.isWhitespace)
        guard let last = words.last?.lowercased() else { return false }
        if last.allSatisfy(\.isNumber) { return words.count > 1 }
        return last.count > 1 && !(language == .tr ? shortTurkish : shortEnglish).contains(last)
    }

    /// The same sentence with and without its full stop is one sound.
    private static func spoken(_ s: String) -> String {
        let t = s.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        guard let last = t.last(where: { !closing.contains($0) }) else { return "" }
        return last.isLetter || last.isNumber ? t + "." : t
    }
}

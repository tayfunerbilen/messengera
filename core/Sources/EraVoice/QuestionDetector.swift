import Foundation

/// Does the last message of a finished turn wait for the user? A false yes rings the phone for nothing, so courtesy never counts.
public enum QuestionDetector {
    public static func needsAnswer(_ lastMessage: String) -> Bool {
        let text = Text.replace(lastMessage, "(?s)```.*?(```|$)", " ")
        let paragraphs = text.components(separatedBy: "\n").map(Text.trimmed).filter { !$0.isEmpty && !Text.matches($0, "^[-=*_|:\\s]+$") }
        // Only the end of a message asks. Look past options and courtesy that follow the question.
        var looked = 0
        for paragraph in paragraphs.reversed() {
            let sentences = Text.sentences(clean(paragraph))
            let real = sentences.filter { !isCourtesy($0) }
            if real.isEmpty { continue }
            if real.contains(where: isRequest) { return true }
            // A question in the middle of a paragraph that then goes on is answered by what follows.
            if let q = real.lastIndex(where: isQuestion) { return real.count - 1 - q <= 1 && !answersItself(real, after: q) }
            if isListItem(paragraph) { if looked < 12 { looked += 1; continue }; return false }
            return false
        }
        return false
    }

    private static func clean(_ s: String) -> String { Text.replace(s, "\\*\\*|__|`|^#+\\s*|^>\\s*", "") }

    private static func isListItem(_ s: String) -> Bool { Text.matches(s, "^\\s*(\\*\\*)?([-*•]|\\d{1,2}[.)]|[A-Za-z][.)]|\\|)\\s*") }

    private static func isQuestion(_ s: String) -> Bool { Text.matches(s, "\\?[\"'”’)\\]*]*$") }

    /// "Why? Because …"
    private static func answersItself(_ sentences: [String], after q: Int) -> Bool {
        guard q + 1 < sentences.count else { return false }
        return Text.matches(Text.folded(sentences[q]), "^(neden|nicin|niye|nasil|why|how|so what|the (result|catch|fix|problem|reason|cause)|what (does|did) (this|that|it) mean|peki neden|ne degisti|what changed|sonuc)\\b.{0,40}\\?")
            || Text.matches(Text.folded(sentences[q + 1]), "^(cunku|because|evet|hayir|yes|no)\\b")
    }

    /// Asks without a question mark: "I'm waiting for your approval", "Let me know which one you prefer".
    private static func isRequest(_ s: String) -> Bool {
        let t = Text.folded(s)
        if Text.matches(t, "\\b(istersen|isterseniz|dilersen|dilerseniz|if you('d| would)? (like|want|prefer)|feel free)\\b") { return false }
        return requests.contains { Text.matches(t, $0) }
    }

    private static let requests = [
        "\\b(onay|cevab|yanit|karar|tercih|secim|talimat|yonlendirme)\\w* (bekliyorum|ihtiyacim var|gerekiyor|gerek|lazim|verir misin)",
        "\\b(onaylarsan|onay verirsen|onayladiginda|karar verince|karar verirsen|secince|sectiginde)\\b",
        "\\b(hangi|hangisi|hangisini|nasil|ne)\\b.*\\b(soyle|soyler misin|belirt|sec|yaz|bildir)(in|iniz|ir misin|sen)?[.!:]?$",
        "\\b(karar|secim) (senin|sizin)\\b",
        "\\b(onaylar misin|onayla lutfen|lutfen onayla)\\b",
        "\\blet me know (which|what|how|whether|your (choice|decision|preference))\\b",
        "\\b(waiting (for|on) (your|you)|i need your (approval|input|decision|confirmation|go-ahead)|please (confirm|choose|pick|decide|approve)|your (call|decision)[.!]?$|tell me (which|how|whether))\\b",
        "\\bonce you (confirm|approve|decide)\\b",
        waitsForGo,
    ]

    /// "Let me know if I should go ahead" reads like a courtesy and still waits.
    private static let waitsForGo = "\\blet me know (if|when|whether) (i (should|can|may)|you('re| are) (ok|okay|happy|fine) with|you approve|it's (ok|okay|fine) to)\\b|\\b(just )?(say the word|give me the (go|green light|go-ahead))\\b|\\bi'll wait for your\\b|\\b(up to you|ready when you are)[.]?$"

    private static func isCourtesy(_ s: String) -> Bool {
        let t = Text.trimmed(Text.folded(s))
        if Text.matches(t, waitsForGo) { return false }
        return courtesy.contains { Text.matches(t, $0) }
    }

    private static let courtesy = [
        // "Is there anything else?"
        "\\bbaska (bir )?(sey|istedigin|istediginiz|sorun|sorunuz|konu|yardim|degisiklik)\\w*",
        "\\b(yardimci olabilecegim|yardimci olmami)\\b|\\b(eklemek|degistirmek|sormak) istedigin(iz)? (bir )?(baska )?(bir )?sey\\b",
        "\\banything else\\b|\\b(something|someone) else\\b.*\\?|\\bany (other |more |further )?questions\\b|\\bhow (else )?can i help\\b|\\bwhat('s| is) next\\b|\\bwhat would you like (to do|to work on|me to do) next\\b",
        "\\b(let me know|haber ver|soyle|soylemen yeterli|yazman yeterli)\\b.*\\b(if|istersen|isterseniz|olursa|gerekirse|takil\\w*|any)\\b",
        "\\bif (you|there|anything)\\b.*\\blet me know\\b|\\b(istersen|isterseniz|olursa|gerekirse|takilirsan|sorun olursa)\\b.*\\b(haber ver|soyle|yaz|sor|bildir)\\w*",
        // Offers of more work after the job is done.
        "^(istersen|isterseniz|dilersen|dilerseniz)\\b|\\b(istersen|isterseniz|dilersen)\\b.*\\b(ebilirim|abilirim|eyim|ayim)\\b|\\b\\w+(ebilirim|abilirim)[.!]$",
        "\\bif you('d| would)? (like|want)\\b|\\b(want|would you like) me to also\\b|\\bi can also\\b|\\bfeel free\\b|\\bhappy to\\b",
        "\\b(sirada|simdi) ne (var|yapalim|yapmak istersin)\\b|\\bnasil yardimci olabilirim\\b|\\bnasil gidiyor\\b",
        "\\b(kolay gelsin|iyi calismalar|hazir oldugunda|bol sans|enjoy|good luck)\\b",
    ]
}

import EraCore
import EraVoice
import Foundation

/// Decides whether a tap on the phone counts.
public enum DecisionCheck {
    public enum Verdict: Sendable, Equatable {
        case accepted(Outcome)
        case refused(DecisionReceipt.Result, String)
    }

    public static func check(_ d: Decision, for r: EraRequest?, tapKey: String, biometricKey: String, now: Millis) -> Verdict {
        guard let r, r.id == d.requestId else { return .refused(.rejected, closed) }
        // Signature first, so nothing about the request is told to anyone but the paired phone.
        guard d.isSigned(by: d.channel == .biometric ? biometricKey : tapKey) else {
            return .refused(.rejected, tx("The question couldn't be verified. Answer on your Mac.", tr: "Soru doğrulanamadı. Mac'inden cevapla."))
        }
        guard r.status.isOpen else {
            return .refused(r.status == .expired ? .expired : .alreadyDecided, closed)
        }
        guard now < r.expiresAt else { return .refused(.expired, closed) }
        guard d.actionHash == r.actionHash, r.computeActionHash() == r.actionHash else {
            return .refused(.rejected, changed)
        }
        if r.risk == .high, d.verdict == .allow || d.verdict == .answer, d.channel != .biometric {
            // The app asks for it before it signs; only a tap from a notification or a wrong app gets here.
            return .refused(.rejected, tx("This can't be undone. Open the chat to approve it.", tr: "Bu geri alınamaz. Sohbeti açıp onayla."))
        }
        return outcome(of: d, for: r)
    }

    private static var closed: String { tx("This question is closed.", tr: "Bu soru kapandı.") }
    private static var changed: String { tx("The question has changed. Read it again before you answer.", tr: "Soru değişti. Yeniden okuyup cevapla.") }

    private static func outcome(of d: Decision, for r: EraRequest) -> Verdict {
        let text = d.text?.trimmingCharacters(in: .whitespacesAndNewlines)
        let words = text?.isEmpty == false ? text : nil
        switch d.verdict {
        case .deny:
            return .accepted(Outcome(verdict: .deny, text: words, spoken: false))
        case .instruct:
            guard let words else { return .refused(.rejected, tx("The answer is empty.", tr: "Cevap boş.")) }
            // Without Face ID a note such as "evet, sil" must not become the approval it looks like.
            let isProven = r.risk < .high || d.channel == .biometric
            return .accepted(Outcome(verdict: .instruct, text: isProven ? words : words + " " + ApprovalNote.text, spoken: false))
        case .allow:
            guard r.kind != .question, r.choices.isEmpty else { return .refused(.rejected, tx("Choose an option.", tr: "Bir seçenek seç.")) }
            return .accepted(Outcome(verdict: .allow, text: words, spoken: false))
        case .answer:
            if let id = d.choiceId {
                guard let c = r.choices.first(where: { $0.id == id }) else { return .refused(.rejected, changed) }
                return .accepted(Outcome(verdict: .answer, choiceId: c.id, choiceLabel: c.label, text: words, spoken: false))
            }
            if !d.answers.isEmpty {
                let given = d.answers.mapValues { $0.filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty } }
                for q in r.questions where given[q.id, default: []].isEmpty { return .refused(.rejected, tx("Answer all of the questions.", tr: "Bütün soruları cevapla.")) }
                for (id, labels) in given {
                    guard let q = r.questions.first(where: { $0.id == id }) else { return .refused(.rejected, changed) }
                    guard q.allowsMultiple || labels.count == 1 else { return .refused(.rejected, tx("Choose only one option for this question.", tr: "Bu soruda tek seçenek seç.")) }
                }
                return .accepted(Outcome(verdict: .answer, answers: given, text: words, spoken: false))
            }
            guard let words, r.kind != .question else { return .refused(.rejected, tx("The answer is empty.", tr: "Cevap boş.")) }
            return .accepted(Outcome(verdict: .answer, text: words, spoken: false))
        }
    }
}

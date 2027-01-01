import Foundation

/// The sentences that the phone says by itself, without the Mac. The only place where they stand: every voice of the Mac has a recording of each one in the app.
/// `Tools/speech.en.txt` and `Tools/speech.tr.txt` list them for `era voice render`; a test compares.
enum OwnSpeech {
    /// Said when a voice is chosen.
    static var sample: String { String(localized: "Hi, the form is ready. I wanted to check with you before I send it.") }
    static var noMicrophone: String { String(localized: "I can't hear you because this app isn't allowed to use the microphone. I'll hang up for now. You can write to me in the chat.") }
    static var notHeard: String { String(localized: "I didn't catch that. Could you say it again?") }
    static var stillNotHeard: String { String(localized: "I can't hear you, so I'll hang up for now. You can write to me in the chat.") }
    static var notDelivered: String { String(localized: "What you said didn't reach your Mac. Could you say it again?") }
    static var noMac: String { String(localized: "I can't reach your Mac right now. I'll go on as soon as it's back.") }
    static var noReply: String { String(localized: "Your Mac isn't answering. I'll wait a little longer.") }
    static var cutOff: String { String(localized: "The sound cut out. Could you say that again?") }

    static var all: [String] { [sample, noMicrophone, notHeard, stillNotHeard, notDelivered, noMac, noReply, cutOff] }
}

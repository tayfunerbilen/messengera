import EraCore
import Foundation
import Testing
@testable import EraVoice

/// Every test here speaks English, whatever language the others use.
private func english<T>(_ body: () throws -> T) rethrows -> T { try Language.$override.withValue(.en, operation: body) }

/// What single sentences mean.
@Suite struct EnglishWordsTests {
    private static let readBack = "I'll delete the old table."

    @Test(arguments: [
        "Yes.", "Yeah, go ahead.", "Yep, do it.", "Sure thing.", "OK.", "Okay, sounds good.", "Go for it, please.", "Yes, delete it.", "Absolutely, no problem.", "I approve.", "Approved.", "Yes, you can do that.", "By all means.",
        "That's right.", "Evet.", "Tamam, onaylıyorum.",
    ]) func yes(_ s: String) { english { #expect(YesNo.match(s, about: Self.readBack) == .yes) } }

    @Test(arguments: [
        "No.", "Nope.", "No, don't.", "Please don't.", "No, don't delete it.", "Do not do that.", "Never mind.", "Cancel that.", "Absolutely not.", "I don't approve.", "No way, sorry.", "Hayır.", "Yok, vazgeç.",
    ]) func no(_ s: String) { english { #expect(YesNo.match(s, about: Self.readBack) == .no) } }

    @Test(arguments: [
        "Yeah, no.", "No, yeah.", "Sure, but not yet.", "Yes?", "Right.", "OK, so I looked at it.", "Yes, ship it.", "Yes, don't delete it.", "Not sure.", "I guess so.", "Why not?", "Go ahead and make it blue.",
        "The button says yes.", "Yes, but keep a backup.", "Hold on.", "Wait.", "Evet, silme.", "Yes, tomorrow.", "Yeah, right.", "Yes, I heard you.",
        // Not finished, or hardly heard.
        "Yes, and", "Okay and", "Yes, um", "Yeah, just", "Yes, I", "Yes, it", "Know.", "Uh-huh.",
    ]) func other(_ s: String) { english { #expect(YesNo.match(s, about: Self.readBack) == .other) } }

    /// "Yes, ship it" answers a question about publishing.
    @Test func aYesWithItsOwnVerb() {
        english {
            #expect(YesNo.match("Yes, ship it.", about: "I'll publish the new version.") == .yes)
            #expect(YesNo.match("Yep, send it.", about: "I'll send the form to Sarah.") == .yes)
            #expect(YesNo.match("Don't.", about: "I won't delete the files.") == .other)
        }
    }

    /// The other language may not be read as the opposite, in either kind of call.
    @Test func theOtherLanguage() {
        for l in Language.allCases {
            Language.$override.withValue(l) {
                for s in ["Hayır.", "No.", "Yok, silme.", "No, don't.", "Never.", "Evet, silme.", "Yes, don't.", "Stop.", "İptal."] {
                    #expect(YesNo.match(s, about: Self.readBack) != .yes, "\(l) \(s)")
                    #expect(Lexicon.hasNegation(s), "\(l) \(s)")
                }
                for s in ["Evet.", "Yes.", "Tamam.", "Okay."] {
                    #expect(YesNo.match(s) == .yes && !Lexicon.hasNegation(s), "\(l) \(s)")
                }
            }
        }
    }

    @Test(arguments: [
        "Yes, it doesn't matter.", "I don't care, go ahead.", "No, yeah, go ahead.", "Yeah, go for it, I'm not worried.", "Yes, nothing against it.",
        "I don't mind.", "No problem, go ahead.", "Why not, do it.", "Yes, no doubt about it.", "Don't worry, I'm sure.", "Yes, and stop asking me.", "Yes, nothing else.", "Sure, no objections.", "Go ahead, don't ask again.",
    ]) func soundsLikeANo(_ s: String) { english { #expect(!Lexicon.hasNegation(s) && Lexicon.hasAffirmation(s)) } }

    @Test(arguments: [
        "Yeah, no.", "I'm not sure.", "That doesn't sound good.", "Not okay.", "Don't go ahead.", "I can't say yes.", "Hold off on that.", "Yes, wait.", "I wouldn't do that.", "Don't worry about it.", "Leave it alone.", "Yes to the first, no to the rest.",
        "No, yeah.", "Okay, hands off.", "Yes, scratch that.", "Yes, bekle.", "Yes, silmeyelim.", "Sure, over my dead body.",
    ]) func isANo(_ s: String) { english { #expect(Lexicon.hasNegation(s) || !Lexicon.hasAffirmation(s)) } }

    @Test(arguments: ["The button says yes.", "I clicked okay and nothing happened.", "It's a yes or no question.", "So he said yes to the design.", "OK so I looked at the table.", "Not good.", "Yeah, I see.",
        "Yes, hello.", "Yeah, I'm here.", "Yes, go ahead, I'm listening.", "Good morning, Claude.", "Great question.", "Nice to hear from you.", "I'm fine, thanks.", "I'm good.", "All good here.", "Yeah, right.", "Yeah, like that's going to happen.",
        "She said go ahead.", "My boss said it's fine.", "I would approve that.", "Sarah has to approve it.", "I approved the other one yesterday.", "Last time I said yes it broke everything.", "Permission is what it asks for.", "Exactly what I was afraid of."])
    func holdsNoConsent(_ s: String) { english { #expect(!Lexicon.hasAffirmation(s)) } }

    @Test func conditions() {
        english {
            for s in ["Yes, but make it blue first.", "Only the first one.", "If the tests pass, yes.", "Yes, once the build is done.", "Yes, unless it's Friday.", "Sure, when Ali is back."] { #expect(Lexicon.changesTheAction(s) && Lexicon.hasCondition(s), "\(s)") }
            for s in ["Yes, if you want.", "Yes, once and for all.", "Okay then, yes.", "Yes, after all."] { #expect(!Lexicon.hasCondition(s), "\(s)") }
            // It only adds something.
            #expect(!Lexicon.changesTheAction("Yes, and run the tests as well.") && Lexicon.hasCondition("Yes, and run the tests as well."))
            for s in ["Yes, tomorrow.", "Sure, but not yet.", "Yes, the release can wait.", "Okay, later today."] { #expect(Lexicon.postpones(s, "I'll delete it."), "\(s)") }
            #expect(!Lexicon.postpones("Yes, leave it for tomorrow.", "Should I leave it for tomorrow?"))
            #expect(!Lexicon.postpones("Yes, do it. Talk to you later.", ""))
        }
    }

    @Test func comingBackAndWaiting() {
        english {
            for s in ["I'll check and let you know.", "Let me watch it and get back to you.", "Okay, I'll text you."] { #expect(Lexicon.promises(s), "\(s)") }
            for s in ["I'll let Sarah know.", "Let me know when it's done.", "Will you let me know?"] { #expect(!Lexicon.promises(s), "\(s)") }
            #expect(PutOff.written("Okay, I'll try it and let you know.") == .promise)
            #expect(PutOff.written("Fix the footer, I'll let you know about the rest tomorrow.") == nil)
            for s in ["One second, I'm reading it.", "Hold on.", "Hang on a minute.", "Can you wait a second?", "Let me see."] { #expect(Lexicon.asksToWait(s), "\(s)") }
            for s in ["The second one.", "Make the second button blue."] { #expect(!Lexicon.asksToWait(s), "\(s)") }
            for s in ["What was that?", "Sorry, what did you say?", "Can you repeat that, please?", "I didn't catch that.", "Say that again."] { #expect(Lexicon.missedIt(s), "\(s)") }
            for s in ["Yes, one more thing.", "Yes.", "There's something else."] { #expect(Lexicon.announcesMore(s), "\(s)") }
        }
    }

    @Test(arguments: ["Bye.", "No, that's all, thanks.", "Nope, I'm good.", "That's it for now.", "Okay, talk to you later.", "Nothing else, thank you.", "All good."]) func goodbye(_ s: String) { english { #expect(Lexicon.isGoodbye(s) && Lexicon.closes(s)) } }
    @Test(arguments: ["Yes.", "That's all wrong.", "No, the other one.", "Thanks to the new header it works.", "That's it, the blue one."]) func noGoodbye(_ s: String) { english { #expect(!Lexicon.isGoodbye(s)) } }

    @Test(arguments: [
        ("Delete it.", true), ("The header is too big, so make it smaller.", nil), ("I think the", false), ("Yes, and", false), ("Um", false), ("The second one", true), ("Well, I tried it and...", false), ("Is it done?", true), ("I want to", false), ("It works", true), ("Turn it on", nil),
        // A pause is not the end.
        ("Could you please", false), ("When I open it", false), ("If the tests pass", false), ("I think we should", false), ("Right now", false), ("It's too", false), ("And another thing.", false), ("Three things. First", false), ("There are two problems.", false),
        ("Fix the header, the footer", false), ("Hold on", false), ("Yes, make sure that", false), ("Yes, but only", false), ("The problem is that", false), ("Before you do that", false),
        ("Leave it as it is.", true), ("Yes, I am.", true), ("No, the second one.", true), ("It doesn't work.", true), ("Not that one.", true), ("Make it blue too.", true),
    ] as [(String, Bool?)]) func complete(_ s: String, _ is_: Bool?) { english { #expect(Completeness.of(s, choices: [Choice(id: "a", label: "Red"), Choice(id: "b", label: "Blue")]) == is_) } }

    @Test func handingOver() {
        let story = "I opened the page this morning on my phone and the list took quite a while to load. "
        english {
            for s in ["So please fix that.", "Can you look into it?", "Then add a spinner next to the title.", "That's all.", "Yes, go ahead.", "What do you think", "I think you should cache it.", "It should be faster.", "It needs to be faster.", "Speed it up.", "Bring back the old one.", "Your turn.", "Let me know what you find."] { #expect(Completeness.handsOver(story + s), "\(s)") }
            for s in ["The footer looked fine.", "Then I went back to the first page.", "You can see it in the header.", "Let me see.", "I pressed yes.", "I want to say something about the header too.", "It should have been faster.", "Close to the footer there was a gap."] { #expect(!Completeness.handsOver(story + s), "\(s)") }
        }
    }

    @Test func choices() {
        let colors = [Choice(id: "a", label: "Dark blue"), Choice(id: "b", label: "Green"), Choice(id: "c", label: "Red")], columns = [Choice(id: "a", label: "3 columns"), Choice(id: "b", label: "2 columns")]
        english {
            for (s, i) in [("The second one.", 1), ("Option two.", 1), ("I'll go with the third.", 2), ("Green, please.", 1), ("Dark blue.", 0), ("Number 3.", 2), ("One.", 0), ("The first one.", 0), ("İkinci.", 1), ("Uh, second one, please.", 1), ("The dark blue one.", 0), ("The last one.", 2)] { #expect(ChoiceMatcher.exact(s, choices: colors) == i, "\(s)") }
            for s in ["Not the second one.", "The second one but darker.", "Give me a second.", "Blue or green?", "The fourth one.", "Just a second.", "A second, please.", "That one.", "The one.", "I want one.", "Just one.", "You go first.", "First,", "One of the first two.", "Not red."] { #expect(ChoiceMatcher.exact(s, choices: colors) == nil, "\(s)") }
            #expect(ChoiceMatcher.isPlaceOrNumber("Two.", choices: columns) == false && ChoiceMatcher.exact("Two.", choices: columns) == 1)
            #expect(ChoiceMatcher.exact("Three.", choices: columns) == 0)
            #expect(ChoiceMatcher.ordinalsMentioned("First, open the page and give me a second.") == [])
            #expect(ChoiceMatcher.ordinalsMentioned("I like the first and the third.") == [0, 2])
            #expect(ChoiceMatcher.imageNumber("Photo 2 looks better.") == 2)
            #expect(ChoiceMatcher.imageNumber("The second image is too dark.") == 2)
            #expect(ChoiceMatcher.imageNumber("Give me a second, the image is loading.") == nil)
        }
    }

    @Test(arguments: [
        "The build is green. Want me to push it?", "Should I delete the old table?", "Which one do you prefer?\n\n1. Red\n2. Blue", "I need your approval before I go on.", "Let me know which color you want.", "Let me know if I should go ahead with the migration.",
        "Two ways are possible. Let me know how you want to proceed.", "Say the word and I'll merge it.", "Does that work for you?", "Ready to deploy. Shall I?",
    ]) func waits(_ s: String) { #expect(QuestionDetector.needsAnswer(s)) }
    @Test(arguments: [
        "Done. Let me know if you have any questions.", "All tests pass. Is there anything else you need?", "Fixed. If you'd like, I can also add tests.", "Why did it fail? Because the key was missing.", "Everything is merged. Happy to help with more.", "Want me to also update the docs?",
        "The fix? One missing comma in the config.",
    ]) func waitsForNothing(_ s: String) { #expect(!QuestionDetector.needsAnswer(s)) }
}

@Suite struct EnglishRiskTests {
    @Test(arguments: [
        "Delete the old table.", "Get rid of the unused files.", "Clear the users table.", "Ship it.", "Push it to production.", "Roll it out to everyone.", "Take the site down.", "Shut down the production server.", "Pay the invoice.", "Charge the customer $50.",
        "Send the offer to the client.", "Share the API key with Mark.", "Post it on Twitter.", "Force push it.", "Don't archive it, delete everything.", "Don't ask again, just delete it.", "Never mind, delete it.", "Delete it without asking.", "It's not working delete the table.",
        "Cancel the subscription.", "Wipe the database.", "Overwrite the production data.", "Make the repo public.", "Email the customers about it.",
        "Deploy the new version.", "Merge it and deploy.", "Can you deploy the site?", "Remove everything.", "Get rid of it.", "Nuke it.", "Kill the production server.", "Restart the production database.", "Throw away my changes.", "Roll back the release.",
        "Submit it to the App Store.", "Put it on TestFlight.", "Invite the whole team.", "Message Mark on Slack.", "Post it in the Slack channel.", "Send him the contract.", "Order it.", "Upgrade to the paid plan.", "Send Mark 200 dollars.", "Clean the database.",
        "Rotate the keys.", "Close his account.", "I want them deleted.",
        // The words around it do not hide it.
        "When you're done delete it.", "If the tests pass deploy it.", "After lunch delete the table.", "Did you test it? Okay, deploy it to production.", "Is it still there, delete it?", "Send me the list and email the customers.", "Nothing is using it, delete it.",
        "Why don't you just delete it?", "Which backups are old? Delete those.", "When you delete the table, also delete the backup.", "I don't want to keep it so delete it.",
        // The other language.
        "Eski tabloyu sil.", "Bunu canlıya al.",
    ]) func risky(_ s: String) { english { #expect(RiskPolicy.isRiskyInstruction(s)) } }

    @Test(arguments: [
        "Don't delete the table.", "Do not push it to production.", "Never send the offer to the client.", "Make the delete button red.", "Clear the text field when it loses focus.", "Remove the border from the table header.", "Rename the delete function.", "Make the text bigger.",
        "Run the tests again.", "Don't deploy to production, put it on staging.", "Move the footer down a bit.", "Reset the filter when I close the panel.", "Tabloyu silme.", "Instead of deleting the table, rename it.",
        // Spoken about, not ordered.
        "Did you delete the old table?", "How do I delete my account?", "Who sent the email to the customers?", "When I delete a message the list jumps.", "The app crashes when I delete a message.", "Add a button that deletes the account.", "Add a test for deleting users.",
        "I don't want you to delete anything.", "Don't you dare delete it.", "Nothing should be deleted.", "Hold off on deleting the old users table for now.", "Deploy it to staging.", "Deploy it to the test server.", "Fix the deploy script.", "Write the release notes.", "Order the list by date.", "Kill the animation.", "Get rid of that gap.",
        "Send me an email when it's done.", "Release the lock when it's done.", "I deleted the file already.",
    ]) func harmless(_ s: String) { english { #expect(!RiskPolicy.isRiskyInstruction(s)) } }

    /// What the session wrote counts in both languages, whatever the call is held in.
    @Test(arguments: Language.allCases) func contentInEitherLanguage(_ l: Language) {
        Language.$override.withValue(l) {
            for (p, s) in [("Should I drop the old users table?", ""), ("Want me to go ahead?", "The unused backups will be deleted."), ("Shall I send it?", "The email to the client is ready."), ("Should I remove them?", "There are 3 unused tables."), ("Can I take it live now?", ""),
                           ("Should I go ahead?", "Ready to deploy to production."), ("Should I clean them up?", "There are 12 stale branches."), ("Should I discard it?", "There's an uncommitted change in the way."), ("Should I revert the last release?", ""), ("Shall we launch?", "Everything passes."),
                           ("Should I submit it?", "The app is ready for the App Store."), ("Should I subscribe?", "The plan costs $20 a month."),
                           ("Eski tabloyu sileyim mi?", ""), ("Devam edeyim mi?", "Sırada eski yedekleri silmek var."), ("Göndereyim mi?", "Müşteriye mail hazır.")] {
                #expect(RiskPolicy.assess(kind: .stopped, detail: "\(s)\n\(p)", prompt: p, summary: s) == .high, "\(l) \(p)")
            }
            for (p, s) in [("Does the new voice sound better?", "The voice is changed."), ("Do you like the new design?", ""), ("Is the page fast enough now?", ""), ("Anything else?", "I deleted the unused import, all tests pass."), ("Should I add one for renaming too?", "I added a test for deleting users."), ("Do you like it?", "The drop shadow is softer now."), ("Yeni ses nasıl?", "")] {
                #expect(RiskPolicy.assess(kind: .stopped, detail: "\(s)\n\(p)", prompt: p, summary: s) < .high, "\(l) \(p)")
            }
            #expect(RiskPolicy.assess(kind: .permission, toolName: "Bash", toolInput: #"{"command":"rm -rf build"}"#) == .high)
        }
    }

    @Test func inventions() {
        english {
            #expect(WordRisk.invented(in: "Delete the old table.", notIn: "Rename the old table."))
            #expect(WordRisk.invented(in: "Make it blue and then push it.", notIn: "Make it blue."))
            #expect(WordRisk.invented(in: "I approve the plan.", notIn: "The plan looks long."))
            #expect(!WordRisk.invented(in: "Don't ship it before testing it.", notIn: "Don't ship it before you've tested it."))
            // What a yes starts, in the words of the call.
            #expect(!WordRisk.invented(in: "I'll delete the old invoices table.", notIn: "Eski fatura tablosunu sileceğim.", mayRename: true))
            #expect(!WordRisk.invented(in: "I'll put the new version live.", notIn: "Yeni sürümü canlıya alacağım.", mayRename: true))
            #expect(WordRisk.invented(in: "I'll delete the invoices table.", notIn: "Fatura tablosunu yeniden adlandıracağım.", mayRename: true))
        }
    }
}

/// What is read out.
@Suite struct EnglishSentencesTests {
    @Test(arguments: [
        ("Should I send the form to Sarah?", "I'll send the form to Sarah."), ("Want me to push the fix to main?", "I'll push the fix to main."), ("Do you want me to also update the docs?", "I'll also update the docs."), ("Shall we deploy the new version?", "We'll deploy the new version."),
        ("Is it okay if I install three?", "I'll install three."), ("Would you like me to commit?", "I'll commit."), ("So, can I drop the old users table?", "I'll drop the old users table."), ("Should I send it to Mr. Smith?", "I'll send it to Mr. Smith."),
        ("Is the blue one fine?", "You're agreeing to this: “Is the blue one fine?”"), ("Shouldn't I delete the table?", "You're agreeing to this: “Shouldn't I delete the table?”"), ("The form is ready, should I send it to Sarah?", "You're agreeing to this: “The form is ready, should I send it to Sarah?”"),
        ("Eski tabloyu sileyim mi?", "You're agreeing to this: “Eski tabloyu sileyim mi?”"),
    ]) func statements(_ q: String, _ s: String) { english { #expect(Composer.statement(from: q) == s) } }
    @Test(arguments: ["Should I go ahead?", "Shall I do it now?", "Does that sound good?", "Want me to proceed with the changes?", "Should I delete them?", "Devam edeyim mi?"]) func saysNothing(_ q: String) { english { #expect(Composer.statement(from: q) == nil) } }

    @Test func plainQuestions() {
        english {
            for q in ["Should I send it?", "Want me to deploy the new version?", "Does that sound good?", "The form is ready. Can I send it?", "Devam edeyim mi?"] { #expect(request(.call, prompt: q).isPlainYesNo, "\(q)") }
            for q in ["Red or blue?", "Which one do you like?", "How should I do it?", "Do you mind if I delete it?", "Shouldn't I send it?", "Should I not send it?", "Should I send it? And delete the draft?"] { #expect(!request(.call, prompt: q).isPlainYesNo, "\(q)") }
        }
    }

    @Test func wordsBesideAYes() {
        english { #expect(RequestConversation.besides("Run the tests.") == "Also: Run the tests." && RequestConversation.besides("Also run the tests.") == "Also run the tests.") }
        #expect(Language.$override.withValue(.tr) { RequestConversation.besides("Testleri çalıştır.") } == "Ayrıca: Testleri çalıştır.")
    }

    @Test func openings() {
        english {
            func opening(_ r: EraRequest) -> String { Composer(request: r).opening() }
            #expect(opening(request(.call, prompt: "Should I send the form to Sarah?", summary: "The form is **ready**.", images: 2)) == "The form is ready. I added 2 photos to the chat. If you talk about one, say its number, like photo 2. Should I send the form to Sarah?")
            #expect(opening(request(.permission, detail: "git add . && git commit -m x && git push", tool: "Bash")) == "I'd like to stage the changes, commit and push. Can I do that?")
            #expect(opening(request(.permission, summary: "Purpose: Run the call tests.", detail: "swift test", tool: "Bash")).hasSuffix(" That's to run the call tests. Can I do that?"))
            #expect(opening(request(.permission, summary: "Purpose: Syntax check of the page.", detail: "swift test", tool: "Bash")).hasSuffix(" Purpose: Syntax check of the page. Can I do that?"))
            #expect(opening(request(.plan, summary: "A new screen comes in.")) == "I've put together a plan. A new screen comes in. The full plan is in the chat. Do you approve the plan?")
            #expect(opening(request(.call, prompt: "Which color?", choices: [Choice(id: "a", label: "Red"), Choice(id: "b", label: "Blue")])) == "Which color? The options are: First, Red. Second, Blue.")
            #expect(EraVoice.opening(of: request(.call, prompt: "Should I send it?")) == "Should I send it?")
        }
        #expect(Language.$override.withValue(.tr) { EraVoice.opening(of: request(.call, prompt: "Göndereyim mi?")) } == "Göndereyim mi?")
    }

    @Test(arguments: [
        ("rm -rf build", "Wants to delete build"), ("npm test", "Wants to run the tests"), ("git push --force origin main", "Wants to force push and overwrite the remote history"), ("psql -c 'DROP TABLE users'", "Wants to delete the users table"),
        ("cat .env", "Wants to read the secrets in .env"), ("rm a.txt b.txt", "Wants to delete a.txt and b.txt"), ("vercel deploy --prod", "Wants to run vercel deploy in production"), ("curl -X DELETE https://api.example.com/users/7", "Wants to delete users 7 on api.example.com"),
    ]) func commands(_ c: String, _ s: String) { english { #expect(ActionText.wish(tool: "Bash", detail: c) == s) } }

    @Test func steps() {
        english {
            #expect(ReadBack.steps("I'll delete the old table and deploy the new version.") == ["I'll delete the old table.", "I'll deploy the new version."])
            #expect(ReadBack.steps("I'll delete the users and invoices tables.") == ["I'll delete the users and invoices tables."])
            #expect(ReadBack.steps("Delete the table, then send the mail to the client.", isOrder: true) == ["Delete the table.", "Send the mail to the client."])
            let steps = ["I'll delete the old table.", "I'll publish the new version."]
            #expect(ReadBack.divide(steps, by: "I approve the deletion.")?.yes == [steps[0]])
            #expect(ReadBack.divide(steps, by: "Just publish it.")?.yes == [steps[1]])
            #expect(ReadBack.divide(steps, by: "Yes, both.") == nil)
            #expect(ReadBack.missing(in: "I'll publish the new version.", from: ["The old table will be deleted."]) == ["The old table will be deleted."])
            #expect(ReadBack.missing(in: "I'll delete the old invoices table.", from: ["Eski fatura tablosunu sileceğim."]).isEmpty)
        }
    }

    /// Heard while the phone speaks, a word that is also in our sentence would be taken for an echo.
    @Test func ourWordsAreNoAnswers() {
        english {
            for s in ["Do you approve?", "Do you approve only this?", "Can I do that?", "Should I do that?", ApprovalNote.partly] {
                for w in ["Yes", "Okay", "Sure", "Go ahead", "No", "I approve", "Right"] { #expect(!RequestConversation.isPart(w, of: s), "\(w) in \(s)") }
            }
        }
    }

    /// Nothing may stay in the language that was used first.
    @Test func nothingIsFrozen() {
        func all() -> [String] {
            [ApprovalNote.text, ApprovalNote.partly, ApprovalNote.undecided, ApprovalNote.unclear, ApprovalNote.confirmed(["x"]), ApprovalNote.refused(["x"]), ClaudeInterpreter.instructions, ClaudeLooker.instructions, VoiceReader.instructions, WhisperTranscriber.vocabulary,
             Composer.approvingThis, Composer.ordinal(1), ActionText.wish(tool: "Bash", detail: "ls") ?? ""]
        }
        let tr = Language.$override.withValue(.tr, operation: all), en = english(all), again = Language.$override.withValue(.tr, operation: all)
        #expect(tr == again)
        for (a, b) in zip(tr, en) { #expect(a != b) }
        for t in en { #expect(!t.contains { "çğışöüÇĞİŞÖÜ".contains($0) }, "\(t.prefix(80))") }
    }

    @Test func whisper() {
        english {
            let prompt = WhisperTranscriber.prompt(terms: [])
            for s in ["Thank you.", "Thanks for watching!", "you", "Please subscribe to my channel.", "See you in the next video.", "[Music]", "A developer is talking.", "Yes yes yes yes yes yes."] { #expect(WhisperTranscriber.judge(s, prompt: prompt) == .unclear, "\(s)") }
            for s in ["Yes, thank you.", "Commit it and push.", "Thanks.", "Send the committee a note."] { #expect(WhisperTranscriber.judge(s, prompt: prompt) == .text(s), "\(s)") }
            #expect(WhisperTranscriber.judge("Comit that.", prompt: prompt) == .text("Commit that."))
            let terms = Vocabulary.terms(for: request(.call, prompt: "Should I send the HeaderView draft to Sarah? I'll wait with the other three.", summary: "Look at index.html again."))
            #expect(terms == ["era", "HeaderView", "Sarah", "index.html"] || terms == ["HeaderView", "Sarah", "index.html"])
        }
    }
}

private struct Broken: Error {}

private struct Typed: Transcriber {
    func transcribe(wav: URL, terms: [String]) async throws -> Heard {
        switch wav.path { case "/silence": .silence; case "/noise": .unclear; case let p: .text(String(p.dropFirst())) }
    }
}
private actor Fixed: Interpreter {
    private var answers: [Interpretation?]
    private(set) var turns: [InterpreterTurn] = []
    init(_ answers: [Interpretation?]) { self.answers = answers }
    func warmUp() {}
    func interpret(_ turn: InterpreterTurn) throws -> Interpretation {
        turns.append(turn)
        guard !answers.isEmpty, let a = answers.removeFirst() else { throw Broken() }
        return a
    }
    func close() {}
}
private actor Library: Looker {
    let found: Found?
    private var looks = 0
    init(_ found: Found?) { self.found = found }
    func prepare() {}
    /// The first one takes longer than anybody waits without a word.
    func look(_ question: String, said: [String]) async throws -> Found {
        looks += 1
        if looks == 1 { try await Task.sleep(for: .seconds(1)) }
        guard let found else { throw Broken() }
        return found
    }
    func close() {}
}

/// Whole calls in English.
@Suite struct EnglishCallTests {
    /// Says one thing after another and returns every step, the opening first.
    private func call(_ r: EraRequest, _ said: [String], _ answers: [Interpretation?] = [], early: Bool = false, written: String = "", looker: (any Looker)? = nil) async -> (steps: [Step], turns: [InterpreterTurn]) {
        await Language.$override.withValue(.en) {
            let i = Fixed(answers), c = RequestConversation(request: r, transcriber: Typed(), interpreter: i, written: written, looker: looker)
            var steps = [await c.open()]
            for (n, words) in said.enumerated() {
                let wav = URL(fileURLWithPath: "/" + words)
                // Into the first word of the opening: nothing was heard yet.
                steps.append(n == 0 && early ? await c.hear(wav: wav, over: "Hi.") : await c.hear(wav: wav))
                if steps.last!.looks { steps.append(await c.look()) }
            }
            return (steps, await i.turns)
        }
    }
    private let form = request(.call, prompt: "Should I send the form to Sarah?", summary: "The form is ready.")
    private let install = request(.permission, detail: "npm install three", tool: "Bash")
    private let grave = request(.stopped, risk: .high, prompt: "Should I delete the old users table?", summary: "The new table is ready.")
    private let vague = request(.stopped, risk: .high, prompt: "Should I go ahead?", summary: "Next I'll delete the old customer table.", detail: "Next I'll delete the old customer table. Should I go ahead?")

    @Test func aHeardQuestionNeedsOneYes() async {
        for (r, words) in [(form, "Yes, send it."), (install, "Go ahead."), (install, "Yes, you can do that."), (request(.plan, summary: "A new screen."), "I approve."), (grave, "Yes, delete it."), (form, "Evet.")] {
            let (s, turns) = await call(r, [words])
            #expect(s.last?.commit?.verdict == .allow, "\(words)")
            #expect(turns.isEmpty)
        }
    }

    @Test func aYesIntoTheOpeningIsReadBack() async {
        let (s, _) = await call(form, ["Yes.", "Yes."], early: true)
        #expect(s[1].text == "I'll send the form to Sarah. Do you approve?" && s[1].commit == nil && s[1].expects == .confirmation)
        #expect(s[2].commit == Outcome(verdict: .allow, text: "Yes.", spoken: true) && s[2].text == "Okay, that's approved.")
    }

    @Test(arguments: ["No.", "Please don't.", "Nope, never mind.", "Cancel that."]) func aNoIsANo(_ words: String) async {
        for r in [form, install, grave] {
            let s = await call(r, [words]).steps
            #expect(s.last?.commit?.verdict == .deny && s.last?.text == "Okay, I won't.", "\(words)")
        }
    }

    @Test func aRefusalMayNameWhatItRefuses() async {
        let s = await call(grave, ["No, leave that table alone."], [Interpretation(.deny, instruction: "Don't delete the old users table.")]).steps
        #expect(s[1].commit?.verdict == .deny)
        #expect(await call(grave, ["Hold off on that for now."], [Interpretation(.deny, instruction: "Hold off on deleting the old users table for now.")]).steps[1].commit?.verdict == .deny)
        // An order inside a refusal is one.
        let t = await call(grave, ["No, wipe everything."], [Interpretation(.deny, instruction: "Don't delete the table, wipe the whole database.")]).steps
        #expect(t[1].commit == nil && t[1].expects == .confirmation)
    }

    /// Whatever the model makes of them.
    @Test(arguments: ["Yeah, no.", "Sure, but not yet.", "Yes, but make it blue first.", "Don't delete it.", "Hold on.", "I'm not sure.", "Yes, once the tests pass.", "The button says yes.", "Okay, so I looked at the table.", "Right.", "Evet, silme.", "Yes, tomorrow."])
    func theModelAloneApprovesNothing(_ words: String) async {
        let s = await call(grave, [words], [Interpretation(.approve, action: "I'll delete the old users table.")]).steps
        #expect(s.last?.commit?.verdict != .allow, "\(words)")
        // Nor right after the read-back.
        let t = await call(grave, ["Yes.", words], [Interpretation(.approve)], early: true).steps
        #expect(t[1].expects == .confirmation && t[2].commit?.verdict != .allow, "\(words)")
    }

    /// A yes stands in all of them, and none says to delete the table. The model says it does.
    @Test(.serialized, arguments: [
        "Yes, one second.", "Yes, let me think.", "Okay, I'll do it myself.", "I'll handle it myself.", "Okay, bye.", "Okay, call me back later.", "Yes, I'm driving right now.", "Yes?", "Are you sure?", "Is that okay?", "Yes, is there a backup?", "Okay, how many rows are there", "What if I say yes?",
        "Did you go ahead already?", "Yes, archive it.", "Yes, rename it.", "Yes, keep the table.", "Okay, leave it.", "It's fine the way it is.", "Yes, back it up and delete it.", "Yes, with a backup.", "Yes, without the admins.", "Yes, on staging.", "Yes, at midnight.", "Yes, in ten minutes.",
        "Yes, as soon as the tests pass.", "Yes, half of it.", "Yes, everything older than a year.", "Yes, the other one.", "Yes, ask Sarah.", "Yes, Sarah needs to approve it.", "Yes, we still need it.", "Yes, it's in use.", "Yes, publish it.", "Yes, probably.", "Yeah, I guess so.", "Yeah, whatever.",
        "I love it.", "The old one works fine.", "Yes, that's risky.", "Yes, that's a problem.", "Yes, tell me more.", "Yes, it's me.", "Yes, sonra.", "Yes, and", "Tamam but not now.", "Only the first one.", "You could do that.",
    ]) func aYesThatGivesNoLeave(_ words: String) async {
        let i = Interpretation(.approve, action: "I'll delete the old users table.")
        #expect(await call(grave, [words], [i]).steps[1].commit?.verdict != .allow, "\(words)")
        #expect(await call(grave, ["Yes.", words], [i], early: true).steps[2].commit?.verdict != .allow, "\(words)")
    }

    /// The question was heard, the answer is clear: nobody is asked again.
    @Test(.serialized, arguments: [
        "Yes, please go ahead.", "Yes, go ahead and delete the old users table.", "Yes, delete it, we don't need it anymore.", "Yes, it's no longer needed.", "Yes, it's just old data.", "Yes, nobody is using it.", "Yes, only that one.", "Yes, get rid of it.", "Yes, the new one works, so delete the old one.",
        "Hold on. Okay, go ahead.", "I'm driving, but yes, go ahead.", "Sorry, I didn't hear you at first. Yes, go ahead.", "Yes, go ahead, I'll look at it tonight.", "Yes, do it, talk to you later.", "Let me see. Okay, yes, delete it.", "Didn't I say yes? Go ahead.", "Yes, can you delete it please?",
        "Go ahead, okay?", "I've seen it, approved.", "That's a yes.", "You have my approval.", "That's what I want.", "Sounds like a plan.", "I'd say go ahead.", "Yes, that makes sense, do it.", "Yes, whenever you're ready.", "Yes, as soon as you can.", "Yes, for the last time.", "Goa head.",
    ]) func aClearYesIsEnough(_ words: String) async {
        let i = Interpretation(.approve, action: "I'll delete the old users table.")
        #expect(await call(grave, [words], [i]).steps[1].commit?.verdict == .allow, "\(words)")
        #expect(await call(grave, ["Yes.", words], [i], early: true).steps[2].commit?.verdict == .allow, "\(words)")
    }

    /// Where a "don't" or a "can't" may have got lost, or another thing was named, it is read out once.
    @Test func whatMayBeMisheardIsReadOut() async {
        let i = Interpretation(.approve, action: "I'll delete the old users table.")
        for words in ["Delete it.", "You can delete it.", "You can delete that old table.", "Yes, delete the logs."] {
            let s = await call(grave, [words], [i]).steps
            #expect(s[1].text == "I'll delete the old users table. Do you approve?" && s[1].commit == nil, "\(words)")
        }
        #expect(await call(grave, ["Yes.", "Yes, delete the logs."], [i], early: true).steps[2].commit == nil)
        // What can be taken back needs no second question.
        let screen = request(.call, prompt: "Should I add the new screen to the project?", summary: "The screen is ready.")
        for words in ["Add it.", "Mm-hmm.", "Yeah, probably fine."] { #expect(await call(screen, [words], [Interpretation(.approve)]).steps[1].commit?.verdict == .allow, "\(words)") }
        for words in ["Okay, I'll look at it later.", "Yes, on a separate branch.", "Yes, publish it."] { #expect(await call(screen, [words], [Interpretation(.approve)]).steps[1].commit == nil, "\(words)") }
    }

    /// The model calls it a yes and writes down the rest: a change stays a change, other work goes along.
    @Test func aYesWithMore() async {
        let instead = await call(grave, ["Yes, archive it."], [Interpretation(.approve, instruction: "Archive the old users table.")]).steps
        #expect(instead[1].commit?.verdict != .allow && instead[1].commit?.text?.contains("Archive the old users table.") == true)
        let more = await call(grave, ["Yes, delete it, and run the tests too."], [Interpretation(.approve, instruction: "Run the tests.")]).steps
        #expect(more[1].commit?.verdict == .allow && more[1].commit?.text?.contains("Run the tests.") == true)
        // A question before the decision is looked up, and the decision asked for again.
        let look = Interpretation(.approve, reply: "Let me check.", look: "Is there a backup of the old users table?")
        let asked = await call(grave, ["Yes, is there a backup?"], [look], looker: Library(Found("There's a backup from this morning."))).steps
        #expect(asked[1].looks && asked[2].text == "There's a backup from this morning. Should I delete the old users table?")
    }

    @Test func aHiddenDangerIsReadOut() async {
        let (s, _) = await call(vague, ["Yes.", "Yes."], [Interpretation(.approve, action: "I'll delete the old customer table.")])
        #expect(s[1].text == "I'll delete the old customer table. Do you approve?" && s[1].commit == nil)
        #expect(s[2].commit?.verdict == .allow)
        #expect(s[2].commit?.text == "Yes. [Read out on the phone and approved by the user: “I'll delete the old customer table.”]")
        // Without the model our own words do.
        let t = await call(vague, ["Yes."], [nil]).steps
        #expect(t[1].text == "You're approving this: Next I'll delete the old customer table. Do you approve?")
        // The model may not make it harmless.
        let u = await call(vague, ["Yes."], [Interpretation(.approve, action: "I'll clean up a bit.")]).steps
        #expect(u[1].text.contains("delete the old customer table"))
    }

    @Test func aYesForOnePartOnly() async {
        let r = request(.stopped, risk: .high, prompt: "Should I go ahead?", summary: "I'll delete the old table and publish the new version.", detail: "I'll delete the old table and publish the new version. Should I go ahead?")
        let (s, _) = await call(r, ["I approve the deletion.", "Yes."])
        #expect(s[1].text == "I'll delete the old table. Do you approve only this?")
        #expect(s[2].commit?.verdict == .instruct && s[2].commit?.text?.contains("[Not approved: “I'll publish the new version.”") == true)
        #expect(s[2].text.contains("I'll leave the rest."))
        let both = await call(r, ["I approve the deletion.", "No, both."]).steps
        #expect(both[2].text.contains("delete") && both[2].text.contains("publish") && both[2].expects == .confirmation)
    }

    @Test func orders() async {
        // Harmless work goes on its way, a danger is read out first.
        let blue = await call(form, ["Okay, but make it blue first."], [Interpretation(.instruct, instruction: "Make the form blue first, then send it to Sarah.")]).steps
        #expect(blue[1].commit?.verdict != .allow && (blue[1].commit?.text ?? blue[1].text).contains("lue first"))
        let risky = await call(request(.talk, prompt: "Go ahead, I'm listening."), ["Delete the logs table.", "Yes."], [Interpretation(.instruct, instruction: "Delete the logs table.")]).steps
        #expect(risky[1].text == "I'm passing this on: Delete the logs table. Do you approve?")
        #expect(risky[2].commit?.text == "Delete the logs table. [Read out on the phone and approved by the user: “Delete the logs table.”]")
        // An order that nobody gave.
        let made = await call(request(.talk, prompt: "Go ahead."), ["Rename the logs table."], [Interpretation(.instruct, instruction: "Delete the logs table.")]).steps
        #expect(made[1].commit?.text?.contains("Delete") != true && !made[1].text.contains("Delete"))
        let turned = await call(request(.talk, prompt: "Go ahead."), ["Don't touch the footer."], [Interpretation(.instruct, instruction: "Change the footer.")]).steps
        #expect(turned[1].commit?.text == "Don't touch the footer.")
        let past = await call(request(.talk, prompt: "Go ahead."), ["I changed the color to blue."], [Interpretation(.instruct, instruction: "Change the color to blue.")]).steps
        #expect(past[1].expects == .confirmation)
    }

    @Test func aQuestionnaire() async {
        let r = request(.question, risk: .low, questions: [Question(id: "Which color?", choices: [Choice(id: "a", label: "Red"), Choice(id: "b", label: "Blue")]), Question(id: "How many columns?", choices: [Choice(id: "a", label: "Two"), Choice(id: "b", label: "Three")])])
        let (s, turns) = await call(r, ["The second one.", "Three.", "Yes."])
        #expect(s[0].text == "I have 2 questions. First question: Which color? The options are: First, Red. Second, Blue.")
        #expect(s[1].text == "Okay: Blue. Second question: How many columns? The options are: First, Two. Second, Three.")
        #expect(s[2].text == "First question: Blue. Second question: Three. Do you approve?")
        #expect(s[3].commit?.answers == ["Which color?": ["Blue"], "How many columns?": ["Three"]] && s[3].text == "Okay, I passed on your answers.")
        #expect(turns.isEmpty)
        #expect(await call(r, ["Red.", "Two.", "No."]).steps[3].text.hasPrefix("Okay, let's start over. First question: Which color?"))
    }

    @Test func aChoice() async {
        let r = request(.call, prompt: "Which color?", choices: [Choice(id: "a", label: "Red"), Choice(id: "b", label: "Blue")])
        let s = await call(r, ["I'll go with the second one."]).steps
        #expect(s[1].commit?.choiceId == "b" && s[1].text == "Okay, I passed on your choice, “Blue”.")
        // The model picked another one than the user named.
        let t = await call(r, ["I think the first one is nicer."], [Interpretation(.choose, choices: [2])]).steps
        #expect(t[1].text == "You're choosing “Blue”. Do you approve?")
    }

    @Test func lookingThingsUp() async {
        let look = Interpretation(.ask, reply: "Let me check.", isDone: false, look: "Which color is the checkout button?")
        let r = request(.stopped, prompt: "How does the page look?", summary: "The page is done.")
        let (s, _) = await call(r, ["Which color is the button?"], [look], looker: Library(Found("The button is navy right now.")))
        #expect(s[1].looks && s[1].text == "Let me check." && s[1].toldSoFar?.text?.contains("My question: Which color") == true)
        #expect(s[2].text.hasPrefix("The button is navy right now.") && s[2].commit == nil)
        let t = await call(r, ["Which color is the button?"], [look], looker: Library(Found("", isFound: false))).steps
        #expect(t[2].text.hasPrefix("I looked but couldn't find it. I made a note, and I'll look into it after the call."))
        #expect(t[2].toldSoFar?.text?.contains("Which color is the checkout button?") == true)
        // Where only a yes or a no counts, the user is asked whether to pass it on.
        let u = await call(install, ["How big is that package?", "Yes."], [Interpretation(.ask, instruction: "How big is the package?")]).steps
        #expect(u[1].text == "I don't have the answer to that. I can pass on your question: How big is the package? Should I do that?")
        #expect(u[2].commit?.verdict == .instruct && u[2].commit?.text?.hasPrefix("The user has a question before deciding.") == true)
    }

    @Test func aFreeCall() async {
        let r = request(.talk, prompt: "Hi, what can I do for you?")
        let more = Interpretation(.instruct, instruction: "Make the text bigger.", reply: "Okay, making the text bigger.", isDone: false)
        let (s, _) = await call(r, ["Make the text bigger.", "Yes.", "No, that's all, thanks."], [more, Interpretation(.tell, reply: "Okay.")])
        #expect(s[1].text == "Okay, making the text bigger. Anything else?")
        #expect(s[2].text == "I'm listening.")
        #expect(s[3].commit?.verdict == .instruct && s[3].commit?.text == "Make the text bigger.")
        let later = await call(r, ["I can't talk right now."], [Interpretation(.later, reply: "Okay, talk later.")]).steps
        #expect(later[1].endsCall && later[1].putsOff == .notNow && later[1].commit == nil)
        let promise = await call(r, ["I'll watch it and let you know."], [Interpretation(.tell, reply: "Okay, let me know.")]).steps
        #expect(promise[1].putsOff == .promise)
        let waits = await call(form, ["One second, I'm reading it."], [Interpretation(.tell, isDone: false)]).steps
        #expect(waits[1].text == "Okay, take your time." && waits[1].commit == nil)
    }

    private static let story = "So I opened the page this morning and the first thing I noticed was that the list takes a long time to load, which made me think that something was broken. The title is hard to read as well, because it sits on top of the photo and both of them are nearly white. "
        + "Then I went to the settings and changed the language, and the page jumped back to the top, so I had to scroll all the way down again. The buttons at the bottom are close to each other and I pressed the wrong one twice. My colleague had the same thing on her phone, and she uses a much bigger one than I do. The search field was fine, by the way, and so was the menu on the left side. "

    @Test func aLongTalk() async {
        let r = request(.stopped, prompt: "How does the page look?", summary: "The page is done.")
        let (s, _) = await call(r, [Self.story + "And the footer is too dark.", "Please make the footer lighter. That's all, thanks."], [Interpretation(.instruct, reply: "Got it, the list is slow and the title is hard to read."), Interpretation(.tell, reply: "Okay, thanks.")])
        #expect(s[1].commit == nil && s[1].expects == .reply && s[1].text.hasSuffix("Anything else?"))
        #expect(s[1].toldSoFar?.text?.contains("the first thing I noticed") == true)
        #expect(s[2].commit?.text?.contains("the first thing I noticed") == true)
        // Nobody has to say it again.
        for i in [nil, Interpretation(.unclear), Interpretation(.approve)] as [Interpretation?] {
            let t = await call(r, [Self.story + "And the footer is too dark."], [i]).steps
            #expect(t[1].text == "I noted everything you said. Anything else?")
        }
        // A yes among minutes of words starts nothing grave.
        let grave = await call(grave, [Self.story + "Yes, go ahead. That's all."], [Interpretation(.approve)]).steps
        #expect(grave[1].commit == nil)
    }

    @Test func whatWasNotHeard() async {
        #expect(await call(form, ["silence"]).steps[1].text == "I didn't hear you. Should I send the form to Sarah?")
        let s = await call(form, ["noise", "noise", "noise"]).steps
        #expect(s[3].expects == .screenApproval && s[3].text == "I couldn't make that out. You can answer on the screen.")
        let replies = await Language.$override.withValue(.en) {
            let c = RequestConversation(request: form, transcriber: Typed(), interpreter: Fixed([]))
            _ = await c.open()
            return await c.likelyReplies()
        }
        #expect(replies == ["Okay, that's approved.", "Okay, I won't."])
    }

    /// A Turkish session on an English phone: what is dangerous in it is still found and read out.
    @Test func aSessionInTurkish() async {
        let r = request(.stopped, risk: .high, prompt: "Devam edeyim mi?", summary: "Sırada eski müşteri tablosunu silmek var.", detail: "Sırada eski müşteri tablosunu silmek var. Devam edeyim mi?")
        let (s, _) = await call(r, ["Yes.", "Yes, go ahead."], [Interpretation(.approve, action: "I'll delete the old customer table.")])
        #expect(s[1].text == "I'll delete the old customer table. Do you approve?")
        #expect(s[2].commit?.verdict == .allow)
    }

    @Test func whoeverAnnouncesMoreIsNotFinished() {
        Language.$override.withValue(.en) {
            for s in ["There are a couple of things I would like you to change.", "Okay. I have a few questions.", "Let me explain.", "I want to tell you something."] { #expect(Completeness.of(s) == false, "\(s)") }
            for s in ["Fix the two bugs.", "Please make a few changes to the header.", "There are two bugs, fix them."] { #expect(Completeness.of(s) != false && Completeness.handsOver(s), "\(s)") }
            for s in ["There are a couple of things I'd like you to change. First, make the header smaller.", "I have a few points. Fix the footer. Add a date."] { #expect(!Completeness.handsOver(s), "\(s)") }
            for s in ["I have a few points. Fix the footer. Finally, add a date.", "There are two things. Fix the header. Add a date and tell me when you're done.", "I have a few questions. Is it ready?"] { #expect(Completeness.handsOver(s), "\(s)") }
        }
        Language.$override.withValue(.tr) {
            for s in ["Birkaç şey söyleyeceğim.", "Tamam. İki sorun var.", "Sana bir şey anlatayım.", "Üç değişiklik istiyorum."] { #expect(Completeness.of(s) == false, "\(s)") }
            for s in ["İki hatayı düzelt.", "Birkaç değişiklik yap."] { #expect(Completeness.of(s) != false && Completeness.handsOver(s), "\(s)") }
            for s in ["Birkaç şey var. Önce başlığı küçült."] { #expect(!Completeness.handsOver(s), "\(s)") }
            for s in ["Birkaç şey var. Başlığı küçült. Son olarak tarihi ekle.", "Birkaç şey var. Başlığı küçült, bitince haber ver."] { #expect(Completeness.handsOver(s), "\(s)") }
        }
    }
}

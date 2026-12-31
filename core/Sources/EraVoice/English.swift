import EraCore
import Foundation

/// The English side of `Lexicon`, `YesNo` and `Completeness`. Turkish hangs its "no" and its "if" on the verb, English puts them into words of their own,
/// so nothing here is a translation: the patterns look at phrases, and at where a clause begins and ends.
enum English {
    /// Folded words with " , " where a clause ends: "Yes, go ahead." → "yes , go ahead ,". Long forms become the short ones, so a pattern needs only one of them.
    static func clauses(_ s: String) -> String {
        var t = Text.replace(Text.folded(s), "[.,;:!?…]+(?=[\\s\"')]|$)|\\s[-–—]+\\s|[—\\n]", " , ")
        t = Text.replace(Text.replace(t, "[^\\w',.]+|(?<!\\w)[.']+|[.']+(?!\\w)", " "), "\\s+", " ")
        for (long, short) in shortForms { t = Text.replace(t, "\\b(\(long))\\b", short) }
        return Text.trimmed(Text.replace(t, "( ,)+", " ,"))
    }
    private static let shortForms = [
        ("do not|dont", "don't"), ("does not", "doesn't"), ("did not|didnt", "didn't"), ("can ?not|cant", "can't"), ("will not|wont", "won't"), ("should not", "shouldn't"), ("would not", "wouldn't"), ("must not", "mustn't"),
        ("i am|im", "i'm"), ("i will", "i'll"), ("i have", "i've"), ("that is|thats", "that's"), ("it is", "it's"), ("you are", "you're"), ("we are", "we're"), ("let us|lets", "let's"), ("ok|okey", "okay"), ("all right", "alright"),
        ("nevermind", "never mind"), ("gonna", "going to"), ("wanna", "want to"), ("gotta", "got to"),
        // What Whisper makes of them.
        ("goa head|go a head|go head(?= ,|$| and\\b| please\\b)", "go ahead"), ("o\\.k", "okay"),
    ]
    private static func has(_ s: String, _ pattern: String) -> Bool { Text.matches(s, pattern) }
    /// The whole text is made of these phrases, with at least one of `need`.
    private static func isOnly(_ s: String, need: String, more: String) -> Bool {
        has(s, "^(, )?((\(need)|\(more))( ,)?( |$))+$") && has(s, "(^| )(\(need))( |$)")
    }

    // MARK: Yes and no

    /// They hold a "no" and mean a yes.
    private static let yesIdioms = "no problems?( at all)?|not a problem|no worries|no issues?|(i've |i got )?no objections?|no doubt( about (it|that))?|((i )?(don't|can't) see )?why not|(i |we )?(don't|wouldn't) mind( at all| if you do)?(?= ,|$)|i've no (problem|issue)s?( with (it|that|this))?"
    /// Impatience, not a prohibition: "Don't worry, I'm sure", "Don't ask again, just delete it". But "Don't worry about it" drops the matter.
    private static let calm = "don't (worry(?! about)|wait|hesitate|hold back|stop|bother asking|(even )?ask( me)?( again| any ?more| twice| every time)?)|no need to (ask|wait|check|confirm)( with)?( me)?( again)?|stop asking( me)?( again)?|without (asking|hesitation|(any |a )?(doubt|delay))"
        + "|(can't|couldn't) (wait|agree more|be better)|nothing else|nothing (is )?wrong( with (it|that|this))?|(it |that )?doesn't matter( any ?more)?|(i |we )?don't care( any ?more)?(?= ,|$)|(i'm )?not (worried|against (it|that)|opposed( to (it|that))?)(?= ,|$)|(i have |i've got |i got )?nothing against (it|that)|(hasn't|haven't|isn't|aren't|doesn't|don't|wasn't|won't) (it|they|that|we|you)(?= ,$)|why (wouldn't|shouldn't) (i|we|you)( ,)?$|no (other|more|further) (questions?|wishes|requests?)|which part (didn't|don't) you (get|understand)|what (didn't|don't) you (get|understand)"

    /// Without what only looks like a "no".
    private static func cleaned(_ s: String) -> String {
        // "No, yeah, go ahead": the "no" only opens it.
        let t = Text.replace(clauses(s), "^(, )?((no|nah) , )+(?=(yeah|yes|yep|sure|totally)\\b.*\\b(go ahead|go for it|do it)\\b)", "")
        return Text.replace(t, "\\b(\(yesIdioms)|\(calm))(?![\\w'])", ",")
    }

    /// Between English words a Turkish "no" still is one.
    private static let foreignNo = "hayir|yok|olmaz|degil|iptal|sakin|vazgec(tim)?|(sil|gonder|yap|et|yayinla|kaldir|pushla|deployla|onayla)m[ae]"

    /// More of them, that forbid nothing.
    private static let foreignStop = "\\w{2,}(m[ae]y[ae]l[iu]m|m[ae]y[iu]n|m[iu]yor(um|sun|uz)?|m[ae]d[iu]m|m[ae]s[iu]n)|dur|durdur|bekle|birak|kalsin|istemiyorum|reddediyorum"

    static func hasNegation(_ s: String) -> Bool {
        has(cleaned(s), "\\b(\(foreignNo)|\(foreignStop)|over my dead body|in your dreams|dream on|nice try|hands off|back off|scratch (it|that)|negative(?= ,|$)|no|nope|nah|not|never|none|neither|nor|\\w+n't|stop|cancel|abort|wait|refuse|reject(ed)?|decline|deny|denied|disagree|disapprove|forget (it|that|about)|hold (on|off|it|up)|hang on|skip|changed my mind|bad idea|wrong|incorrect|leave (it|that|them) (alone|as|be))\\b")
    }

    /// Something is forbidden, as opposed to a plain "no" and to "it isn't working".
    static func hasProhibition(_ s: String) -> Bool {
        let t = Text.replace(cleaned(s), "\\b(it's|that's|i'm|you're|we're|they're|is|are|was|were|i|we|they|has|have|why) (just |still |really )?(not|never|don't)\\b", "")
        return has(t, "\\b(\(foreignNo)|don't|never|not|mustn't|shouldn't|avoid)\\b")
    }

    private static let additions = "also|then|after that|afterwards|as well|plus|on top of that|while you're at it|one more thing"
    private static func conditions(_ s: String) -> String {
        Text.replace(cleaned(s), "\\bif you (want|like|insist|must|say so|think so|ask me|don't mind|think (it's|that's) \\w+)\\b|\\b(if|when|whenever) you're ready\\b|\\bat once\\b|\\bas soon as (you can|possible|you like)\\b|\\bonce (more|again|and for all)\\b|\\bafter all\\b|\\bthen(?= ,|$)|(^|, )(okay|well|alright|yes|yeah|sure) then\\b|(^|, )then (?=(yes|go|do|sure)\\b)", " ")
    }
    private static let conditional = "but|if|unless|except|only|first|instead|before|after|once|until|till|when|provided|assuming|as long as|however|although|rather|other than|apart from|without|minus|(some|half|most|parts?) of|(as|so) soon as|depend(s|ing)( on)?|ama|fakat|eger|sadece|yalnizca|haric|sonra|just (the|those|these|one|that|this|part|half)"
    static func hasCondition(_ s: String) -> Bool { has(conditions(s), "\\b(\(conditional)|\(additions))\\b") }

    /// "Yes, but first …" changes what was asked; "yes, and also …" only adds to it.
    static func changesTheAction(_ s: String) -> Bool { hasNegation(s) || has(Text.replace(conditions(s), "\\bafter that\\b", ""), "\\b(\(conditional))\\b") }

    /// A part is left as it is, or everything waits: "the release can wait", "yes, delete it tomorrow". Not when that was the question.
    static func postpones(_ s: String, _ asked: String) -> Bool {
        var t = Text.replace(clauses(s), "\\b(see|talk to|speak to|call) you (later|tomorrow|soon)\\b|\\b(talk|speak|see you) (later|soon)\\b", " ")
        let known = Text.words(asked), question = Text.folded(asked)
        let number = "one|two|three|four|five|six|seven|eight|nine|ten|eleven|twelve|fifteen|twenty|thirty|\\d+"
        let later = "\\b(tomorrow|later|tonight|(mon|tues|wednes|thurs|fri|satur|sun)day|next (week|month|year|time)|in (a|an|a few|\(number)) (\\w+ )?(minutes?|hours?|days?|weeks?|bit|while|moment)|at (noon|midnight|(\(number))(?= ,|$| (thirty|o'clock|am|pm)\\b))|(this|over the|on the) (evening|afternoon|weekend)|some ?day|eventually|at some point|yarin|birazdan|(can|could|should|must|has to|needs to) wait|(another|some other) (day|time)|not (yet|today|now)"
            + "|(leave|keep) (it|them|that|this|those)(?= ,|$| (then|please|for now|like (it|that))\\b)|(the way|as) (it's|they're|they are)|as is|leave (it|them|that|this|(the |my |our )?\\w+) (alone|there|be|out|as|for|in place|where)|let (it|them|that) (stay|wait|be)|hold off|put (it|that|them) off|keep (it|them|that|the \\w+)( \\w+)?(?= ,|$))\\b"
        while let r = t.range(of: later, options: .regularExpression) {
            // "Should it stay like this until tomorrow?" In "keep the table" the table was asked about, not the keeping.
            if !question.contains(t[r]), !Text.words(Text.replace(String(t[r]), "^(leave|keep) (the|my|our) \\w+", "$1")).contains(where: { w in w.count > 3 && known.contains { $0.hasPrefix(w.prefix(4)) } }) { return true }
            t.removeSubrange(r)
        }
        return false
    }

    /// "No, …", "Wait, …", "Actually …": a correction, not one more wish.
    static func takesBack(_ s: String) -> Bool { has(clauses(s), "^(, )?(no|nope|nah|wait|stop|actually|scratch|cancel|sorry|wrong|never mind|forget|hold on|hang on|i mean|i meant)\\b") || postpones(s, "") }

    static func meansAll(_ s: String) -> Bool {
        let t = Text.replace(clauses(s), "\\b(that's|not|at|after|above) all\\b|\\ball (good|set|clear|done|fine)\\b", " ")
        return !s.contains("?") && has(t, "\\b(both|all|everything|the (whole|entire) (thing|lot)|(the|that) (other|rest|second|first|last)( one)?( too| as well))\\b") && !hasProhibition(s)
    }

    // MARK: Coming back and waiting

    /// "I'll check and let you know": the next word is theirs. Not "I'll let Sarah know".
    static func promises(_ s: String) -> Bool {
        !s.contains("?") && has(clauses(s), "\\b(i'll|i'm going to|let me|will)( [\\w']+){0,9} (let you know|(get|come) back to you|report back|tell you(?! (to|that|what to|what ,))|(call|text|message|ping|write|email) you|write back|call back|keep you posted)\\b")
    }
    static func willLook(_ s: String) -> Bool {
        !s.contains("?") && has(clauses(s), "\\b(i'll|i'm going to|will|let me) (just |quickly |first |go )?(look|check|try|test|watch|read|listen|see|review|think|have a look|take a look|give it a (try|go))\\b")
    }
    /// Written in the chat: nothing in it is work for Claude.
    static func isOnlyPromise(_ s: String) -> Bool {
        let t = Text.trimmed(Text.replace(clauses(s), "^(, )?((okay|sure|yes|yeah|alright|great|cool|thanks|will do)( ,)? )+| ,$", ""))
        return !t.contains(",") && Text.words(t).count <= 12 && has(t, "^(i'll|i'm going to|let me)\\b") && promises(t)
    }

    /// "One second, I'm reading it": they stay on the line and want quiet.
    static func asksToWait(_ s: String) -> Bool {
        let t = clauses(s)
        return Text.words(s).count <= 9 && (!s.contains("?") || has(t, "^(, )?(can|could) you (wait|hold on|give me)\\b"))
            && has(t, "\\b((one|a|1|two|a couple( of)?|just a|half a) (sec|second|seconds|moment|minute|min|minutes)|hold on|hang on|wait|bear with me|let me (see|look|check|think|read|finish)|i'm (still |just )?(reading|looking|thinking|checking|watching|reviewing))\\b")
    }

    /// "Yes.", "There's one more thing": more is coming.
    static func announcesMore(_ s: String) -> Bool {
        !s.contains("?") && isOnly(clauses(s), need: "yes|yeah|yep|yup|sure|there's|there is|i do|one (more|other|last) thing|something else|another thing|(a couple|two|a few)( more)? things", more: "actually|and|oh|um|uh|please|claude|just|more|also")
    }

    static func missedIt(_ s: String) -> Bool {
        isOnly(clauses(s), need: "what|(?<!uh )huh|pardon( me)?|excuse me|(what|how) (did you|was) (say|that|just say|you say)|what was that( again)?|what did you( just)? say|come again|say (that|it)( one more time| again)|(can|could|would) you (please )?(say|repeat) (that|it)( for me)?( again| one more time)?|repeat (that|it)|(can|could) you repeat|i (didn't|couldn't) (quite |really )?(catch|hear|get|understand) (that|you|it)|i missed (that|it)|sorry", more: "sorry|please|i|oh|again|claude|uh|um")
    }

    /// "The user said that the sound is clear": a report about the user where their own message belongs.
    static func reportsAboutTheUser(_ s: String) -> Bool {
        Text.sentences(s).contains { has(clauses($0), "\\bthe user('s)?\\b.*\\b(said|says|told|wants?|wanted|asked|asks|asking|would like|prefers|confirmed|approved|agreed|mentioned|request|question|wish|is waiting|liked|likes)\\b") }
    }

    static func endsWithMore(_ s: String) -> Bool { has(clauses(s), "\\b(one (more|other|last) thing|something else|another thing|there's more|(two|a few|a couple of) more things|more to say)( ,)?$") }

    // MARK: Consent

    private static let affirmative = "yes|yeah|yep|yup|yea|yah?|sure|absolutely|definitely|certainly|of course|go (right |on )?ahead|go for it|do (it|that|so|both|all)|(sounds?|looks?|is|it's|that's|that|all) (very |really |pretty |so |just )?(good|great|fine|right|perfect|okay|correct|nice)|please do|approved?|confirm(ed)?|agreed?"
        + "|correct|exactly(?= ,|$| (that|right|so)\\b)|okay|alright|fine|good|great|perfect|awesome|cool|nice|excellent|lovely|works for me|that works|ship it|send it|push it|let's (do|go|ship|start)|make it so|proceed|continue|carry on|keep going|you (can|may)(?! (see|tell|imagine|find|hear|think)\\b)|allow(ed)?"
        + "|granted|(have|got) (my|the|full|all) (\\w+ )?(permission|approval|okay|blessing)|with my (permission|approval|blessing)|(good|clear|free) to go|sounds like a (plan|deal)|roger( that)?|knock yourself out|makes sense|it can go|(a|one|100) (hundred )?percent|get (it|this|that) (done|over with)|(give|giving) you (my |the )?(permission|approval|okay|go ahead)|authori[sz]ed?( (it|that|this))?(?= ,|$)|(what|exactly) i (want|wanted|need)(?= ,|$)|by all means|be my guest|for sure|totally|indeed|affirmative|lgtm|thumbs up|green light|i do|i'm (sure|positive|certain)|i'm (\\w+ )?(okay|fine|good|happy|cool|alright) with (it|that|this|the)|(love|like) (it|that)"
    /// "The button says yes", "a yes or no question", "I said yes to him": the word is only quoted. "I said yes, do it" is one.
    private static let quoted = "\\b(says?|said|saying|clicks?|clicked|press(es|ed)?|taps?|tapped|hits?|called|labell?ed|answers?|answered|word|a|an|the|his|her|their|tells?|told (him|her|them|me)) (yes|yeah|okay|sure|confirm|approve|continue|proceed)\\b(?! ,|$)|\\b(says?|clicks?|press(es)?|taps?|hits?|called|labell?ed|word|a|the|he said|she said|they said|user said) (yes|okay|confirm|approve|continue|proceed)\\b|\\byes (or|and) no\\b"
        // "She said go ahead", "I would approve that", "Sarah has to approve it", "I approved the other one": nobody approves this one now.
        + "|(?<![\\w'])(?!i )[\\w']+ (said|says|say|told me|tells me)( that| to| it's| it is)?( to)? (go ahead|do it|(it's |that's )?(fine|okay|good))\\b|\\b(would|might|could|may|to|gets?|should) (\\w+ )?(approve|confirm|agree|say yes)\\b|\\bapproved (the other|another|a|an|your)\\b"

    /// At least one phrase that can carry consent.
    static func hasAffirmation(_ s: String) -> Bool {
        var t = Text.replace(clauses(s), "\\bi (already |just )?(said|told you) yes(?= ,|$)", "yes")
        t = Text.replace(t, "(^|, )(i|i'd|i would) say (yes|go|go ahead)(?= ,|$)", ", yes")
        t = Text.replace(t, "\\b(yesterday|the other day|(the )?last (time|week|night))\\b[^,]*|\\byou could\\b[^,]*", " ")
        t = Text.replace(t, "\\b(that's|it's) (a|an) (\\w+ )?yes\\b(?! (or|and) no)", "yes")
        t = Text.replace(t, quoted, " ")
        // Somebody answers the phone, or how they are.
        t = Text.replace(t, "\\b(yes|yeah|yep|okay|sure|alright)( ,)? (hello|hi|hey|speaking|i'm (here|listening|back|on|all ears)|this is \\w+|tell me|talk to me|i can hear you|what's up)\\b|\\b((yes|yeah|okay|sure) , )?go ahead( ,)? (i'm (here|listening|all ears)|tell me|talk to me|speak|what is it)\\b|\\ball good here\\b", " ")
        t = Text.replace(t, "\\bi'm (\\w+ )?(good|fine|okay|great|alright|cool)\\b(?! (with|to go)\\b)", " ")
        // "Good morning", "great question", "nice to hear from you".
        t = Text.replace(t, "(?<!\\b(is|it's|that's|that|sounds?|looks?|all|very|really|pretty|so|just|be|are|i'm|works?) )\\b(good|great|perfect|nice|cool|awesome|excellent|lovely|fine)(?= (?!(then|thanks|thank|claude|by me|with|for|to (me|go)|enough|go|let's|do|please|yes|yeah|and|so|now|idea)\\b)\\w)", " ")
        // Not meant.
        t = Text.replace(t, "\\b(yeah|yes|sure|okay|fine)( ,)? (right(?= ,|$)|whatever\\b|like (that's going|that'll|that will|i would|i'd|i care|hell)\\b)", " ")
        // "Yes, I heard you" agrees to nothing.
        t = Text.replace(t, "\\b(yes|yeah|yep|okay|right|sure|alright)( ,)? i('ve)? (know|see|saw|hear|heard|understand|understood|remember|read|got you)\\b", " ")
        // "Okay, so I looked at the table" only takes a breath.
        t = Text.replace(t, "\\b(okay|alright|yeah|right|good|cool|great)( ,)? (so|well|listen|look|let me|now let me|let's see)\\b", " ")
        t = Text.replace(t, "\\b(not|\\w+n't|never) (\\w+ )?(\(affirmative))\\b", " ")
        return has(t, "\\b(\(affirmative)|\(yesIdioms))(?![\\w'])")
    }

    /// What a clause can order. The first word decides in English: "Delete it", "and push the branch".
    static let verbs = "delete|remove|erase|wipe|clear|clean|empty|reset|drop|discard|purge|destroy|terminate|send|share|post|publish|release|ship|deploy|push|merge|commit|pay|buy|purchase|refund|charge|run|start|launch|stop|restart|install|uninstall|upload|download|overwrite|force|apply|update|upgrade"
        + "|create|add|make|change|rename|move|replace|fix|use|open|close|write|build|rebase|revert|undo|cancel|archive|submit|email|migrate|switch|enable|disable|transfer|copy|save|edit|execute|set|turn|pull|check|test|try|show|tell|give|put|take|keep|leave|call|let|look|read|find|explain|refactor|implement|increase|decrease|reduce|shorten|simplify|align|center|hide|swap|split|tag|roll"
    private static let lead = "(^|, |\\band |\\bthen |\\bso |\\bplease |\\bjust |\\bgo ahead and |\\byou can |\\byou may |\\blet's )"

    /// "Mm-hmm": good enough for what can be taken back. "Mm-mm" would be a no.
    static func hums(_ s: String) -> Bool { has(clauses(s), "^(, )?((mm ?hmm?|mhmm?|uh ?huh)( ,)? ?)+$") }

    /// Right after a read-back people also say yes with its own verb: "Delete it", "Just push".
    static func confirms(_ s: String, _ readBack: String) -> Bool {
        if hasAffirmation(s) || has(clauses(s), "\\b(handle it|take care of (it|that)|get (it|that) done|make it happen)\\b") || has(clauses(s), "\\bget rid of (it|them|that|those)\\b") && has(Text.folded(readBack), deleting) { return true }
        let known = Text.words(readBack), t = clauses(s)
        return verbs.split(separator: "|").contains { v in known.contains { $0 == v } && has(t, "\(lead)\(v)\\b") }
    }

    // MARK: A yes that gives no leave

    private static let strongYes = "go (right |on )?ahead|go for it|do (it|that|so)|(i |we )approved?( (it|that|this))?|approved|confirmed|please do|let's (do|go)|ship it|send it|proceed|continue|carry on|make it so|you (can|may)|by all means|be my guest|makes? it happen|green light|granted|get (it|this|that) (done|over with)|it can go"
    /// They say yes and take the matter into their own hands, or are on their way out: "Okay, I'll look at it later."
    private static let ownHands = "\\blet's (see|talk|discuss|think|wait|check|look|ask|decide)\\b|\\b(i'll|i'm going to|let me|i have to|i've to|i need to|i got to|i've got to|i want to|i'd like to|i should) (\\w+ ){0,2}(check|look|think|see|do|handle|take care|try|test|read|review|call|get back|let you know|talk|discuss|ask|decide|wait|confirm|approve|write|answer)\\b"
    private static let busy = "\\bmyself\\b|\\blet me (think|see|check|look|read)\\b|\\bi'm (still )?waiting\\b|\\bi'm (\\w+ )?(driving|busy|in (a|the)|at (the|work)|on (the|my)|cooking|eating|walking|running)\\b"
    private static let leaving = "\\b(bye|goodbye|(talk|speak)( to you)? (later|soon|tomorrow)|call (you|me) (back|later)|see you|hang(ing)? up|(got|have) to (go|run))\\b"
    private static let hedge = "\\b(maybe|probably|possibly|perhaps|i guess( so)?|i suppose( so)?|i think( so)?(?= ,|$)|i hope so|in theory|theoretically|in principle|whatever(?= ,|$))\\b"
    /// Done instead of what was asked, not next to it.
    private static let alternatives = "archive|rename|move|keep|leave|pause|postpone|back|undo|revert|copy|hide|skip|disable|park|store|export|restore|explain|describe|ask|tell|show|repeat|say"
    private static let deleting = "\\b(delet|remov|eras|wip(e|ing)|drop|clear|clean|discard|purg|destroy|get(ting)? rid|sil(?!ver|ent)|kaldir|temizl|bosalt)\\w*"

    /// The yes is to a deletion, and the "no" next to it only says why: "Yes, we don't need it anymore."
    static func withoutReasons(_ s: String, _ asked: String) -> String {
        guard has(Text.folded(asked), deleting) else { return s }
        let thing = "(it|that|this|them|those|these|the \\w+( \\w+)?)", end = "( any ?more| any longer| now| at all)?"
        return Text.replace(clauses(s), "\\b((i|we|you|they) (don't|won't) (really |even |actually )?(need|use) \(thing)|(\(thing)|that \\w+) (isn't|aren't) (really |even )?(used|needed|in use|important)|(it's|that's|they're) (not|no longer) (really |even )?(used|needed|in use|important)|(it's|that's|they're) (only|just) [^,]+)\(end)(?= ,|$| (so|and)\\b)", ",")
    }

    /// Without the hesitation or the excuse before a clear yes, and without what they will do themselves after it: "Hold on. Okay, go ahead, I'll look at it tonight." A condition stays, wherever it stands.
    static func fromTheYesOn(_ s: String) -> String {
        let go = "(go (right )?ahead|go for it|do (it|that)|i approve|approved|(\(verbs)) (it|that|them|the))\\b"
        let excuse = "((oh|um|well|hey|hello|hi) , )*((hold on|hang on|wait|sorry|(just )?(one|a) (sec|second|moment|minute)|let me (see|think|check|look)|i was [^,]*|i'm (driving|busy|in|at|on) ?[^,]*|i (didn't|couldn't) (hear|catch|get) [^,]*|didn't i [^,]*say [^,]*|did(n't)? you (not )?hear [^,]*)( ,)+ ?)+"
        let t = Text.replace(Text.replace(clauses(s), "\\bwhy are you (even |still )?asking( me)?( that)?\\b", ""), "^(, )?\(excuse)(but )?(?=go ahead\\b|(yes|yeah|yep|okay|alright|sure)\\b.*\\b\(go))", "")
        return Text.replace(t, "(\\b\(go)[^,]*) , (and |but )?(i'll|i'm going to) (just )?(check|look|see|test|read|review|try|watch)\\b[^,]*", "$1 ,")
    }

    /// The order names something else than the read-back does: "Yes, delete the logs."
    static func namesOther(_ s: String, than statement: String) -> Bool {
        let known = Text.words(statement), own = verbs.split(separator: "|").filter { v in known.contains { $0 == v } }
        guard !own.isEmpty else { return false }
        let t = clauses(s), skip: Set<String> = ["the", "my", "our", "your", "that", "those", "these", "all", "now", "please", "one", "ones", "thing", "things", "then", "already", "for", "good", "with", "and", "just", "right", "away"]
        guard let r = t.range(of: "\\b(\(own.joined(separator: "|"))) (the|my|our|your|that|those|these|all) [^,]+", options: .regularExpression) else { return false }
        return Text.words(String(t[r])).dropFirst().contains { w in w.count > 2 && !skip.contains(w) && !known.contains { $0.hasPrefix(w.prefix(4)) } }
    }

    /// A yes stands among the words, and still they do not say to go on with what was asked: a question, half a sentence, something else instead, only a part or another place, "I'll do it myself".
    /// The model reads that better; this only keeps a mistake of its own from starting anything.
    static func givesNoLeave(_ s: String, _ asked: String, isGrave: Bool) -> Bool {
        let t = clauses(s), known = Text.words(asked)
        func isKnown(_ word: String) -> Bool { known.contains { $0.hasPrefix(word.prefix(4)) } }
        let own = verbs.split(separator: "|").map(String.init).filter { known.contains($0) }
        let order = own.isEmpty ? "" : "|(^|, |\\b(and|just|please|can|may|yes|yeah|you to|want to) )(\(own.joined(separator: "|")))"
        func isStrong(_ t: String) -> Bool { has(t, "\\b(\(strongYes))\\b\(order.isEmpty ? "" : order + "\\b")") }
        if s.contains("?") {
            let sentences = Text.sentences(s), said = sentences.filter { !$0.hasSuffix("?") }
            // "Go ahead, okay?" and "Yes, can you delete it?" ask nothing.
            let isPolite = sentences.filter { $0.hasSuffix("?") }.allSatisfy {
                let q = clauses($0)
                return has(q, "\\w.* , (okay|alright|will you|would you|can you|please|thanks)( ,)?$") || has(q, "\\b(can|could|will|why don't) you (please |just |now )*(go ahead|do (it|that|so)|\(own.isEmpty ? "go ahead" : own.joined(separator: "|")))\\b") || has(q, "\\bwhy (not( ,)?$|are you (even|still) asking|(wouldn't|shouldn't) (i|we)\\b)|\\bdidn't i (just |already )?(say|tell)\\b|\\bdid(n't)? you (not )?hear\\b")
            }
            if !isPolite, !said.contains(where: { isGrave ? isStrong(clauses($0)) && !hasNegation($0) : hasAffirmation($0) }) { return true }
        }
        if has(t, "\\b(and|or|because|if|the|(?<!over )with|(?<!\\b(allowed|free|want|have|like) )to|um|uh)( ,)?$") || asksToWait(s) && !isStrong(t) { return true }
        // Whisper sometimes loses the question mark. And the line itself: "Yes, Mark here."
        if !s.contains("?") && has(t, "(^|, )(which|how (many|much|long|do|does|is|are|did)|what (is|are|do|does|about|happens)|who (is|are)|where (is|are)|why (do|does|is|are))\\b") || has(t, "\\bit's me\\b|\\b\\w+ here(?= ,|$)|\\bhear you\\b|\\bbreaking up\\b|\\byour voice\\b|\\b(risky|careful|dangerous|too (early|soon|late))\\b"), !isStrong(t) { return true }
        // Only a part.
        if let r = t.range(of: "\\b(older|newer|earlier|later|bigger|smaller|larger|less|fewer) than\\b|\\bup to\\b(?! you)", options: .regularExpression), !Text.folded(asked).contains(t[r]) { return true }
        let isYes = has(t, "\\b(yes|yeah|yep|yup|absolutely|definitely|of course)\\b")
        let hands = Text.replace(t, "\\blet me know\\b", ""), isBusy = has(hands, busy)
        if isBusy || has(hands, ownHands) || !isYes && has(t, leaving), !isStrong(Text.replace(hands, "(\(ownHands)|\(busy))[^,]*", "")), isGrave || isBusy || !isYes { return true }
        // Somebody else decides, or something is in the way.
        if has(t, "\\b(needs?|has|have|wants?) to (approve|confirm|check|see|look|agree|decide|sign)\\b|\\b(that's|it's|there's) (exactly |still )?(a|the|my) (\\w+ )?(problem|issue|mistake|concern|worry)\\b") { return true }
        // "Yes, archive it" to a deletion.
        if let r = t.range(of: "(^|, |\\b(yes|yeah|okay|sure|just|please|you can) )(\(alternatives)) (it|that|them|this|those|these|me|the|\\w+ (first|up|instead))\\b", options: .regularExpression) {
            let verb = Text.words(String(t[r])).first { w in alternatives.split(separator: "|").contains { $0 == w } } ?? ""
            if !isKnown(verb) { return true }
        }
        if has(t, "(^|, |\\b(yes|yeah|okay|sure) )ask (?!away|no)\\w+"), !isKnown("ask") { return true }
        // "Yes, on staging": another place, time or case than the one that was asked about.
        let place = "(^|, |\\b(yes|yeah|okay|sure|ahead) )((on|in|at|for|to|from|during|within|by) (?!(it|that|this|them|me|you|us|all|both|everything|these|those|sure|certain|now|once|last|least|fact|real|good|go|your|my|the \\w+ time|god)\\b)|with an? (?!(pleasure|smile))|with no )[^,]+"
        if let r = t.range(of: place, options: .regularExpression), !Text.words(String(t[r])).contains(where: { $0.count > 3 && !["with", "from", "during", "within", "yeah", "okay", "sure", "ahead"].contains($0) && isKnown($0) }) { return true }
        if has(t, "\\bthe other (one|\\w+)\\b(?! (too|as well)\\b)"), !known.contains("other") { return true }
        guard isGrave else { return ReadBack.addsDanger(Text.replace(t, "\\b(ship|send|push) (it|that|them)\\b", ""), to: asked) }
        // "Yes, we still need it" to a deletion.
        if has(Text.folded(asked), deleting), has(t, "\\bstill (need|use|using|want|needs|uses|needed|in use)\\b|(?<!\\b(nobody|no one|anyone|anybody) )\\b((is|are) using|uses?) (it|that|this|them)\\b|\\b(it's|that's|is|are|they're) (used by|in use)\\b|(^|, |yes |yeah )(i|we) (need|use|want) (it|that|this|them|the|a|some)\\b") { return true }
        // "I guess so, go ahead" makes up its mind.
        if let r = t.range(of: hedge, options: [.regularExpression, .backwards]) ?? t.range(of: hedge, options: .regularExpression), !isStrong(String(t[r.upperBound...])) { return true }
        // Praise is no leave for what cannot be taken back.
        if has(t, "\\b(love|like) (it|that)\\b|\\b(the|my|our) \\w+( \\w+)? (is|are|looks?|sounds?|works?)\\b"), !isYes, !isStrong(t) { return true }
        // "Yes, ship it" to a deletion.
        return ReadBack.addsDanger(s, to: asked)
    }

    /// "Delete it" and "add it" to a question that says the same: a yes, unless a "don't" got lost.
    static func repeatsOrder(_ s: String, _ statement: String) -> Bool { !hasAffirmation(s) && confirms(s, statement) }
    /// "You can do that" is one letter away from "you can't do that".
    static func restsOnCan(_ s: String) -> Bool { !hasAffirmation(Text.replace(clauses(s), "\\byou (can|may)( \\w+)?( (it|that|so))?\\b", " ")) && has(clauses(s), "\\byou can\\b") }

    /// "Yes, only that one" takes nothing away when only one thing was read out.
    static func withoutOnlyThat(_ s: String, _ readBack: String) -> String {
        let hasMore = Text.sentences(readBack).count > 1 || has(Text.folded(readBack), ",|\\band\\b")
        return hasMore ? s : Text.replace(clauses(s), "\\b(only|just) (that|this|it|those|them)( one)?\\b|\\b(that|this|it)( one)? only\\b", "it")
    }

    // MARK: The end

    private static let farewell = "that's (all|it|everything|about it)|that('ll| will) be all|that was (all|it|everything)|nothing( else)?|no(thing)? more|i'm (good|done|finished|all set)|we're (good|done|all set)|all (good|set|done)|thanks( a lot| so much| very much| again)?|thank you( so much| very much| again)?"
        + "|bye( bye)?|goodbye|see you( later| soon| tomorrow| around)?|see ya|(talk|speak)( to you)? (later|soon|tomorrow)|later|have a (good|great|nice) (day|night|evening|one|weekend)|good night|take care|cheers|(you can )?hang up( now)?|(i'm |i'll )?(hanging|hang) up( now)?|i('ve)? got to (go|run)|i've to (go|run)|i need to go"
    private static let polite = "okay|alright|great|perfect|good|cool|nice|awesome|super|fine|got it|gotcha|no|nope|nah|well|so|now|then|and|i think|i guess|for (now|today|the moment)|from (me|my side)|really|anyway|claude|man|buddy|dude|yeah|yep|yes|i|just"

    /// Nothing but thanks and a farewell. "No." to "Anything else?" is one too, "Yes." is not.
    static func isGoodbye(_ s: String) -> Bool { isOnly(clauses(s), need: "\(farewell)|okay|alright|great|perfect|good|cool|nice|awesome|super|fine|got it|gotcha|no|nope|nah", more: polite) }

    /// The end of a long talk says that this was all. "That's all wrong" does not, and neither does a breath.
    static func closes(_ s: String) -> Bool {
        guard let last = Text.sentences(s).last, !Text.matches(last, "(\\.\\.|…|,)$") else { return false }
        // The last clause alone: "Fix the footer as well, thanks."
        let end = Text.trimmed(clauses(last).split(separator: ",").map { Text.trimmed(String($0)) }.last { !$0.isEmpty } ?? "")
        return isOnly(end, need: farewell, more: polite)
    }

    // MARK: Yes or no, and nothing else

    private static let yesCore = "yes|yeah|yep|yup|yea|sure( thing)?|okay|absolutely|definitely|certainly|of course|go (right )?ahead|go for it|do (it|that)|sounds (good|great|fine)|looks (good|great|fine)|please do|approved?|approve (it|that|this)|confirm(ed)?|confirm (it|that|this)|agreed?|correct|exactly"
        + "|that's (right|correct|fine|okay|good)|it's (fine|okay)|alright|fine( by me| with me)?|that works( for me)?|works for me|by all means|be my guest|let's do (it|that)|you (can|may)( do (it|that|so)| go ahead)?|i allow (it|that|this)|allow(ed)?|for sure|i do"
    private static let yesExtras = "please|thanks|thank you|claude|man|buddy|dude|then|now|just|and|go|it|i|totally|right|oh|um|uh|too|completely|fully|why not|no problem|no worries|i said yes|i'm sure|let's go"
    private static let noCore = "no|nope|nah|no way|no thanks|no thank you|(please )?don't|don't do (it|that|so)|i don't (approve|agree|allow)( (it|that|this))?|i don't want (that|it|this|to)|not approved|den(y|ied)|i deny (it|that)|cancel( (it|that|this))?|never mind|forget (it|that|about it)|(absolutely|definitely|certainly|of course) not"
        + "|(i'd )?rather not|not okay|that's (wrong|not right|not okay|incorrect)|wrong|incorrect|reject(ed)?|i reject (it|that)|i changed my mind"
    private static let noExtras = "please|thanks|thank you|claude|man|buddy|sorry|actually|at all|oh|um|uh|i|yet again"

    static func match(_ phrase: String, about readBack: String) -> YesNo {
        guard (1...10).contains(Text.words(phrase).count), !phrase.contains("?") else { return .other }
        let t = clauses(phrase), about = clauses(readBack), isForbidden = hasNegation(readBack)
        // "Yes, delete it" about a deletion. About a prohibition it would mean the opposite.
        let own = isForbidden ? [] : verbs.split(separator: "|").map(String.init).filter { Text.matches(about, "\\b\($0)\\b") }
        // "Yes, ship it" is no plain yes to a deletion.
        let sends = readBack.isEmpty || Text.matches(about, "\\b(send|pass|share|email|post|push|publish|release|ship|deploy|merge|commit|submit)")
        let said = own.map { "\($0)( (it|them|that|this))?" } + (sends ? ["(send|ship) it"] : [])
        // "Yes, and": they are not finished.
        if has(t, "\\b(and|just|i|um|uh)( ,)?$|(^|, |\\b(yes|yeah|yep|okay|sure) )it( ,)?$") { return .other }
        // It can also mean "surely not".
        if t.hasPrefix("yeah , right") || t.hasPrefix("yeah right") { return .other }
        if isOnly(t, need: yesCore, more: ([yesExtras] + said).joined(separator: "|")) { return .yes }
        // "Don't" to "don't delete the files" could be either.
        let core = isForbidden ? noCore.replacingOccurrences(of: "(please )?don't|don't do (it|that|so)|", with: "") : noCore
        return isOnly(t, need: core, more: ([noExtras] + own.map { "(please )?(don't|never) \($0)( (it|them|that|this|anything))?" }).joined(separator: "|")) ? .no : .other
    }

    // MARK: Finished or not

    /// Nothing ends with these. Words such as "on", "it" and "that" are missing: "turn it on" is complete.
    private static let goesOn = "and|or|but|so|because|cause|cuz|if|when|while|unless|until|since|although|the|a|an|to|of|for|with|from|by|at|into|onto|about|between|than|as|my|your|our|their|his|its|is|are|was|were|be|has|have|had|i|i'm|i'll|i'd|i've|we|we're|we'll|they|he|she|it's|there's|let's|can|could|would|should|will|must|might|may"
        + "|um|umm|uh|uhh|uhm|er|erm|hm|hmm|mm|well|like|maybe|perhaps|actually|basically|just|really|very|also|plus|then|which|who|whose|every|some|any|another|not|don't|okay so|you know|i mean|i think|i guess|kind of|sort of|let me|let me see|one more thing|the thing is|right now i|want to|need to|going to|such as|for example|and then|but then"
        + "|without|except|whether|whenever|(but|yes ,|yes) only|make sure( that)?|ahead and|(the|an?) (problem|thing|issue|idea|point) is that|(thinking|make sure|tell (him|her|them)|so) that|(if|when|can|could|would|will|before|until|that) you|let me think"
    /// More is announced, or they only ask for a moment.
    private static let announces = "(^|, |[.] )((and|but|so|okay|yes|no|well|then) (, )?)*(by the way|after that|right now|first(ly)?( of all)?|second(ly)?|next|finally|you know what|wait|hold on|hang on|before|after)$"
        + "|^(, )?((and|so|okay|yes|no|well|there|there's|there are|i|i've|i have|i've got|we|we have|that|are|have|got) (, )?)*(another|(a|one) (more )?|two|three|four|five|a few|a couple( of)?|some|several)( more| other)? (things?|problems?|issues?|points?|notes?)$"
    private static let ends = "please|thanks|thank you|done|ready|fine|good|great|perfect|correct|wrong|sure|enough|(the \\w+|this|that|other|another|right|left) one|today|tomorrow|tonight|now|instead|again|together|everything|nothing|anything|something|too|as well|for me|call me|let me know|it|them|here|there|work(ing|s)?|no|yes"

    static func isComplete(_ text: String, choices: [Choice]) -> Bool? {
        let words = Text.words(text)
        guard !words.isEmpty else { return nil }
        // Whisper writes three dots, a comma or a dash when the voice stays up.
        if Text.matches(Text.trimmed(text), "(\\.\\.\\.|…|,|-|–|:|;)$") { return false }
        let t = Text.replace(clauses(text), " ,$", "")
        if words.count > 1, has(t, "\\b(and|but|or|so|because|um|uh)$"), !has(t, "\\b(think|hope|guess|say|do) so$") { return false }
        if YesNo.match(text) != .other || words.count <= 10 && ChoiceMatcher.exact(text, choices: choices) != nil { return true }
        if Text.trimmed(text).hasSuffix("?") || Lexicon.isGoodbye(text) { return true }
        // "Leave it as it is", "Yes, I am."
        if has(t, "\\b(as|way|what|where|how|who) (it's|they're|that's|you're|(\\w+ )?(is|are|was|were))$|^(, )?(yes|no|yeah)( ,)? i'm$"), !has(Text.folded(text), "'\\w+\\W*$") { return true }
        let end = t.split(separator: ",").last.map { Text.trimmed(String($0)) } ?? ""
        if words.count <= 12, has(t, announces) || has(Text.folded(Text.withoutFinalMark(Text.sentences(text).last ?? "")).replacingOccurrences(of: ",", with: " ,"), "^(first|second|third|next|then|finally)( of all)?$") { return false }
        // "When I open it": the main clause is still to come. And a list that lacks its "and": "Fix the header, the footer".
        if has(Text.replace(clauses(Text.sentences(text).last ?? ""), " ,$", ""), "^(, )?((and|so|but|okay|well|yes|no|yeah) (, )?)*(when(?!ever you)|if|before|after|while|once|unless|until|since|although|even though|as soon as|every time) [^,]+$"), !has(t, "\\b(if|when) you('re| (want|like|think|can|have))\\b") { return false }
        if has(t, "(^|, |\\b(and|please) )(\(verbs)) [^,]+ , (the|my|an?) [\\w']+( [\\w']+)?$"), !has(end, "\\b(one|way|time|please)$") { return false }
        if has(t, "\\b(can|could|will|would) you please$|\\b(is|it's|that's|are|was|way) too$") { return false }
        // "I think so", "Do it then."
        if has(t, "\\b((think|hope|guess|believe|say) so|(do|go|it|that|ahead|okay|now) then|i do|i am|(^|, |if |as |whatever |whenever |wherever )(i|you|we) (can|could|would|should|will|have)|if you like)$") { return true }
        if has(t, "\\b(\(goesOn))$") { return false }
        return has(t, "\\b(\(ends))$") ? true : nil
    }

    static func beginsWithOrder(_ sentence: String) -> Bool { has(clauses(sentence), "(^|, )((and|so|then|also|please|just) (, )?)*(please|(?!let me\\b)(\(verbs)))\\b") }

    private static let moreOrders = "go (ahead|back|with)|go for it|do (it|that)|have a (look|go)|figure|speed|slow|bring|get|improve|clean|tidy|tell|translate|compare|investigate|debug|prepare|draft|think about"

    /// Only a question, an order or a closing word asks for an answer. An order stands at the beginning of its clause: "…, so add a short note next to it."
    static func handsOver(_ text: String) -> Bool {
        guard Text.words(text).count >= 16, let last = Text.sentences(text).last else { return true }
        return Text.trimmed(text).hasSuffix("?") || Lexicon.closes(text)
            || has(clauses(last), "(^|, )((and|so|then|also|now|okay|just|please|but|maybe|yes|yeah) (, )?)*(please|(?!(let me(?! know)|(look|listen|see) ,|close to|test \\w+s? (is|are|was|were))\\b)(\(verbs)|\(moreOrders))\\b(?! (is|are|was|has|and|or)\\b)|let's|(can|could|would) you|i (want|need) (?!to (say|tell|add|mention|talk|ask)\\b)|i'd like (?!to (say|tell|add|mention|talk)\\b)|we need|you (can|should|could)(?! (see|tell|hear|imagine|notice|have|find|say)\\b))\\b|(^|, )(please|thanks|yes|no|okay|never mind|(it's )?your turn|over to you)( ,)?$|\\b(please|thanks)( ,)?$")
            || has(clauses(last), "\\b(i think|maybe|perhaps) (you|we|it|that|this|they) (should|could|need)\\b|\\b(it|that|this|they|(the|those|these) \\w+) (\\w+ )?(should(?! have\\b)|needs? to|has to|have to|must(?! have\\b))\\b")
            // Whisper sometimes loses the question mark.
            || has(clauses(last), "^(, )?((and|so|but|okay) (, )?)*(what|why|how|where|when|who|which) (is|are|do|does|did|should|can|would) (it|that|this|you|we|i|they|the)\\b|^(, )?((and|so|but) )*(do|did|can|could|would|should|have) you\\b")
    }

    // MARK: What the session asked

    private static let asks = "(?:(?:do|did) you want|would you like|want|you want) (?:me|us) to|(?:should|shall|can|could|may|might) (i|we)|(?:is it|would it be|are you) (?:ok|okay|fine|alright|all right|good) (?:if i|with me|for me to)|(?:ok|okay|fine|alright|ready for me|good|safe) (?:to|if i)|am i (?:ok|okay|good|clear) to"

    /// One question that a bare "yes" answers.
    static func isPlainYesNo(_ prompt: String) -> Bool {
        let questions = Text.sentences(prompt).filter { $0.hasSuffix("?") }.map { Text.folded($0) }
        guard questions.count == 1, let q = questions.first, prompt.filter({ $0 == "?" }).count == 1 else { return false }
        // A choice, an open question, or one that a yes could answer both ways: "Shouldn't I send it?", "Do you mind if I …?"
        guard !has(q, "\\bor\\b(?! (so|more|less|later)\\b)|(^|[,;:] )(\\w+ )?(which|what|how|who|when|where|why|whose)\\b|\\b(mind|rather|instead of)\\b|\\b\\w+n't\\b|\\b(should|shall|can|may|do|does|is|are|would|could) (i|you|we|it|they) (not|still not)\\b|\\bnot to\\b") else { return false }
        return has(q, "(^|[,;:] |\\b(so|and|then|but|now|okay|ok) )(\(asks)|should|shall|can|could|may|do|does|did|is|are|will|would|ok|okay|ready|sound|sounds|good|happy)\\b")
    }

    /// Words that name nothing: "Should I go ahead with it now?"
    private static let empty: Set<String> = [
        "go", "ahead", "proceed", "continue", "carry", "on", "do", "it", "it's", "its", "this", "that", "that's", "these", "those", "them", "all", "both", "so", "now", "then", "start", "started", "begin", "get", "going", "with", "the", "a", "plan", "changes", "change",
        "ok", "okay", "alright", "fine", "good", "great", "ready", "sound", "sounds", "look", "looks", "right", "approve", "approved", "approval", "confirm", "agree", "allow", "permission", "you", "your", "me", "my", "i", "we", "us", "want", "would", "like", "should", "shall", "can", "could", "may",
        "is", "are", "does", "will", "to", "if", "for", "please", "and", "make", "apply", "run", "implement", "here", "as", "described", "proposed", "above", "today", "away", "right", "what", "think", "be", "have", "give", "next", "step", "from", "there", "yes",
    ]
    /// Verbs with which Claude describes a command, beside those above.
    private static let tasks: Set<String> = [
        "back", "clone", "collect", "compare", "compile", "compress", "configure", "confirm", "connect", "convert", "count", "debug", "describe", "detect", "draft", "export", "extract", "fetch", "fill", "format", "gather", "generate", "get", "identify", "import", "inspect", "investigate",
        "kill", "list", "load", "locate", "mark", "measure", "monitor", "optimize", "preview", "print", "rebuild", "record", "render", "resize", "restore", "review", "scan", "search", "see", "sort", "stage", "sync", "track", "validate", "verify", "view", "wait", "watch",
    ]

    /// "Purpose: Run the tests." is made for the eye. Aloud it is a sentence: "That's to run the tests."
    static func purpose(_ summary: String) -> String {
        guard let m = summary.firstMatch(of: /^Purpose: (\w+)( .+)$/.dotMatchesNewlines()) else { return summary }
        let verb = m.1.lowercased()
        return tasks.contains(verb) || verbs.split(separator: "|").contains(where: { $0 == verb }) ? "That's to \(verb)\(m.2)" : summary
    }

    /// Verbs say what happens only together with their object.
    private static let bare: Set<String> = Set(verbs.split(separator: "|").map(String.init)).union(["just", "straight", "immediately", "too", "also", "still"])

    /// "Should I send the form to Sarah?" → "I'll send the form to Sarah." See `Composer.statement`.
    static func statement(_ body: String, quoted: String, bareVerb: Bool) -> String? {
        let words = Text.words(body), isBare = words.allSatisfy { empty.contains($0) || bare.contains($0) }
        // "Should I commit?" names it all; "Should I delete them?" does not.
        let isWhole = words.contains { ["commit", "push", "merge", "deploy", "publish", "rebase", "release", "restart"].contains($0) } && !words.contains { ["it", "this", "that", "them", "these", "those", "all", "both"].contains($0) }
        guard bareVerb ? words.contains(where: { bare.contains($0) && !empty.contains($0) }) : !isBare || isWhole else { return nil }
        let t = Text.replace(body, "’", "'")
        guard let m = t.wholeMatch(of: try! Regex("(.*?)(?:^|[,;:] |\\b)(?:\(asks))( go ahead and| also| now| just| then)? (.+)", as: (Substring, Substring, Substring?, Substring?, Substring).self).ignoresCase()) else { return bareVerb ? nil : quoted }
        let before = Text.words(String(m.output.1)), rest = String(m.output.4), folded = Text.folded(rest)
        let lead = m.output.2?.lowercased() == "we" ? "We'll" : "I'll", also = m.output.3?.lowercased() == " also" ? " also" : ""
        // Two verbs to choose from, a negated one, or something that the words before it explain: quoting is clearer than bending.
        if has(folded, "\\b(or|not|\\w+n't|mind)\\b") || !before.allSatisfy({ ["so", "ok", "okay", "then", "now", "and", "well", "alright", "claude"].contains($0) }) { return bareVerb ? nil : quoted }
        // "Is it okay if I ran …" and "Can I help you?" are no announcements.
        guard has(folded, "^(\\w+ly )?[a-z][a-z-]+\\b") else { return quoted }
        return Text.asSentence("\(lead)\(also) \(rest)")
    }

    /// "I changed the color" is a report. When it came back as an order, it was probably misheard.
    static func reportsWork(_ said: String, as orders: Set<String>) -> Bool {
        let past = ["sent": "send", "made": "make", "ran": "run", "built": "build", "wrote": "write", "took": "take", "gave": "give", "did": "do"]
        let t = clauses(said)
        guard has(t, "\\b(i|we|i've|we've) (have |already |just )*(\\w+ed|\(past.keys.sorted().joined(separator: "|")))\\b") else { return false }
        return Text.words(said).contains { w in
            if let now = past[w] { return orders.contains(now) && !orders.contains(w) }
            return w.count > 4 && w.hasSuffix("ed") && !orders.contains(w) && (orders.contains(String(w.dropLast(2))) || orders.contains(String(w.dropLast())) || orders.contains(String(w.dropLast(3))))
        }
    }

    /// "Did you delete the table?" and "How do I delete my account?" order nothing. "Why don't you delete it?" and "Can you delete it?" do.
    static func withoutQuestions(_ s: String) -> String {
        guard s.contains("?") else { return s }
        return Text.sentences(s).filter { q in !(q.hasSuffix("?") && has(clauses(q), "^(, )?((and|so|but|okay|yes|no|wait|well) (, )?)*(what|how(?! about)|why(?! don't)|when|where|who|which|did|do|does|have|has|is|are|was|were)\\b") && !has(clauses(q), " , (and )?(please |just |then )?(\(verbs)) (it|them|that|the)\\b")) }.joined(separator: " ")
    }

    /// "When I delete a message", "a button that deletes the account", "a test for deleting users", "nothing should be deleted", "I don't want you to deploy": spoken about, not ordered.
    static func withoutCircumstances(_ s: String) -> String {
        let verb = "(delet|remov|eras|wip|clear|send|sent|post|shar|publish|deploy|pay|buy|purchas|refund|push|releas|drop|empt|reset)\\w*", who = "(i|you|we|they|he|she|it|people|someone|somebody|users?|(a|the) (user|customer|client))"
        var t = Text.replace(clauses(s), "\\b(i|we) (don't|never|didn't) want (you |us |anyone |anybody )?to [^,]*?(?= ,|$| (and|but|just|so)\\b)|\\bnothing (is|should|must|may|can|will|gets?|has)\\b[^,]*", " ")
        t = Text.replace(t, "\\b(when|whenever|if|while|once|after|before|until) \(who) ((just|have|try to|want to|press|click|tap|hit|on) )*\(verb)( (it|that|this|them|(the|an?|my) \\w+))?", " ")
        t = Text.replace(t, "\\b(that|which|who) (delete|remove|erase|wipe|clear|send|post|share|publishe|deploy|pay|drop|reset)s( (it|them|(the|an?|my|all|old) \\w+|\\w+))?|\\b(after|when|while|for|since) (?=\\w+ing\\b)\(verb)( (it|that|this|them|(the|an?|my) \\w+|\\w+))?", " ")
        return Text.replace(t, "\\b(send|e-?mail|text|message|ping) me (an? |the |that )?(e-?mail|mail|message|text|note|link|file|screenshot|photo)?\\b", " ")
    }

    /// Verbs that are dangerous only as an order: "Deploy the new version", but not "the deploy failed" or "kill the animation".
    static func ordersDanger(_ s: String) -> Bool {
        let t = withoutProhibitions(s), lead = "(^|[.,] |\\b(and|then|please|just|now|to|also|so|you can|can you|could you|go ahead and|let's|should) )"
        if has(t, "\\b(staging|preview|locally|simulator|(test|dev) (server|environment|system))\\b"), !has(t, "\\b(prod|production|live)\\b") { return false }
        return has(t, "\(lead)(deploy(?! (scripts?|buttons?|keys?|logs?|steps?|jobs?|hooks?|pages?|previews?|config\\w*)\\b)|release(?! (notes?|page|date|branch|the (lock|memory|pressure|button))\\b)|(nuke|drop|wipe|purge|kill|get rid of) (it|them|everything|(that|those)(?= ,|$| (now|too|then|please|thing)\\b))|clean the (database|db|disk|bucket)|(clean|clear|empty)( out| up)? (my|the|your) (inbox|mailbox)|(remove|clear|erase) (everything|all of (it|them))|order (it|them|that|one|\\w+ (of|more))|buy(?! (the way|some time|time)\\b)|cancel (the|my|our) order|book (the|a|an|my) (?!page|icon)\\w+|send (him|her|them)|(tell|inform|answer|contact|write to|reach out to|ping|let) (the |our |my |all )*(customers?|clients?|team|investors?|subscribers?)|(reply|respond) to (that|this|his|her|their) (e-?mail|message|mail)|(reset|rotate|change|revoke) (the |my |our )?(\\w+ )?(passwords?|keys?|secrets?|tokens?|credentials)(?! (field|page|form|input|label|screen|box)s?\\b)|kill the (\\w+ )?(server|database|cluster|instance)|(text|e-?mail) (my|him|her|them)|push \\w+ with force)\\b(?! (off|down to|shadow|button|animation)\\b)")
            || has(t, "\\b(want|need) (it|them|this|that|these|those|everything|(the|my|our|all) (\\w+ ){0,2}\\w+) (deleted|removed|gone|wiped|deployed|published|released)\\b")
    }

    /// Without what the words forbid, each up to the end of its clause: "Don't deploy to production, push it to staging" → "push it to staging".
    /// "And" may end it too, so "don't archive and delete it" still counts as an order to delete; better one question too many.
    static func withoutProhibitions(_ s: String) -> String {
        var t = Text.replace(clauses(s), "\\b(\(yesIdioms)|\(calm)|never mind|if not|why not)(?![\\w'])", ",")
        // "It's not working" forbids nothing.
        t = Text.replace(t, "\\b(it's|that's|is|are|was|were|i|we|they) (just |still |really )?(not|never|don't)\\b", " ")
        let more = "(ever |please |you |even |actually |go and |dare )*"
        return Text.replace(t, "\\b(don't|never|not|mustn't|shouldn't|avoid|without|instead of|rather than|no need to|stop(?= \\w+ing)|before|hold off( on| with)?|wait with) \(more)(?!(only|just|forget|hesitate|wait|stop)\\b)[\\w']+[^,.]*?(?= ,|\\.\\s|$| (and|but|then|just|only|or)\\b| (\(verbs)) (it|them|that|this|those|these|the|all|everything|my|our|your)\\b)", ".")
    }
}

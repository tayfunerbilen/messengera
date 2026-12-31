/// `worker.py` in the folder of a `VoiceModel`: keeps the model loaded and turns text into sound.
///
/// Input: one JSON object per line, {"id", "voice", "text"}. A newer line replaces the one being spoken; an empty text only stops it.
/// Output: frames of id (UInt32), kind (UInt8) and length (UInt32), little endian, then the content: 24 kHz mono Int16 samples,
/// for `ready` where it runs, "mps" (the GPU) or "cpu". `cpu` as a second argument keeps it off the GPU.
///
/// The models share everything but the middle, which gives `load()`: a `Voice` with its `device` and `chunks(text, voice)`.
enum VoiceWorkerScript {
    static let ready: UInt8 = 0, audio: UInt8 = 1, end: UInt8 = 2, failed: UInt8 = 3

    static let yazgi = start + turkish + loop
    static let phonon = start + english + stream + loop
    static let kokoro = start + english + spelling + whole + loop

    private static let start = #"""
    import ctypes, json, queue, struct, sys, threading

    out = sys.stdout.buffer
    sys.stdout = sys.stderr

    def frame(id, kind, data=b""):
        out.write(struct.pack("<IBI", id, kind, len(data)) + data)
        out.flush()

    # Other work on this Mac must not make the voice stutter. Threads that are started later inherit this.
    c = ctypes.CDLL(None)
    c.pthread_self.restype = ctypes.c_void_p
    c.pthread_setschedparam(ctypes.c_void_p(c.pthread_self()), 1, (ctypes.c_int * 2)(47, 0))

    import numpy as np

    jobs = queue.Queue()

    class Newer(Exception):
        """Something else is to be spoken."""

    """#

    /// yazgı-tts-1
    private static let turkish = #"""
    import torch
    import yazgi_tts.fast
    from yazgi_tts import YazgiTTS
    from yazgi_tts.synth import stream
    torch.set_num_threads(8)

    # The model reads every word the Turkish way, so foreign words are written as they sound.
    SOUNDS = """
    GitHub git hab|Railway reylvey|Servera servera|Claude klod|Code kod|Xcode eks kod|Swift svift|iOS ay o es|iPhone ayfon|Mac mek|Apple epıl|Google gugıl
    WhatsApp vatsap|YouTube yutub|Docker dakır|Node nod|React riekt|Next nekst|Vercel vörsel|Python paytın|TypeScript tayp skript|JavaScript cava skript
    commit kamit|push puş|pull pul|request rikuest|branch brenç|merge mörç|deploy diploy|build bild|release riliis|issue işu|main meyn|master mastır
    frontend frontend|backend bekend|server sörvır|staging steycing|production prodakşın|database deytabeys|cache keş|token tokın|script skript|feature fiçır
    update apdeyt|login login|header hedır|footer futır|layout leyaut|dashboard deşbord|design dizayn|email imeyl|mail meyl|web veb|framework freymvörk
    timeout taymaut|endpoint endpoint|refactor rifektır|hook huk|plugin plagin|session seşın|widget vicıt|icon aykın|mobile mobayl|workflow vörkflov
    API ey pi ay|URL yu ar el|UI yu ay|PR pi ar|JSON ceyson|CSS si es es|HTML eyç ti em el|SQL es kü el|AI ey ay|SSH es es eyç|CLI si el ay|SDK es di key|README ridmi
    """
    pronunciations = {}
    for entry in SOUNDS.replace("\n", "|").split("|"):
        word, _, sound = entry.strip().partition(" ")
        if sound:
            for w in {word, word.lower(), word.capitalize(), word.upper()}:
                pronunciations[w] = sound

    class Dice:
        """The random numbers always come from the CPU. The GPU would throw others and so speak another take, often a worse one."""

        def __init__(self, device):
            self.device, self.left = device, None

        def restart(self):
            torch.manual_seed(7)
            self.left = None

        def take(self, n):
            if self.left is None or len(self.left) < n:
                # 8 frames of 16 levels at once; the same numbers in the same order as one by one.
                noise = torch.rand(8 * (2049 + 15 * 2048)).clamp_(1e-10, 1.0)
                noise = (-torch.log(-torch.log(noise))).to(self.device)
                self.left = noise if self.left is None else torch.cat([self.left, noise])
            taken, self.left = self.left[:n], self.left[n:]
            return taken

        def sample(self, logits, temperature, top_k=0):
            # Called 16 times per frame, so a new sentence does not wait for this one.
            if not jobs.empty():
                raise Newer
            logits = logits.float() / temperature
            if top_k:
                cutoff = logits.topk(top_k, -1).values[..., -1:]
                logits = logits.masked_fill(logits < cutoff, float("-inf"))
            return (logits + self.take(logits.shape[-1])).argmax(-1)

    class Voice:
        def __init__(self, device):
            self.device = device
            self.dice = Dice(device)
            yazgi_tts.fast.gumbel_sample = self.dice.sample
            self.tts = YazgiTTS(sys.argv[1], device=device, pronunciations=pronunciations)

        def chunks(self, text, voice):
            # The same take every time, so that a repeated sentence sounds alike.
            self.dice.restart()
            first, window = (4, 8) if self.device == "mps" else (12, 12)
            return stream(self.tts.model, self.tts.codec, text, first=first, window=window, **self.tts._inputs(voice, None, 0.8, 0.3))

    def load():
        if "cpu" not in sys.argv[2:] and torch.backends.mps.is_available():
            try:
                voice = Voice("mps")
                sound = np.concatenate(list(voice.chunks("Merhaba, seni dinliyorum.", "female-01")))
                # As long and as loud as on the CPU, or this GPU does not calculate as it should.
                if len(sound) == 21 * 1920 and 0.079 < float(np.sqrt((sound ** 2).mean())) < 0.089:
                    return voice
            except Exception as error:
                print(type(error).__name__, file=sys.stderr)
        voice = Voice("cpu")
        for _ in voice.chunks("Merhaba.", "female-01"):
            pass
        return voice

    """#

    /// English text as it is read aloud, and what the English models share. The tests run it by itself.
    static let english = #"""
    import re, unicodedata

    # What a developer's assistant says all day, written the way it sounds. Letters with a hyphen are spelled.
    SOUNDS = """
    npm N-P-M|npx N-P-X|pnpm P-N-P-M|uv U-V|js J-S|ts T-S|jsx J-S-X|tsx T-S-X|mjs M-J-S|md M-D|py pie|rs R-S|sh S-H|css C-S-S|html H-T-M-L|yml yammel|yaml yammel|toml tommel
    json jason|xml X-M-L|csv C-S-V|pdf P-D-F|png P-N-G|jpg J-peg|jpeg J-peg|svg S-V-G|gif gif|mp3 M-P 3|mp4 M-P 4|wav wave|env env|src source|dist dist|lib lib|tmp temp|config config|repo reepo|repos reepos
    api A-P-I|apis A-P-Is|url U-R-L|urls U-R-Ls|ui U-I|ux U-X|id I-D|ids I-Ds|db D-B|sql S-Q-L|mysql my S-Q-L|sqlite S-Q-lite|postgresql postgres Q-L|ssh S-S-H|cli C-L-I|sdk S-D-K|ci C-I|cd C-D|pr P-R|prs P-Rs|qa Q-A
    aws A-W-S|gcp G-C-P|dns D-N-S|tls T-L-S|ssl S-S-L|http H-T-T-P|https H-T-T-P-S|ip I-P|os O-S|ios i O-S|macos mac O-S|ipados iPad O-S|vscode V-S code|llm L-L-M|ai A-I|gpu G-P-U|cpu C-P-U|jwt J-W-T|oauth oh auth|2fa two F-A
    github git hub|gitlab git lab|readme read me|nginx engine X|sudo sue doo|kubectl cube control|kubernetes koober netties|vercel ver sell|xcode ex code|swiftui swift U-I|numpy num pie|pytorch pie torch|pypi pie P-I|regex rej ex|async a sink|cron cron
    localhost local host|webhook web hook|webhooks web hooks|middleware middle ware|codebase code base|changelog change log|testflight test flight|stdout standard out|stderr standard error|stdin standard in|chmod change mode|mkdir make dir|ls L-S|rm R-M|cwd C-W-D|pid P-I-D
    head head|ok okay|eg for example|ie that is|etc et cetera|vs versus|approx about|yazgi yahz guh|messengera messenger ah
    """
    sounds = {}
    for entry in SOUNDS.replace("\n", "|").split("|"):
        word, _, sound = entry.strip().partition(" ")
        if sound:
            sounds[word] = sound

    ONES = "zero one two three four five six seven eight nine ten eleven twelve thirteen fourteen fifteen sixteen seventeen eighteen nineteen".split()
    TENS = "zero ten twenty thirty forty fifty sixty seventy eighty ninety".split()
    MONTHS = "January February March April May June July August September October November December".split()
    UNITS = {"ms": "millisecond", "s": "second", "sec": "second", "m": "minute", "min": "minute", "h": "hour", "kb": "kilobyte", "mb": "megabyte", "gb": "gigabyte", "tb": "terabyte",
             "px": "pixel", "km": "kilometer", "cm": "centimeter", "mm": "millimeter", "kg": "kilogram", "hz": "hertz", "khz": "kilohertz", "fps": "frames per second", "x": "times"}

    def count(n):
        if n < 20:
            return ONES[n]
        if n < 100:
            return TENS[n // 10] + (" " + ONES[n % 10] if n % 10 else "")
        for size, name in (10 ** 12, "trillion"), (10 ** 9, "billion"), (10 ** 6, "million"), (1000, "thousand"), (100, "hundred"):
            if n >= size:
                return count(n // size) + " " + name + (" " + count(n % size) if n % size else "")

    def digits(s):
        return " ".join(ONES[int(c)] for c in s)

    def year(n):
        if 2000 <= n < 2010 or n % 1000 == 0:
            return count(n)
        return count(n // 100) + (" hundred" if n % 100 == 0 else " oh " + ONES[n % 100] if n % 100 < 10 else " " + count(n % 100))

    def number(s):
        """Digits, perhaps with commas and dots."""
        if re.fullmatch(r"\d{1,3}(,\d{3})+(\.\d+)?", s):
            s = s.replace(",", "")
        parts = s.split(".")
        if len(parts) == 2:
            return whole(parts[0]) + " point " + digits(parts[1])
        return " point ".join(whole(p) for p in parts)

    def whole(s):
        if len(s) > 1 and s[0] == "0" or len(s) > 12:
            return digits(s)
        return count(int(s))

    def alone(m):
        s = m[0]
        if re.fullmatch(r"19\d\d|20\d\d", s):
            return year(int(s))
        if re.fullmatch(r"[45]0[1-9]", s):
            return ONES[int(s[0])] + " oh " + ONES[int(s[2])]
        return number(s)

    def many(n, unit):
        return number(n) + " " + (unit if n == "1" or unit[-1] in "sz" else unit + "s")

    def ordinal(s):
        w = count(int(s)).split(" ")
        special = {"one": "first", "two": "second", "three": "third", "five": "fifth", "eight": "eighth", "nine": "ninth", "twelve": "twelfth"}
        w[-1] = special.get(w[-1]) or (w[-1][:-1] + "ieth" if w[-1][-1] == "y" else w[-1] + "th")
        return " ".join(w)

    def money(m):
        sign, n, size = {"$": "dollar", "€": "euro", "£": "pound", "₺": "lira"}[m[1]], m[2], m[3]
        if size:
            return number(n) + " " + {"k": "thousand", "m": "million", "b": "billion"}[size.lower()] + " " + sign + "s"
        n, _, cents = n.replace(",", "").partition(".")
        text = many(n, sign)
        return text + (" and " + many(str(int(cents)), "cent") if len(cents) == 2 and int(cents) else " point " + digits(cents) if cents and int(cents) else "")

    def clock(m):
        h, n = int(m[1]), int(m[2])
        return count(h) + (" o'clock" if n == 0 and h else " oh " + ONES[n] if n < 10 else " " + count(n))

    def date(m):
        y, mo, d = int(m[1]), int(m[2]), m[3]
        return f"{MONTHS[mo - 1]} {ordinal(str(int(d)))}, {year(y)}" if 0 < mo < 13 and 0 < int(d) < 32 else m[0]

    MARKS = {"/": "slash", "\\": "backslash", ".": "dot", "~": "tilde", "@": "at", "*": "star", "=": "equals", "+": "plus", "&": "and", "%": "percent", "$": "dollar", "#": "hash", "?": "question mark",
             ":": ",", "|": "pipe", "<": "less than", ">": "greater than", "^": "caret"}

    def code(t):
        """A path, an address, a flag or a name from the code: every mark counts."""
        t = re.sub(r"^https?://(www\.)?", "", t)
        t = re.sub(r"^~/", " home slash ", t)
        t = re.sub(r"^--", " dash dash ", t)
        t = re.sub(r"^-(?=\w)", " dash ", t)
        if t.startswith(" dash ") and re.fullmatch(r"[a-zA-Z]{2,3}", t[6:]):
            t = " dash " + "-".join(t[6:].upper())
        t = re.sub(r"/$", "", t)
        t = re.sub(r"v?(\d+(\.\d+)+)", lambda m: " " + number(m[1]) + " ", t)
        t = "".join(f" {MARKS[c]} " if c in MARKS else c for c in t)
        t = re.sub(r"[_\-]+", " ", t)
        t = re.sub(r"(?<=[a-z])(?=[A-Z])", " ", t)
        return re.sub(r"(?<=[A-Z])(?=[A-Z][a-z])", " ", t)

    CODE = re.compile(r"""https?://\S+|(?<![\w\-])--?[a-zA-Z][\w-]*|~?[\w.@~*\-]*(?:/[\w.@~*\-]*)+|[\w\-]*\.[a-zA-Z][\w]*(?:\.\w+)*|\w*[a-z][A-Z]\w*|\w+(?:_\w+)+|\w+[~=@]\w+|\*\.\w+""", re.X)

    def coded(m):
        t = m[0]
        tail = ""
        while t and t[-1] in ".,;:!?)":
            t, tail = t[:-1], t[-1] + tail
        if not t or t.lower() in sounds or t == "/" or re.fullmatch(r"(?:[a-zA-Z]\.)+[a-zA-Z]?|[A-Z][a-z]+(?:[A-Z][a-z]+)?s?|\w+n't", t) and "/" not in t and not re.search("[a-z][A-Z]", t):
            return m[0]
        if re.fullmatch(r"\d+/\d+|and/or", t):
            return m[0]
        return code(t) + tail

    LETTERS = str.maketrans({"ı": "i", "İ": "I", "ş": "sh", "Ş": "Sh", "ç": "ch", "Ç": "Ch", "ğ": "gh", "Ğ": "G", "ß": "ss", "æ": "ae", "ø": "o", "đ": "d", "ł": "l",
                             "’": "'", "‘": "'", "“": "", "”": "", "\"": "", "`": "", "«": "", "»": "", "–": ", ", "—": ", ", "…": ".", "\u00a0": " ", "→": " to ", "×": " times ", "≈": " about ", "•": ", "})

    def plain(t):
        # File names of macOS come in pieces: an s and its cedilla.
        t = unicodedata.normalize("NFKD", unicodedata.normalize("NFC", t).translate(LETTERS))
        return "".join(c for c in t if not unicodedata.combining(c) and (c == "\n" or 32 <= ord(c) < 127 or c in "€£₺"))

    def say(t):
        """English text as it is read aloud, in letters and a few marks only."""
        t = plain(t)
        t = re.sub(r"\be\.g\.,?", "for example", t)
        t = re.sub(r"\bi\.e\.,?", "that is", t)
        t = re.sub(r"\betc\.", "et cetera.", t)
        t = re.sub(r"\bC\+\+", "C plus plus", t)
        t = re.sub(r"\b([CF])#", r"\1 sharp", t)
        t = re.sub(r"(\d{4})-(\d\d)-(\d\d)\b", date, t)
        t = re.sub(r"([$€£₺])(\d[\d,]*(?:\.\d+)?)([kKmMbB])?\b", money, t)
        t = re.sub(r"#(?=\d)", " number ", t)
        t = re.sub(r"\b[aA]nd/or\b", "and or", t)
        t = re.sub(r"(?<=[\w]):(?=\d{4,5}\b)", " port ", t)
        t = re.sub(r"\b(?=[a-f]*\d)(?=\d*[a-f])[0-9a-f]{6,40}\b", lambda m: " ".join(ONES[int(c)] if c.isdigit() else c.upper() for c in m[0][:7]), t)
        t = re.sub(r"\b([vV]ersion) v(?=\d)", r"\1 ", t)
        t = re.sub(r"\bv(\d+(?:\.\d+)*)\b", lambda m: "version " + number(m[1]), t)
        t = CODE.sub(coded, t)
        t = re.sub(r"\b(\d{1,2}):(\d\d)\b", clock, t)
        t = re.sub(r"(\d[\d,]*(?:\.\d+)?) ?%", lambda m: number(m[1]) + " percent", t)
        t = re.sub(r"\b(\d+)(st|nd|rd|th)\b", lambda m: ordinal(m[1]), t)
        t = re.sub(r"\b(\d+(?:\.\d+)?)[kK]\b", lambda m: number(m[1]) + " thousand", t)
        t = re.sub(r"\b(\d+(?:\.\d+)?) ?(ms|sec|min|[KMGT]B|px|k?Hz|fps|[km]m|cm|kg)\b", lambda m: many(m[1], UNITS[m[2].lower()]), t)
        t = re.sub(r"\b(\d+(?:\.\d+)?)([smhx])\b", lambda m: many(m[1], UNITS[m[2]]), t)
        t = re.sub(r"(?<=\d)(?=[a-zA-Z])", " ", t)
        t = re.sub(r"\b1/2\b", "one half", t)
        t = re.sub(r"\b(\d+)/(\d+)\b", lambda m: number(m[1]) + " of " + number(m[2]), t)
        t = re.sub(r"(?<![\w.])-(?=\d)", "minus ", t)
        t = re.sub(r"(?<=\d)-(?=\d)", " to ", t)
        t = re.sub(r"\d[\d,]*\d(?:\.\d+)*|\d(?:\.\d+)*", alone, t)
        t = re.sub(r"&&?", " and ", t)
        t = re.sub(r"[#|~*=<>^\\@+%$/]", lambda m: f" {MARKS[m[0]]} ", t)
        t = re.sub(r"[()\[\]{}]", ", ", t)
        t = re.sub(r"[A-Za-z][A-Za-z0-9]*", lambda m: sounds.get(m[0].lower(), m[0]) if m[0] not in ("Ts", "Id") else m[0], t)
        t = re.sub(r"[_€£₺]", " ", t)
        t = re.sub(r"\s+-+\s+", ", ", t)
        t = re.sub(r"\s+", " ", t)
        t = re.sub(r"\s+(?=[,.!?;:])", "", t)
        t = re.sub(r"[,;:](?:\s*[,;:])+", ",", t)
        t = re.sub(r"[,;:]\s*(?=[.!?])", "", t)
        return re.sub(r"^[\s,;:.\-]+", "", t).strip()

    def tight(chunks):
        """Without the silence at both ends, as another sentence or the end of the text follows."""
        quiet, begun = [], False
        for audio in chunks:
            for i in range(0, len(audio), 240):
                piece = audio[i:i + 240]
                quiet.append(piece)
                if np.abs(piece).max() >= 0.006:
                    yield np.concatenate(quiet if begun else quiet[-6:])
                    quiet, begun = [], True
        if begun and quiet:
            yield np.concatenate(quiet[:10])

    """#

    /// Phonon
    private static let stream = #"""
    import glob, os
    import ptts

    class Voice:
        device = "cpu"

        def __init__(self):
            # It is many times faster than speech even on one; more only take turns.
            ptts.set_num_threads(2)
            self.tts = ptts.TTS(sys.argv[1], lang="en", quant="q8", device=self.device)
            for file in glob.glob(sys.argv[1] + "/voices/*.safetensors"):
                self.tts.add_voice(os.path.basename(file).split(".")[0], file)

        def chunks(self, text, voice):
            text = say(text)
            return tight(self.make(text, voice.split("-")[-1])) if text else iter(())

        def make(self, text, voice):
            # Its seed is always the same, so a repeated sentence sounds alike.
            with self.tts.stream(text, voice=voice) as audio:
                for piece in audio:
                    if not jobs.empty():
                        raise Newer
                    yield piece

    def load():
        voice = Voice()
        for _ in voice.chunks("Hello, I'm listening.", "en-phonon-harper"):
            pass
        return voice

    """#

    /// Kokoro reads sounds, not letters.
    private static let spelling = #"""
    RULES = """tion ʃən|sion ʒən|tch ʧ|dge ʤ|sch sk|igh I|eigh A|ough O|augh ɔ|eau O|ch ʧ|sh ʃ|th θ|ph f|gh ɡ|ck k|qu kw|wh w|wr ɹ|kn n|ng ŋ|ee i|ea i|oo u|ou W|ow O|oi Y|oy Y|ai A|ay A|au ɔ|aw ɔ|ei A|ey i|ie i|ue u|ew u|ui u|oa O
    ar ɑɹ|er əɹ|ir ɜɹ|or ɔɹ|ur ɜɹ|a æ|b b|c k|d d|e ɛ|f f|g ɡ|h h|i ɪ|j ʤ|k k|l l|m m|n n|o ɑ|p p|q k|r ɹ|s s|t t|u ʌ|v v|w w|x ks|y i|z z"""
    SOUND = dict(r.split(" ") for r in RULES.replace("\n", "|").split("|"))
    VOWELS = "AIOQWYaiuæɑɔəɛɜɪʊʌ"

    def guess(word, known):
        """How a word that is in no dictionary may be said. Leaving it out, as the model would, could change what the user agrees to."""
        w = re.sub("[^a-z]", "", word.lower())
        if len(w) < 2 or not re.search("[aeiouy]", w):
            return "".join(known(c.upper()) or "" for c in w) or None
        # Two known words in one: "messengera", "supabase".
        for n in range(len(w) - 1, 3, -1):
            head = known(w[:n])
            if head:
                rest = w[n:]
                tail = known(rest) if len(rest) > 3 else None
                return head + (tail or letters(rest, False))
        return letters(w, True)

    def letters(w, stressed):
        out, i = "", 0
        while i < len(w):
            n = next(n for n in (4, 3, 2, 1) if w[i:i + n] in SOUND)
            part, s = w[i:i + n], SOUND[w[i:i + n]]
            after = w[i + n:]
            if part == "e" and not after and re.search("[aeiouy]", w[:-1]):
                s = ""
            elif part == "a" and not after:
                s = "ə"
            elif part in "aiou" and re.fullmatch("[bcdfgklmnprstvz]e.*", after) and len(after) < 4:
                s = {"a": "A", "i": "I", "o": "O", "u": "u"}[part]
            elif part == "y" and re.match("[aeiou]", after):
                s = "j"
            elif part in "io" and not after:
                s = {"i": "i", "o": "O"}[part]
            elif part in "cg" and after[:1] in ("e", "i", "y") and after[:1]:
                s = {"c": "s", "g": "ʤ"}[part]
            if after[:1] == part and part not in "aeiou":
                i += 1
            out += s
            i += n
        if stressed:
            for k, c in enumerate(out):
                if c in VOWELS:
                    return out[:k] + "ˈ" + out[k:]
        return out

    """#

    /// Kokoro
    private static let whole = #"""
    import onnxruntime
    from misaki import en

    class Voice:
        device = "cpu"

        def __init__(self):
            o = onnxruntime.SessionOptions()
            # The slow cores would hold up the fast ones.
            cores, size = ctypes.c_int(4), ctypes.c_size_t(4)
            c.sysctlbyname(b"hw.perflevel0.physicalcpu", ctypes.byref(cores), ctypes.byref(size), None, ctypes.c_size_t(0))
            o.intra_op_num_threads = min(8, cores.value)
            self.model = onnxruntime.InferenceSession(sys.argv[1] + "/model.onnx", o, providers=["CPUExecutionProvider"])
            with open(sys.argv[1] + "/tokenizer.json", encoding="utf8") as f:
                self.ids = json.load(f)["model"]["vocab"]
            self.readers, self.styles = {}, {}

        def reader(self, british):
            if british not in self.readers:
                read = en.G2P(british=british)
                def known(word):
                    sound = read.lexicon.golds.get(word) or read.lexicon.silvers.get(word)
                    return sound.get("DEFAULT") if isinstance(sound, dict) else sound
                read.fallback = lambda token: (guess(token.text, known) or "", 1)
                self.readers[british] = read
            return self.readers[british]

        def chunks(self, text, voice):
            text, name = say(text), voice.split("-")[-1]
            if not text:
                return
            if name not in self.styles:
                self.styles[name] = np.fromfile(f"{sys.argv[1]}/voices/{name}.bin", np.float32).reshape(-1, 1, 256)
            sounds, _ = self.reader(name == "emma")(text)
            parts = clauses("".join(c for c in sounds if c in self.ids).strip())
            for n, part in enumerate(parts):
                if not jobs.empty():
                    raise Newer
                ids = [self.ids[c] for c in part]
                audio = self.model.run(None, {"input_ids": np.array([[0, *ids, 0]]), "style": self.styles[name][len(ids)], "speed": np.ones(1, np.float32)})[0]
                yield from tight([audio.reshape(-1)])
                if n < len(parts) - 1:
                    yield np.zeros(2400, np.float32)

    def clauses(sounds):
        """It makes a whole text at once, so a long one is cut where the speaker breathes: the first part is heard while the next is made."""
        parts = [""]
        for piece in re.findall(r"[^,;:.!?]+[,;:.!?]*\s*", sounds):
            if len(parts[-1]) > 40 and len(piece) > 20 or len(parts[-1]) + len(piece) > 400:
                parts.append("")
            parts[-1] += piece
            while len(parts[-1]) > 480:
                cut = parts[-1].rfind(" ", 1, 480)
                cut = cut if cut > 0 else 480
                parts[-1:] = [parts[-1][:cut], parts[-1][cut:]]
        return [p for p in parts if p.strip()]

    def load():
        voice = Voice()
        for _ in voice.chunks("Hello, I'm listening.", "en-kokoro-heart"):
            pass
        return voice

    """#

    private static let loop = #"""
    voice = load()
    frame(0, 0, voice.device.encode())

    def read():
        for line in sys.stdin:
            jobs.put(json.loads(line))
        jobs.put(None)

    def pcm(audio):
        return (np.clip(audio, -1, 1) * 32767).astype("<i2").tobytes()

    class Pauses:
        """The model sometimes stops in the middle of a sentence for a second or more. Longer than 0.6 s is cut."""

        def __init__(self):
            self.quiet = 0

        def cut(self, audio):
            kept = []
            for i in range(0, len(audio), 240):
                piece = audio[i:i + 240]
                self.quiet = self.quiet + 1 if np.abs(piece).max() < 0.006 else 0
                if self.quiet <= 60:
                    kept.append(piece)
            return np.concatenate(kept) if kept else audio[:0]

    threading.Thread(target=read, daemon=True).start()
    while True:
        job = jobs.get()
        while job is not None and not jobs.empty():
            job = jobs.get()
        if job is None:
            break
        if not job["text"]:
            continue
        sent = 0
        pauses = Pauses()

        def speak():
            global sent
            at = 0
            for audio in voice.chunks(job["text"], job["voice"]):
                new = pauses.cut(audio[max(0, sent - at):])
                at += len(audio)
                sent = max(sent, at)
                if len(new):
                    frame(job["id"], 1, pcm(new))
            frame(job["id"], 2)

        try:
            try:
                speak()
            except (Newer, BrokenPipeError):
                raise
            except Exception:
                if voice.device == "cpu":
                    raise
                # The CPU speaks the same take, so it goes on where the GPU failed.
                voice = Voice("cpu")
                speak()
        except Newer:
            pass
        except BrokenPipeError:
            break
        except Exception as error:
            print(type(error).__name__, file=sys.stderr)
            frame(job["id"], 3)

    """#
}

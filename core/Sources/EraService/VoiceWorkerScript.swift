/// `~/.era/voice/worker.py`: keeps the model loaded and turns text into sound.
///
/// Input: one JSON object per line, {"id", "voice", "text"}. A newer line replaces the one being spoken; an empty text only stops it.
/// Output: frames of id (UInt32), kind (UInt8) and length (UInt32), little endian, then the content: 24 kHz mono Int16 samples,
/// for `ready` where it runs, "mps" (the GPU) or "cpu". `cpu` as a second argument keeps it off the GPU.
enum VoiceWorkerScript {
    static let ready: UInt8 = 0, audio: UInt8 = 1, end: UInt8 = 2, failed: UInt8 = 3

    static let text = #"""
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

    jobs = queue.Queue()

    class Newer(Exception):
        """Something else is to be spoken."""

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

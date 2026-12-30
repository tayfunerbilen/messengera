/// `~/.era/voice/worker.py`: keeps the model loaded and turns text into sound.
///
/// Input: one JSON object per line, {"id", "voice", "text"}. A newer line replaces the one being spoken; an empty text only stops it.
/// Output: frames of id (UInt32), kind (UInt8) and length (UInt32), little endian, then the content: 24 kHz mono Int16 samples.
enum VoiceWorkerScript {
    static let ready: UInt8 = 0, audio: UInt8 = 1, end: UInt8 = 2, failed: UInt8 = 3

    static let text = #"""
    import json, queue, struct, sys, threading

    out = sys.stdout.buffer
    sys.stdout = sys.stderr

    def frame(id, kind, data=b""):
        out.write(struct.pack("<IBI", id, kind, len(data)) + data)
        out.flush()

    import numpy as np
    import torch
    torch.set_num_threads(8)
    from yazgi_tts import YazgiTTS
    from yazgi_tts.synth import stream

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

    tts = YazgiTTS(sys.argv[1], device="cpu", pronunciations=pronunciations)

    def chunks(text, voice):
        # The same take every time, so that a repeated sentence sounds alike.
        return stream(tts.model, tts.codec, text, first=12, window=12, **tts._inputs(voice, 7, 0.8, 0.3))

    for _ in chunks("Merhaba.", next(iter(tts.voices))):
        pass
    frame(0, 0)

    jobs = queue.Queue()

    def read():
        for line in sys.stdin:
            jobs.put(json.loads(line))
        jobs.put(None)

    threading.Thread(target=read, daemon=True).start()
    while True:
        job = jobs.get()
        while job is not None and not jobs.empty():
            job = jobs.get()
        if job is None:
            break
        if not job["text"]:
            continue
        try:
            for audio in chunks(job["text"], job["voice"]):
                if not jobs.empty():
                    break
                frame(job["id"], 1, (np.clip(audio, -1, 1) * 32767).astype("<i2").tobytes())
            else:
                frame(job["id"], 2)
        except BrokenPipeError:
            break
        except Exception as error:
            print(type(error).__name__, file=sys.stderr)
            frame(job["id"], 3)
    """#
}

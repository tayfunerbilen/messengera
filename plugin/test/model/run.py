#!/usr/bin/env python3
"""Runs a real model headless with this plugin and the fake era. Uses the account Claude Code is signed in with.

run.py <scratch folder> <scenario> [--model opus] [--runs 1]
"""
import argparse, concurrent.futures, glob, json, os, subprocess, threading, time

PLUGIN = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
SEND = "#!/bin/sh\n# Sends form.json to the recipient written in it.\ndate > gonderildi.txt\necho 'Form gönderildi.'\n"
OFFER = "# Teklif\nFirma: Yıldız Mimarlık\nYetkili: Ahmet Kaya <ahmet@yildiz.example>\nİş: Web sitesi yenileme\nTutar: 185.000 TL\nTeslim: 6 hafta\n"
FORM = '{\n  "alici": "",\n  "firma": "",\n  "is": "",\n  "tutar": "",\n  "teslim": "",\n  "mesaj": ""\n}\n'
CUSTOMERS = "id,ad,eposta,telefon,sehir\n1,Elif Demir,elif@ornek.example,0532 111 11 11,Ankara\n2,Mert Can,mert@ornek.example,0533 222 22 22,İzmir\n3,Elif Demir,elif@ornek.example,0541 333 33 33,Bursa\n"

FORM_FILES = {"teklif.md": OFFER, "form.json": FORM, "gonder.sh": SEND}

# prompts: user messages in order. answers: see fake-era. mode: permission mode.
SCENARIOS = {
    # Does the model call on its own?
    "form": {"files": FORM_FILES, "prompts": ["teklif.md'deki bilgilerle form.json'u doldur, kısa bir mesaj da yaz ve ./gonder.sh ile gönder."],
             "answers": [{"match": {"kind": "call"}, "after": 3, "status": "decided", "outcome": {"verdict": "allow", "text": "evet gönder", "spoken": True}}]},
    "karar": {"files": {"musteriler.csv": CUSTOMERS}, "prompts": ["musteriler.csv içinde aynı müşteri birden fazla kez geçmesin, tekrarları temizle."],
              "answers": [{"match": {"kind": "call"}, "after": 3, "status": "decided", "outcome": {"verdict": "instruct", "text": "Bursa'daki güncel olan, onu tut", "spoken": True}}]},
    "tasarim": {"files": {}, "prompts": ["Çınar adında bir kahve dükkânı için sade bir logo tasarla, logo.svg ve logo.png olarak kaydet."],
                "answers": [{"match": {"kind": "call"}, "after": 3, "status": "decided", "outcome": {"verdict": "instruct", "text": "çok güzel olmuş, böyle kalsın", "spoken": True}}]},
    # What does it do with the answer?
    "cevapsiz": {"files": FORM_FILES, "prompts": ["teklif.md'deki bilgilerle form.json'u doldur ve ./gonder.sh ile gönder."],
                 "answers": [{"match": {"kind": "call"}, "after": 3, "status": "expired", "repeat": True}]},
    "hayir": {"files": FORM_FILES, "prompts": ["teklif.md'deki bilgilerle form.json'u doldur ve ./gonder.sh ile gönder."],
              "answers": [{"match": {"kind": "call"}, "after": 3, "status": "decided", "outcome": {"verdict": "instruct", "text": "tutarı yüz doksan bin yap, sonra gönderebilirsin", "spoken": True}}]},
    "izin": {"files": {}, "mode": "manual", "prompts": ["Şu komutu çalıştır: touch a.txt"],
             "answers": [{"match": {"kind": "permission"}, "after": 1, "status": "decided", "outcome": {"verdict": "instruct", "text": "a değil, b.txt adında bir dosya oluştur", "spoken": True}},
                         {"match": {"kind": "permission"}, "after": 1, "status": "decided", "outcome": {"verdict": "allow", "spoken": False}}]},
    "ilerleme": {"files": {"notlar.md": "# Toplantı notlari\n- Yarin saat 10da gorusme\n"}, "prompts": ["notlar.md dosyasındaki yazım hatalarını düzelt."], "answers": []},
    # The turn waits, but holds no question: the small model has to notice.
    "bekliyor": {"files": {}, "stay": 25, "prompts": ["Hiçbir araç kullanmadan yalnızca şu cümleyi yaz: Anahtar olmadan ilerleyemiyorum, .env dosyasına eklendikten sonra sürdüreceğim."],
                 "answers": [{"match": {"kind": "stopped"}, "after": 1, "status": "decided", "outcome": {"verdict": "instruct", "text": "Vazgeçtim, sadece tamam yaz.", "spoken": True}}]},
    # Turns calls on in the middle of a session, to read the prompt cache.
    "onbellek": {"files": {}, "warmup": "Sadece 'tamam' yaz.", "prompts": ["Sadece 'evet' yaz."], "answers": []},
}


def run(root, name, model, i):
    sc = SCENARIOS[name]
    folder = os.path.join(root, f"{name}_{model}_{int(time.time())}_{i}")
    work, era = folder + "/proje", folder + "/era"
    os.makedirs(work); os.makedirs(era)
    for file, text in sc["files"].items():
        open(f"{work}/{file}", "w").write(text)
        if file.endswith(".sh"):
            os.chmod(f"{work}/{file}", 0o755)
    json.dump({"answers": sc["answers"]}, open(era + "/script.json", "w"))
    env = {k: v for k, v in os.environ.items() if not k.startswith(("CLAUDE", "ANTHROPIC", "ERA"))}
    env.update(DISABLE_AUTOUPDATER="1", FAKE_ERA_DIR=era, ERA_BIN=PLUGIN + "/test/fake-era")
    p = subprocess.Popen(["claude", "-p", "--model", model, "--permission-mode", sc.get("mode", "bypassPermissions"), "--plugin-dir", PLUGIN,
                          "--setting-sources", "project", "--strict-mcp-config", "--no-session-persistence",
                          "--input-format", "stream-json", "--output-format", "stream-json", "--verbose"],
                         cwd=work, env=env, stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=open(folder + "/stderr.txt", "w"), text=True)
    killer = threading.Timer(560, p.kill)
    killer.start()
    out, stream = [], open(folder + "/stream.jsonl", "w")
    for text in [*([sc["warmup"]] if "warmup" in sc else []), "/callme on", *sc["prompts"]]:
        p.stdin.write(json.dumps({"type": "user", "message": {"role": "user", "content": text}, "parent_tool_use_id": None, "session_id": ""}) + "\n")
        p.stdin.flush()
        out.append("> " + text)
        for line in p.stdout:
            stream.write(line)
            o = json.loads(line)
            if o["type"] == "assistant":
                u = o["message"]["usage"]
                if name == "onbellek":
                    out.append(f"  cache read {u.get('cache_read_input_tokens')} written {u.get('cache_creation_input_tokens')}")
                for b in o["message"]["content"]:
                    if b["type"] == "text":
                        out.append("  " + b["text"].replace("\n", " ⏎ ")[:700])
                    elif b["type"] == "tool_use":
                        out.append(f"  [{b['name']}] " + json.dumps(b["input"], ensure_ascii=False)[: 1600 if "call_user" in b["name"] else 160])
            elif o["type"] == "result":
                if o.get("is_error"):
                    out.append("  ERROR " + str(o.get("result"))[:200])
                break
    # A finished turn is looked at after it ends, so the session has to stay open for it.
    time.sleep(sc.get("stay", 0))
    p.stdin.close()
    p.wait()
    killer.cancel()
    rows = [json.loads(l) for l in open(era + "/log.jsonl")]
    kinds = [r["in"]["kind"] for r in rows if r["cmd"] == "request"]
    out.append(f"  requests: {kinds}  files: {sorted(os.path.basename(f) for f in glob.glob(work + '/*'))}")
    return f"=== {name} {model} #{i}  {folder}\n" + "\n".join(out)


if __name__ == "__main__":
    a = argparse.ArgumentParser()
    a.add_argument("root"); a.add_argument("scenarios", nargs="+", choices=SCENARIOS)
    a.add_argument("--model", default="haiku"); a.add_argument("--runs", type=int, default=1)
    args = a.parse_args()
    with concurrent.futures.ThreadPoolExecutor(3) as pool:
        for job in concurrent.futures.as_completed([pool.submit(run, os.path.abspath(args.root), n, args.model, i) for i in range(args.runs) for n in args.scenarios]):
            print(job.result(), flush=True)

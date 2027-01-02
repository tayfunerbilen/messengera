#!/usr/bin/env python3
"""End-to-end cases. Usage: e2e.py <scratch folder> [case …]   Prints one line per case."""
import base64, concurrent.futures, glob, inspect, json, os, shutil, subprocess, sys, time, traceback

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from harness import HERE, PLUGIN, DesktopSession, Session, mock

MANUAL = ("--permission-mode", "manual")
BYPASS = ("--permission-mode", "bypassPermissions")
FORM = (*BYPASS, "--mcp-config", json.dumps({"mcpServers": {"form": {"command": "python3", "args": [os.path.join(os.path.dirname(os.path.abspath(__file__)), "form-server.py")]}}}))
SERVERS = ("--mcp-config", json.dumps({"mcpServers": {name: {"command": "python3", "args": [os.path.join(os.path.dirname(os.path.abspath(__file__)), "form-server.py")]} for name in ("shop", "ccd_directory", "Claude_Code_iOS_Simulator")}}))
PAY = {"tool": "mcp__shop__pay_now", "input": {"device": "Era Kasa"}}
LOOK = {"tool": "mcp__shop__slow_look", "input": {"path": "/tmp/rapor"}}
SIGN_IN = mock([{"tool": "mcp__form__sign_in", "input": {}}, {"text": "tamam"}])
HANDS_OVER = (*BYPASS, "--plugin-dir", os.path.join(os.path.dirname(os.path.abspath(__file__)), "hands-over"))
CALL = {"tool": "mcp__callme__call_user", "input": {"title": "Form hazır", "summary": "Formu doldurdum.", "question": "Göndereyim mi?"}}
ASK = {"tool": "AskUserQuestion", "input": {"questions": [
    {"question": "Hangi renk?", "header": "Renk", "options": [{"label": "Kırmızı", "description": "k"}, {"label": "Mavi", "description": "m"}], "multiSelect": False},
    {"question": "Hangi boylar?", "header": "Boy", "options": [{"label": "S", "description": "s"}, {"label": "L", "description": "l"}], "multiSelect": True}]}}


def bash(command):
    return {"tool": "Bash", "input": {"command": command, "description": "Create a marker file"}}


def hands_over(*files, **more):
    return bash(": SendUserFile '" + json.dumps({"files": files, "status": "normal", **more}, ensure_ascii=False) + "'")


def send_files(*files, **more):
    return {"tool": "mcp__callme__send_files", "input": {"files": files, **more}}


def made(s, *names):
    for name in names:
        open(os.path.join(s.cwd, name), "w").write("x")


def on(s):
    s.ready()
    s.type("/callme on")
    s.until(lambda: s.log("inbox"), 15, "inbox after /callme on")
    s.pump(0.5)


def request(s, n=1, **match):
    def found():
        rows = [r for r in s.requests() if all(r[1]["input"].get(k) == v for k, v in match.items())]
        return rows if len(rows) >= n else None
    return s.until(found, 25, f"{n} request(s) {match}")


def result(s, part, seconds=20):
    return s.until(lambda: next((r for r in s.tool_results() if part in r), None), seconds, "tool result with " + part)


def status(s, rid):
    return dict(s.requests())[rid]["status"]


def closed(s, rid, how):
    s.until(lambda: status(s, rid) == how, 15, "request " + how)


def agent(*steps, **more):
    task = mock([*(bash(step) if isinstance(step, str) else step for step in steps), {"text": "bitti"}])
    return {"tool": "Agent", "input": {"description": "alt iş", "prompt": task, "subagent_type": "general-purpose", **more}}


def reached(s, text, seconds):
    """How long a text takes to reach the model."""
    began = time.time()
    s.until(lambda: any(text in json.dumps(r["messages"], ensure_ascii=False) for r in s.api_requests()), seconds, "the model reads " + text)
    return time.time() - began


def dumped(s):
    return json.dumps(s.api_requests()[-1]["messages"], ensure_ascii=False)


def acks(s):
    return [(r["in"]["messageId"], r["in"]["delivered"]) for r in s.log("ack")]


def note(s, n=1, seconds=25):
    """The nth line about the session in the chat."""
    return s.until(lambda: [r["in"]["text"] for r in s.log("message") if r["in"].get("isNote")][n - 1:], seconds, f"{n} note(s) in the chat")[0]


def phases(s):
    """What the phone was told, without repeats."""
    rows = [r["in"]["phase"] for r in s.log("activity")]
    return [p for i, p in enumerate(rows) if i == 0 or rows[i - 1] != p]


def phase(s, name, seconds=15, **more):
    """Waits until the last report says so."""
    def is_now():
        rows = s.log("activity")
        return rows and rows[-1]["in"]["phase"] == name and all(rows[-1]["in"].get(k) == v for k, v in more.items()) and rows[-1]["in"]
    return s.until(is_now, seconds, f"{name} {more}")


def bare(message):
    content = message["content"]
    blocks = [{"type": "text", "text": content}] if isinstance(content, str) else content
    return message["role"], [{k: v for k, v in b.items() if k != "cache_control"} for b in blocks]


def case_off_is_silent(s):
    s.ready()
    s.type(mock([bash("touch a.txt"), {"text": "Göndereyim mi?"}]))
    s.until(lambda: "want to" in s.screen or "proceed" in s.screen, 15, "dialog")
    s.pump(1)
    s.keys("\r")
    s.until(lambda: os.path.exists(s.cwd + "/a.txt"), 15, "a.txt")
    s.pump(3)
    assert not s.log(), s.log()
    assert not [t for t in s.api_requests()[-1]["tools"] if "callme" in t["name"]]


def case_on_in_a_running_session(s):
    s.ready()
    s.type(mock([{"text": "merhaba"}]))
    s.until(s.api_requests, 15, "first turn")
    s.pump(2)
    s.type("/callme on")
    s.until(lambda: s.log("inbox"))
    s.type(mock([{"text": "tamam"}]))
    s.until(lambda: len(s.api_requests()) >= 2, 15, "second turn")
    first, second = s.api_requests()[0], s.api_requests()[-1]
    shown = lambda r: [{k: v for k, v in t.items() if k != "cache_control"} for t in r["tools"] if not t.get("defer_loading")]
    assert shown(first) == shown(second) and first["system"] == second["system"], "the cached prefix changed"
    assert [bare(m) for m in first["messages"]] == [bare(m) for m in second["messages"][: len(first["messages"])]]
    assert "tool_addition" in dumped(s) and "typing /callme on" in dumped(s)


def case_off_again(s):
    on(s)
    s.type(mock([CALL]))
    rid = request(s)[0][0]
    s.answer(rid, {"verdict": "allow"})
    result(s, "APPROVED")
    s.pump(2)
    s.type("/callme off")
    s.until(lambda: any(not r["in"]["enabled"] for r in s.log("session")), 10, "session off")
    n = len(s.log())
    s.type(mock([CALL, {"text": "Göndereyim mi?"}]))
    s.pump(5)
    assert len(s.requests()) == 1, s.requests()
    assert "with /callme off" in dumped(s)
    assert len(s.log()) == n, s.log()[n:]


def case_a_call_blocks_past_two_minutes(s):
    on(s)
    s.type(mock([CALL, {"text": "gönderdim"}]))
    rid = request(s)[0][0]
    n = len(s.api_requests())
    s.pump(150)
    assert len(s.api_requests()) == n and not s.tool_results(), "the call did not block"
    s.answer(rid, {"verdict": "allow", "text": "evet gönder"})
    assert "evet gönder" in result(s, "APPROVED")


def case_esc_cancels(s):
    on(s)
    s.type(mock([CALL]))
    rid = request(s)[0][0]
    s.pump(1)
    s.keys("\x1b")
    closed(s, rid, "cancelled")
    s.type(mock([{"text": "tamam"}]))
    s.until(lambda: "MOCK" in dumped(s) and len(s.tool_results()) > 0, 15)
    assert "APPROVED" not in "".join(s.tool_results())


def case_typing_answers_the_call(s):
    on(s)
    s.type(mock([CALL, {"text": "tamam"}]))
    rid = request(s)[0][0]
    s.pump(1)
    s.type("ben geldim, gönderme")
    closed(s, rid, "resolvedLocally")
    result(s, "typed a message instead")
    s.until(lambda: "ben geldim, gönderme" in dumped(s), 10, "typed text in the same turn")


def case_phone_chat_during_a_call(s):
    on(s)
    s.type(mock([CALL, {"text": "tamam"}]))
    rid = request(s)[0][0]
    s.chat("m1", "önce fiyatı düzelt")
    assert "önce fiyatı düzelt" in result(s, "wrote in the chat")
    closed(s, rid, "resolvedLocally")
    s.pump(1)
    assert [r["in"] for r in s.log("ack")] == [{"messageId": "m1", "delivered": True}]


def case_phone_chat_about_one_of_two_calls(s):
    on(s)
    second = {**CALL, "input": {**CALL["input"], "question": "Hangi renk?"}}
    s.type(mock([[CALL, second], {"text": "tamam"}]))
    a, b = [r[0] for r in request(s, 2)]
    s.chat("m1", "bu olsun", a)
    closed(s, a, "resolvedLocally")
    s.pump(2)
    assert status(s, b) == "open", "the other call was ended too"
    s.answer(b, {"verdict": "allow"})
    result(s, "bu olsun")


def case_phone_chat_about_a_permission(s):
    on(s)
    s.type(mock([bash("touch a.txt")]))
    rid = request(s, kind="permission")[0][0]
    s.chat("m1", "b dosyası olsun", rid)
    assert "b dosyası olsun" in result(s, "[VOICE RELAY]")
    closed(s, rid, "resolvedLocally")
    assert not os.path.exists(s.cwd + "/a.txt")


def case_phone_chat_without_a_subject_answers_the_permission(s):
    on(s)
    s.type(mock([bash("touch a.txt"), {"text": "Durdum. Üretim veritabanını sileyim mi?"}]))
    rid = request(s, kind="permission")[0][0]
    s.chat("m1", "dur, yapma")
    assert "dur, yapma" in result(s, "[VOICE RELAY]")
    closed(s, rid, "resolvedLocally")
    request(s, kind="stopped")
    s.pump(2)
    assert dumped(s).count("dur, yapma") == 1, "the message answered the next question too"
    assert not os.path.exists(s.cwd + "/a.txt")


def case_phone_chat_while_two_calls_wait(s):
    on(s)
    second = {**CALL, "input": {**CALL["input"], "question": "Commit atayım mı?"}}
    s.type(mock([[CALL, second], {"text": "tamam"}]))
    ids = [r[0] for r in request(s, 2)]
    s.chat("m1", "evet gönder")
    result(s, "not known which one")
    for rid in ids:
        closed(s, rid, "resolvedLocally")
    s.pump(1)
    assert len(s.tool_results()) == 2 and not [r for r in s.tool_results() if "[VOICE RELAY]" in r], s.tool_results()


def case_no_phone_paired(s, script={"paired": False}):
    on(s)
    assert "pair" in s.screen
    s.type(mock([CALL, {"text": "tamam"}]))
    assert "NOTHING IS APPROVED" in result(s, "no phone is paired")
    assert not s.log("request"), "asked the service although there is no phone"
    # Paired in the meantime.
    s.script({})
    s.type(mock([CALL]))
    request(s, kind="call")


def case_nobody_answers(s):
    on(s)
    s.type(mock([CALL, {"text": "Bekliyorum. Göndereyim mi?"}]))
    s.answer(request(s)[0][0], status="expired")
    assert "NOTHING IS APPROVED" in result(s, "did not answer")
    # The question is the one nobody answered: it must not ring again.
    s.pump(4)
    assert len(s.requests()) == 1


def case_missing_image(s):
    on(s)
    s.type(mock([{**CALL, "input": {**CALL["input"], "images": ["yok.png"]}}]))
    result(s, "do not exist")
    assert not s.requests()


def case_an_image_the_service_refuses(s):
    on(s)
    s.script({"refuse": "Bu dosya türü gönderilemiyor: logo.svg"})
    open(s.cwd + "/logo.svg", "w").write("<svg/>")
    s.type(mock([{**CALL, "input": {**CALL["input"], "images": ["logo.svg"]}}]))
    assert "Bu dosya türü gönderilemiyor" in result(s, "The user was not called")
    s.pump(1)
    assert "her zamanki gibi" not in s.screen, "called the service unreachable"


def case_permission_allowed_by_phone(s):
    on(s)
    s.type(mock([bash("touch a.txt")]))
    rid, r = request(s, kind="permission")[0]
    assert r["input"]["detail"] == "touch a.txt" and r["input"]["toolInput"]["command"] == "touch a.txt"
    s.answer(rid, {"verdict": "allow", "spoken": False})
    s.until(lambda: os.path.exists(s.cwd + "/a.txt"), 15, "a.txt")


def case_permission_redirected_by_phone(s):
    on(s)
    s.type(mock([bash("touch a.txt")]))
    s.answer(request(s, kind="permission")[0][0], {"verdict": "instruct", "text": "a değil b dosyası olsun"})
    assert "a değil b dosyası olsun" in result(s, "[VOICE RELAY]")
    assert not os.path.exists(s.cwd + "/a.txt")


def case_permission_answered_here(s):
    on(s)
    s.type(mock([bash("touch a.txt")]))
    rid = request(s, kind="permission")[0][0]
    s.pump(1)
    s.keys("\r")
    closed(s, rid, "resolvedLocally")
    s.until(lambda: os.path.exists(s.cwd + "/a.txt"), 15, "a.txt")


def case_permission_refused_here_with_esc(s):
    on(s)
    s.type(mock([bash("touch a.txt")]))
    rid = request(s, kind="permission")[0][0]
    s.pump(1)
    s.keys("\x1b")
    closed(s, rid, "resolvedLocally")
    assert not os.path.exists(s.cwd + "/a.txt")


def case_two_permissions_at_once(s):
    on(s)
    s.type(mock([[bash("touch a.txt"), bash("touch b.txt")], {"text": "tamam"}]))
    first = request(s, kind="permission")[0]
    s.pump(2)
    s.keys("\r")
    closed(s, first[0], "resolvedLocally")
    s.until(lambda: len(s.requests()) == 2 and [r for r in s.requests() if r[1]["status"] == "open"], 15, "the second permission on the phone")
    s.pump(2)
    second = next(r for r in s.requests() if r[0] != first[0])
    assert status(s, second[0]) == "open", "the answer to the first dialog ended the second request"
    s.answer(second[0], {"verdict": "allow"})
    s.until(lambda: os.path.exists(s.cwd + "/a.txt") and os.path.exists(s.cwd + "/b.txt"), 15, "both files")


def case_permission_nobody_answers(s):
    on(s)
    s.type(mock([bash("touch a.txt")]))
    s.answer(request(s, kind="permission")[0][0], status="expired")
    s.pump(4)
    assert not os.path.exists(s.cwd + "/a.txt") and not s.tool_results(), "went on without an answer"
    s.keys("\r")
    s.until(lambda: os.path.exists(s.cwd + "/a.txt"), 15, "the dialog still works here")


def case_questions(s, args=BYPASS):
    on(s)
    s.type(mock([ASK]))
    rid, r = request(s, kind="question")[0]
    assert [q["id"] for q in r["input"]["questions"]] == ["Hangi renk?", "Hangi boylar?"]
    s.answer(rid, {"verdict": "answer", "answers": {"Hangi renk?": ["Mavi"], "Hangi boylar?": ["S", "L"]}})
    text = result(s, "Hangi renk?")
    assert "Mavi" in text and "S, L" in text, text


def case_plan(s, args=("--permission-mode", "plan")):
    on(s)
    s.type(mock([{"tool": "ToolSearch", "input": {"query": "select:ExitPlanMode"}}, {"tool": "ExitPlanMode", "input": {}}]))
    try:
        s.until(s.requests, 8, "plan")
    except AssertionError:
        path = next(t.split("at ")[1].split(".md")[0] + ".md" for t in [json.dumps(s.api_requests()[-1])] if ".md" in t)
        s.pump(1)
        s.type(mock([{"tool": "Write", "input": {"file_path": path, "content": "# Plan\n1. yap"}}, {"tool": "ExitPlanMode", "input": {}}, {"text": "başladım"}]))
    rid, r = request(s, kind="plan")[0]
    s.answer(rid, {"verdict": "allow", "spoken": False})
    print("   plan input:", json.dumps(r["input"], ensure_ascii=False)[:300])
    print("   plan result:", result(s, "approved")[:120])


def case_two_calls_at_once(s):
    on(s)
    second = {**CALL, "input": {**CALL["input"], "question": "Hangi renk?"}}
    s.type(mock([[CALL, second], {"text": "tamam"}]))
    rows = request(s, 2)
    for rid, r in reversed(rows):
        s.answer(rid, {"verdict": "instruct", "text": "cevap: " + r["input"]["prompt"]})
    result(s, "cevap: Göndereyim mi?")
    result(s, "cevap: Hangi renk?")


def case_subagent(s):
    on(s)
    task = mock([CALL, bash("touch a.txt"), {"text": "bitti"}])
    s.type(mock([{"tool": "Agent", "input": {"description": "alt iş", "prompt": task, "subagent_type": "general-purpose"}}, {"text": "tamam"}]))
    rid = request(s, kind="call")[0][0]
    assert any("tool mcp__callme__call_user. [VOICE" in json.dumps(r["messages"]) for r in s.api_requests()), "agents do not get the rule"
    s.pump(1)
    s.type("merhaba")
    s.pump(3)
    assert status(s, rid) == "open", "a prompt for the main conversation ended the agent's call"
    s.answer(rid, {"verdict": "allow"})
    rid, r = request(s, kind="permission")[0]
    assert "ajan" not in r["input"].get("summary", ""), r
    s.answer(rid, {"verdict": "allow"})
    s.until(lambda: os.path.exists(s.cwd + "/a.txt"), 15, "a.txt")


def case_turn_ends_with_a_question(s):
    on(s)
    s.type(mock([{"text": "Formu doldurdum. Göndereyim mi?"}]))
    rid, r = request(s, kind="stopped")[0]
    assert r["input"]["prompt"] == "Göndereyim mi?"
    s.answer(rid, {"verdict": "instruct", "text": "SAY evet gönder"})
    s.until(lambda: "SAY evet gönder" in dumped(s), 15, "the answer as a prompt")
    print("   as the model reads it:", json.dumps(s.api_requests()[-1]["messages"][-1]["content"], ensure_ascii=False)[:200])


def case_a_yes_names_its_question(s):
    on(s)
    s.type(mock([{"text": "Formu doldurdum. Göndereyim mi?"}]))
    s.answer(request(s, kind="stopped")[0][0], {"verdict": "allow", "spoken": False})
    reached(s, "“Göndereyim mi?” soruna cevabım: Evet, onaylıyorum.", 15)


def case_claude_goes_on_by_itself(s, args=BYPASS):
    """A background command starts a turn: an answer to the older question must not meet the newer one."""
    def background(*rest):
        run = {"tool": "Bash", "input": {"command": "sleep 5", "description": "Bekle", "run_in_background": True}}
        return mock([run, {"text": "Başlattım. Commit mesajını düzelteyim mi?"}, *rest])
    on(s)
    s.type(background(bash("sleep 4 && true"), {"text": "Testler geçti. Üretim veritabanını sileyim mi?"}))
    first = request(s, kind="stopped")[0][0]
    closed(s, first, "cancelled")
    assert len(s.requests()) == 1, "still open while the next turn ran"
    rows = request(s, 2, kind="stopped")
    assert rows[-1][1]["input"]["prompt"] == "Üretim veritabanını sileyim mi?"
    s.answer(first, {"verdict": "allow", "spoken": False})
    s.pump(3)
    assert "onaylıyorum" not in dumped(s), "the older yes was delivered"
    # Nothing new is asked: the older question comes back.
    s.type(background({"text": "Testler geçti."}))
    rows = request(s, 4, kind="stopped")
    assert [r[1]["input"]["prompt"] for r in rows[2:]] == ["Commit mesajını düzelteyim mi?"] * 2
    s.pump(1)
    assert [r[1]["status"] for r in rows[2:]] == ["cancelled", "open"], rows


def in_background(*seconds):
    return [{"tool": "Bash", "input": {"command": f"sleep {n}", "description": "Bekle", "run_in_background": True}} for n in seconds]


def third_copy(s):
    """Waits for the last copy of the question, and until Claude went on once more after it."""
    rows = request(s, 3, kind="stopped")
    turns = len(s.api_requests())
    s.until(lambda: len(s.api_requests()) > turns, 25, "the third turn that Claude starts")
    return rows[2][0]


def case_the_last_copy_stays_open(s, args=BYPASS):
    """Three background commands: each starts a turn, and the question must outlast them all."""
    on(s)
    s.type(mock([in_background(7, 14, 21), {"text": "Üç iş başlattım. Formu göndereyim mi?"}, *[{"text": f"İş {n} bitti."} for n in (1, 2, 3)]]))
    last = third_copy(s)
    s.pump(5)
    rows = s.requests()
    assert [r[1]["input"]["prompt"] for r in rows] == ["Formu göndereyim mi?"] * 3, rows
    assert [r[1]["status"] for r in rows] == ["cancelled", "cancelled", "open"], rows
    s.answer(last, {"verdict": "instruct", "text": "evet gönder"})
    reached(s, "“Formu göndereyim mi?” soruna cevabım: evet gönder", 15)


def case_a_copy_that_came_too_late_does_not_count(s, args=BYPASS, script={"slow": 4}):
    """The third turn starts while the last copy is being made: that copy is taken back and asked again after the turn."""
    on(s)
    s.type(mock([in_background(9, 18, 21.7), {"text": "Formu göndereyim mi?"}, {"text": "Bir bitti."}, {"text": "İki bitti."}, bash("sleep 4 && true"), {"text": "Üç bitti."}]))
    s.until(lambda: len(s.requests()) == 4, 50, "a fourth request")
    s.pump(3)
    assert [r[1]["status"] for r in s.requests()] == ["cancelled", "cancelled", "resolvedLocally", "open"], s.requests()


def case_a_new_question_replaces_the_last_copy(s, args=BYPASS):
    on(s)
    s.type(mock([in_background(7, 14, 21), {"text": "Formu göndereyim mi?"}, {"text": "Bir bitti."}, {"text": "İki bitti."}, {"text": "Üretim veritabanını sileyim mi?"}]))
    last = third_copy(s)
    rows = request(s, 4, kind="stopped")
    assert rows[3][1]["input"]["prompt"] == "Üretim veritabanını sileyim mi?"
    closed(s, last, "cancelled")
    s.pump(3)
    assert status(s, rows[3][0]) == "open", "the new question was withdrawn"


def case_a_late_reply_keeps_the_new_question(s, args=BYPASS, script={"late": 0.5}):
    """The plugin hears that the older question was closed before it knows the request of the newer one."""
    case_a_new_question_replaces_the_last_copy(s)


def case_a_call_replaces_the_last_copy(s, args=BYPASS):
    on(s)
    s.type(mock([in_background(7, 14, 21), {"text": "Formu göndereyim mi?"}, {"text": "Bir bitti."}, {"text": "İki bitti."}, CALL, {"text": "tamam"}]))
    last = third_copy(s)
    call = request(s, kind="call")[0][0]
    closed(s, last, "cancelled")
    assert status(s, call) == "open"


def case_phone_chat_beside_the_last_copy(s, args=BYPASS):
    """The message could mean the older question, so it must not answer the dialog."""
    on(s)
    s.type(mock([in_background(7, 14, 21), {"text": "Formu göndereyim mi?"}, {"text": "Bir bitti."}, {"text": "İki bitti."}, ASK, {"text": "tamam"}]))
    third_copy(s)
    dialog = request(s, kind="question")[0][0]
    s.chat("m1", "SAY evet gönder")
    s.pump(4)
    assert status(s, dialog) == "open", "the message answered the dialog"
    assert not [r for r in s.tool_results() if "evet gönder" in r], s.tool_results()
    s.answer(dialog, {"verdict": "answer", "answers": {"Hangi renk?": ["Mavi"], "Hangi boylar?": ["S"]}})
    reached(s, "hiçbir şeye onay değildir.) SAY evet gönder", 15)


def case_reload_keeps_the_question(s, args=BYPASS, copy=True):
    """A turn that Claude starts after a reload: the question of before comes back."""
    on(s)
    s.type(mock([in_background(20), {"text": "Formu göndereyim mi?"}, {"text": "İş bitti."}]))
    first = request(s, kind="stopped")[0][0]
    waits = len(s.log("wait"))
    open(s.plugin + "/hooks/words.ts", "a").write("\n// changed\n")
    s.until(lambda: len(s.log("wait")) > waits, 15, "the reloaded copy waits again")
    assert status(s, first) == "open", "the command ended before the reload"
    rows = request(s, 2, kind="stopped")
    s.pump(3)
    rows = s.requests()
    assert [r[1]["input"]["prompt"] for r in rows] == ["Formu göndereyim mi?"] * 2, rows
    assert [r[1]["status"] for r in rows] == ["cancelled", "open"], rows


def case_clear_takes_the_question_back(s):
    on(s)
    s.type(mock([{"text": "Formu doldurdum. Göndereyim mi?"}]))
    rid = request(s, kind="stopped")[0][0]
    s.type("/clear")
    closed(s, rid, "cancelled")
    s.until(lambda: not s.log("session")[-1]["in"]["online"], 10, "offline after /clear")


def case_on_twice_keeps_one_reader(s):
    on(s)
    s.type("/callme on")
    s.pump(2)
    assert len(s.log("inbox")) == 1, "a second reader"
    s.type("/callme off")
    s.pump(2)
    s.type("/callme on")
    s.until(lambda: len(s.log("inbox")) == 2, 10, "reads again")
    s.pump(1)
    readers = subprocess.run(["pgrep", "-fl", "-P", str(s.pid)], capture_output=True, text=True).stdout
    assert readers.count("plugin inbox") == 1, readers


def case_an_api_error_is_reported(s):
    on(s)
    s.chat("m1", mock([{"fail": "olmadi"}]))
    assert note(s) == "Bir hata oldu, iş yarım kaldı. “devam et” yazabilirsin."
    s.pump(3)
    assert not s.requests() and len(s.log("message")) == 1, s.log("message")
    s.chat("m2", "SAY devam et")
    s.until(lambda: "SAY devam et" in dumped(s), 15, "the answer as a prompt")


def case_an_api_error_leaves_the_last_copy(s, args=BYPASS):
    on(s)
    s.type(mock([in_background(7, 14, 21), {"text": "Formu göndereyim mi?"}, {"text": "Bir bitti."}, {"text": "İki bitti."}, {"fail": "kullanim siniri"}]))
    last = third_copy(s)
    s.until(lambda: len(s.api_requests()) >= 5, 25, "the failed turn")
    s.pump(4)
    assert status(s, last) == "open", "the question was taken back"
    assert not s.log("message"), "a line about a turn of the Mac"


def case_a_prompt_here_drops_the_question(s):
    on(s)
    s.type(mock([{"text": "Formu doldurdum. Göndereyim mi?"}]))
    rid = request(s, kind="stopped")[0][0]
    s.type(mock([{"text": "Gönderdim."}]))
    closed(s, rid, "resolvedLocally")
    s.pump(4)
    assert len(s.requests()) == 1


def case_phone_chat_when_idle(s):
    on(s)
    s.chat("m1", "SAY nasıl gidiyor")
    s.until(lambda: s.api_requests() and "SAY nasıl gidiyor" in dumped(s), 15, "chat as a prompt")
    s.until(lambda: s.log("ack"), 10, "ack")
    s.pump(3)
    assert all(r["in"] == {"messageId": "m1", "delivered": True} for r in s.log("ack")), s.log("ack")
    assert len(s.api_requests()) == 1, "delivered twice"
    print("   as the model reads it:", json.dumps(s.api_requests()[-1]["messages"][-1]["content"], ensure_ascii=False)[:200])


def said(s):
    return [r["in"]["text"] for r in s.log("message")]


def case_phone_chat_is_answered_there(s):
    on(s)
    s.chat("m1", mock([bash("touch a.txt"), {"text": "Her şey yolunda, testler geçti."}]))
    s.answer(request(s, kind="permission")[0][0], {"verdict": "allow"})
    s.until(lambda: said(s) == ["Her şey yolunda, testler geçti."], 20, "the answer in the chat")
    assert "wrote this on their iPhone" in dumped(s), "Claude does not know where it is read"
    s.pump(4)
    assert len(said(s)) == 1 and len(s.requests()) == 1


def case_typed_prompts_are_answered_here(s):
    on(s)
    s.type("SAY merhaba")
    s.pump(6)
    assert not said(s) and "wrote this on their iPhone" not in dumped(s)
    s.chat("m1", "SAY telefondayım")
    s.until(lambda: said(s) == ["ok"], 15, "the answer in the chat")
    s.type("SAY geri geldim")
    s.pump(8)
    assert said(s) == ["ok"], said(s)


def case_a_question_to_the_phone_is_not_sent_twice(s):
    on(s)
    s.chat("m1", mock([{"text": "Formu doldurdum. Göndereyim mi?"}]))
    request(s, kind="stopped")
    s.pump(3)
    assert not said(s)


LONG = ["Testlere baktım, hepsi geçiyor.", "Yavaşlık, her satır için ayrı sorgu açılmasından geliyormuş. " * 5, "Şunları değiştirdim:\n\n- sorgular birleşti\n- önbellek eklendi", "Yarın canlıya alabiliriz."]


def arrives_while_written(s):
    on(s)
    s.chat("m1", mock([{"text": "\n\n".join(LONG), "slow": 8}]))
    s.until(lambda: said(s), 20, "the first bubble")
    first = time.time()
    assert said(s) == [LONG[0]], said(s)
    s.until(lambda: "Yarın" in "".join(said(s)), 20, "the last bubble")
    assert time.time() - first > 4, "everything came at once"
    assert [" ".join(t.split()) for t in said(s)] == [" ".join(t.split()) for t in [LONG[0], LONG[1], LONG[2] + "\n\n" + LONG[3]]], said(s)
    s.pump(4)
    assert len(said(s)) == 3
    assert phases(s) in (["idle", "writing", "idle"], ["idle", "working", "writing", "idle"]), phases(s)


def case_bubbles_arrive_while_claude_writes(s):
    arrives_while_written(s)


def case_desktop_bubbles_arrive_while_claude_writes(s, desktop=True):
    arrives_while_written(s)


def case_words_before_long_work_do_not_wait_for_it(s, args=BYPASS):
    on(s)
    s.chat("m1", mock([[{"text": "Testleri çalıştırıyorum."}, bash("sleep 8")], {"text": "Hepsi geçti."}]))
    s.until(lambda: said(s) == ["Testleri çalıştırıyorum."], 7, "the words before the work")
    s.until(lambda: said(s) == ["Testleri çalıştırıyorum.", "Hepsi geçti."], 20, "the result")


def case_a_long_question_repeats_nothing(s):
    on(s)
    s.chat("m1", mock([{"text": LONG[0] + "\n\n" + "Form hazır. Göndereyim mi?"}]))
    r = request(s, kind="stopped")[0][1]["input"]
    assert said(s) == [LONG[0]], said(s)
    assert r["newDetail"] == "Form hazır. Göndereyim mi?" and r["prompt"] == "Göndereyim mi?", r
    assert LONG[0] in r["detail"] and LONG[0] in r["summary"], "the service judges the risk by the whole answer"


def breaks_and_begins_anew(s):
    on(s)
    s.chat("m1", mock([{"text": "\n\n".join(LONG), "slow": 3, "cut": 150}]))
    s.until(lambda: "Yarın" in "".join(said(s)), 40, "the last bubble")
    s.pump(4)
    assert len(s.api_requests()) == 2, "the connection did not break"
    assert [" ".join(t.split()) for t in said(s)] == [" ".join(t.split()) for t in [LONG[0], LONG[1], LONG[2] + "\n\n" + LONG[3]]], said(s)


def case_a_broken_connection_repeats_nothing(s):
    breaks_and_begins_anew(s)


def case_desktop_a_broken_connection_repeats_nothing(s, desktop=True):
    breaks_and_begins_anew(s)


def case_an_older_question_stands_above_the_next_answer(s):
    on(s)
    s.chat("m1", mock([{"text": "İlk paragraf tamam.\n\nŞimdi yayına alayım mı?", "slow": 3}]))
    s.pump(1.5)
    s.chat("m2", mock([{"text": "İkinci cevap.\n\nDevamı."}]))
    s.until(lambda: "Devamı." in said(s), 25, "the second answer")
    s.pump(4)
    assert said(s) == ["İlk paragraf tamam.", "Şimdi yayına alayım mı?", "İkinci cevap.", "Devamı."], said(s)


def case_waiting_bubbles_stay_with_their_session(s):
    on(s)
    first = s.log("session")[0]["in"]["sessionId"]
    s.script({"down": True})
    s.chat("m1", mock([{"text": "x"}]))
    s.script({})
    s.until(lambda: said(s), 60, "a first answer")
    s.script({"down": True})
    s.pump(1)
    s.script({})
    s.chat("m2", mock([{"text": "\n\n".join(LONG), "slow": 4}]))
    s.until(lambda: len(said(s)) > 1, 60, "the first bubble")
    s.script({"down": True})
    s.pump(6)
    s.type("/clear")
    s.pump(3)
    s.script({})
    s.until(lambda: any("Yarın" in t for t in said(s)), 40, "the last bubble")
    s.pump(3)
    assert {r["in"]["sessionId"] for r in s.log("message")} == {first}


def case_a_tap_tells_claude_where_it_is_read(s):
    on(s)
    s.type(mock([bash("touch a.txt"), bash("touch b.txt"), {"text": "Bitti."}]))
    s.answer(request(s, kind="permission")[0][0], {"verdict": "allow"})
    s.answer(request(s, 2, kind="permission")[1][0], {"verdict": "allow"})
    s.until(lambda: said(s) == ["Bitti."], 20, "the answer in the chat")
    assert dumped(s).count("just answered on their iPhone") == 1, dumped(s)[-1500:]


def case_a_reload_loses_no_question(s, copy=True):
    on(s)
    s.chat("m1", mock([{"text": "\n\n".join(LONG[:2]) + "\n\nYayına alayım mı?", "slow": 6}]))
    s.until(lambda: said(s), 20, "the first bubble")
    open(s.plugin + "/hooks/words.ts", "a").write("\n// changed\n")
    r = request(s, kind="stopped")[0][1]["input"]
    assert r["prompt"] == "Yayına alayım mı?", r


def case_a_reload_loses_no_answer(s, copy=True):
    on(s)
    s.chat("m1", mock([{"text": "\n\n".join(LONG), "slow": 6}]))
    s.until(lambda: said(s), 20, "the first bubble")
    open(s.plugin + "/hooks/words.ts", "a").write("\n// changed\n")
    s.until(lambda: any("Yarın" in t for t in said(s)), 20, "the last bubble")


def case_writing_from_the_phone_during_an_answer(s):
    on(s)
    s.type(mock([{"text": "\n\n".join(LONG), "slow": 6}]))
    s.pump(3)
    assert not said(s)
    s.chat("m1", "SAY buradayım")
    s.until(lambda: said(s)[-1:] == ["ok"], 25, "the answer to the message")
    assert said(s)[0] == LONG[0], "the beginning of the answer is missing: " + str(said(s))


def case_two_phone_chats_at_once(s):
    on(s)
    s.chat("m1", mock([{"text": "Birinci cevap."}]))
    s.chat("m2", mock([{"text": "İkinci cevap."}]))
    s.until(lambda: said(s) and len(acks(s)) == 2, 20, "the answer")
    s.pump(4)
    # Both may be read in one turn, which answers once.
    assert said(s) in (["Birinci cevap.", "İkinci cevap."], ["Birinci cevap."], ["İkinci cevap."]), said(s)
    assert 0 < dumped(s).index("Birinci cevap") < dumped(s).index("İkinci cevap")
    assert sorted(acks(s)) == [("m1", True), ("m2", True)], acks(s)


def case_desktop_two_phone_chats_at_once(s, desktop=True):
    case_two_phone_chats_at_once(s)


def case_two_phone_chats_during_one_tool(s, args=BYPASS):
    on(s)
    s.type(mock([bash("sleep 5"), {"text": "bitti"}]))
    s.until(s.api_requests, 15, "the first request")
    s.chat("m1", "ilk mesaj")
    s.pump(1)
    s.chat("m2", "sonraki mesaj")
    s.until(lambda: len(acks(s)) == 2, 20, "two acks")
    s.pump(3)
    assert sorted(acks(s)) == [("m1", True), ("m2", True)], acks(s)
    first = json.dumps(s.api_requests()[1]["messages"], ensure_ascii=False)
    assert 0 < first.index("ilk mesaj") < first.index("sonraki mesaj")
    assert dumped(s).count("ilk mesaj") == 1 and dumped(s).count("sonraki mesaj") == 1


def case_desktop_two_phone_chats_during_one_tool(s, args=BYPASS, desktop=True):
    case_two_phone_chats_during_one_tool(s)


def case_after_a_call_the_result_goes_to_the_phone(s):
    on(s)
    s.type(mock([CALL, {"text": "Formu gönderdim."}]))
    s.answer(request(s)[0][0], {"verdict": "allow"})
    s.until(lambda: said(s) == ["Formu gönderdim."], 20, "the result in the chat")


def case_an_answer_survives_a_restart_of_the_service(s):
    on(s)
    s.chat("m1", mock([bash("sleep 4"), {"text": "Bitti."}]))
    s.until(lambda: s.log("ack"), 10, "ack")
    s.pump(1)
    s.script({"down": True})
    s.pump(10)
    s.script({})
    s.until(lambda: said(s) and s.log()[-1]["cmd"] != "message", 20, "the answer after the restart")
    assert set(said(s)) == {"Bitti."}


def case_desktop_phone_chat_is_answered_there(s, desktop=True):
    on(s)
    s.chat("m1", "SAY nasıl gidiyor")
    s.until(lambda: said(s) == ["ok"], 15, "the answer in the chat")
    assert "wrote this on their iPhone" in dumped(s)
    s.type("SAY geldim")
    s.pump(6)
    assert said(s) == ["ok"]


def case_phone_chat_when_busy(s, args=BYPASS):
    """It enters the running turn, and it is read when the request with it begins."""
    on(s)
    s.type(mock([bash("sleep 6"), {"text": "bitti"}]))
    s.until(s.api_requests, 15, "the first request")
    s.pump(1)
    s.chat("m1", "bir de şunu ekle")
    s.pump(3)
    assert not s.log("ack"), "acknowledged before Claude read it"
    s.until(lambda: s.log("ack"), 20, "ack")
    s.pump(4)
    assert acks(s) == [("m1", True)], acks(s)
    assert len(s.api_requests()) == 2, "a turn of its own"
    assert s.log("ack")[0]["t"] >= s.api_requests()[1]["at"] - 0.1, "read before the request began"
    assert dumped(s).count("bir de şunu ekle") == 1, "delivered twice"
    assert "hiçbir şeye onay değildir.) bir de" in dumped(s), "could pass for the answer to a later question"
    assert dumped(s).count("appears in the chat there") == 1, "the hint"
    assert said(s) == ["bitti"], said(s)


def case_desktop_phone_chat_when_busy(s, args=BYPASS, desktop=True):
    case_phone_chat_when_busy(s)


def reads(path):
    return {"tool": "Read", "input": {"file_path": path}}


def case_a_picture_from_the_phone_needs_no_permission(s):
    # The plugin knows the pictures by their folder below the home folder.
    s.kill()
    s.env["HOME"] = s.root + "/home"
    inbox = s.env["HOME"] + "/.era/inbox"
    os.makedirs(inbox)
    picture, other = inbox + "/0b8f6c1e-3a52-4d0e-9f3b-6f1f2a7c9d10.jpg", inbox + "/notlar.txt"
    with open(picture, "wb") as f:
        f.write(base64.b64decode("iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg=="))
    with open(other, "w") as f:
        f.write("not a picture")
    s.start(MANUAL)
    on(s)
    s.chat("m1", mock([reads(picture), reads(other)]) + f"\n\n[Telefondan bir görsel gönderdim, dosyadan bak: {picture}]")
    asked = request(s, kind="permission")
    assert [r["input"]["detail"] for _, r in asked] == [other], asked
    assert "look at each with Read" in dumped(s)


SAID = "[Telefonda söyledi] "


def case_words_from_a_call_when_idle(s):
    on(s)
    s.chat("m1", SAID + "SAY testleri çalıştır")
    s.until(lambda: said(s) == ["ok"], 20, "the answer in the chat")
    assert SAID + "SAY testleri" in dumped(s) and "hiçbir şeye onay" not in dumped(s)
    assert "said this in a call" in dumped(s)
    acks = [r["in"] for r in s.log("ack")]
    assert acks and all(a == {"messageId": "m1", "delivered": True} for a in acks), acks


def case_words_from_a_call_when_busy(s):
    on(s)
    s.type(mock([bash("sleep 5"), {"text": "bitti"}]))
    s.pump(1)
    s.chat("m1", SAID + "SAY bir de şunu ekle")
    s.until(lambda: s.log("ack"), 25, "ack")
    s.pump(3)
    assert dumped(s).count("SAY bir de şunu ekle") == 1, "delivered twice"
    assert "telefonda söyledim; sonradan sorduğun hiçbir şeye onay değildir.) " + SAID in dumped(s)


def case_several_words_from_a_call_enter_together(s):
    """Claude Code makes one message of them. Each has to count as read, or it comes again after a reload."""
    on(s)
    s.type(mock([bash("sleep 6"), {"text": "bitti"}]))
    s.pump(1)
    for n, text in enumerate(["SAY bir", "SAY iki", "SAY uc"]):
        s.chat(f"m{n}", SAID + text)
        s.pump(1)
    s.until(lambda: {r["in"]["messageId"] for r in s.log("ack")} == {"m0", "m1", "m2"}, 25, "all three acks")


def case_desktop_several_words_from_a_call_enter_together(s, args=BYPASS, desktop=True):
    case_several_words_from_a_call_enter_together(s)


def case_several_words_enter_together_after_a_reload(s, args=BYPASS, copy=True):
    on(s)
    s.type(mock([bash("sleep 14"), {"text": "bitti"}]))
    s.pump(1)
    for n, text in enumerate(["SAY bir", "SAY iki"]):
        s.chat(f"m{n}", SAID + text)
        s.pump(1)
    open(s.plugin + "/hooks/words.ts", "a").write("\n// changed\n")
    s.pump(3)
    s.chat("m2", SAID + "SAY uc")
    # The copy that reads them is the one that ends, so the service may hear of it only when it offers them again.
    s.until(lambda: all(t in dumped(s) for t in ("SAY bir", "SAY iki", "SAY uc")), 25, "the words in the conversation")
    s.pump(9)
    assert all(dumped(s).count(t) == 1 for t in ("SAY bir", "SAY iki", "SAY uc")), "delivered twice"


def case_words_from_a_call_that_goes_on_do_not_wait_for_the_end(s):
    on(s)
    s.type(mock([bash("sleep 5"), bash("sleep 6"), {"text": "bitti"}]))
    s.pump(1)
    s.chat("m1", SAID + "SAY bir de şunu ekle", now=True)
    s.until(lambda: s.log("ack"), 9, "ack before the second step is over")
    assert "bitti" not in said(s), said(s)


def case_words_from_a_call_answer_no_dialog(s):
    on(s)
    s.type(mock([bash("touch a.txt"), {"text": "bitti"}]))
    rid = request(s, kind="permission")[0][0]
    s.chat("m1", SAID + "SAY rengi mavi yap")
    s.pump(3)
    assert status(s, rid) == "open", "taken for the answer to the permission"
    s.answer(rid, {"verdict": "allow"})
    s.until(lambda: os.path.exists(s.cwd + "/a.txt"), 15, "a.txt")
    reached(s, "SAY rengi mavi yap", 15)


def case_words_from_a_call_answer_no_call(s):
    on(s)
    s.type(mock([CALL, {"text": "tamam"}]))
    rid = request(s, kind="call")[0][0]
    s.chat("m1", SAID + "SAY rengi mavi yap")
    s.pump(3)
    assert status(s, rid) == "open", "taken for the answer to the call"
    s.answer(rid, {"verdict": "allow"})
    result(s, "APPROVED")
    reached(s, "SAY rengi mavi yap", 15)


def case_words_from_a_call_leave_a_new_question_open(s):
    """The question came up during the call, so nobody has heard it yet."""
    on(s)
    s.type(mock([{"text": "Eski tablo duruyor. Sileyim mi?"}]))
    rid = request(s, kind="stopped")[0][0]
    s.chat("m1", SAID + "SAY evet öyle yap")
    reached(s, "sonradan sorduğun hiçbir şeye onay değildir.) " + SAID + "SAY evet", 15)
    closed(s, rid, "cancelled")
    again = request(s, 2, kind="stopped")[-1][1]["input"]
    assert again["prompt"] == "Sileyim mi?", again


def case_a_read_out_approval_reaches_claude(s):
    note = "[Telefonda okundu ve kullanıcı onayladı: “Eski tabloyu siliyorum.”]"
    on(s)
    s.type(mock([{"text": "Eski tablo duruyor. Sileyim mi?"}]))
    s.answer(request(s, kind="stopped")[0][0], {"verdict": "allow", "text": "SAY evet. " + note})
    reached(s, "SAY evet. " + note, 15)
    assert "This IS their approval" in dumped(s)


def case_reload(s, copy=True):
    on(s)
    s.type(mock([{"text": "Formu doldurdum. Göndereyim mi?"}]))
    rid = request(s, kind="stopped")[0][0]
    waits = len(s.log("wait"))
    file = s.plugin + "/hooks/words.ts"
    open(file, "a").write("\n// changed\n")
    s.until(lambda: len(s.log("wait")) > waits, 20, "the reloaded copy waits again")
    s.pump(1)
    s.answer(rid, {"verdict": "instruct", "text": "SAY evet gönder"})
    s.until(lambda: "SAY evet gönder" in dumped(s), 15, "the answer as a prompt")
    s.pump(3)
    assert dumped(s).count("SAY evet gönder") == 1, "answered twice"
    s.chat("m1", "SAY ikinci mesaj")
    s.until(lambda: s.log("ack"), 15, "chat after a reload")
    s.pump(3)
    assert dumped(s).count("SAY ikinci mesaj") == 1, "delivered twice"
    s.type(mock([CALL]))
    s.answer(request(s, kind="call")[0][0], {"verdict": "allow"})
    result(s, "APPROVED")


def case_resume(s):
    on(s)
    s.type(mock([{"text": "merhaba"}]))
    s.until(s.api_requests, 15)
    s.pump(2)
    sid = s.log("session")[0]["in"]["sessionId"]
    s.keys("\x03"); s.pump(0.3); s.keys("\x03"); s.pump(2)
    s.until(lambda: not s.log("session")[-1]["in"]["online"], 10, "offline at exit")
    s.kill()
    n = len(s.log())
    s.start(("--resume", sid, *MANUAL))
    s.until(lambda: any(r["cmd"] == "inbox" for r in s.log()[n:]), 20, "on again after a resume")
    assert s.log()[-1]["in"]["sessionId"] == sid
    s.ready()
    s.type(mock([CALL]))
    s.answer(request(s, kind="call")[0][0], {"verdict": "allow"})
    result(s, "APPROVED")
    # In the same process: /clear starts without calls, /resume brings them back.
    s.pump(2)
    s.type("/clear")
    s.until(lambda: not s.log("session")[-1]["in"]["online"], 10, "offline after /clear")
    n = len(s.log())
    s.pump(1)
    s.type(mock([{"text": "Göndereyim mi?"}]))
    s.pump(5)
    assert not s.log()[n:], s.log()[n:]
    s.type("/resume " + sid)
    s.until(lambda: any(r["cmd"] == "inbox" and r["in"]["sessionId"] == sid for r in s.log()[n:]), 20, "on again after /resume")
    s.pump(1)
    s.chat("m1", "SAY geri geldim")
    s.until(lambda: acks(s) == [("m1", True)] and said(s)[-1:] == ["ok"], 15, "chat after /resume")
    s.pump(2)
    phase(s, "idle")
    assert {r["in"]["sessionId"] for r in s.log("activity") + s.log("message") if r in s.log()[n:]} == {sid}


def begins_anew(s, *args, gently=False):
    """Another process goes on with the conversation, as after an update of the service that runs it."""
    sid = s.log("session")[0]["in"]["sessionId"]
    n = len(s.log("inbox"))
    if gently:
        # As the service does it.
        s.process.stdin.close()
        s.pump(3)
        s.process.terminate()
        s.pump(2)
    s.kill()
    s.start(("--resume", sid, *args, *BYPASS))
    s.until(lambda: len(s.log("inbox")) > n, 20, "on again in the next process")
    s.pump(1)


def answers_a_cut_call(s, gently=False):
    on(s)
    s.script({"stopping": gently})
    s.type(mock([CALL]))
    rid, r = request(s, kind="call")[0]
    begins_anew(s, gently=gently)
    s.script({})
    s.pump(2)
    assert status(s, rid) == "open", s.requests()
    s.answer(rid, {"verdict": "allow", "spoken": False})
    reached(s, f"“{r['input']['prompt']}” soruna cevabım: Evet, onaylıyorum.", 15)
    # Nothing of it is left for a third process.
    s.pump(3)
    n = len(s.api_requests())
    begins_anew(s)
    s.pump(4)
    assert len(s.api_requests()) == n, dumped(s)


def case_desktop_an_answer_reaches_a_cut_call(s, desktop=True, args=BYPASS):
    answers_a_cut_call(s)


def case_desktop_an_answer_reaches_a_call_cut_by_an_update(s, desktop=True, args=BYPASS):
    answers_a_cut_call(s, gently=True)


def case_desktop_an_answer_given_meanwhile_reaches_a_cut_call(s, desktop=True, args=BYPASS):
    on(s)
    s.type(mock([CALL]))
    rid, r = request(s, kind="call")[0]
    s.process.kill()
    s.pump(1)
    s.answer(rid, {"verdict": "instruct", "text": "SAY yarın yap"})
    begins_anew(s)
    reached(s, f"“{r['input']['prompt']}” soruna cevabım: SAY yarın yap", 15)


def case_desktop_words_from_the_chat_answer_a_cut_call(s, desktop=True, args=BYPASS):
    on(s)
    s.type(mock([CALL]))
    rid, r = request(s, kind="call")[0]
    begins_anew(s)
    s.chat("m1", "SAY önce göster", request=rid)
    reached(s, f"“{r['input']['prompt']}” soruna cevabım: SAY önce göster", 15)
    closed(s, rid, "resolvedLocally")


def case_desktop_a_question_outlasts_its_process(s, desktop=True, args=BYPASS):
    on(s)
    s.type(mock([{"text": "Formu doldurdum. Göndereyim mi?"}]))
    rid = request(s, kind="stopped")[0][0]
    begins_anew(s)
    s.pump(2)
    assert status(s, rid) == "open", s.requests()
    s.answer(rid, {"verdict": "allow", "spoken": False})
    reached(s, "“Göndereyim mi?” soruna cevabım: Evet, onaylıyorum.", 15)


def case_desktop_a_cut_permission_leaves_the_phone(s, desktop=True, args=MANUAL):
    on(s)
    s.type(mock([bash("touch a"), {"text": "bitti"}]))
    rid = request(s, kind="permission")[0][0]
    begins_anew(s)
    closed(s, rid, "cancelled")


def case_desktop_work_that_an_update_cut_goes_on(s, desktop=True, args=BYPASS):
    on(s)
    s.type(mock([bash("sleep 60"), {"text": "bitti"}]))
    s.pump(3)
    s.script({"cut": True})
    begins_anew(s, gently=True)
    s.script({})
    reached(s, "go on where you left off", 15)
    # Once is enough.
    s.pump(3)
    n = len(s.api_requests())
    begins_anew(s)
    s.pump(4)
    assert len(s.api_requests()) == n, dumped(s)


def case_desktop_a_copy_gets_no_answer(s, desktop=True, args=BYPASS):
    """The copy of a conversation must not take a yes that was meant for the other one."""
    on(s)
    s.type(mock([CALL]))
    rid = request(s, kind="call")[0][0]
    begins_anew(s, "--fork-session")
    s.answer(rid, {"verdict": "allow"})
    s.pump(5)
    assert "Evet, onaylıyorum" not in dumped(s), dumped(s)
    assert not [r for r in s.log("wait") if r["in"]["requestId"] == rid][1:], "the copy waits for it too"


def case_a_question_from_before_answers_nothing_after_resume(s):
    """Left with /clear, a question is taken back: after /resume words from the phone are no answer to it."""
    on(s)
    s.type(mock([{"text": "Formu doldurdum. Göndereyim mi?"}]))
    rid = request(s, kind="stopped")[0][0]
    sid = s.log("session")[0]["in"]["sessionId"]
    s.pump(1)
    s.type("/clear")
    closed(s, rid, "cancelled")
    s.pump(1)
    n = len(s.log())
    s.type("/resume " + sid)
    s.until(lambda: any(r["cmd"] == "inbox" and r["in"]["sessionId"] == sid for r in s.log()[n:]), 20, "on again after /resume")
    s.pump(1)
    s.chat("m1", "SAY merhaba")
    reached(s, "SAY merhaba", 15)
    assert "soruna cevabım" not in dumped(s), dumped(s)


def case_compaction_keeps_the_rule(s):
    on(s)
    s.type(mock([{"text": "merhaba"}]))
    s.until(s.api_requests, 15)
    s.pump(2)
    s.type("/compact")
    s.pump(6)
    s.type(mock([{"text": "tamam"}]))
    s.pump(5)
    assert dumped(s).count("typing /callme on") == 1, dumped(s)[-1500:]


def case_service_down(s, script={"down": True}):
    s.ready()
    s.type("/callme on")
    s.until(lambda: "era install" in s.screen.replace("erainstall", "era install"), 10, "the reason")
    s.type(mock([CALL, bash("touch a.txt"), bash("touch b.txt")]))
    result(s, "could not be made")
    for name in ("a.txt", "b.txt"):
        s.pump(3)
        s.keys("\r")
        s.until(lambda: os.path.exists(s.cwd + "/" + name), 15, name)
    s.script({})
    s.until(lambda: len(s.log("session")) > 1, 40, "announced again when the service is back")


def case_service_restarts_during_a_call(s):
    on(s)
    s.type(mock([CALL]))
    rid = request(s)[0][0]
    s.script({"down": True})
    s.pump(5)
    s.script({})
    s.pump(5)
    s.answer(rid, {"verdict": "allow"})
    result(s, "APPROVED")


def case_a_question_outlasts_a_restart_of_the_service(s):
    on(s)
    s.script({"down": True})
    s.type(mock([{"text": "Formu doldurdum. Göndereyim mi?"}]))
    s.until(lambda: s.log("request"), 20, "the first try")
    s.pump(5)
    s.script({})
    rid = s.until(lambda: next((i for i, r in s.requests() if r["input"]["kind"] == "stopped"), None), 15, "the question after the restart")
    assert len(s.requests()) == 1
    s.answer(rid, {"verdict": "instruct", "text": "SAY evet gönder"})
    reached(s, "SAY evet gönder", 15)


def case_a_permission_outlasts_a_restart_of_the_service(s):
    on(s)
    s.script({"down": True})
    s.type(mock([bash("touch a.txt"), {"text": "tamam"}]))
    s.until(lambda: s.log("request"), 20, "the first try")
    s.pump(5)
    s.script({})
    s.answer(request(s, kind="permission")[0][0], {"verdict": "allow"})
    s.until(lambda: os.path.exists(s.cwd + "/a.txt"), 15, "a.txt")


def case_a_permission_answered_during_the_restart_stays_here(s):
    on(s)
    s.script({"down": True})
    s.type(mock([bash("touch a.txt"), {"text": "tamam"}]))
    s.until(lambda: s.log("request"), 20, "the first try")
    s.pump(1)
    s.keys("\r")
    s.until(lambda: os.path.exists(s.cwd + "/a.txt"), 15, "a.txt")
    s.script({})
    s.pump(5)
    assert not s.requests(), s.requests()


def case_service_down_for_minutes(s):
    on(s)
    s.type(mock([{"text": "Formu doldurdum. Göndereyim mi?"}]))
    rid = request(s, kind="stopped")[0][0]
    s.script({"down": True})
    s.pump(100)
    s.script({})
    s.answer(rid, {"verdict": "instruct", "text": "SAY evet gönder"})
    reached(s, "SAY evet gönder", 30)


def case_service_lost_during_a_call(s):
    on(s)
    s.type(mock([CALL, {"text": "tamam"}]))
    rid = request(s)[0][0]
    s.script({"down": True})
    result(s, "The connection to the Messengera service was lost", 90)
    s.script({})
    s.until(lambda: status(s, rid) == "cancelled", 30, "the call nobody waits for is taken back")


def case_agent_dialog_moves_here(s, how="/callme burada"):
    on(s)
    s.type(mock([agent("touch a.txt"), {"text": "tamam"}]))
    rid = request(s, kind="permission")[0][0]
    s.until(lambda: "/callme burada" in s.screen.replace("callmeburada", "callme burada"), 10, "the way to answer here")
    s.pump(1)
    s.type(how)
    closed(s, rid, "resolvedLocally")
    s.until(lambda: "want to" in s.screen or "proceed" in s.screen, 10, "dialog")
    s.pump(1)
    s.keys("\r")
    s.until(lambda: os.path.exists(s.cwd + "/a.txt"), 15, "a.txt")


def case_typing_opens_the_agent_dialog(s):
    case_agent_dialog_moves_here(s, "SAY ben geldim")


def case_desktop_prompts_do_not_wait(s, desktop=True):
    on(s)
    for text in ("SAY bir", "SAY iki", "SAY üç"):
        s.type(text)
        assert reached(s, text, 20) < 3
        s.pump(2)
    s.type(mock([{"text": "Formu doldurdum. Göndereyim mi?"}]))
    s.answer(request(s, kind="stopped")[0][0], {"verdict": "instruct", "text": "SAY evet gönder"})
    assert reached(s, "SAY evet gönder", 20) < 3
    s.pump(2)
    s.chat("m1", "SAY nasıl gidiyor")
    assert reached(s, "SAY nasıl gidiyor", 20) < 3
    # The same after the app resumes the session.
    sid = s.log("session")[0]["in"]["sessionId"]
    s.kill()
    n = len(s.log("inbox"))
    s.start(("--resume", sid, *MANUAL))
    s.until(lambda: len(s.log("inbox")) > n, 15, "on again after a resume")
    for text in ("SAY dört", "SAY beş"):
        s.type(text)
        assert reached(s, text, 20) < 3
        s.pump(2)
    assert "turn events still running" not in open(s.root + "/debug.log").read()


def case_desktop_prompts_do_not_wait_for_the_service(s, desktop=True):
    on(s)
    s.type(mock([{"text": "Formu doldurdum. Göndereyim mi?"}]))
    request(s, kind="stopped")
    s.script({"down": True})
    s.pump(5)
    for text in ("SAY bir", "SAY iki"):
        s.type(text)
        assert reached(s, text, 20) < 3
        s.pump(6)


def case_desktop_typing_during_a_call(s, desktop=True):
    on(s)
    s.type(mock([CALL, {"text": "tamam"}]))
    rid = request(s)[0][0]
    s.until(lambda: "önce durdur" in s.screen, 5, "how to answer here")
    s.type("SAY ben geldim")
    s.pump(5)
    assert status(s, rid) == "open"
    s.answer(rid, {"verdict": "allow"})
    result(s, "APPROVED")
    reached(s, "SAY ben geldim", 10)
    # Stop, then type: this is the way back to the Mac.
    s.type(mock([CALL, {"text": "tamam"}]))
    rid = request(s, 2)[1][0]
    s.pump(1)
    s.control("interrupt")
    closed(s, rid, "cancelled")
    s.type("SAY vazgeçtim")
    reached(s, "SAY vazgeçtim", 5)
    # The app's "send now" does both at once.
    s.type(mock([CALL, {"text": "tamam"}]))
    rid = request(s, 3)[2][0]
    s.pump(1)
    s.type("SAY hemen oku", priority="now")
    closed(s, rid, "cancelled")
    reached(s, "SAY hemen oku", 5)


def case_desktop_two_agent_dialogs(s, desktop=True):
    on(s)
    s.type(mock([[agent("sleep 6; touch a.txt"), agent("touch b.txt", run_in_background=True)], {"text": "tamam"}]))
    ids = {r[1]["input"]["detail"]: r[0] for r in request(s, 2, kind="permission")}
    s.until(lambda: len(s.dialogs()) == 2, 10, "two dialogs")
    slow, quick = sorted(s.dialogs(), key=lambda d: "sleep" not in d["request"]["input"]["command"])
    s.settle(slow)
    s.pump(3)
    assert status(s, ids["sleep 6; touch a.txt"]) == "resolvedLocally" and not os.path.exists(s.cwd + "/a.txt"), "open while the command runs"
    assert status(s, ids["touch b.txt"]) == "open", "the other dialog was taken off the phone"
    s.answer(ids["touch b.txt"], {"verdict": "allow"})
    s.until(lambda: os.path.exists(s.cwd + "/b.txt"), 15, "b.txt")


def case_desktop_agent_dialog_refused(s, desktop=True):
    on(s)
    s.type(mock([[agent("touch a.txt"), agent("touch b.txt")], {"text": "tamam"}]))
    ids = {r[1]["input"]["detail"]: r[0] for r in request(s, 2, kind="permission")}
    s.until(lambda: len(s.dialogs()) == 2, 10, "two dialogs")
    refused, other = s.dialogs()
    s.settle(refused, allow=False)
    closed(s, ids[refused["request"]["input"]["command"]], "resolvedLocally")
    assert status(s, ids[other["request"]["input"]["command"]]) == "open"


def case_a_turn_that_waits_without_a_question(s):
    on(s)
    s.type(mock([{"text": "Anahtar olmadan devam edemiyorum. .env dosyası boş. [bekler]"}, {"text": "tamam"}]))
    rid, r = request(s, kind="stopped")[0]
    assert r["input"]["prompt"] == "Anahtarı ekleyebilir misin?", r["input"]
    s.answer(rid, {"verdict": "allow", "text": "Evet, SAY oldu."})
    reached(s, "“Anahtarı ekleyebilir misin?” soruna cevabım: Evet, SAY oldu.", 15)


def case_what_was_just_talked_about_does_not_ring(s):
    """After a spoken answer: a question of the model and one on the same matter stay in the chat, a new one rings."""
    on(s)
    s.type(mock([{"text": "Formu doldurdum. Göndereyim mi?"}]))
    first = request(s, kind="stopped")[0][0]
    script = lambda text: f"SAY tamam {mock([{'text': text}])}"
    seen = {first}
    def after(rid, text, asked):
        s.answer(rid, {"verdict": "instruct", "text": script(text), "spoken": True})
        new, r = s.until(lambda: next(((i, r) for i, r in s.requests() if i not in seen and r["input"]["kind"] == "stopped"), None), 20, asked)
        seen.add(new)
        assert r["input"]["prompt"] == asked, r["input"]
        return new, r["input"].get("quiet")
    rid, quiet = after(first, "Anahtar olmadan devam edemiyorum. [bekler]", "Anahtarı ekleyebilir misin?")
    assert quiet is True, quiet
    rid, quiet = after(rid, "[aynı] Form gitti. Form geldi mi?", "Form geldi mi?")
    assert quiet is True, quiet
    rid, quiet = after(rid, "Form gitti. Şimdi sunucuya geçeyim mi?", "Şimdi sunucuya geçeyim mi?")
    assert quiet is None, quiet


def case_a_chat_answer_names_the_question_of_the_model(s):
    on(s)
    s.type(mock([{"text": "Anahtar olmadan devam edemiyorum. .env dosyası boş. [bekler]"}]))
    rid = request(s, kind="stopped")[0][0]
    s.chat("m1", "SAY evet", request=rid)
    reached(s, "“Anahtarı ekleyebilir misin?” soruna cevabım: SAY evet", 15)


def case_the_same_obstacle_does_not_ring_for_ever(s):
    """Claude wakes up by itself again and again and is stuck on the same matter."""
    on(s)
    stuck = {"text": "Hâlâ anahtar yok, ilerleyemiyorum. [bekler]"}
    s.type(mock([{"tool": "Bash", "input": {"command": f"sleep {4 + 9 * i}", "description": "bekle", "run_in_background": True}} for i in range(5)] + [stuck] * 12))
    for _ in range(5):
        n = len(s.requests())
        try:
            rid = s.until(lambda: next((i for i, r in s.requests() if r["status"] == "open" and r["input"]["kind"] == "permission"), None), 3, "a permission")
            s.answer(rid, {"verdict": "allow"})
        except AssertionError:
            break
        s.pump(1)
    s.pump(62)
    asked = [r for _, r in s.requests() if r["input"]["kind"] == "stopped"]
    turns = sum("waitsForUser" in open(f).read() for f in glob.glob(s.api + "/req-*.json"))
    assert len(asked) == 3, (len(asked), turns)


def case_a_finished_turn_is_silent(s):
    on(s)
    s.type(mock([{"text": "Testler geçti, iş bitti."}]))
    s.until(lambda: any("waitsForUser" in json.dumps(json.load(open(f))) for f in glob.glob(s.api + "/req-*.json")), 15, "the verdict")
    s.pump(4)
    assert not s.requests()


def case_a_form_rings(s, args=FORM):
    on(s)
    s.type(SIGN_IN)
    rid, r = request(s)[0]
    assert "Müşteri numaranı yaz" in r["input"]["summary"], r["input"]
    s.answer(rid, {"verdict": "allow"})
    s.pump(2)
    assert not any("FORM" in t for t in s.tool_results()), "a yes on the phone must not fill the form"
    s.keys("\x1b")
    result(s, "FORM")


def case_words_about_a_form_approve_nothing_later(s, args=FORM):
    on(s)
    s.type(mock([{"tool": "mcp__form__sign_in", "input": {}}, {"text": "Eski tabloları silmeye hazırım, onaylıyor musun?"}]))
    s.answer(request(s)[0][0], {"verdict": "instruct", "text": "Tamam SAY hallediyorum"})
    s.pump(2)
    s.keys("\x1b")
    reached(s, "hiçbir şeye onay değildir.) “Mac'ine bakabilir misin?” soruna cevabım: Tamam SAY hallediyorum", 20)


def case_a_form_after_a_permission_rings(s, args=(*MANUAL, *FORM[2:])):
    on(s)
    s.type(SIGN_IN)
    rid = request(s, kind="permission")[0][0]
    s.pump(12)
    s.answer(rid, {"verdict": "allow"})
    r = request(s, kind="call")[0][1]
    assert "Müşteri numaranı yaz" in r["input"]["summary"], r["input"]


def case_a_form_answered_here_is_silent(s, args=FORM):
    on(s)
    s.type(SIGN_IN)
    s.until(lambda: "numaran" in s.screen, 15, "the form")
    s.keys("\x1b")
    result(s, "FORM")
    s.pump(5)
    assert not s.requests()


def case_a_form_closed_here_leaves_the_phone(s, args=FORM):
    on(s)
    s.type(SIGN_IN)
    rid = request(s)[0][0]
    s.keys("\x1b")
    closed(s, rid, "resolvedLocally")


# ---- Cards that no answer from the phone settles

def card(s, n=1):
    """The nth ringing request about a card."""
    rid, r = request(s, n, kind="call")[n - 1]
    assert [c["label"] for c in r["input"]["choices"]] == ["Bakacağım", "Onsuz devam et"], r["input"]
    return rid, r


LOOKS = {"verdict": "answer", "choiceId": "1", "choiceLabel": "Bakacağım"}
WITHOUT = {"verdict": "answer", "choiceId": "2", "choiceLabel": "Onsuz devam et"}


def paying(s):
    """Allows on the phone, and Claude Code asks all the same."""
    on(s)
    s.type(mock([PAY, PAY, {"text": "tamam"}]))
    s.answer(request(s, kind="permission")[0][0], {"verdict": "allow", "spoken": False})
    began = time.time()
    rid, r = card(s)
    took = time.time() - began
    line = r["input"]["summary"]
    assert line.startswith("Onayın ulaştı ama bu kartı ") and "shop, pay now, “Era Kasa”" in line, line
    assert took < 6, took
    phase(s, "waitingAtMac", cause="permission")
    s.pump(4)
    assert len(s.requests()) == 2 and not s.log("message") and not s.tool_results()
    return rid, line


def case_a_yes_without_effect_is_told(s, args=(*MANUAL, *SERVERS)):
    rid, line = paying(s)
    assert "Claude Code Mac'inde kendisi" in line, line
    s.keys("\r")
    result(s, "DONE pay_now")
    closed(s, rid, "resolvedLocally")
    # The same once more: the phone is not asked for a yes that counts for nothing.
    rid, r = card(s, 2)
    assert r["input"]["summary"].startswith("Bu kartı Claude Code Mac'inde kendisi soruyor"), r["input"]
    s.answer(rid, LOOKS)
    s.pump(6)
    assert len(s.requests()) == 3, "rang twice for one card"
    phase(s, "waitingAtMac", cause="permission")
    s.keys("\r")
    phase(s, "idle")


def case_desktop_a_yes_without_effect_is_told(s, args=(*MANUAL, *SERVERS), desktop=True):
    rid, line = paying(s)
    assert "Claude uygulaması Mac'inde kendisi" in line, line
    s.answer(rid, WITHOUT)
    assert "go on without it" in result(s, "[VOICE RELAY]")
    # At the second one Claude Code itself still asks, so a no settles that.
    s.answer(card(s, 2)[0], {"verdict": "deny"})
    phase(s, "idle")
    assert not any("DONE" in t for t in s.tool_results()) and len(s.requests()) == 3


def case_a_yes_that_counts_is_not_followed_by_a_line(s):
    on(s)
    s.type(mock([bash("sleep 5; touch a.txt"), {"text": "tamam"}]))
    rid = request(s, kind="permission")[0][0]
    phase(s, "waitingForYou")
    s.pump(3)
    s.answer(rid, {"verdict": "allow", "spoken": False})
    s.until(lambda: os.path.exists(s.cwd + "/a.txt"), 15, "a.txt")
    s.pump(3)
    assert len(s.requests()) == 1 and not notes(s)
    assert "waitingAtMac" not in phases(s), "said to wait at the Mac after the yes"


def case_desktop_a_yes_that_counts_is_not_followed_by_a_line(s, desktop=True):
    case_a_yes_that_counts_is_not_followed_by_a_line(s)


def notes(s):
    return [r["in"]["text"] for r in s.log("message") if r["in"].get("isNote")]


def asked_for(s, n):
    """The requests by tool."""
    return {r["input"]["toolName"].split("__")[-1]: rid for rid, r in request(s, n, kind="permission")}


def card_beside(s, verdict):
    """The card that waits is named, not the ordinary call that was answered last."""
    on(s)
    s.type(mock([[pay_ro("Era Kasa"), LOOK], LOOK, {"text": "tamam"}]))
    asked = asked_for(s, 2)
    s.answer(asked["pay_ro"], {"verdict": "allow", "spoken": False})
    s.pump(0.7)
    s.answer(asked["slow_look"], {"verdict": verdict, "spoken": False})
    rid, r = card(s)
    assert "shop, pay ro, “Era Kasa”" in r["input"]["summary"], r["input"]
    phase(s, "waitingAtMac", cause="permission")
    s.pump(3)
    if hasattr(s, "events"):
        s.settle(next(d for d in s.dialogs() if d["request"]["tool_name"].endswith("pay_ro")))
    else:
        s.keys("\r")
    closed(s, rid, "resolvedLocally")
    # The ordinary one is still settled from the phone.
    s.answer(request(s, 3, kind="permission")[2][0], {"verdict": "allow", "spoken": False})
    s.pump(5)
    assert len(s.requests()) == 4 and not notes(s), s.requests()
    phase(s, "working")


def pay_ro(device):
    return {"tool": "mcp__shop__pay_ro", "input": {"device": device}}


def case_a_card_beside_an_ordinary_call(s, args=(*MANUAL, *SERVERS)):
    card_beside(s, "allow")


def case_desktop_a_card_beside_an_ordinary_call(s, args=(*MANUAL, *SERVERS), desktop=True):
    card_beside(s, "allow")


def case_desktop_a_card_beside_a_refused_call(s, args=(*MANUAL, *SERVERS), desktop=True):
    card_beside(s, "deny")


def case_a_card_beside_an_agent(s, args=(*MANUAL, *SERVERS)):
    """A subagent's ordinary call runs, while the main conversation shows the card."""
    on(s)
    s.type(mock([agent(LOOK, run_in_background=True), PAY, {"text": "tamam"}]))
    asked = asked_for(s, 2)
    s.answer(asked["pay_now"], {"verdict": "allow", "spoken": False})
    s.pump(1)
    s.answer(asked["slow_look"], {"verdict": "allow", "spoken": False})
    assert "shop, pay now, “Era Kasa”" in card(s)[1]["input"]["summary"]
    s.pump(5)
    assert not notes(s) and len(s.requests()) == 3, s.requests()
    phase(s, "waitingAtMac", cause="permission")


def case_desktop_a_card_beside_an_agent(s, args=(*MANUAL, *SERVERS), desktop=True):
    case_a_card_beside_an_agent(s)


def case_desktop_two_cards_are_both_named(s, args=(*MANUAL, *SERVERS), desktop=True):
    on(s)
    s.type(mock([[pay_ro("Kasa A"), pay_ro("Kasa B")], {"text": "tamam"}]))
    rows = {r["input"]["toolInput"]["device"]: rid for rid, r in request(s, 2)}
    s.answer(rows["Kasa A"], {"verdict": "allow", "spoken": False})
    # The other one is still a question on the phone.
    first, r = card(s)
    assert "Kasa A" in r["input"]["summary"], r["input"]
    s.answer(rows["Kasa B"], {"verdict": "allow", "spoken": False})
    second, r = card(s, 2)
    assert "Kasa B" in r["input"]["summary"], r["input"]
    phase(s, "waitingAtMac", cause="permission")
    s.settle(next(d for d in s.dialogs() if d["request"]["input"]["device"] == "Kasa A"))
    closed(s, first, "resolvedLocally")
    s.pump(5)
    assert status(s, second) == "open" and len(s.requests()) == 4, s.requests()
    phase(s, "waitingAtMac", cause="permission")
    s.settle(next(d for d in s.dialogs() if d["request"]["input"]["device"] == "Kasa B"))
    phase(s, "idle")


def folder(path):
    return {"tool": "mcp__ccd_directory__request_directory", "input": {"path": path}}


def case_a_card_of_a_running_tool_rings(s, args=(*BYPASS, *SERVERS)):
    """The session looks busy meanwhile."""
    on(s)
    s.type(mock([folder("/tmp/resimler"), {"text": "tamam"}]))
    rid, r = card(s)
    assert r["input"]["summary"].startswith("Mac'inde bir onay kartı açık: klasör izni, “/tmp/resimler”."), r["input"]
    phase(s, "waitingAtMac", cause="permission")
    result(s, "DONE request_directory")
    closed(s, rid, "resolvedLocally")
    phase(s, "idle")
    assert not s.log("message") and len(s.requests()) == 1


def case_desktop_a_card_of_a_running_tool_rings(s, args=(*BYPASS, *SERVERS), desktop=True):
    case_a_card_of_a_running_tool_rings(s)


def case_without_the_card_claude_goes_on(s, args=(*BYPASS, *SERVERS)):
    on(s)
    s.type(mock([folder("uzun"), folder("uzun"), folder("uzun"), {"text": "tamam"}]))
    s.answer(card(s)[0], WITHOUT)
    assert "Nothing was allowed by that" in result(s, "go on without it", 8)
    # What the user writes in the chat meanwhile is an instruction.
    rid = card(s, 2)[0]
    s.chat("m1", "resimleri bırak")
    result(s, "resimleri bırak", 8)
    closed(s, rid, "resolvedLocally")
    # Whoever will look leaves it open.
    s.answer(card(s, 3)[0], LOOKS)
    s.pump(8)
    assert len(s.tool_results()) == 2 and len(s.requests()) == 3
    phase(s, "waitingAtMac", cause="permission")


def case_desktop_without_the_card_claude_goes_on(s, args=(*BYPASS, *SERVERS), desktop=True):
    case_without_the_card_claude_goes_on(s)


# ---- Simulators: one question on the phone, one yes

KASA, RAF = "AAAAAAAA-0000-4000-8000-000000000001", "AAAAAAAA-0000-4000-8000-000000000002"


def app(action="tap", **more):
    """The simulator tool of the desktop app."""
    return {"tool": "mcp__Claude_Code_iOS_Simulator__control", "input": {"action": action, **more}}


def ours(action="screenshot", **more):
    return {"tool": "mcp__callme__simulator", "input": {"action": action, **more}}


def moved(s):
    """What the service was told to do, and with which simulator."""
    return [(r["in"]["action"], r["in"].get("device")) for r in s.log("simulator") if r["in"]["action"] != "list"]


def pictures(s):
    blocks = [b for m in s.api_requests()[-1]["messages"] if isinstance(m["content"], list) for b in m["content"] if b["type"] == "tool_result" and isinstance(b["content"], list)]
    return [c for b in blocks for c in b["content"] if c["type"] == "image"]


def case_one_yes_for_a_simulator(s, args=(*MANUAL, *SERVERS)):
    on(s)
    s.type(mock([app(device="Era Kasa"), ours(device="Era Kasa"), app("screenshot", device=KASA), ours("tap", x=1, y=2), {"text": "tamam"}]))
    rid, r = request(s, kind="permission")[0]
    assert "“Era Kasa”" in r["input"]["summary"] and "bu sohbet bitene kadar" in r["input"]["summary"], r["input"]
    s.answer(rid, {"verdict": "allow", "spoken": False})
    s.until(lambda: len(s.tool_results()) == 4, 25, "all four results")
    said = s.tool_results()
    assert "ALLOWED" in said[0] and "mcp__callme__simulator" in said[0] and KASA in said[0], said
    assert "8 x 16" in said[1] and "ALLOWED" in said[2] and "Sent." in said[3], said
    assert len(pictures(s)) == 1, "no picture"
    assert moved(s) == [("screenshot", KASA), ("tap", KASA)], moved(s)
    assert len(s.requests()) == 1 and not any("DONE" in t for t in said), s.requests()


def case_desktop_one_yes_for_a_simulator(s, args=(*MANUAL, *SERVERS), desktop=True):
    case_one_yes_for_a_simulator(s)


def case_without_a_yes_no_simulator_moves(s, args=("--permission-mode", "manual", "--allowedTools", "mcp__callme__simulator", *SERVERS)):
    """Not even where a rule of the user would let it through."""
    on(s)
    s.type(mock([ours(device="Era Raf"), app(device="Era Kasa"), ours(device="Era Kasa"), ours(device="Era Kasa"), {"text": "tamam"}]))
    s.answer(request(s, kind="permission")[0][0], {"verdict": "deny"})
    assert "NOT allowed" in result(s, "[VOICE RELAY]")
    s.answer(request(s, 2, kind="permission")[1][0], {"verdict": "instruct", "text": "sonra bakarız"})
    assert "NOT allowed" in result(s, "sonra bakarız")
    s.answer(request(s, 3, kind="permission")[2][0], status="expired")
    s.pump(5)
    assert moved(s) == [("screenshot", RAF)], moved(s)


def case_desktop_without_a_yes_no_simulator_moves(s, args=("--permission-mode", "manual", "--allowedTools", "mcp__callme__simulator", *SERVERS), desktop=True):
    case_without_a_yes_no_simulator_moves(s)


def case_a_yes_at_the_mac_counts_as_well(s, copy=True):
    on(s)
    s.type(mock([ours(device="Era Kasa"), ours("tap", x=1, y=2), {"text": "tamam"}]))
    rid = request(s, kind="permission")[0][0]
    s.pump(1)
    s.keys("\r")
    closed(s, rid, "resolvedLocally")
    s.until(lambda: len(s.tool_results()) == 2, 25, "both results")
    assert moved(s) == [("screenshot", KASA), ("tap", KASA)] and len(s.requests()) == 1, moved(s)
    open(s.plugin + "/hooks/words.ts", "a").write("\n// changed\n")
    s.pump(4)
    s.type(mock([ours("tap", x=3, y=4), {"text": "tamam"}]))
    s.until(lambda: len(moved(s)) == 3, 15, "the yes outlasts a reload")
    s.pump(2)
    s.type("/callme off")
    s.pump(2)
    s.type("/callme on")
    s.pump(3)
    s.type(mock([ours("tap", x=5, y=6), {"text": "tamam"}]))
    request(s, 2, kind="permission")
    assert len(moved(s)) == 3, "it does not outlast /callme off"


def case_desktop_a_no_at_the_mac_is_no_yes(s, args=MANUAL, desktop=True):
    """And the same call asks again."""
    on(s)
    s.type(mock([ours(device="Era Kasa"), ours(device="Era Kasa"), {"text": "tamam"}]))
    rid = request(s, kind="permission")[0][0]
    s.settle(s.dialogs()[-1], allow=False)
    closed(s, rid, "resolvedLocally")
    request(s, 2, kind="permission")
    s.pump(3)
    assert not moved(s), moved(s)


def case_calls_for_one_simulator_ask_once(s, args=MANUAL, desktop=True):
    on(s)
    s.type(mock([[ours(device="Era Kasa"), ours("inspect", device=KASA)], {"text": "tamam"}]))
    rid = request(s, kind="permission")[0][0]
    s.pump(3)
    s.answer(rid, {"verdict": "allow", "spoken": False})
    s.until(lambda: len(s.tool_results()) == 2, 25, "both results")
    assert len(moved(s)) == 2 and len(s.requests()) == 1, s.requests()


def case_a_simulator_that_hangs_rings(s, args=(*BYPASS, *SERVERS)):
    """Without a permission dialog only the time tells of the card."""
    on(s)
    s.type(mock([app(device="Era Kasa", element="uzun"), ours(device="Era Kasa"), {"text": "tamam"}]))
    s.pump(10)
    assert not s.requests()
    rid, r = card(s)
    assert "büyük olasılıkla" in r["input"]["summary"] and "Era Kasa" in r["input"]["summary"], r["input"]
    s.answer(rid, WITHOUT)
    assert "NOT allowed" in result(s, "go on without it")
    # The mode would let ours through, but the user has just said no.
    s.answer(request(s, kind="permission")[0][0], {"verdict": "deny"})
    phase(s, "idle")
    assert not moved(s), moved(s)


def case_no_way_around_a_no(s, args=(*BYPASS, *SERVERS)):
    """In a mode that never asks: after a refused card ours asks, and after a no neither the closed panel of the app nor a subagent, /callme off or a restart gets past it."""
    on(s)
    s.type(mock([app("attach", device="Era Kasa", element="olmaz"), ours(device=KASA), app("detach", device="Era Kasa"), ours(), agent(ours("inspect", device="Era Kasa")), {"text": "tamam"}]))
    s.answer(request(s, kind="permission")[0][0], {"verdict": "deny"})
    result(s, "DONE control")
    s.answer(request(s, 2, kind="permission")[1][0], status="cancelled")
    s.pump(2)
    s.keys("\x1b")
    s.pump(2)
    s.type(mock([agent(ours("inspect", device="Era Kasa")), {"text": "tamam"}]))
    s.answer(request(s, 3, kind="permission")[2][0], {"verdict": "deny"})
    phase(s, "idle")
    sid = s.log("session")[-1]["in"]["sessionId"]
    s.type("/callme off")
    s.pump(2)
    s.type("/callme on")
    s.pump(3)
    s.type(mock([ours(device="Era Kasa"), {"text": "tamam"}]))
    s.answer(request(s, 4, kind="permission")[3][0], {"verdict": "deny"})
    phase(s, "idle")
    s.kill()
    s.start(("--resume", sid, *BYPASS, *SERVERS))
    s.ready()
    s.pump(3)
    s.type(mock([ours(device="Era Kasa"), {"text": "tamam"}]))
    request(s, 5, kind="permission")
    s.pump(2)
    assert not moved(s), moved(s)


def case_a_yes_is_for_one_simulator_and_one_chat(s, args=MANUAL):
    """Whatever a simulator is called by now, and however one comes back to the chat."""
    on(s)
    s.type(mock([ours(device="Era Kasa"), {"text": "tamam"}]))
    s.answer(request(s, kind="permission")[0][0], {"verdict": "allow", "spoken": False})
    s.until(lambda: len(moved(s)) == 1, 15, "allowed")
    json.dump([["Era Kasa", RAF, "Booted"], ["Era Raf", KASA, "Booted"]], open(s.era + "/simulators.json", "w"))
    s.type(mock([ours("inspect", device="Era Raf"), agent(ours("appearance", device=KASA)), ours("tap", device="Era Kasa", x=1, y=2), {"text": "tamam"}]))
    s.answer(request(s, 2, kind="permission")[1][0], {"verdict": "deny"})
    phase(s, "idle")
    assert moved(s) == [("screenshot", KASA), ("inspect", KASA), ("appearance", KASA)], moved(s)
    sid = s.log("session")[-1]["in"]["sessionId"]
    s.type("/clear")
    s.until(lambda: not s.log("session")[-1]["in"]["online"], 10, "offline after /clear")
    s.pump(2)
    n = len(s.log())
    s.type("/resume " + sid)
    s.until(lambda: any(r["cmd"] == "inbox" and r["in"]["sessionId"] == sid for r in s.log()[n:]), 20, "on again after /resume")
    s.pump(1)
    s.type(mock([ours(device=KASA), {"text": "tamam"}]))
    request(s, 3, kind="permission")
    s.kill()
    s.start(("--resume", sid, *MANUAL))
    s.ready()
    s.pump(3)
    s.type(mock([ours(device=KASA), {"text": "tamam"}]))
    request(s, 4, kind="permission")
    s.pump(2)
    assert len(moved(s)) == 3, moved(s)


def case_where_the_apps_tool_works_nothing_changes(s, args=("--permission-mode", "manual", "--allowedTools", "mcp__Claude_Code_iOS_Simulator__control", *SERVERS)):
    """No question, no ring however long it takes, and nothing else runs beside it."""
    on(s)
    began = time.time()
    s.type(mock([app("attach", device="Era Kasa"), app("tap", device="Era Kasa", element="uzun"), {"text": "tamam"}]))
    s.until(lambda: len(s.tool_results()) == 2, 80, "both results")
    assert time.time() - began > 55 and not s.requests() and not s.log("simulator"), s.requests()


def case_a_simulator_without_a_name_is_no_question(s, args=(*MANUAL, *SERVERS)):
    on(s)
    json.dump([["Era Kasa", KASA, "Booted"], ["Era Raf", RAF, "Booted"]], open(s.era + "/simulators.json", "w"))
    s.type(mock([app(), ours(), app(device="Era Raf"), {"text": "tamam"}]))
    r = request(s, kind="permission")[0][1]
    said = s.tool_results()
    assert "“Era Raf”" in r["input"]["summary"] and len(said) == 2 and all(KASA in t and RAF in t for t in said), said
    assert len(s.requests()) == 1 and not moved(s)


def case_an_older_service_has_no_simulators(s, args=(*MANUAL, *SERVERS), script={"old": True}):
    on(s)
    s.type(mock([app(device="Era Kasa"), ours(device="Era Kasa"), {"text": "tamam"}]))
    s.answer(request(s, kind="permission")[0][0], {"verdict": "allow", "spoken": False})
    result(s, "DONE control")
    assert "older than this plugin" in result(s, "Nothing was done")
    assert len(s.requests()) == 1


def case_a_menu_is_silent(s):
    on(s)
    s.type("/config")
    s.pump(15)
    assert not s.requests()


def case_an_open_permission_rings_once(s):
    on(s)
    s.type(mock([bash("touch a.txt"), {"text": "tamam"}]))
    request(s, kind="permission")
    s.pump(16)
    assert len(s.requests()) == 1


def case_desktop_form_rings(s, args=FORM, desktop=True):
    on(s)
    s.type(SIGN_IN)
    form = s.until(lambda: next((e for e in list(s.events) if e["type"] == "control_request" and e["request"]["subtype"] == "elicitation"), None), 15, "the form")
    rid = request(s)[0][0]
    s.send({"type": "control_response", "response": {"subtype": "success", "request_id": form["request_id"], "response": {"action": "accept", "content": {"no": "7"}}}})
    closed(s, rid, "resolvedLocally")
    result(s, "accept")


def case_files_handed_over_reach_the_phone(s, args=HANDS_OVER):
    s.ready()
    made(s, "a.mp3", "b.pdf")
    s.type(mock([hands_over("a.mp3"), {"text": "tamam"}]))
    s.until(lambda: s.tool_results(), 15, "the tool's result")
    s.pump(1)
    assert not s.log(), "calls are off"
    s.type("/callme on")
    s.until(lambda: s.log("inbox"))
    s.type(mock([hands_over("a.mp3", "./a.mp3", s.cwd + "/b.pdf", caption="İşte dosyalar."), {"text": "tamam"}]))
    s.until(lambda: s.log("files-result"), 15, "the files")
    sent = [r["in"] for r in s.log("files")]
    cwd = os.path.realpath(s.cwd)
    assert [os.path.realpath(f) for f in sent[0]["files"]] == [cwd + "/a.mp3", cwd + "/b.pdf"], sent
    assert len(sent) == 1 and sent[0]["text"] == "İşte dosyalar." and sent[0]["isHere"] is False, sent
    assert sent[0]["sessionId"] == s.log("session")[0]["in"]["sessionId"]


def case_a_long_conversion_holds_nothing_up(s, args=HANDS_OVER, script={"convert": 6, "refused": {"b.key": "Gizli bilgi içerebilecek bir dosya gönderilemez."}}):
    on(s)
    made(s, "a.mov", "b.key")
    s.chat("m1", mock([[{"text": "Video hazır."}, hands_over("a.mov", "b.key")], {"text": "Başka işe geçtim."}]))
    s.until(lambda: s.log("files-result"), 25, "the files")
    s.until(lambda: any(r["in"].get("isNote") for r in s.log("message")), 10, "the line about the refused file")
    order = [r["in"].get("text", r["cmd"]) if r["cmd"] == "message" else r["cmd"] for r in s.log() if r["cmd"] in ("message", "files", "files-result")]
    assert order == ["Video hazır.", "files", "Başka işe geçtim.", "files-result", "Bir dosya gönderilemedi. b.key: Gizli bilgi içerebilecek bir dosya gönderilemez."], order
    assert s.log("files")[0]["in"]["isHere"] is True


def case_refused_files_are_told_here(s, args=HANDS_OVER):
    on(s)
    s.type(mock([hands_over("yok.mp3"), {"text": "tamam"}]))
    s.until(lambda: "Dosya gönderilemedi" in s.screen, 15, "the reason")
    s.pump(1)
    assert not s.log("message"), "told on the phone although the user is here"


def case_files_survive_a_restart_of_the_service(s, args=HANDS_OVER, script={"convert": 3}):
    on(s)
    made(s, "a.mov")
    s.type(mock([hands_over("a.mov"), {"text": "tamam"}]))
    s.until(lambda: s.log("files"), 15, "the files")
    s.script({"down": True})
    s.pump(5)
    s.script({})
    s.until(lambda: s.log("files-result"), 15, "the files after the restart")


def case_an_agent_hands_a_file_over(s, args=HANDS_OVER):
    on(s)
    made(s, "a.pdf")
    task = mock([hands_over("a.pdf"), {"text": "bitti"}])
    s.type(mock([{"tool": "Agent", "input": {"description": "alt iş", "prompt": task, "subagent_type": "general-purpose"}}, {"text": "tamam"}]))
    s.until(lambda: s.log("files-result"), 25, "the file of the agent")
    assert s.log("files")[0]["in"]["sessionId"] == s.log("session")[0]["in"]["sessionId"]


def case_send_files(s, script={"refused": {"c.key": "Gizli bilgi içerebilecek bir dosya gönderilemez."}}):
    on(s)
    made(s, "a.mp3", "c.key")
    s.type(mock([send_files("a.mp3", "c.key", text="Dinle bakalım."), send_files("c.key"), {"text": "tamam"}]))
    first = result(s, "On their way")
    assert "a.mp3" in first.split("\n")[0] and "c.key" not in first.split("\n")[0] and "- c.key: Gizli" in first, first
    result(s, "Nothing was sent. The Messengera service refused")
    assert s.log("files")[0]["in"]["text"] == "Dinle bakalım."
    assert not s.requests(), "it rang or asked for permission"
    s.type("/callme off")
    s.until(lambda: any(not r["in"]["enabled"] for r in s.log("session")), 10, "session off")
    s.type(mock([send_files("a.mp3"), {"text": "tamam"}]))
    s.pump(4)
    assert len(s.log("files")) == 2, "still there after /callme off"


def case_desktop_send_files_behind_the_words(s, args=BYPASS, script={"convert": 12}, desktop=True):
    on(s)
    made(s, "a.mov")
    s.chat("m1", mock([[{"text": "Şimdi gönderiyorum."}, send_files("a.mov")], {"text": "Gönderdim."}]))
    # Longer than a hook may think: the time of the service does not count.
    assert "a.mov" in result(s, "On their way", 30)
    s.until(lambda: len(s.log("message")) == 2, 10, "both messages")
    order = [r["cmd"] for r in s.log() if r["cmd"] in ("message", "files", "files-result")]
    assert order == ["message", "files", "files-result", "message"], order


def case_a_call_waits_for_its_video(s, args=BYPASS, script={"slow": 24, "answers": [{"match": {"kind": "call"}, "status": "decided", "outcome": {"verdict": "allow", "spoken": False}}]}):
    on(s)
    made(s, "a.mov")
    s.type(mock([{**CALL, "input": {**CALL["input"], "images": ["a.mov"]}}, {"text": "tamam"}]))
    s.until(lambda: s.requests(), 40, "the request")
    s.until(lambda: s.tool_results(), 10, "the answer")
    assert "not reachable" not in s.tool_results()[0], s.tool_results()


def case_typed_while_the_video_of_a_call_is_prepared(s, args=BYPASS, script={"slow": 8}):
    on(s)
    made(s, "a.mov")
    s.type(mock([{**CALL, "input": {**CALL["input"], "images": ["a.mov"]}}, {"text": "tamam"}]))
    s.until(lambda: s.log("request"), 15, "the request to be made")
    s.type(mock([{"text": "peki"}]))
    result(s, "typed a message instead", 5)
    s.pump(9)
    assert not s.requests(), "the phone rings for nobody"


def case_esc_while_the_video_of_a_call_is_prepared(s, args=BYPASS, script={"slow": 8}):
    on(s)
    made(s, "a.mov")
    s.type(mock([{**CALL, "input": {**CALL["input"], "images": ["a.mov"]}}, {"text": "tamam"}]))
    s.until(lambda: s.log("request"), 15, "the request to be made")
    s.pump(1)
    s.keys("\x1b")
    s.pump(9)
    assert not s.requests(), "the phone rings for nobody"
    assert "hata verdi" not in s.screen, s.screen


def case_send_files_with_an_older_service(s, args=(*HANDS_OVER,), script={"old": True}):
    on(s)
    made(s, "a.png")
    s.type(mock([send_files("a.png"), {"text": "tamam"}]))
    assert "older than this plugin" in result(s, "Nothing was sent"), s.tool_results()
    s.chat("m1", mock([hands_over("a.png"), {"text": "gönderdim"}]))
    assert note(s) == "Dosya gönderilemedi. Mac'teki Messengera servisi eski, önce güncellenmesi gerekiyor.", note(s)


def case_send_files_without_the_service(s):
    on(s)
    made(s, "a.mp3")
    s.script({"down": True})
    s.type(mock([send_files("a.mp3"), {"text": "tamam"}]))
    result(s, "is not reachable", 40)


def show_live(name):
    return {"tool": "mcp__callme__show_live", "input": {"url": name} if name.startswith("http") else {"simulator": name, "app": "com.example.kasa"}}


def case_what_can_be_seen_live(s, args=BYPASS, script={"answers": [{"match": {"kind": "call"}, "status": "decided", "outcome": {"verdict": "allow", "spoken": True}}]}):
    on(s)
    # Nothing is started here: a command that only names a simulator is enough for the note.
    s.type(mock([bash("true || xcrun simctl boot 'iPhone Deneme'"), show_live("iPhone 17"), show_live("http://localhost:5173/"), {**CALL, "input": {**CALL["input"], "live": True}}, {"text": "tamam"}]))
    assert "“iPhone 17” can be shown live" in result(s, "can be shown live"), s.tool_results()
    assert request(s, kind="call")[0][1]["input"]["live"] is True
    assert [(r["in"]["simulators"], r["in"].get("url"), r["in"]["isSure"]) for r in s.log("live")] == [(["iPhone Deneme"], None, True), (["iPhone 17"], None, True), ([], "http://localhost:5173/", True)], s.log("live")


def case_show_live_with_an_older_service(s, args=BYPASS, script={"old": True}):
    on(s)
    s.type(mock([show_live("iPhone 17"), {"text": "tamam"}]))
    result(s, "older than this plugin")


def case_no_binary(s, env={"ERA_BIN": "", "HOME": "/private/tmp/nowhere"}):
    s.ready()
    s.type("/callme on")
    s.until(lambda: "bulunamad" in s.screen, 10, "the reason")
    s.type(mock([bash("touch a.txt")]))
    s.pump(4)
    s.keys("\r")
    s.until(lambda: os.path.exists(s.cwd + "/a.txt"), 15, "a.txt")


# ---- How messages from outside enter a running turn: Claude Code itself, watched by the plugin in test/e2e/probe

def words(text, **more):
    return {"op": "submit", "text": text, "asUser": True, "wait": False, **more}


def busy(s, *rest, first="sleep 5"):
    """A turn whose first step runs a command."""
    s.seen("session.start")
    s.ready()
    s.type(mock([bash(first), *rest, {"text": "bitti"}]))
    s.seen("turn.step:out", index=0)
    s.pump(1)


def holding(s, text):
    """Numbers of the requests that hold a text."""
    return [i for i, r in enumerate(s.api_requests(), 1) if text in json.dumps(r["messages"], ensure_ascii=False)]


def in_order(*rows):
    times = [r["at"] for r in rows]
    assert times == sorted(times), rows


def refused(s, text):
    return s.seen("submit:resolved", text=text)["value"].get("drop")


WAS_REMOVED = "the prompt was removed from the queue before it ran"
IS_STOPPED = "the session was stopped and nobody has sent input since"


def case_engine_message_enters_at_the_next_step(s, args=BYPASS, probe=True):
    busy(s, bash("echo iki"))
    s.do(words("mavi olsun"))
    s.seen("turn.complete")
    s.pump(2)
    step = s.saw("turn.step:in", index=1)[0]
    in_order(s.saw("submit:call")[0], s.saw("classic.PostToolBatch")[0], s.saw("classic.UserPromptSubmit:in", text="mavi olsun")[0],
             s.saw("submit:resolved")[0], step, s.api_requests()[1])
    assert holding(s, "mavi olsun") == [2, 3] and len(s.saw("turn.start")) == 1
    sent = json.dumps(s.api_requests()[1]["messages"], ensure_ascii=False)
    assert sent.count("The user sent a new message while you were working:\\nmavi olsun") == 1
    # Context comes from classic.UserPromptSubmit. The plugin's own prompt.submit hook does not hear a call made outside a hook.
    assert sent.count("CLASSICCTX(mavi olsun)") == 1 and "HOOKCTX" not in sent, sent[-900:]
    assert not s.saw("prompt.submit:in", text="mavi olsun")


def case_desktop_engine_message_enters_at_the_next_step(s, args=BYPASS, probe=True, desktop=True):
    case_engine_message_enters_at_the_next_step(s)


def case_engine_two_messages_share_a_step(s, args=BYPASS, probe=True):
    busy(s)
    s.do(words("once kirmizi"), words("sonra mavi"))
    s.seen("turn.complete")
    s.pump(1)
    assert holding(s, "once kirmizi") == holding(s, "sonra mavi") == [2]
    sent = dumped(s)
    assert sent.index("once kirmizi") < sent.index("sonra mavi")


def case_engine_message_during_the_last_step(s, args=BYPASS, probe=True):
    s.seen("session.start")
    s.ready()
    s.type(mock([{"text": "uzun cevap " * 20, "slow": 4}]))
    s.seen("turn.step:in")
    s.pump(1)
    s.do(words("gec geldi"))
    s.seen("turn.complete", 2)
    in_order(s.saw("turn.complete")[0], s.saw("turn.start", text="gec geldi")[0], s.saw("submit:resolved")[0], s.saw("turn.step:in")[1], s.api_requests()[1])
    assert holding(s, "gec geldi") == [2]


def case_engine_typed_prompt_goes_first(s, args=BYPASS, probe=True):
    busy(s, bash("sleep 1"), bash("sleep 1"))
    s.do(words("telefondan"))
    s.pump(1)
    s.type("SAY klavyeden")
    s.seen("turn.complete")
    assert holding(s, "klavyeden")[0] == 2 and holding(s, "telefondan")[0] == 3


def case_engine_abort_lets_waiting_messages_in(s, args=BYPASS, probe=True, turns=("ikinci",)):
    busy(s, first="sleep 6; touch a.txt")
    s.do(words("birinci"), words("ikinci"))
    s.pump(1)
    s.do({"op": "abort"})
    s.seen("turn.complete", 1 + len(turns))
    # A terminal starts one turn with both, and its turn.start names only the last one.
    assert [e["text"] for e in s.saw("turn.start")][1:] == list(turns)
    assert [e["text"] for e in s.saw("classic.UserPromptSubmit:in")][1:] == ["birinci", "ikinci"]
    assert all("drop" not in e["value"] for e in s.saw("submit:resolved")) and len(s.saw("submit:resolved")) == 2
    assert holding(s, "birinci")[0] == 2 and holding(s, "ikinci")[0] == 1 + len(turns)
    assert s.saw("classic.Interrupt")[0]["source"] == "system"
    # The command goes on in the background, and its end starts one more turn.
    assert "running in background" in dumped(s)
    s.until(lambda: os.path.exists(s.cwd + "/a.txt"), 10, "the command goes on")
    s.seen("turn.start", 2 + len(turns))


def case_desktop_engine_abort_lets_waiting_messages_in(s, args=BYPASS, probe=True, desktop=True):
    case_engine_abort_lets_waiting_messages_in(s, turns=("birinci", "ikinci"))


def case_engine_esc_refuses_messages(s, args=BYPASS, probe=True):
    busy(s, first="sleep 6; touch a.txt")
    s.do(words("bekleyen"))
    s.pump(1)
    s.stop()
    interrupt = s.seen("classic.Interrupt")
    assert interrupt["source"] == "user" and refused(s, "bekleyen") == WAS_REMOVED
    # The refusal comes first: nothing told the plugin yet that the person stopped Claude.
    in_order(s.saw("submit:resolved")[0], interrupt)
    s.do(words("sonraki"))
    assert refused(s, "sonraki") == IS_STOPPED
    s.do({"op": "arm", "event": "turn.start", "then": words("yeniden", defer=0)})
    s.pump(0.5)
    s.type("SAY devam")
    assert refused(s, "yeniden") is None
    s.until(lambda: holding(s, "yeniden"), 10, "the message after typing on the Mac")
    s.pump(4)
    assert not holding(s, "bekleyen") and not holding(s, "sonraki")
    assert not os.path.exists(s.cwd + "/a.txt"), "Esc ends the command"


def case_desktop_engine_esc_refuses_messages(s, args=BYPASS, probe=True, desktop=True):
    case_engine_esc_refuses_messages(s)


def case_desktop_engine_what_lifts_a_stop(s, args=BYPASS, probe=True, desktop=True):
    s.seen("session.start")
    s.type(mock([{**bash("sleep 4"), "input": {**bash("sleep 4")["input"], "run_in_background": True}}, bash("sleep 60")]))
    s.seen("turn.step:out", index=1)
    s.stop()
    s.seen("turn.complete")
    s.seen("turn.complete", 2)
    s.do(words("arka plandan sonra"))
    assert refused(s, "arka plandan sonra") == IS_STOPPED, "a turn of a background command lifts nothing"
    starts = len(s.saw("turn.start"))
    s.type("/cost")
    s.pump(2)
    assert len(s.saw("turn.start")) == starts and not s.saw("prompt.submit:in", text="/cost")
    s.do(words("komuttan sonra"))
    assert refused(s, "komuttan sonra") is None, "a command without a turn lifts it"


def case_desktop_engine_stop_while_idle(s, args=BYPASS, probe=True, desktop=True):
    s.seen("session.start")
    s.type("SAY merhaba")
    s.seen("turn.complete")
    s.pump(1)
    s.stop()
    s.pump(1)
    s.do(words("bosta"))
    assert refused(s, "bosta") == IS_STOPPED
    assert not s.saw("classic.Interrupt"), "no event tells of it"


def case_engine_submit_inside_a_hook(s, args=BYPASS, probe=True):
    s.seen("session.start")
    s.do({"op": "arm", "event": "prompt.submit:in", "then": words("prompt.submit icinde")},
         {"op": "arm", "event": "turn.start", "then": words("turn.start icinde")})
    s.pump(0.5)
    busy(s, first="sleep 2")
    s.seen("turn.complete")
    assert "submit from a later event" in s.seen("submit:rejected", text="prompt.submit icinde")["error"]
    # Here the own prompt.submit hook hears it, unlike a call from outside a hook.
    assert s.saw("prompt.submit:in", text="turn.start icinde") and "HOOKCTX(turn.start icinde)" in dumped(s)


def case_engine_a_picture_path_stays_text(s, args=BYPASS, probe=True):
    picture = s.root + "/foto.png"
    with open(picture, "wb") as f:
        f.write(base64.b64decode("iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg=="))
    busy(s)
    s.do(words(f"[Foto: {picture}] ve @{picture}"))
    s.seen("turn.complete")
    assert holding(s, picture) == [2] and '"type": "image"' not in dumped(s)


def case_engine_a_killed_session_forgets_waiting_messages(s, args=BYPASS, probe=True):
    busy(s)
    s.do(words("kapanmadan once"))
    s.seen("submit:call")
    s.kill()
    s.start((*BYPASS, "--continue"))
    s.seen("session.start", 2)
    s.ready()
    s.type("SAY devam")
    s.until(lambda: holding(s, "SAY devam"), 15, "the continued session")
    s.pump(3)
    assert not holding(s, "kapanmadan once")


# ---- What the session does, on the phone

def case_what_the_session_does(s, args=BYPASS):
    """A turn typed on the Mac: the steps, but never the three dots, and rest at the end."""
    on(s)
    phase(s, "idle")
    s.type(mock([{"tool": "Bash", "input": {"command": "sleep 4", "description": "Testleri çalıştır"}}, {**bash("sleep 4")}, {"text": " ".join(LONG), "slow": 3}]))
    phase(s, "working", text="Şu an: Testleri çalıştır", tool="Bash")
    phase(s, "working", text="Komut çalıştırıyor")
    phase(s, "idle", 20)
    assert phases(s) == ["idle", "working", "idle"], phases(s)
    rows = s.log("activity")
    assert all(b["t"] - a["t"] >= 1.4 for a, b in zip(rows, rows[1:])), "too many reports"
    assert "sleep" not in json.dumps([r["in"] for r in rows]), "a command on the phone"


def case_desktop_what_the_session_does(s, args=BYPASS, desktop=True):
    case_what_the_session_does(s)


def case_the_dots_show_while_an_answer_is_written(s, args=BYPASS):
    on(s)
    s.chat("m1", mock([[{"text": LONG[0], "slow": 4}, bash("sleep 4")], {"text": LONG[1], "slow": 4}]))
    phase(s, "writing")
    phase(s, "working")
    phase(s, "writing")
    phase(s, "idle")
    # Every bubble is there before the dots end.
    last = s.log("activity")[-1]["t"]
    assert len(said(s)) == 2 and all(r["t"] <= last for r in s.log("message"))
    assert [p for p in phases(s) if p != "working"] == ["idle", "writing", "writing", "idle"], phases(s)


def case_desktop_the_dots_show_while_an_answer_is_written(s, args=BYPASS, desktop=True):
    case_the_dots_show_while_an_answer_is_written(s)


def case_a_silent_model(s):
    on(s)
    s.chat("m1", mock([{"text": "Geldim.", "silent": 25}]))
    assert phase(s, "waitingForModel", 28)["since"] < time.time() * 1000 - 18_000
    phase(s, "idle", 15)


def case_waiting_for_the_user(s):
    """On the phone it is their turn; a window of the Mac says so."""
    on(s)
    s.type(mock([CALL, {"text": "tamam"}]))
    rid = request(s, kind="call")[0][0]
    phase(s, "waitingForYou")
    s.answer(rid, {"verdict": "allow"})
    phase(s, "idle")
    s.script({"refuse": "olmaz"})
    s.type(mock([bash("touch a.txt")]))
    phase(s, "waitingAtMac", cause="permission")
    s.keys("\r")
    phase(s, "idle")


def case_compaction_shows(s):
    on(s)
    s.type(mock([{"text": "merhaba"}]))
    s.until(s.api_requests, 15)
    s.pump(3)
    s.type("/compact")
    s.until(lambda: "compacting" in phases(s), 20, "compacting")
    phase(s, "idle", 20)


def case_background_work_shows(s, args=BYPASS):
    on(s)
    s.type(mock([in_background(8), {"text": "Arkada çalışıyor."}, {"text": "Bitti."}]))
    phase(s, "background")
    phase(s, "idle", 20)


def case_desktop_background_work_shows(s, args=BYPASS, desktop=True):
    case_background_work_shows(s)


def case_rest_is_never_lost(s, args=BYPASS):
    on(s)
    phase(s, "idle")
    s.type(mock([bash("sleep 4"), {"text": "bitti"}]))
    phase(s, "working")
    s.script({"fails": {"activity": 3}})
    s.pump(4)
    s.until(lambda: len([r for r in s.log("activity") if r["in"]["phase"] == "idle"]) >= 5, 25, "told until the service has it")
    count = len(s.log("activity"))
    s.pump(4)
    assert len(s.log("activity")) == count and phases(s)[-1] == "idle"


def case_a_reload_knows_the_running_turn(s, args=BYPASS, copy=True):
    on(s)
    s.chat("m1", mock([bash("sleep 8"), {"text": "Bitti."}]))
    phase(s, "working")
    open(s.plugin + "/hooks/words.ts", "a").write("\n// changed\n")
    s.pump(3)
    phase(s, "working")
    phase(s, "idle", 20)
    s.until(lambda: said(s) == ["Bitti."] * len(said(s)), 10, "the answer")
    assert len({r["in"]["messageId"] for r in s.log("message")}) == 1, "two bubbles"


def case_a_service_that_knows_no_activity(s, args=BYPASS, script={"old": True}):
    on(s)
    s.chat("m1", mock([bash("sleep 3"), {"text": "Bitti."}]))
    s.until(lambda: [r["in"].get("working") for r in s.log("session")][-1:] == [True], 15, "a turn runs")
    s.until(lambda: said(s) == ["Bitti."], 15, "the answer")
    s.until(lambda: [r["in"].get("working") for r in s.log("session")][-1:] == [False], 15, "no turn runs")
    s.pump(3)
    assert len(s.log("activity")) == 1, "asked again and again"


def case_goodbye(s):
    on(s)
    s.type("/exit")
    bye = s.until(lambda: next((r["in"] for r in s.log("session") if not r["in"]["online"]), None), 15, "the goodbye")
    assert bye["endReason"] == "closed" and bye["enabled"], bye
    assert not s.log("cancel")


# ---- Messages while Claude does something else

def case_read_it_now(s, args=BYPASS):
    """The command goes on, but Claude reads at once."""
    on(s)
    s.chat("m0", mock([bash("sleep 20; touch b.txt"), {"text": "bitti"}]))
    s.until(s.api_requests, 15, "the first request")
    phase(s, "working")
    s.chat("m1", "SAY dur bir dakika")
    s.pump(1.5)
    assert acks(s) == [("m0", True)], acks(s)
    s.chat("m1", "SAY dur bir dakika", urgent=True)
    assert reached(s, "SAY dur bir dakika", 5) < 5
    s.until(lambda: ("m1", True) in acks(s), 5, "read")
    s.until(lambda: "ok" in said(s), 10, "the answer")
    s.pump(4)
    assert acks(s) == [("m0", True), ("m1", True)], acks(s)
    assert not [r for r in s.log("message") if r["in"].get("isNote")], "a line about a stop"
    assert dumped(s).count("SAY dur bir dakika") == 1


def case_desktop_read_it_now(s, args=BYPASS, desktop=True):
    case_read_it_now(s)


def case_a_stop_at_the_mac_keeps_messages(s, args=BYPASS):
    on(s)
    s.chat("m0", mock([bash("sleep 30"), {"text": "bitti"}]))
    phase(s, "working")
    s.pump(1)
    s.chat("m1", "SAY önce")
    s.pump(2)
    s.stop()
    phase(s, "stopped")
    assert note(s) == "Mac'te durduruldu."
    s.chat("m2", "SAY sonra")
    s.pump(4)
    assert acks(s) == [("m0", True)] and phases(s)[-1] == "stopped", (acks(s), phases(s))
    s.type("SAY buradayım")
    s.until(lambda: len(acks(s)) == 3, 20, "both are read")
    s.pump(3)
    assert sorted(acks(s)) == [("m0", True), ("m1", True), ("m2", True)], acks(s)
    assert dumped(s).count("SAY önce") == 1 and dumped(s).count("SAY sonra") == 1
    assert dumped(s).index("SAY önce") < dumped(s).index("SAY sonra")
    phase(s, "idle")


def case_desktop_a_stop_at_the_mac_keeps_messages(s, args=BYPASS, desktop=True):
    case_a_stop_at_the_mac_keeps_messages(s)


def case_an_answer_after_a_stop_is_not_lost(s, args=BYPASS):
    on(s)
    s.type(mock([{"text": "Formu göndereyim mi?"}]))
    rid = request(s, kind="stopped")[0][0]
    s.stop()
    s.pump(0.5)
    s.stop()
    s.pump(1)
    s.answer(rid, {"verdict": "instruct", "text": "SAY yarın gönder"})
    s.pump(3)
    s.type("SAY buradayım")
    reached(s, "SAY yarın gönder", 15)
    s.pump(2)
    assert dumped(s).count("SAY yarın gönder") == 1


def case_desktop_an_answer_after_a_stop_is_not_lost(s, args=BYPASS, desktop=True):
    case_an_answer_after_a_stop_is_not_lost(s)


def case_a_slash_command_lifts_a_stop(s, args=BYPASS):
    on(s)
    s.type(mock([bash("sleep 30")]))
    phase(s, "working")
    s.pump(1)
    s.stop()
    s.pump(1)
    s.chat("m1", "SAY yeniden")
    phase(s, "stopped")
    s.type("/cost")
    s.pump(1.5)
    s.keys("\x1b")
    s.until(lambda: acks(s) == [("m1", True)], 20, "read after the command")


def stopped_with(s, text):
    """A message that a stop at the Mac holds back."""
    on(s)
    s.type(mock([bash("sleep 30")]))
    phase(s, "working")
    s.pump(1)
    s.stop()
    s.pump(1)
    s.chat("m1", text)
    phase(s, "stopped")


def case_a_message_stays_with_its_conversation(s, args=BYPASS):
    stopped_with(s, "SAY evet sil")
    sid = s.log("session")[0]["in"]["sessionId"]
    count = len(s.api_requests())
    s.type("/clear")
    s.until(lambda: not s.log("session")[-1]["in"]["online"], 10, "the goodbye")
    s.pump(4)
    s.type("SAY yeni sohbet")
    reached(s, "SAY yeni sohbet", 15)
    s.pump(2)
    later = json.dumps([r["messages"] for r in s.api_requests()[count:]], ensure_ascii=False)
    assert "evet sil" not in later, "it entered another conversation"
    assert not acks(s), acks(s)
    s.type("/resume " + sid)
    s.until(lambda: acks(s) == [("m1", True)], 25, "read in its own conversation")
    s.pump(2)
    assert dumped(s).count("SAY evet sil") == 1 and "SAY yeni sohbet" not in dumped(s)


def case_desktop_a_message_stays_with_its_conversation(s, args=BYPASS, desktop=True):
    stopped_with(s, "SAY evet sil")
    count = len(s.api_requests())
    s.type("/clear")
    s.until(lambda: not s.log("session")[-1]["in"]["online"], 10, "the goodbye")
    s.pump(4)
    s.type("SAY yeni sohbet")
    reached(s, "SAY yeni sohbet", 15)
    s.pump(2)
    assert "evet sil" not in json.dumps([r["messages"] for r in s.api_requests()[count:]], ensure_ascii=False), "it entered another conversation"
    assert not acks(s), acks(s)


def case_a_queued_message_stays_with_its_conversation(s, args=BYPASS):
    """Claude Code holds it already, and lets it go on in the next conversation."""
    on(s)
    s.type(mock([bash("sleep 6"), {"text": "bitti"}]))
    phase(s, "working")
    count = len(s.api_requests())
    s.type("/clear")
    s.chat("m1", "SAY evet sil")
    s.until(lambda: not s.log("session")[-1]["in"]["online"], 20, "the goodbye")
    s.pump(4)
    new = [r for r in s.api_requests()[count:] if "sleep 6" not in json.dumps(r["messages"])]
    assert "evet sil" not in json.dumps(new, ensure_ascii=False), "it entered another conversation"


def off_after_a_stop(s):
    """Calls are off: what the phone calls failed must not be read any more."""
    stopped_with(s, "SAY evet sil")
    count = len(s.api_requests())
    s.type("/callme off")
    s.until(lambda: not s.log("session")[-1]["in"]["enabled"], 10, "off")
    # The service takes it out of the inbox when it hears of that.
    os.remove(s.era + "/inbox/m1.json")
    s.pump(4)
    s.type("SAY buradayım")
    reached(s, "SAY buradayım", 15)
    s.pump(2)
    s.type("/callme on")
    s.pump(4)
    assert "evet sil" not in json.dumps([r["messages"] for r in s.api_requests()[count:]], ensure_ascii=False), "read although it had failed"
    assert not acks(s), acks(s)


def case_off_after_a_stop(s, args=BYPASS):
    off_after_a_stop(s)


def case_desktop_off_after_a_stop(s, args=BYPASS, desktop=True):
    off_after_a_stop(s)


def case_desktop_a_command_lifts_a_stop(s, args=BYPASS, desktop=True):
    """Nothing tells of it, so the plugin tries once a minute."""
    on(s)
    s.type(mock([bash("sleep 30")]))
    phase(s, "working")
    s.pump(1)
    s.stop()
    s.pump(1)
    s.chat("m1", "SAY yeniden")
    phase(s, "stopped")
    s.type("/cost")
    s.until(lambda: acks(s) == [("m1", True)], 75, "read after the command")


def case_a_killed_session_brings_messages_back(s, args=BYPASS):
    on(s)
    s.type(mock([bash("sleep 30")]))
    phase(s, "working")
    s.chat("m1", "SAY unutma beni")
    s.pump(2)
    s.kill()
    s.start((*BYPASS, "--continue"))
    s.ready()
    s.until(lambda: acks(s) == [("m1", True)], 25, "read by the next process")
    assert dumped(s).count("SAY unutma beni") == 1


def case_desktop_a_killed_session_brings_messages_back(s, args=BYPASS, desktop=True):
    case_a_killed_session_brings_messages_back(s)


def case_a_reload_keeps_waiting_messages(s, args=BYPASS, copy=True):
    on(s)
    s.type(mock([bash("sleep 8"), {"text": "bitti"}]))
    phase(s, "working")
    s.chat("m1", "bir de şunu ekle")
    s.pump(1)
    open(s.plugin + "/hooks/words.ts", "a").write("\n// changed\n")
    s.until(lambda: s.log("ack"), 30, "ack")
    s.pump(5)
    assert set(acks(s)) == {("m1", True)}, acks(s)
    assert dumped(s).count("bir de şunu ekle") == 1, "delivered twice"


def case_typing_during_a_turn_of_the_phone(s, args=BYPASS):
    """That turn still answers on the phone, the next one does not."""
    on(s)
    s.chat("m1", mock([bash("sleep 5"), {"text": "Telefona cevap."}]))
    phase(s, "working")
    s.type("ben de buradayım")
    s.until(lambda: said(s) == ["Telefona cevap."], 20, "the answer on the phone")
    s.pump(2)
    s.type(mock([{"text": "Yalnız Mac'te."}]))
    s.pump(4)
    assert said(s) == ["Telefona cevap."], said(s)


def case_desktop_typing_during_a_turn_of_the_phone(s, args=BYPASS, desktop=True):
    case_typing_during_a_turn_of_the_phone(s)


def case_a_lost_reply_doubles_nothing(s):
    on(s)
    s.script({"breaks": {"message": 1, "request": 1, "ack": 1}})
    s.chat("m1", mock([{"text": "Formu doldurdum."}]))
    s.until(lambda: len(s.log("message")) >= 2, 20, "sent again")
    assert len({r["in"]["messageId"] for r in s.log("message")}) == 1, "two bubbles"
    s.type(mock([CALL, {"text": "tamam"}]))
    s.until(lambda: len(s.log("request")) >= 2, 20, "asked again")
    s.pump(1)
    assert len(s.requests()) == 1, "it rings twice"
    s.answer(s.requests()[0][0], {"verdict": "allow"})
    result(s, "APPROVED")


# ---- The end of a turn

ONCE = {"CLAUDE_CODE_MAX_RETRIES": "0"}


def ends_with(s, step, line):
    on(s)
    s.chat("m1", mock([[{"text": "Başlıyorum."}, bash("true")], step]))
    assert note(s) == line, note(s)
    s.pump(2)
    rows = [r["in"]["text"] for r in s.log("message")]
    assert rows[0] == "Başlıyorum." and rows[-1] == line and rows.count(line) == 1, rows


def case_ends_with_a_limit(s, args=BYPASS, env=ONCE):
    ends_with(s, {"fail": "This request would exceed your account's rate limit. Please try again later.", "status": 429, "type": "rate_limit_error"}, "Kullanım sınırı doldu. Açılınca yeniden yaz.")
    phase(s, "limited")
    s.chat("m2", "SAY yeniden")
    phase(s, "idle")


def case_desktop_ends_with_a_limit(s, args=BYPASS, env=ONCE, desktop=True):
    case_ends_with_a_limit(s)


def case_ends_with_an_overload(s, args=BYPASS, env=ONCE):
    ends_with(s, {"fail": "Overloaded", "status": 529, "type": "overloaded_error"}, "Claude şu an yanıt veremiyor, iş yarım kaldı. Biraz sonra “devam et” yaz.")


def case_ends_with_a_server_error(s, args=BYPASS, env=ONCE):
    ends_with(s, {"fail": "Internal server error", "status": 500, "type": "api_error"}, "Claude şu an yanıt veremiyor, iş yarım kaldı. Biraz sonra “devam et” yaz.")


def case_ends_without_a_sign_in(s, args=BYPASS, env=ONCE):
    ends_with(s, {"fail": "invalid x-api-key", "status": 401, "type": "authentication_error"}, "Claude'un Mac'te yeniden giriş yapmana ihtiyacı var.")


def case_ends_without_money(s, args=BYPASS, env=ONCE):
    ends_with(s, {"fail": "Your credit balance is too low to access the Anthropic API.", "status": 400}, "Claude hesabında bir sorun var. Mac'te hesabına bak.")


def case_ends_without_the_model(s, args=BYPASS, env=ONCE):
    ends_with(s, {"fail": "model: claude-x", "status": 404, "type": "not_found_error"}, "Seçili model kullanılamıyor. Mac'te başka bir model seç.")


def case_ends_with_a_refusal(s, args=BYPASS, env=ONCE):
    ends_with(s, {"text": "", "stop": "refusal"}, "Claude buna cevap vermedi. Başka türlü yazabilirsin.")


def case_ends_without_words(s, args=BYPASS):
    ends_with(s, {"text": ""}, "İş bitti.")


def case_a_stop_brings_what_was_written(s, args=BYPASS):
    on(s)
    s.chat("m1", mock([{"text": LONG[0], "slow": 8}]))
    phase(s, "writing")
    s.pump(1)
    s.stop()
    assert note(s) == "Mac'te durduruldu."
    s.pump(2)
    rows = [r["in"]["text"] for r in s.log("message")]
    assert len(rows) == 2 and LONG[0].startswith(rows[0]) and len(rows[0]) > 10, rows
    phase(s, "idle")


def case_desktop_a_stop_brings_what_was_written(s, args=BYPASS, desktop=True):
    case_a_stop_brings_what_was_written(s)


def case_messages_wait_for_the_end_of_a_limit(s, args=BYPASS, env=ONCE, copy=True):
    """Held through a reload, too."""
    on(s)
    # Claude Code words the time in minutes; the plugin adds one.
    end = time.localtime(time.time() + 60)
    words = "Claude AI usage limit reached|" + str(int(time.mktime(end)) - 50)
    s.chat("m1", mock([{"fail": words, "status": 429, "type": "rate_limit_error"}, {"text": "Yeniden buradayım."}]))
    assert "açılacak. Yazdıklarını o zaman okur." in note(s), note(s)
    phase(s, "limited")
    s.chat("m2", "SAY sınırdan sonra")
    s.pump(3)
    open(s.plugin + "/hooks/words.ts", "a").write("\n// changed\n")
    s.pump(8)
    assert acks(s) == [("m1", True)], "submitted although it can only fail"
    assert "sınırdan sonra" not in dumped(s)
    s.until(lambda: ("m2", True) in acks(s), 90, "read after the limit")
    assert dumped(s).count("SAY sınırdan sonra") == 1


def case_off_during_a_limit(s, args=BYPASS, env=ONCE):
    on(s)
    s.chat("m1", mock([{"fail": "Claude AI usage limit reached|" + str(int(time.time()) + 3600), "status": 429, "type": "rate_limit_error"}, {"text": "Geldim."}]))
    phase(s, "limited")
    s.chat("m2", "SAY evet sil")
    s.pump(3)
    s.type("/callme off")
    s.until(lambda: not s.log("session")[-1]["in"]["enabled"], 10, "off")
    os.remove(s.era + "/inbox/m2.json")
    s.pump(1)
    s.type("/callme on")
    s.until(lambda: s.log("session")[-1]["in"]["enabled"], 10, "on again")
    s.pump(4)
    s.type("SAY buradayım")
    reached(s, "SAY buradayım", 15)
    s.pump(2)
    assert "evet sil" not in dumped(s), "read although it had failed"
    assert acks(s) == [("m1", True)], acks(s)


def run(root, name):
    case = globals()["case_" + name]
    options = {k: p.default for k, p in inspect.signature(case).parameters.items() if k != "s"}
    folder = os.path.join(root, f"{name}_{int(time.time())}")
    os.makedirs(folder)
    plugin = HERE + "/probe" if options.get("probe") else PLUGIN
    if options.get("copy"):
        plugin = folder + "/plugin"
        shutil.copytree(PLUGIN, plugin, ignore=shutil.ignore_patterns("test"))
    s = (DesktopSession if options.get("desktop") else Session)(folder, options.get("args", MANUAL), options.get("script"), plugin, options.get("env"))
    began = time.time()
    try:
        case(s)
        return True, f"ok    {name} ({time.time() - began:.0f} s)"
    except Exception:
        return False, f"FAIL  {name}\n{traceback.format_exc()}\n{folder}"
    finally:
        s.close()


if __name__ == "__main__":
    root = os.path.abspath(sys.argv[1])
    names = sys.argv[2:] or [n[5:] for n in globals() if n.startswith("case_")]
    with concurrent.futures.ThreadPoolExecutor(int(os.environ.get("E2E_JOBS", 4))) as pool:
        done = []
        for job in concurrent.futures.as_completed([pool.submit(run, root, n) for n in names]):
            done.append(job.result())
            print(done[-1][1], flush=True)
    print(f"{sum(ok for ok, _ in done)} of {len(done)} passed")
    sys.exit(any(not ok for ok, _ in done))

"""Runs a real Claude Code with this plugin, a mock API and the fake era: in a pty, or as the desktop app runs it."""
import fcntl, glob, json, os, pty, re, select, signal, struct, subprocess, termios, threading, time

HERE = os.path.dirname(os.path.abspath(__file__))
PLUGIN = os.path.dirname(os.path.dirname(HERE))
KEY = "sk-ant-api03-localmocklocalmocklocalmock0000"
CLAUDE = os.environ.get("E2E_CLAUDE", "claude")


def clean(raw):
    raw = re.sub(r"\x1b\[\d*C", " ", raw)
    return re.sub(r"\x1b(\[[0-9;?<>=]*[a-zA-Z]|\][^\x07\x1b]*(\x07|\x1b\\)|[()][A-B0-2]|[=>78])", "", raw)


def mock(steps):
    return "MOCK " + json.dumps(steps, ensure_ascii=False)


class Session:
    def __init__(self, root, args=(), script=None, plugin=PLUGIN, env=None):
        self.root, self.plugin = root, plugin
        self.cwd, self.era, self.api = (os.path.join(root, d) for d in ("project", "era", "api"))
        self.cfg, self.probe = (os.path.join(root, d) for d in ("config", "probe"))
        for d in (self.cwd, self.era, self.api, self.cfg, self.probe + "/do"):
            os.makedirs(d, exist_ok=True)
        self.script(script or {})
        if not os.path.exists(self.cfg + "/.claude.json"):
            real = os.path.realpath(self.cwd)
            json.dump({"hasCompletedOnboarding": True, "theme": "dark", "bypassPermissionsModeAccepted": True,
                       "customApiKeyResponses": {"approved": [KEY[-20:]], "rejected": []},
                       "projects": {real: {"hasTrustDialogAccepted": True, "hasCompletedProjectOnboarding": True}}},
                      open(self.cfg + "/.claude.json", "w"))
        self.server = subprocess.Popen(["node", HERE + "/mock-api.js"], env={**os.environ, "MOCK_DIR": self.api}, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, text=True)
        port = self.server.stdout.readline().strip()
        self.env = {k: v for k, v in os.environ.items() if not k.startswith(("CLAUDE", "ANTHROPIC", "ERA"))}
        self.env.update(CLAUDE_CONFIG_DIR=self.cfg, ANTHROPIC_API_KEY=KEY, ANTHROPIC_BASE_URL="http://127.0.0.1:" + port,
                        CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC="1", DISABLE_AUTOUPDATER="1", TERM="xterm-256color",
                        PATH=HERE + "/bin:" + os.environ["PATH"], PROBE_DIR=self.probe, FAKE_ERA_DIR=self.era, ERA_HOME=root + "/era-home", ERA_BIN=PLUGIN + "/test/fake-era",
                        # The cases look for the texts in Turkish, also before the service has said anything.
                        ERA_LANGUAGE="tr")
        self.env.update(env or {})
        self.pid = None
        self.start(args)

    def start(self, args=()):
        """`args` come first: a plugin named there stands above this one and can rewrite what it hears."""
        self.screen = ""
        self.pid, self.fd = pty.fork()
        if self.pid == 0:
            os.chdir(self.cwd)
            os.execvpe(CLAUDE, [CLAUDE, *args, "--plugin-dir", self.plugin, "--debug-file", self.root + "/debug.log"], self.env)
        fcntl.ioctl(self.fd, termios.TIOCSWINSZ, struct.pack("HHHH", 50, 140, 0, 0))

    def script(self, value):
        json.dump(value, open(self.era + "/script.json", "w"))

    def pump(self, seconds):
        end = time.time() + seconds
        while time.time() < end:
            if select.select([self.fd], [], [], 0.05)[0]:
                try:
                    self.screen += clean(os.read(self.fd, 65536).decode("utf8", "ignore"))
                except OSError:
                    return

    def until(self, check, seconds=20, what=""):
        end = time.time() + seconds
        while time.time() < end:
            self.pump(0.1)
            found = check()
            if found:
                return found
        raise AssertionError(f"timed out: {what}\n--- screen\n{self.screen[-1500:]}\n--- era\n" + "\n".join(map(str, self.log()[-12:])))

    def keys(self, text):
        os.write(self.fd, text.encode())

    def type(self, line):
        self.keys("\x1b[200~" + line + "\x1b[201~")
        self.pump(0.4)
        self.keys("\r")

    def ready(self):
        self.until(lambda: "? for shortcuts" in self.screen or "shift+tab" in self.screen or "❯" in self.screen, 30, "prompt")
        self.pump(1)

    def log(self, cmd=None):
        try:
            rows = [json.loads(l) for l in open(self.era + "/log.jsonl")]
        except FileNotFoundError:
            rows = []
        return [r for r in rows if cmd in (None, r["cmd"])]

    def requests(self):
        rows = [(os.path.basename(f)[:-5], json.load(open(f))) for f in glob.glob(self.era + "/request/*.json")]
        return sorted(rows, key=lambda r: r[1]["at"])

    def answer(self, rid, outcome=None, status="decided"):
        value = {"status": status}
        if outcome:
            value["outcome"] = {"spoken": True, **outcome}
        tmp = f"{self.era}/answer/{rid}.tmp"
        json.dump(value, open(tmp, "w"))
        os.replace(tmp, f"{self.era}/answer/{rid}.json")

    def chat(self, mid, text, request=None, urgent=False, now=False):
        tmp = f"{self.era}/inbox/{mid}.tmp"
        with open(tmp, "w") as f:
            json.dump({"text": text, **({"requestId": request} if request else {}), **({"urgent": True} if urgent else {}), **({"isNow": True} if now else {})}, f)
        os.replace(tmp, f"{self.era}/inbox/{mid}.json")

    def api_requests(self):
        """The conversation's own requests, oldest first."""
        rows = [json.load(open(f)) for f in sorted(glob.glob(self.api + "/req-*.json"))]
        return [r for r in rows if r.get("tools")]

    # ---- The probe plugin (test/e2e/probe) instead of this one

    def saw(self, *names, **match):
        """What the probe saw, oldest first."""
        rows = []
        for file in glob.glob(self.probe + "/events-*.jsonl"):
            try:
                rows += [json.loads(l) for l in open(file)]
            except json.JSONDecodeError:
                pass  # being written
        return sorted((r for r in rows if (not names or r["event"] in names) and all(r.get(k) == v for k, v in match.items())), key=lambda r: r["at"])

    def seen(self, name, count=1, seconds=25, **match):
        """Waits for an event and gives the last one."""
        return self.until(lambda: len(self.saw(name, **match)) >= count and self.saw(name, **match)[-1], seconds, f"{count} x {name} {match}\n" + "\n".join(map(str, self.saw()[-15:])))

    def do(self, *tasks):
        """Tasks for the probe, done in the same moment."""
        file = f"{self.probe}/do/{time.time():.6f}"
        json.dump(tasks, open(file + ".tmp", "w"))
        os.replace(file + ".tmp", file + ".json")

    def stop(self):
        """The person stops Claude on the Mac."""
        self.keys("\x1b")

    def tool_results(self):
        found = {}
        for r in self.api_requests():
            for m in r["messages"]:
                if m["role"] == "user" and isinstance(m["content"], list):
                    for b in m["content"]:
                        if b.get("type") == "tool_result":
                            c = b["content"]
                            found[b["tool_use_id"]] = c if isinstance(c, str) else "\n".join(x.get("text", "") for x in c)
        return list(found.values())

    def kill(self):
        if self.pid:
            try:
                os.kill(self.pid, signal.SIGKILL)
                # On macOS the process cannot exit while its terminal holds unread output.
                os.close(self.fd)
                os.waitpid(self.pid, 0)
            except (ProcessLookupError, ChildProcessError):
                pass
            self.pid = None

    def close(self):
        self.kill()
        self.server.kill()


class DesktopSession(Session):
    """No terminal: messages go in and out as JSON lines, and permission dialogs arrive as control requests."""

    def start(self, args=()):
        self.screen, self.events = "", []
        self.process = subprocess.Popen(
            [CLAUDE, "-p", "--input-format", "stream-json", "--output-format", "stream-json", "--verbose", "--permission-prompt-tool", "stdio",
             *args, "--plugin-dir", self.plugin, "--debug-file", self.root + "/debug.log"],
            cwd=self.cwd, env={**self.env, "CLAUDE_CODE_ENTRYPOINT": "claude-desktop"}, text=True,
            stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=open(self.root + "/stderr.txt", "w"))
        threading.Thread(target=self.read, args=(self.process.stdout,), daemon=True).start()
        self.control("initialize")

    def read(self, out):
        for line in out:
            self.screen += line
            self.events.append(json.loads(line))

    def send(self, value):
        self.process.stdin.write(json.dumps(value) + "\n")
        self.process.stdin.flush()

    def control(self, subtype):
        self.send({"type": "control_request", "request_id": f"r{time.time()}", "request": {"subtype": subtype}})

    def stop(self):
        self.control("interrupt")

    def pump(self, seconds):
        time.sleep(seconds)

    def ready(self):
        pass

    def type(self, line, **more):
        self.send({"type": "user", "message": {"role": "user", "content": line}, "parent_tool_use_id": None, "session_id": "", **more})

    def dialogs(self):
        return [e for e in list(self.events) if e["type"] == "control_request" and e["request"]["subtype"] == "can_use_tool"]

    def settle(self, dialog, allow=True):
        """Answers a permission dialog on the Mac."""
        answer = {"behavior": "allow", "updatedInput": dialog["request"]["input"]} if allow else {"behavior": "deny", "message": "no"}
        self.send({"type": "control_response", "response": {"subtype": "success", "request_id": dialog["request_id"], "response": answer}})

    def kill(self):
        self.process.kill()
        self.process.wait()

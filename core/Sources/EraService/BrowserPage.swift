import EraCore
import EraVoice
import Foundation

/// The one page in the helper's own Chrome: opens it, keeps it on this Mac and brings it back.
actor BrowserPage {
    enum Layout: Equatable {
        case phone(isLandscape: Bool), desktop
        var size: CGSize {
            switch self {
            case .phone(let isLandscape): isLandscape ? CGSize(width: 844, height: 390) : CGSize(width: 390, height: 844)
            case .desktop: CGSize(width: 1280, height: 800)
            }
        }
        var scale: Double { self == .desktop ? 1 : 2 }
    }

    let home: URL
    let chrome: BrowserChrome
    let screen: BrowserScreen
    private let isAllowed: @Sendable (URL) -> Bool
    private(set) var session = ""
    private var target = "", frame = "", version = "0"
    private(set) var layout = Layout.phone(isLandscape: false)
    private(set) var isDark: Bool?
    private(set) var dialog: BrowserDialog?
    /// It is known by now whether anything answers.
    private(set) var isOpen = false
    /// The server did not answer the last time.
    private(set) var isDown = true
    private(set) var isLoading = false
    /// Where the main document is.
    private(set) var url: URL
    /// It was only asked for, and no form was sent to get it.
    private(set) var isFetched = false
    /// The documents on their way that were only asked for.
    private var fetchedOnly: Set<String> = []
    /// What the page is fetching, and since when.
    private var fetching: [String: UInt64] = [:]
    private var popup: URL?
    private var waiting: Task<Void, Never>?
    /// What was handed out last, to find it again.
    var known: [Reading] = []
    /// When a finger was on it last, and when the document came that is there now.
    var touchedAt: UInt64 = 0
    private(set) var arrivedAt: UInt64 = 0
    /// When Chrome drew it for the first time, on its own clock. Until then it still shows the page before.
    private var paintedAt: Double?
    /// Seen once as one for a password, it stays one.
    var secrets: Set<Int> = []

    init(home: URL, chrome: BrowserChrome, screen: BrowserScreen, isAllowed: @escaping @Sendable (URL) -> Bool) {
        self.home = home; url = home; self.chrome = chrome; self.screen = screen; self.isAllowed = isAllowed
    }

    /// Until Chrome ends.
    func run() async {
        let begin = Task { do { try await self.open() } catch { Terminal.error("live: the browser does not start: \(error)"); self.chrome.stop() } }
        for await e in chrome.events { heard(e) }
        begin.cancel(); waiting?.cancel()
    }

    /// Runs in the page before anything of its own does. It must not call anybody or open anything on this Mac.
    private static let guards = """
    (() => {
      const web = u => { try { return ['http:', 'https:', 'about:', 'blob:', 'data:', 'javascript:'].includes(new URL(u, location.href).protocol) } catch { return true } }
      window.navigation?.addEventListener('navigate', e => { if (!web(e.destination.url) && e.cancelable) { e.preventDefault(); e.stopImmediatePropagation() } })
      // A frame opens other programs too, and only a rule of the page keeps it from that. The rule stays when its element goes.
      const rule = () => { const m = document.createElement('meta'); m.httpEquiv = 'Content-Security-Policy'; m.content = 'frame-src http: https: blob: data:'; document.head.prepend(m); m.remove() }
      if (document.head) rule()
      else new MutationObserver((_, o) => { if (document.head) { o.disconnect(); rule() } }).observe(document, { childList: true, subtree: true })
      const none = () => {}
      try { window.print = none } catch {}
      try { if (window.speechSynthesis) SpeechSynthesis.prototype.speak = none } catch {}
    })()
    """

    private func open() async throws {
        let agent = try await chrome.send("Browser.getVersion", patience: 30).text("userAgent") ?? ""
        let parts = agent.split(separator: "/").reversed()
        let majors: [Int] = parts.compactMap { Int($0.split(separator: ".").first ?? "") }
        let major = majors.first { ($0 > 99 && $0 < 537) || $0 > 537 }
        version = major.map(String.init) ?? "150"
        guard let page = try await chrome.send("Target.getTargets").list("targetInfos").first(where: { $0.text("type") == "page" })?.text("targetId") else { throw BrowserChrome.Failure.over }
        target = page
        session = try await chrome.send("Target.attachToTarget", ["targetId": page, "flatten": true]).text("sessionId") ?? ""
        // New windows stand still until it is decided what becomes of them.
        try await chrome.send("Target.setAutoAttach", ["autoAttach": true, "waitForDebuggerOnStart": true, "flatten": true, "filter": [["type": "page"]]])
        // Everything that asks for a permission is refused, and nothing is saved on this Mac.
        try await chrome.send("Browser.grantPermissions", ["permissions": [String]()])
        try await chrome.send("Browser.setDownloadBehavior", ["behavior": "deny"])
        for domain in ["Page", "DOM", "Accessibility", "Network", "Inspector"] { try await call(domain + ".enable") }
        frame = try await call("Page.getFrameTree")["frameTree"]["frame"].text("id") ?? ""
        let documents = ["Request", "Response"].map { ["urlPattern": "*", "resourceType": "Document", "requestStage": $0] }
        try await call("Fetch.enable", ["patterns": documents, "handleAuthRequests": true])
        try await call("Page.setInterceptFileChooserDialog", ["enabled": true])
        try await call("Page.setLifecycleEventsEnabled", ["enabled": true])
        // Without it the page could ask for a passkey or a fingerprint.
        _ = try? await call("WebAuthn.enable", ["enableUI": false])
        try await call("Network.setBypassServiceWorker", ["bypass": true])
        try await call("Page.addScriptToEvaluateOnNewDocument", ["source": Self.guards, "runImmediately": true])
        try await call("Emulation.setFocusEmulationEnabled", ["enabled": true])
        try await arrange(layout)
        await go(to: home)
    }

    @discardableResult
    func call(_ method: String, _ parameters: [String: any Sendable] = [:], patience: TimeInterval = 5) async throws -> ChromeReply {
        try await chrome.send(method, parameters, to: session, patience: patience)
    }

    /// Whoever asks right at the beginning gets the page, and not that it is still to come.
    func opened() async { for _ in 0..<40 where !isOpen && chrome.isRunning { try? await Task.sleep(for: .milliseconds(100)) } }

    // MARK: How it is shown

    func arrange(_ new: Layout) async throws {
        layout = new
        let size = new.size, isPhone = new != .desktop, isLandscape = new == .phone(isLandscape: true)
        let language = Language.current
        // Of the engine that it really is, but not of one without a window.
        try await call("Emulation.setUserAgentOverride", [
            "userAgent": isPhone ? "Mozilla/5.0 (Linux; Android 10; K) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/\(version).0.0.0 Mobile Safari/537.36"
                : "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/\(version).0.0.0 Safari/537.36",
            "acceptLanguage": language == .en ? "en-US,en" : "\(language.tag),\(language.rawValue)", "platform": isPhone ? "Linux armv81" : "MacIntel",
        ])
        try await call("Emulation.setTouchEmulationEnabled", ["enabled": isPhone, "maxTouchPoints": 5])
        try await call("Emulation.setDeviceMetricsOverride", [
            "width": Int(size.width), "height": Int(size.height), "deviceScaleFactor": new.scale, "mobile": isPhone,
            "screenOrientation": ["type": isPhone && !isLandscape ? "portraitPrimary" : "landscapePrimary", "angle": isLandscape ? 90 : 0] as [String: any Sendable],
        ])
        let chrome = chrome, session = session
        let picture: [String: any Sendable] = ["format": "jpeg", "quality": 85, "maxWidth": Int(size.width * new.scale), "maxHeight": Int(size.height * new.scale)]
        let refresh: @Sendable () -> Void = {
            chrome.tell("Page.stopScreencast", to: session)
            chrome.tell("Page.startScreencast", picture, to: session)
        }
        screen.shows(size, scale: new.scale, on: session, refresh: refresh)
        refresh()
    }

    func dress(isDark: Bool) async throws {
        self.isDark = isDark
        try await call("Emulation.setEmulatedMedia", ["features": [["name": "prefers-color-scheme", "value": isDark ? "dark" : "light"]]])
    }

    // MARK: Where it is

    /// Returns when its answer has begun, or when it is known that there is none. Then it is tried again until there is one: see `frameNavigated`.
    func go(to url: URL) async { _ = try? await call("Page.navigate", ["url": url.absoluteString], patience: 60) }

    /// Asks for nothing but whether something listens, so that the server does not see half a request every time.
    private func comeBack() {
        isDown = true
        isOpen = true
        screen.cover(.waiting(BrowserAddress.name(url)))
        guard waiting == nil else { return }
        waiting = Task {
            var pause = 300
            while !Task.isCancelled, isDown {
                try? await Task.sleep(for: .milliseconds(pause))
                guard await BrowserAddress.answers(url) else { continue }
                // It may listen and still answer nothing.
                pause = min(pause * 2, 3_000)
                await go(to: url)
                try? await Task.sleep(for: .milliseconds(200))
            }
            waiting = nil
        }
    }

    private func heard(_ e: BrowserChrome.Event) {
        let f = e.fields
        if e.name == "Target.attachedToTarget" { return opened(f) }
        guard e.session == session else { return }
        switch e.name {
        case "Page.windowOpen": popup = f.text("url").flatMap(URL.init(string:))
        case "Fetch.requestPaused": decide(f)
        case "Fetch.authRequired": chrome.tell("Fetch.continueWithAuth", ["requestId": f.text("requestId") ?? "", "authChallengeResponse": ["response": "CancelAuth"]], to: session)
        case "Page.frameNavigated" where f["frame"].text("parentId") == nil:
            let d = f["frame"]
            frame = d.text("id") ?? frame
            fetching = [:]
            secrets = []
            isFetched = d.text("loaderId").map(fetchedOnly.contains) ?? false
            fetchedOnly = []
            if let missed = d.text("unreachableUrl").flatMap(URL.init(string:)) {
                url = isAllowed(missed) ? missed : home
                return comeBack()
            }
            guard let now = d.text("url").flatMap(URL.init(string:)) else { return }
            if now.scheme == "about" || now.scheme == "blob" { return }
            // Nothing should lead here past the check of the request. If something has, it does not stay.
            guard isAllowed(now) else { Task { await go(to: home) }; return }
            url = now.appending(anchor: d.text("urlFragment"))
            isDown = false
            isOpen = true
            arrivedAt = e.at
            paintedAt = f.text("type") == "BackForwardCacheRestore" ? 0 : nil
            screen.cover(nil)
        case "Page.lifecycleEvent" where f.text("name") == "firstPaint" && f.text("frameId") == frame: paintedAt = f.number("timestamp")
        case "Page.navigatedWithinDocument" where f.text("frameId") == frame: if let u = f.text("url").flatMap(URL.init(string:)), isAllowed(u) { url = u }
        case "Page.frameStartedLoading" where f.text("frameId") == frame: isLoading = true
        case "Page.frameStoppedLoading" where f.text("frameId") == frame: isLoading = false
        case "Network.requestWillBeSent":
            if ["Document", "Script", "Stylesheet", "Fetch", "XHR", "Image"].contains(f.text("type")), let id = f.text("requestId") { fetching[id] = BrowserScreen.now }
        case "Network.loadingFinished", "Network.loadingFailed": fetching[f.text("requestId") ?? ""] = nil
        case "Page.javascriptDialogOpening":
            let d = BrowserDialog(kind: f.text("type").flatMap(BrowserDialog.Kind.init) ?? .alert,
                                  message: f.text("type") == "beforeunload" ? tx("Leave this page? What you typed may be lost.", tr: "Bu sayfadan ayrılınsın mı? Yazdıkların kaybolabilir.") : BrowserTree.clean(f.text("message") ?? ""),
                                  input: f.text("defaultPrompt") ?? "")
            ask(d)
        case "Page.javascriptDialogClosed": ask(nil)
        case "Inspector.targetCrashed":
            isDown = true
            comeBack()
        default: break
        }
    }

    func ask(_ d: BrowserDialog?) {
        dialog = d
        screen.cover(d.map { .dialog($0) } ?? (isDown ? .waiting(BrowserAddress.name(url)) : nil))
    }

    /// The newest picture is one of this page. An empty one is never drawn.
    var isDrawn: Bool {
        let s = screen.state
        return s.heardAt >= arrivedAt && (paintedAt.map { s.drawnAt >= $0 } ?? (BrowserScreen.now - arrivedAt > 600))
    }

    /// Something that the page began after this moment is still on its way.
    func isBusy(since: UInt64) -> Bool { isLoading || fetching.values.contains { $0 >= since } }

    /// Every document passes here, also those of frames and after a redirect.
    private func decide(_ f: ChromeReply) {
        let id = f.text("requestId") ?? "", request = f["request"].text("url").flatMap(URL.init(string:))
        // Answered with nothing: the page that is there stays.
        func refuse() { chrome.tell("Fetch.fulfillRequest", ["requestId": id, "responseCode": 204], to: session) }
        guard let request, isAllowed(request) else { return refuse() }
        // It keeps its number when it is led on to another address, perhaps in another way.
        if let load = f.text("networkId"), f.text("frameId") == frame { if f["request"].text("method") == "GET" { fetchedOnly.insert(load) } else { fetchedOnly.remove(load) } }
        guard let status = f.int("responseStatusCode") else { return chrome.tell("Fetch.continueRequest", ["requestId": id], to: session) }
        var headers = f.list("responseHeaders").compactMap { h in h.text("name").map { ["name": $0, "value": h.text("value") ?? ""] } }
        if 300..<400 ~= status {
            if let to = headers.first(where: { $0["name"]?.lowercased() == "location" })?["value"], let u = URL(string: to, relativeTo: request), !["http", "https"].contains(u.scheme?.lowercased()) { return refuse() }
            return chrome.tell("Fetch.continueRequest", ["requestId": id], to: session)
        }
        // A frame that leads to another program, such as "mailto:", would open that on this Mac. The rule of `guards` comes too late for a page without a script.
        // Chrome minds a header that is added here only when the whole answer is given anew. One that comes in pieces may go on for ever and passes as it is.
        func header(_ name: String) -> String? { headers.first { $0["name"]?.lowercased() == name }?["value"] }
        guard header("content-length") != nil, header("content-type")?.lowercased().contains("html") == true else { return chrome.tell("Fetch.continueRequest", ["requestId": id], to: session) }
        headers.append(["name": "Content-Security-Policy", "value": "frame-src http: https: blob: data:"])
        headers.removeAll { ["content-length", "content-encoding"].contains($0["name"]?.lowercased()) }
        let given = headers
        Task {
            let body = try? await call("Fetch.getResponseBody", ["requestId": id], patience: 30)
            let text = body?.text("body") ?? ""
            chrome.tell("Fetch.fulfillRequest", ["requestId": id, "responseCode": status, "responseHeaders": given, "body": body?.bool("base64Encoded") == true ? text : Data(text.utf8).base64EncodedString()], to: session)
        }
    }

    /// There is only one tab, so a new window opens in it.
    private func opened(_ f: ChromeReply) {
        let info = f["targetInfo"]
        guard let id = info.text("targetId"), id != target else { return }
        Task {
            _ = try? await chrome.send("Target.closeTarget", ["targetId": id])
            // The new window lay in front, and what lies behind is not drawn.
            _ = try? await call("Page.bringToFront")
            screen.renew()
        }
        guard let to = popup ?? info.text("url").flatMap(URL.init(string:)) else { return }
        popup = nil
        if isAllowed(to) { Task { await go(to: to) } }
    }
}

extension URL {
    fileprivate func appending(anchor: String?) -> URL { anchor.flatMap { URL(string: absoluteString + $0) } ?? self }
    var withoutAnchor: URL { absoluteString.firstIndex(of: "#").flatMap { URL(string: String(absoluteString[..<$0])) } ?? self }
}

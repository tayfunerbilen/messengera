import EraCore
import EraVoice
import Foundation

extension BrowserPage: Hands {
    /// The page at one moment, and which node is behind every element.
    struct Reading: Sendable {
        /// `order`: its place in the page, wherever it has been scrolled to. `row`: the words around it.
        struct Entry: Sendable { var node: Int; var element: ScreenElement; var order = 0; var row: [String] = [] }
        var state: ScreenState
        var entries: [Entry]
        var url: URL
        /// When its document came. Another one may give its nodes the same numbers.
        var document: UInt64
        var at = BrowserScreen.now

        /// Which page of the site it is. An anchor only says how far down.
        var page: String { url.fragment.map { $0.hasPrefix("/") || $0.hasPrefix("!") } == true ? url.absoluteString : url.withoutAnchor.absoluteString }
        /// All that can be read, in the order of the page, but for a clock that goes on.
        var words: [String] { entries.sorted { $0.order < $1.order }.map { "\($0.element.kind.rawValue) \($0.element.steadyWords)" } }

        init(_ state: ScreenState, _ entries: [Entry], url: URL, document: UInt64) {
            (self.state, self.entries, self.url, self.document) = (state, entries, url, document)
            for i in entries.indices {
                let e = entries[i]
                self.entries[i].element = ScreenIdentity.mark(e.element, [document, page, state.name, e.node, e.row, e.element.isInAlert ? state.alert : nil])
            }
            self.state.elements = self.entries.map(\.element)
        }
    }

    /// So many elements in view, and so many others.
    private static let most = 250, mostElsewhere = 150
    /// More than a page that can be used has.
    private static let mostRead = 2_000

    func look() async -> ScreenState? {
        await opened()
        guard let r = try? await read() else { return nil }
        keep(r)
        return r.state
    }

    func photo() async -> URL? {
        // While nobody looks, the newest picture is an old one.
        screen.look()
        try? await Task.sleep(for: .milliseconds(120))
        return screen.photo()
    }

    func act(_ act: ScreenAct) async throws(ScreenProblem) -> ScreenState {
        await opened()
        guard isOpen else { throw .broken }
        do { return try await perform(act) } catch let p as ScreenProblem { throw p } catch { Terminal.error("live: \(error)"); throw .broken }
    }

    /// Long enough for a question and its answer, during which the page is read again and again.
    private func keep(_ r: Reading) { known = known.filter { $0.state != r.state }.suffix(15) + [r] }

    // MARK: Reading

    private func read() async throws -> Reading {
        let size = layout.size
        func made(_ name: String, _ entries: [Reading.Entry], alert: String? = nil) -> Reading {
            Reading(ScreenState(name: name, path: BrowserAddress.path(url), width: size.width, height: size.height, elements: [], alert: alert), entries, url: url, document: arrivedAt)
        }
        let name = known.last?.state.name ?? BrowserAddress.name(home)
        if let dialog { return made(name, dialog.elements(on: size).map { .init(node: 0, element: $0) }, alert: dialog.message) }
        if isDown {
            let words = tx("Waiting for \(BrowserAddress.name(url))", tr: "\(BrowserAddress.name(url)) bekleniyor")
            return made(BrowserAddress.name(home), [.init(node: 0, element: ScreenElement(.text, words, frame: .init(x: 20, y: size.height / 2 - 34, width: size.width - 40, height: 30)))])
        }
        do { return try await readPage(size, made) } catch BrowserChrome.Failure.dialog { return try await read() }
    }

    private func readPage(_ size: CGSize, _ made: (String, [Reading.Entry], String?) -> Reading) async throws -> Reading {
        var frames: [String] = []
        func collect(_ t: ChromeReply) { if let id = t["frame"].text("id") { frames.append(id) }; t.list("childFrames").forEach(collect) }
        collect(try await call("Page.getFrameTree")["frameTree"])
        var title = "", items: [(item: BrowserTree.Item, dialog: String?)] = []
        for (i, f) in frames.prefix(8).enumerated() {
            // A frame can go away meanwhile.
            guard let nodes = try i == 0 ? await call("Accessibility.getFullAXTree", ["frameId": f]) : try? await call("Accessibility.getFullAXTree", ["frameId": f]) else { continue }
            let page = BrowserTree.read(nodes.list("nodes"))
            if i == 0 { title = page.title }
            items += page.items.map { item in (item, item.dialog.map { page.dialogs[$0] }) }
        }
        items = Array(items.prefix(Self.mostRead))
        let sheet = await sheet()
        let places = try await places(items.map(\.item))
        var all: [(entry: Reading.Entry, isHere: Bool)] = [], words: [String] = [], order = SecretField.Order()
        for (n, (item, dialog)) in items.enumerated() {
            let isLed = order.isSecret(item.kind, item.label)
            guard let place = places[n] else { continue }
            let isHere = place.frame.maxX > 2 && place.frame.maxY > 2 && place.frame.minX < size.width - 2 && place.frame.minY < size.height - 2
            let isInSheet = sheet?.contains(item.node) == true
            // It lies under something that covers all of it.
            if isHere, sheet != nil, !isInSheet { continue }
            var e = ScreenElement(item.kind, item.label, value: item.value, frame: .init(x: place.frame.minX, y: place.frame.minY, width: place.frame.width, height: place.frame.height),
                                  isEnabled: item.isEnabled, isInAlert: isHere && (isInSheet || dialog != nil))
            if item.kind == .field, place.isSecret || isLed || SecretField.isCard(item.value) || secrets.contains(item.node) { secrets.insert(item.node); e.isSecret = true; e.value = nil }
            if e.isInAlert {
                if let dialog, !dialog.isEmpty, !words.contains(dialog) { words.append(dialog) }
                if e.kind == .text, !words.contains(e.label) { words.append(e.label) }
            }
            all.append((.init(node: item.node, element: e, order: n), isHere))
        }
        for (n, row) in ScreenIdentity.surroundings(all.map(\.entry.element)).enumerated() { all[n].entry.row = row }
        let here = all.filter(\.isHere).map(\.entry), elsewhere = all.filter { !$0.isHere }.map(\.entry)
        let isAsked = here.contains { $0.element.isInAlert }
        return made(title.isEmpty ? BrowserAddress.name(home) : title, Array(here.prefix(Self.most) + elsewhere.prefix(Self.mostElsewhere)), isAsked ? String(words.joined(separator: " ").prefix(400)) : nil)
    }

    /// Where the elements are, in points of the picture. Nil: nowhere.
    private func places(_ items: [BrowserTree.Item]) async throws -> [(frame: CGRect, isSecret: Bool)?] {
        let chrome = chrome, session = session, zoom = try await zoom()
        @Sendable func frame(_ about: [String: any Sendable]) async -> CGRect? {
            guard let quads = try? await chrome.send("DOM.getContentQuads", about, to: session).fields["quads"] as? [[Double]] else { return nil }
            return quads.reduce(nil) { r, q in
                let xs = stride(from: 0, to: q.count, by: 2).map { q[$0] }, ys = stride(from: 1, to: q.count, by: 2).map { q[$0] }
                guard let a = xs.min(), let b = xs.max(), let c = ys.min(), let d = ys.max() else { return r }
                let one = CGRect(x: a * zoom, y: c * zoom, width: (b - a) * zoom, height: (d - c) * zoom)
                return r?.union(one) ?? one
            }
        }
        return await withTaskGroup(of: (Int, CGRect, Bool)?.self) { group in
            for (n, item) in items.enumerated() {
                group.addTask {
                    var place = await frame(["backendNodeId": item.node])
                    // Switches are often drawn by their label, with the real one hidden behind it.
                    if item.kind == .toggle, place.map({ $0.width < 6 || $0.height < 6 }) ?? true,
                       let own = try? await chrome.send("DOM.resolveNode", ["backendNodeId": item.node], to: session)["object"].text("objectId"),
                       let label = try? await chrome.send("Runtime.callFunctionOn", ["objectId": own, "functionDeclaration": "function() { return this.labels?.[0] ?? this.closest('label') }"], to: session)["result"].text("objectId") {
                        place = await frame(["objectId": label])
                    }
                    guard let place, place.width > 1.5, place.height > 1.5 else { return nil }
                    guard item.kind == .field else { return (n, place, false) }
                    // Unknown is treated like a password.
                    guard let given = try? await chrome.send("DOM.describeNode", ["backendNodeId": item.node], to: session)["node"] else { return (n, place, true) }
                    return (n, place, BrowserTree.isSecret(Self.attributes(given), label: item.label))
                }
            }
            var all = [(frame: CGRect, isSecret: Bool)?](repeating: nil, count: items.count)
            for await r in group { if let r { all[r.0] = (r.1, r.2) } }
            return all
        }
    }

    /// A page that is not made for phones is shown smaller than it is, and Chrome says where things are as if it were not.
    private func zoom() async throws -> Double { max(try await call("Page.getLayoutMetrics")["cssVisualViewport"].number("scale") ?? 1, 0.01) }

    private static func attributes(_ node: ChromeReply) -> [String: String] {
        let a = node.fields["attributes"] as? [String] ?? []
        return stride(from: 0, to: a.count - 1, by: 2).reduce(into: [:]) { $0[a[$1].lowercased()] = a[$1 + 1] }
    }

    /// Many pages ask something in a box of their own, over a veil that dims the rest, and do not say that it is a dialog. The nodes in it; nil when there is none.
    private func sheet() async -> Set<Int>? {
        let script = """
        (() => {
          const W = innerWidth, H = innerHeight, seen = []
          const isVeil = e => {
            const s = getComputedStyle(e), r = e.getBoundingClientRect()
            if (!/fixed|absolute/.test(s.position) || r.left > 1 || r.top > 1 || r.right < W - 1 || r.bottom < H - 1) return false
            const a = s.backgroundColor.match(/^rgba\\(.*, *([\\d.]+)\\)$/)?.[1] ?? s.backgroundColor.match(/\\/ *([\\d.]+)\\)$/)?.[1] ?? (s.backgroundColor === 'transparent' ? 0 : 1)
            return a > 0.05 && a * s.opacity < 0.98 || (s.backdropFilter && s.backdropFilter !== 'none')
          }
          let veil
          for (let i = 0; i < 5; i++) for (let k = 0; k < 9; k++) {
            const hit = document.elementFromPoint(3 + (W - 6) * i / 4, 3 + (H - 6) * k / 8)
            if (hit) seen.push(hit)
            for (let e = hit; e && !veil; e = e.parentElement) if (isVeil(e)) veil = e
          }
          if (!veil) return null
          const inside = seen.filter(e => e !== veil && veil.contains(e))
          if (inside.length || veil.innerText?.trim()) return veil
          // The box is beside its veil.
          for (const e of seen) {
            if (e === veil) continue
            let top = e
            while (top.parentElement && !top.parentElement.contains(veil)) top = top.parentElement
            if (veil.compareDocumentPosition(top) & Node.DOCUMENT_POSITION_FOLLOWING && /fixed|absolute/.test(getComputedStyle(top).position)) return top
          }
          return null
        })()
        """
        guard let box = try? await call("Runtime.evaluate", ["expression": script, "objectGroup": "era"])["result"].text("objectId") else { return nil }
        let nodes = try? await call("Accessibility.queryAXTree", ["objectId": box]).list("nodes")
        chrome.tell("Runtime.releaseObjectGroup", ["objectGroup": "era"], to: session)
        let found = Set((nodes ?? []).compactMap { $0.int("backendDOMNodeId") })
        return found.isEmpty ? nil : found
    }

    // MARK: Moving

    private func perform(_ act: ScreenAct) async throws -> ScreenState {
        screen.look()
        // What was touched just before may still be fading, and of a page that has just come there may be no picture yet.
        while dialog == nil, !isDown, BrowserScreen.now - touchedAt < Self.fading || !isDrawn && BrowserScreen.now - arrivedAt < 1_000 {
            try await Task.sleep(for: .milliseconds(30))
            screen.look()
        }
        let before = try await read(), shot = screen.state.picture, began = BrowserScreen.now
        if dialog != nil { try answer(act, before) } else if isDown {
            switch act {
            case .restart: await go(to: url)
            case .home: await go(to: home)
            case .layout(let isDesktop): try await arrange(isDesktop ? .desktop : .phone(isLandscape: false))
            default: throw ScreenProblem.notPossible
            }
        } else {
            // A dialog that the page opens on the way is part of the result.
            do { try await move(act, before) } catch BrowserChrome.Failure.dialog {}
        }
        let isStill = try await settle(since: began)
        var after = try await read()
        // Chrome tints what a finger touches for a moment. That alone is nothing that happened.
        while isStill, touchedAt >= began, BrowserScreen.now - touchedAt < Self.fading, ScreenIdentity.looksSame(before.state, after.state), before.url == after.url, !BrowserScreen.looksSame(screen.state.picture, shot) {
            try await Task.sleep(for: .milliseconds(60))
            screen.look()
            after = try await read()
        }
        if case .scroll(let direction, isFar: false) = act, dialog == nil, !isDown, isSame(before, after, shot) {
            // Under the middle of the screen nothing moves, but perhaps somewhere else.
            try await slide(direction, isFar: false)
            _ = try await settle(since: BrowserScreen.now)
            after = try await read()
        }
        keep(after)
        // A page that has come anew may well look as before.
        if arrivedAt < began, isSame(before, after, shot) { throw ScreenProblem.nothingHappened }
        return after.state
    }

    private func isSame(_ a: Reading, _ b: Reading, _ shot: Data?) -> Bool { ScreenIdentity.looksSame(a.state, b.state) && a.url == b.url && BrowserScreen.looksSame(screen.state.picture, shot) }

    /// For so long after a touch its tint may be seen.
    private static let fading: UInt64 = 700

    /// Until the page shows what came of it: it has loaded, and stands still or moves all the time anyway. True when it stands still.
    private func settle(since began: UInt64) async throws -> Bool {
        while true {
            try await Task.sleep(for: .milliseconds(30))
            screen.look()
            let now = BrowserScreen.now, time = now - began
            if time > 4_000 { return false }
            guard time > 150 else { continue }
            if dialog != nil || isDown { return true }
            // The last picture is still that of the page before.
            if isBusy(since: began) || !isDrawn && time < 2_000 { continue }
            if now - max(screen.state.at, began) > 200 { return true }
            if time > 900 { return false }
        }
    }

    private func answer(_ act: ScreenAct, _ now: Reading) throws {
        guard var d = dialog else { return }
        switch act {
        case .tap(let e):
            guard e.kind == .button, now.entries.contains(where: { $0.element == e }) else { throw ScreenProblem.gone }
            chrome.tell("Page.handleJavaScriptDialog", ["accept": e.label == d.yes, "promptText": d.input], to: session)
            // Answered it is gone, even when Chrome takes a moment to say so.
            ask(nil)
        case .type(let text, let into) where d.kind == .prompt && (into == nil || into?.kind == .field):
            d.input = text
            ask(d)
        default: throw ScreenProblem.notPossible
        }
    }

    private func move(_ act: ScreenAct, _ now: Reading) async throws {
        switch act {
        case .tap(let e): try await touch(point(of: e, now), for: 50)
        case .hold(let e): try await touch(point(of: e, now), for: 800)
        case .type(let text, let into):
            var field: Reading.Entry?
            if let into { field = try await found(into, now) }
            try await type(text, into: field)
        case .scroll(let direction, let isFar): if isFar { try await slide(direction, isFar: true) } else { try await swipe(direction) }
        case .back:
            let h = try await call("Page.getNavigationHistory"), at = h.int("currentIndex") ?? 0, entries = h.list("entries")
            guard at > 0, entries.indices.contains(at), let to = entries[at - 1].text("url").flatMap(URL.init(string:)), BrowserAddress.isLocal(to), let id = entries[at - 1].int("id") else { throw ScreenProblem.notPossible }
            try await call("Page.navigateToHistoryEntry", ["entryId": id])
        case .home: await go(to: home)
        case .look(let isDark): try await dress(isDark: isDark)
        case .turn(let isLandscape):
            guard layout != .desktop else { throw ScreenProblem.notPossible }
            try await arrange(.phone(isLandscape: isLandscape))
        case .layout(let isDesktop): if (layout == .desktop) != isDesktop { try await arrange(isDesktop ? .desktop : .phone(isLandscape: false)) }
        // What a form has sent would be sent again, and the order placed twice. The same address is only fetched.
        case .restart: if isFetched { try await call("Page.reload", ["ignoreCache": true]) } else { await go(to: url.withoutAnchor) }
        case .key(let name):
            // They would press the button that has the focus, whatever it does. It has a name, and by that it can be asked for.
            if ["Enter", "Space", " "].contains(name), try await isOnControl() { throw ScreenProblem.notPossible }
            try await press(name)
        case .open(let path):
            guard let to = BrowserAddress.page(path, of: home) else { throw ScreenProblem.notPossible }
            await go(to: to)
        }
    }

    /// The very same element as it stands now, wherever it has been scrolled to, or none. Never another one that is called the same.
    private func find(_ e: ScreenElement, _ now: Reading) throws(ScreenProblem) -> Reading.Entry {
        func alike(_ r: Reading) -> [Reading.Entry] { r.entries.filter { $0.element.kind == e.kind && $0.element.label == e.label }.sorted { $0.order < $1.order } }
        guard let r = known.last(where: { $0.entries.contains { $0.element == e } }), let was = r.entries.first(where: { $0.element == e }),
              r.page == now.page, !e.isInAlert || r.state.alert == now.state.alert else { throw .gone }
        let before = alike(r), all = alike(now), isOnly = before.count == 1 && all.count == 1, age = now.at - r.at
        var found: Reading.Entry?
        if r.document == now.document, let same = all.first(where: { $0.node == was.node }) {
            // Many pages keep the button and give it the next row.
            if same.row == was.row && r.state.name == now.state.name || age < (isOnly ? ScreenIdentity.fresh : ScreenIdentity.freshRow) { found = same }
        }
        // The page has drawn itself anew.
        else if isOnly, age < ScreenIdentity.fresh, all[0].row == was.row { found = all[0] }
        else if r.words == now.words, let n = before.firstIndex(where: { $0.node == was.node }) { found = all[n] }
        // Nobody was asked whether something may be typed into a password field.
        guard let found, e.isSecret || !found.element.isSecret else { throw .gone }
        guard found.element.isEnabled else { throw .notPossible }
        return found
    }

    /// A page may have drawn itself anew while it was read, and half of it was missing. A second look is as strict as the first.
    private func found(_ e: ScreenElement, _ now: Reading) async throws -> Reading.Entry {
        do { return try find(e, now) } catch .gone { return try await find(e, read()) }
    }

    /// A page that draws itself anew many times a second may do so on the way. Nothing has been touched yet, so it is looked for again.
    private func point(of e: ScreenElement, _ now: Reading) async throws -> CGPoint {
        var entry = try await found(e, now)
        for _ in 0..<3 {
            do { return try await point(of: entry) } catch BrowserChrome.Failure.dialog { throw BrowserChrome.Failure.dialog } catch {
                let next = try await find(e, read())
                guard next.node != entry.node else { throw error }
                entry = next
            }
        }
        throw ScreenProblem.gone
    }

    /// Where a finger reaches it, and nothing that lies over it. Brings it into view first.
    private func point(of e: Reading.Entry) async throws -> CGPoint {
        for isLast in [false, true] {
            let size = layout.size, zoom = try await zoom()
            var points: [CGPoint] = []
            if let quads = try await call("DOM.getContentQuads", ["backendNodeId": e.node]).fields["quads"] as? [[Double]] {
                for q in quads.map({ $0.map { $0 * zoom } }) where q.count == 8 && abs(q[4] - q[0]) >= 6 {
                    func at(_ x: Double, _ y: Double) -> CGPoint { CGPoint(x: q[0] + (q[4] - q[0]) * x, y: q[1] + (q[5] - q[1]) * y) }
                    points += [at(0.5, 0.5), at(0.25, 0.5), at(0.75, 0.5), at(0.5, 0.25), at(0.5, 0.75), at(0.08, 0.5), at(0.92, 0.5), at(0.5, 0.1), at(0.5, 0.9)]
                }
            }
            // One that its label draws.
            let f = e.element.frame
            if points.isEmpty { points = [CGPoint(x: f.x + f.width / 2, y: f.y + f.height / 2)] }
            for p in points where p.x > 0 && p.y > 0 && p.x < size.width && p.y < size.height { if try await isHit(e, at: p) { return p } }
            if isLast { break }
            _ = try? await call("DOM.scrollIntoViewIfNeeded", ["backendNodeId": e.node])
            try await Task.sleep(for: .milliseconds(300))
        }
        throw ScreenProblem.gone
    }

    /// What does something of its own when it is pressed.
    private static let controls = "a[href], area, button, input, select, textarea, summary, audio, video, [contenteditable], [onclick], [onmousedown], [onmouseup], [onpointerdown], [onpointerup], [ontouchstart], [ontouchend], "
        + ["button", "link", "menuitem", "menuitemcheckbox", "menuitemradio", "checkbox", "switch", "radio", "tab", "option", "slider", "spinbutton", "textbox", "searchbox", "combobox", "treeitem"].map { "[role=\($0)]" }.joined(separator: ", ")

    private func isHit(_ e: Reading.Entry, at p: CGPoint) async throws -> Bool {
        let node = e.node
        let view = try await call("Page.getLayoutMetrics")["cssVisualViewport"], scale = max(view.number("scale") ?? 1, 0.01)
        let x = (view.number("pageX") ?? 0) + p.x / scale, y = (view.number("pageY") ?? 0) + p.y / scale
        guard let hit = try? await call("DOM.getNodeForLocation", ["x": Int(x), "y": Int(y)]).int("backendNodeId") else { return false }
        if hit == node { return true }
        guard let wanted = try await call("DOM.resolveNode", ["backendNodeId": node, "objectGroup": "era"])["object"].text("objectId"),
              let there = try await call("DOM.resolveNode", ["backendNodeId": hit, "objectGroup": "era"])["object"].text("objectId") else { return false }
        // Many pages say only by a script that something reacts.
        let heard: Set = ["click", "mousedown", "mouseup", "pointerdown", "pointerup", "touchstart", "touchend"]
        let listeners = (try? await call("DOMDebugger.getEventListeners", ["objectId": wanted, "depth": -1, "pierce": true]).list("listeners")) ?? []
        var reacts: [[String: any Sendable]] = []
        for n in Set(listeners.filter { heard.contains($0.text("type") ?? "") }.compactMap { $0.int("backendNodeId") }).subtracting([node]).prefix(100) {
            if let o = try? await call("DOM.resolveNode", ["backendNodeId": n, "objectGroup": "era"])["object"].text("objectId") { reacts.append(["objectId": o]) }
        }
        let script = """
        function (hit, ...reacts) {
          const own = this.nodeType === 1 ? this : this.parentElement
          const isPressed = e => reacts.includes(e) || Object.keys(e).some(k => k.startsWith('__reactProps$') && ['onClick', 'onMouseDown', 'onPointerDown', 'onTouchStart'].some(n => e[k]?.[n]))
          for (let e = hit; e; e = e.parentNode ?? e.host) {
            if (e === own || (e.localName === 'label' && e.control === own)) return hit === own ? '' : (hit.textContent ?? '').trim().slice(0, 60)
            // "Sil" in the middle of the row "Ahmet" is a button of its own.
            if (e.matches?.(`\(Self.controls), [tabindex], label`) || isPressed(e)) return null
          }
          return null
        }
        """
        let r = try await call("Runtime.callFunctionOn", ["objectId": wanted, "functionDeclaration": script, "arguments": [["objectId": there]] + reacts, "returnByValue": true])["result"].text("value")
        chrome.tell("Runtime.releaseObjectGroup", ["objectGroup": "era"], to: session)
        // "Sil" on the row "Ahmet" may be pressed by a script that nobody sees.
        return r.map { e.element.soundsRisky || !ScreenElement(.button, $0, frame: e.element.frame).soundsRisky } ?? false
    }

    private func touch(_ p: CGPoint, for time: Int) async throws {
        defer { touchedAt = BrowserScreen.now }
        // Told in the measure of the page, not in that of the picture.
        let zoom = try await zoom(), p = CGPoint(x: p.x / zoom, y: p.y / zoom)
        if layout == .desktop {
            func mouse(_ type: String) async throws { try await call("Input.dispatchMouseEvent", ["type": type, "x": p.x, "y": p.y, "button": type == "mouseMoved" ? "none" : "left", "clickCount": type == "mouseMoved" ? 0 : 1]) }
            try await mouse("mouseMoved")
            try await mouse("mousePressed")
            try await Task.sleep(for: .milliseconds(time))
            try await mouse("mouseReleased")
        } else {
            try await call("Input.dispatchTouchEvent", ["type": "touchStart", "touchPoints": [["x": p.x, "y": p.y]]])
            try await Task.sleep(for: .milliseconds(time))
            try await call("Input.dispatchTouchEvent", ["type": "touchEnd", "touchPoints": [[String: Double]]()])
        }
    }

    // MARK: Typing

    private func type(_ text: String, into e: Reading.Entry?) async throws {
        let object: String
        if let e {
            guard e.element.kind == .field || e.element.kind == .slider else { throw ScreenProblem.notPossible }
            _ = try await point(of: e)
            guard let o = try await call("DOM.resolveNode", ["backendNodeId": e.node])["object"].text("objectId") else { throw ScreenProblem.gone }
            object = o
        } else {
            guard let o = try await call("Runtime.evaluate", ["expression": "(() => { let e = document.activeElement; while (e?.shadowRoot?.activeElement) e = e.shadowRoot.activeElement; return e === document.body ? null : e })()"])["result"].text("objectId") else { throw ScreenProblem.notPossible }
            let node = try await call("DOM.describeNode", ["objectId": o])["node"]
            // Nobody was asked whether something may be typed into a password field.
            if BrowserTree.isSecret(Self.attributes(node), label: "") || node.int("backendNodeId").map(secrets.contains) == true { throw ScreenProblem.notPossible }
            object = o
        }
        // Lists and dates have no text that could be typed: there it is chosen.
        let script = """
        function (text) {
          const said = () => { for (const t of ['input', 'change']) this.dispatchEvent(new Event(t, { bubbles: true })); return 'done' }
          const plain = s => s.trim().toLocaleLowerCase('tr').replaceAll('i̇', 'i')
          if (this.disabled || this.readOnly) return 'no'
          if (this.localName === 'select') {
            const all = [...this.options].filter(o => !o.disabled), like = f => { const l = all.filter(f); return l.length === 1 ? l[0] : undefined }
            const one = like(o => plain(o.label) === plain(text)) ?? like(o => plain(o.label).startsWith(plain(text)))
            if (!one) return 'no'
            this.selectedIndex = one.index
            return said()
          }
          if (this.localName === 'input' && /^(date|time|month|week|datetime-local|color|range)$/.test(this.type)) {
            const before = this.value
            Object.getOwnPropertyDescriptor(HTMLInputElement.prototype, 'value').set.call(this, text)
            if (this.value !== text) { Object.getOwnPropertyDescriptor(HTMLInputElement.prototype, 'value').set.call(this, before); return 'no' }
            return said()
          }
          if (this.localName === 'input' ? /^(checkbox|radio|file|button|submit|reset|image|hidden)$/.test(this.type) : this.localName !== 'textarea' && !this.isContentEditable) return 'no'
          this.focus()
          if (this.select) this.select()
          else getSelection().selectAllChildren(this)
          return 'type'
        }
        """
        switch try await call("Runtime.callFunctionOn", ["objectId": object, "functionDeclaration": script, "arguments": [["value": text]], "returnByValue": true, "userGesture": true])["result"].text("value") {
        case "done": return
        case "type": if text.isEmpty { try await press("Backspace") } else { try await call("Input.insertText", ["text": text]) }
        default: throw ScreenProblem.notPossible
        }
    }

    private static let keys: [String: (key: String, code: String, number: Int, text: String?)] = [
        "ArrowLeft": ("ArrowLeft", "ArrowLeft", 37, nil), "ArrowUp": ("ArrowUp", "ArrowUp", 38, nil), "ArrowRight": ("ArrowRight", "ArrowRight", 39, nil), "ArrowDown": ("ArrowDown", "ArrowDown", 40, nil),
        "Enter": ("Enter", "Enter", 13, "\r"), "Space": (" ", "Space", 32, " "), " ": (" ", "Space", 32, " "), "Escape": ("Escape", "Escape", 27, nil), "Tab": ("Tab", "Tab", 9, nil),
        "Backspace": ("Backspace", "Backspace", 8, nil), "Delete": ("Delete", "Delete", 46, nil), "Home": ("Home", "Home", 36, nil), "End": ("End", "End", 35, nil),
        "PageUp": ("PageUp", "PageUp", 33, nil), "PageDown": ("PageDown", "PageDown", 34, nil), "Shift": ("Shift", "ShiftLeft", 16, nil),
    ]

    /// The keys go to something that they press or send. Not so in a field, on a game or on the page itself.
    private func isOnControl() async throws -> Bool {
        let script = """
        (() => {
          let e = document.activeElement
          for (;;) {
            const inside = e?.shadowRoot?.activeElement ?? (/^i?frame$/.test(e?.localName) ? e.contentDocument?.activeElement : null)
            if (!inside) break
            e = inside
          }
          if (!e || ['body', 'html', 'canvas'].includes(e.localName)) return false
          if (e.isContentEditable || e.localName === 'textarea') return false
          if (e.localName === 'input' && !/^(button|submit|reset|image|file|checkbox|radio|color|range)$/.test(e.type)) return false
          // Into a frame of another site and into a closed part nobody can look.
          return e.matches(`\(Self.controls), iframe, frame`) || e.localName.includes('-')
        })()
        """
        // Unknown is treated like a button.
        return try await call("Runtime.evaluate", ["expression": script, "returnByValue": true])["result"].fields["value"] as? Bool ?? true
    }

    private func press(_ name: String) async throws {
        var key = Self.keys[name]
        // A line break is an Enter that does not say so.
        if key == nil, name.count == 1, let c = name.uppercased().utf8.first, name.uppercased().utf8.count == 1, c > 0x20, c < 0x7f {
            let isLetter = (0x41...0x5a).contains(c), isDigit = (0x30...0x39).contains(c)
            key = (name, isLetter ? "Key\(name.uppercased())" : isDigit ? "Digit\(name)" : "", isLetter || isDigit ? Int(c) : 0, name)
        }
        guard let key else { throw ScreenProblem.notPossible }
        var down: [String: any Sendable] = ["type": key.text == nil ? "rawKeyDown" : "keyDown", "key": key.key, "code": key.code, "windowsVirtualKeyCode": key.number]
        down["text"] = key.text
        try await call("Input.dispatchKeyEvent", down)
        // Long enough for a game that looks at its keys once in every picture.
        try await Task.sleep(for: .milliseconds(70))
        try await call("Input.dispatchKeyEvent", ["type": "keyUp", "key": key.key, "code": key.code, "windowsVirtualKeyCode": key.number])
    }

    // MARK: Scrolling

    /// As a finger or a wheel does it, so that the user sees it move and a game notices it.
    private func swipe(_ direction: ScreenAct.Direction) async throws {
        let zoom = try await zoom(), size = CGSize(width: layout.size.width / zoom, height: layout.size.height / zoom)
        let isUpright = direction == .up || direction == .down, way = (isUpright ? size.height : size.width) * 0.65
        let sign: Double = direction == .down || direction == .right ? -1 : 1
        try await call("Input.synthesizeScrollGesture", [
            "x": size.width / 2, "y": size.height / 2 - (isUpright ? sign * way * 0.35 : 0), isUpright ? "yDistance" : "xDistance": sign * way, "speed": Int(1_600 / zoom),
            "gestureSourceType": layout == .desktop ? "mouse" : "touch",
        ])
    }

    /// Moves what can be moved that way: what lies in the middle, the page itself, or the largest part of it.
    private func slide(_ direction: ScreenAct.Direction, isFar: Bool) async throws {
        let script = """
        ((x, y, isFar) => {
          const room = e => y ? (y > 0 ? e.scrollHeight - e.clientHeight - e.scrollTop : e.scrollTop) : (x > 0 ? e.scrollWidth - e.clientWidth - e.scrollLeft : e.scrollLeft)
          const root = document.scrollingElement
          const moves = e => room(e) > 2 && (e === root || /auto|scroll|overlay/.test(getComputedStyle(e)[y ? 'overflowY' : 'overflowX']))
          const middle = []
          for (let e = document.elementFromPoint(innerWidth / 2, innerHeight / 2); e; e = e.parentElement) middle.push(e)
          const size = e => { const r = e.getBoundingClientRect(); return Math.max(0, Math.min(r.right, innerWidth) - Math.max(r.left, 0)) * Math.max(0, Math.min(r.bottom, innerHeight) - Math.max(r.top, 0)) }
          const one = middle.find(moves) ?? (root && moves(root) ? root : [...document.querySelectorAll('*')].filter(moves).filter(e => size(e) > 0).sort((a, b) => size(b) - size(a))[0])
          if (!one) return
          const far = isFar ? room(one) : (y ? one.clientHeight : one.clientWidth) * 0.65
          one.scrollBy({ left: x * far, top: y * far, behavior: isFar ? 'instant' : 'smooth' })
        })
        """
        let x = direction == .left ? -1 : direction == .right ? 1 : 0, y = direction == .up ? -1 : direction == .down ? 1 : 0
        try await call("Runtime.evaluate", ["expression": "\(script)(\(x), \(y), \(isFar))"])
    }
}

import EraCore
import Foundation
import ImageIO
import UniformTypeIdentifiers
@testable import EraVoice

/// A small app of several screens behind `Hands`, and what was done to it.
actor FakeApp: Hands {
    private(set) var screen: String
    private(set) var acts: [ScreenAct] = []
    private(set) var pressed: [String] = []
    private(set) var isDark = false, isDesktop = false, offset = 0
    var alert: String?
    private(set) var fields = ["Ad": "Tayfun", "E-posta": "t@ornek.com", "Mesajlarda ara": ""]
    private(set) var toggles = ["Bildirimler": true, "Sesler": false]
    private(set) var notes = ["Market listesi", "Toplantı notu", "Tatil planı"]
    private var before: [String] = []
    private let isPage: Bool, delay: Duration
    private var isBroken = false
    /// Something that happens by itself, right before the next touch.
    private var surprise: (@Sendable (isolated FakeApp) -> Void)?

    init(_ screen: String = "Ana Sayfa", isPage: Bool = false, delay: Duration = .zero) { self.screen = screen; self.isPage = isPage; self.delay = delay }
    func breakDown() { isBroken = true }
    func change(_ work: (isolated FakeApp) -> Void) { work(self) }
    func go(_ s: String) { before.append(screen); screen = s; offset = 0 }
    func show(_ words: String) { alert = words }
    func whenNext(_ s: @escaping @Sendable (isolated FakeApp) -> Void) { surprise = s }

    func look() async -> ScreenState? { isBroken ? nil : state }

    var state: ScreenState {
        var all: [ScreenElement] = []
        var y = 60.0
        func add(_ kind: ScreenElement.Kind, _ label: String, _ value: String? = nil, secret: Bool = false, enabled: Bool = true, x: Double = 20, width: Double = 350, stays: Bool = false) {
            all.append(ScreenElement(kind, label, value: value, frame: .init(x: x, y: y, width: width, height: 44), isEnabled: enabled, isSecret: secret, isInAlert: alert != nil && stays))
            if !stays { y += 54 }
        }
        add(.text, screen)
        switch screen {
        case "Ana Sayfa":
            add(.text, "Hoş geldin")
            add(.button, "Başla"); add(.button, "Menü"); add(.button, "Yeni not")
            for i in 0..<4 { add(.cell, "Haber \(i + 1 + offset)") }
        case "Menü": add(.button, "Kapat"); add(.button, "Yardım"); add(.button, "Hakkında")
        case "Notlar": for n in notes { add(.cell, n) }
        case "Not": add(.button, "Geri"); add(.text, "Süt, ekmek"); add(.button, "Sil"); add(.button, "Paylaş")
        case "Ayarlar":
            for t in ["Bildirimler", "Sesler"] { add(.toggle, t, toggles[t]! ? "1" : "0") }
            add(.button, "Dil"); add(.button, "Şifre değiştir"); add(.button, "Çıkış yap"); add(.button, "Hesabı sil")
        case "Dil": add(.button, "Geri"); add(.cell, "Türkçe"); add(.cell, "İngilizce")
        case "Profil":
            add(.field, "Ad", fields["Ad"]); add(.button, "Kaydet"); add(.field, "E-posta", fields["E-posta"]); add(.button, "Kaydet"); add(.button, "")
        case "Şifre": add(.field, "Eski şifre", secret: true); add(.field, "Yeni şifre", secret: true); add(.button, "Kaydet", enabled: false)
        case "Arama": add(.field, "Mesajlarda ara", fields["Mesajlarda ara"]); add(.button, "Kapat")
        case "Oyun": add(.text, "Puan 0")
        // What tells them apart is only in the picture.
        case "Renkler": for n in ["Birinci", "İkinci", "Üçüncü"] { add(.button, n) }
        default: break
        }
        if let alert {
            all = all.filter { $0.kind == .text }
            y = 400
            add(.text, alert, stays: true)
            add(.button, "Vazgeç", x: 60, width: 120, stays: true)
            add(.button, alert.contains("silinsin") ? "Sil" : "Tamam", x: 200, width: 120, stays: true)
        } else if screen != "Menü", screen != "Oyun" {
            for (i, t) in ["Ana Sayfa", "Notlar", "Gönderiler", "Profil", "Ayarlar"].enumerated() { all.append(ScreenElement(.tab, t, frame: .init(x: Double(i) * 78, y: 790, width: 78, height: 50))) }
        }
        return ScreenState(name: isPage ? screen : "Deneme", path: isPage ? "/" + screen.lowercased().replacingOccurrences(of: " ", with: "-") : nil, width: isDesktop ? 1280 : 390, height: 844, elements: all, alert: alert)
    }

    func act(_ act: ScreenAct) async throws(ScreenProblem) -> ScreenState {
        try? await Task.sleep(for: delay)
        if isBroken { throw .broken }
        if let s = surprise { surprise = nil; s(self) }
        let old = state, wasDark = isDark
        if case .tap(let e) = act, !old.elements.contains(where: { $0.label == e.label && $0.kind == e.kind }) { throw .gone }
        acts.append(act)
        switch act {
        case .tap(let e), .hold(let e): pressed.append(e.label); press(e)
        case .type(let s, let f): if let f { fields[f.label] = s }
        case .scroll(let d, let isFar): offset = max(0, min(20, d == .down ? offset + (isFar ? 20 : 4) : d == .up ? offset - (isFar ? 20 : 4) : offset))
        case .back: if let b = before.popLast() { screen = b }
        case .home: before.append(screen); screen = "Ana Sayfa"
        case .look(let d): isDark = d
        case .layout(let d): guard isPage else { throw .notPossible }; isDesktop = d
        case .key: guard isPage else { throw .notPossible }
        case .open: guard isPage else { throw .notPossible }
        case .turn, .restart: return state
        }
        if act == .look(isDark: isDark), wasDark != isDark { return state }
        if case .key = act { return state }
        guard state != old else { throw .nothingHappened }
        return state
    }

    private func press(_ e: ScreenElement) {
        if alert != nil {
            if e.label == "Sil" { notes.removeFirst(); go("Notlar") }
            return alert = nil
        }
        if let on = toggles[e.label] { return toggles[e.label] = !on }
        switch e.label {
        case "Ana Sayfa", "Notlar", "Gönderiler", "Profil", "Ayarlar", "Menü", "Dil": go(e.label)
        case "Başla": go("Oyun")
        case "Şifre değiştir": go("Şifre")
        case "Kapat", "Geri": screen = before.popLast() ?? "Ana Sayfa"
        case let l where notes.contains(l): go("Not")
        case "Sil": alert = "Not silinsin mi?"
        default: go(e.label.isEmpty ? "Adsız" : e.label)
        }
    }

    /// The buttons of "Renkler" as they look: red, blue, green.
    func photo() async -> URL? {
        guard screen == "Renkler", let c = CGContext(data: nil, width: 390, height: 844, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        c.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        c.fill(CGRect(x: 0, y: 0, width: 390, height: 844))
        let colours = ["Birinci": CGColor(red: 0.9, green: 0.1, blue: 0.1, alpha: 1), "İkinci": CGColor(red: 0.1, green: 0.3, blue: 0.95, alpha: 1), "Üçüncü": CGColor(red: 0.1, green: 0.7, blue: 0.2, alpha: 1)]
        for e in state.elements {
            guard let colour = colours[e.label] else { continue }
            c.setFillColor(colour)
            c.fill(CGRect(x: e.frame.x, y: 844 - e.frame.y - e.frame.height, width: e.frame.width, height: e.frame.height))
        }
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".jpg")
        guard let image = c.makeImage(), let to = CGImageDestinationCreateWithURL(file as CFURL, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(to, image, nil)
        return CGImageDestinationFinalize(to) ? file : nil
    }
}

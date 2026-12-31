import Accessibility
import AVFoundation
import EraCore
import SwiftUI

/// The voices of the Mac, then those of the iPhone.
struct VoiceList {
    let mac: [VoiceOption]
    let phone: [VoiceOption]

    init(_ macData: Data?) {
        mac = (Demo.macVoices ?? Voices.macVoices(macData)).map { VoiceOption(id: Voices.macPrefix + $0.id, name: $0.name, quality: .premium, label: $0.isFemale ? String(localized: "Female") : String(localized: "Male")) }
        phone = Demo.voices ?? Voices.ofPhone()
    }

    func chosen(_ id: String) -> VoiceOption? { mac.first { $0.id == id } ?? Voices.selected(from: phone, id: id) }
}

/// Like the ringtones of the iPhone: a tap chooses a voice and plays it, the next one stops it.
struct VoiceView: View {
    @AppStorage(Voices.voiceKey) private var voiceId = ""
    @AppStorage(Voices.rateKey) private var rate = 1.0
    @AppStorage(Voices.macVoicesKey) private var macData: Data?
    @Environment(AppModel.self) private var model
    @State private var voices = VoiceList(nil)
    @State private var sample = VoiceSample()

    var body: some View {
        let chosen = voices.chosen(voiceId)?.id
        List {
            if !voices.mac.isEmpty { Section("Natural voices") { rows(voices.mac, chosen) } }
            Section {
                rows(voices.phone, chosen)
                if voices.mac.isEmpty, !Voices.missing(from: voices.phone).isEmpty { NavigationLink("Get a better voice", value: SettingsPage.betterVoice) }
            } header: {
                if !voices.mac.isEmpty { Text("iPhone voices") }
            }
            Section("Speaking rate") {
                Slider(value: $rate, in: Voices.rates, step: 0.1) {
                    Text("Speaking rate")
                } minimumValueLabel: {
                    Image(systemName: "tortoise").foregroundStyle(Color.meta).accessibilityHidden(true)
                } maximumValueLabel: {
                    Image(systemName: "hare").foregroundStyle(Color.meta).accessibilityHidden(true)
                } onEditingChanged: { isEditing in
                    if !isEditing, let chosen { sample.play(chosen, rate: rate) }
                }
            }
        }
        .onCanvas()
        .navigationTitle("Voice")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear(perform: load)
        .onChange(of: macData) { load() }
        .onReceive(NotificationCenter.default.publisher(for: AVSpeechSynthesizer.availableVoicesDidChangeNotification).receive(on: RunLoop.main)) { _ in load() }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in load() }
        .onDisappear { sample.stop() }
    }

    private func rows(_ list: [VoiceOption], _ chosen: String?) -> some View {
        ForEach(list) { v in
            VoiceRow(voice: v, isChosen: v.id == chosen, isPlaying: v.id == sample.playing) { choose(v.id) }
        }
    }

    private func choose(_ id: String) {
        if sample.playing == id { return sample.stop() }
        sample.play(id, rate: rate)
        guard voiceId != id else { return }
        voiceId = id
        model.voiceChanged()
    }

    private func load() {
        voices = VoiceList(macData)
        Voices.adoptWanted(from: voices.phone)
        #if DEBUG
        if Demo.screen == "voice" { sample.show(voices.mac.first?.id) }
        #endif
    }
}

private struct VoiceRow: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let voice: VoiceOption
    let isChosen: Bool
    let isPlaying: Bool
    let choose: () -> Void

    var body: some View {
        Button(action: choose) {
            HStack(spacing: Space.m) {
                LabeledContent {
                    Text(verbatim: voice.label).font(.rowText).foregroundStyle(Color.meta)
                } label: {
                    Text(verbatim: voice.name).foregroundStyle(Color(.label))
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                ZStack {
                    if isPlaying {
                        Image(systemName: "waveform").symbolEffect(.variableColor.iterative, options: .repeating, isActive: !reduceMotion)
                    } else if isChosen {
                        Image(systemName: "checkmark").fontWeight(.semibold)
                    }
                }
                .foregroundStyle(Color.accentColor)
                .frame(minWidth: 26)
                .accessibilityHidden(true)
            }
            .contentShape(.rect)
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(isChosen ? .isSelected : [])
    }
}

/// How a better voice comes to the iPhone: no app can start this download itself.
struct BetterVoiceView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        List {
            Section {
                step(1, speechSettings)
                step(2, "Tap Voices, then English")
                step(3, "Download the Premium voice for Ava or Zoe")
            }
            Section {
                Button("Open Settings") {
                    Voices.want(Voices.missing(from: Voices.ofPhone()))
                    Task { await openSettings() }
                }
            }
        }
        .onCanvas()
        .navigationTitle("Better voice")
        .navigationBarTitleDisplayMode(.inline)
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in
            if Voices.adoptWanted(from: Voices.ofPhone()) { dismiss() }
        }
    }

    private func step(_ number: Int, _ text: LocalizedStringKey) -> some View {
        // Large text gets the whole width, under its number.
        let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: Space.s)) : AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: Space.m))
        return layout {
            Image(systemName: "\(number).circle.fill").foregroundStyle(Color.accentColor)
            Text(text)
        }
        .accessibilityElement(children: .combine)
    }

    /// Apple lets no app open the page of the voices. Personal Voice is its neighbour, one step back from the way there.
    private func openSettings() async {
        if #available(iOS 18, *), (try? await AccessibilitySettings.openSettings(for: .personalVoiceAllowAppsToRequestToUse)) != nil { return }
        guard let url = URL(string: UIApplication.openSettingsURLString) else { return }
        await UIApplication.shared.open(url)
    }

    private var speechSettings: LocalizedStringKey {
        if #available(iOS 26, *) { "In Accessibility, open Read & Speak" } else { "In Accessibility, open Spoken Content" }
    }
}

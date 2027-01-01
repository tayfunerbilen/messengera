import EraCore
import PhotosUI
import SwiftUI

/// Everything the user can send: text, photos and videos, or a voice message, each with a quote above it.
struct Composer: View {
    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var typeSize
    let thread: ThreadModel
    @State private var text: String
    @State private var problem: String?
    /// Photos that are still being read.
    @State private var coming = 0
    @State private var picked: [PhotosPickerItem] = []
    @State private var showsLibrary = false
    @State private var showsCamera = false
    @Binding private var hold: HoldToRecord
    @State private var wakes = 0
    @State private var lastSent: ContinuousClock.Instant?

    init(thread: ThreadModel, draft: String, hold: Binding<HoldToRecord>) {
        self.thread = thread
        _hold = hold
        _text = State(initialValue: draft)
        #if DEBUG
        if Demo.screen == "composer-problem" { _problem = State(initialValue: Self.tooMany) }
        #endif
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let problem {
                Text(verbatim: problem).font(.quoteText).foregroundStyle(Color.danger).padding(.horizontal, Space.xl).transition(.opacity)
            }
            FloatingGroup {
                HStack(alignment: .bottom, spacing: Space.m) {
                    if hold.drag == nil { if isRecording { trash } else { plus } }
                    field
                    if showsCameraButton, !showsSend, !isRecording, hold.drag == nil { cameraButton }
                    ZStack {
                        if showsSend {
                            SendButton(label: isRecording ? "Send recording" : "Send", action: {
                                lastSent = .now
                                if isRecording { sendRecording() } else { send() }
                            })
                                // A second tap on the microphone lands here and must not end what has just begun.
                                .disabled(isRecording ? model.recorder.phase != .stopped && !model.recorder.isLongEnough : coming > 0)
                        }
                        // Always there: a new one would miss the taps that come while the other one is still fading.
                        MicButton(hold: $hold, isShown: !showsSend, lastSent: lastSent, onAction: follow)
                            .disabled(model.calls.call != nil)
                    }
                }
            }
        }
        .padding(.horizontal, Space.l)
        .padding(.vertical, Space.m)
        .animation(Motion.quick(reduceMotion), value: hasContent)
        .animation(Motion.quick(reduceMotion), value: isRecording)
        .animation(Motion.quick(reduceMotion), value: hold.drag == nil)
        .animation(Motion.settle(reduceMotion), value: thread.reply)
        .animation(Motion.settle(reduceMotion), value: thread.photos.map(\.id))
        .animation(.fade, value: problem)
        .onDrop(of: [.image, .movie], isTargeted: nil) { add($0.map { $0.chosen() }); return true }
        .photosPicker(isPresented: $showsLibrary, selection: $picked, maxSelectionCount: max(1, OutgoingPhoto.maxCount - thread.photos.count), selectionBehavior: .ordered,
                      // As they are: a second conversion would only take time.
                      matching: .any(of: [.images, .videos]), preferredItemEncoding: .current)
        .camera(isPresented: $showsCamera) { photo in add([Task.detached { photo.jpegData(compressionQuality: 0.95).map(Chosen.picture) }]) }
        .onChange(of: picked) {
            guard !picked.isEmpty else { return }
            add(picked.map { item in
                Task {
                    if item.supportedContentTypes.contains(where: { $0.conforms(to: .movie) }), !item.supportedContentTypes.contains(where: { $0.conforms(to: .image) }) {
                        return (try? await item.loadTransferable(type: ChosenVideo.self)).map { .video($0.url) }
                    }
                    return (try? await item.loadTransferable(type: Data.self)).map(Chosen.picture)
                }
            })
            picked = []
        }
        .onChange(of: model.chatRequests) { showsLibrary = false }
        .onChange(of: text) { model.store.setDraft(text, in: thread.id) }
        .onChange(of: thread.reply) { if thread.reply != nil { wakes += 1 } }
        .onChange(of: problem) { if let problem { AccessibilityNotification.Announcement(problem).post() } }
    }

    // MARK: Parts

    private var field: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let quote = thread.reply {
                QuoteView(quote: quote, agentName: thread.name, place: .composer) { thread.reply = nil }
                    .keyboardShortcut(.cancelAction)
                    .padding(.leading, Space.l).padding(.top, Space.m)
                    .transition(.opacity)
            }
            if !thread.photos.isEmpty || coming > 0 {
                ChosenPhotos(photos: thread.photos, coming: coming) { photo in thread.photos.removeAll { $0.id == photo.id } }
                    .padding(.top, 10)
                    .transition(.opacity)
            }
            MessageField(text: text, placeholder: placeholder, isLocked: isRecording || hold.drag != nil, wakes: wakes, onEdit: { text = $0; problem = nil }, onPictures: { add($0.map { $0.chosen() }) })
                .overlay(alignment: .leading) {
                    if text.isEmpty { Text(verbatim: placeholder).foregroundStyle(Color.meta.opacity(0.9)).padding(.horizontal, Space.xl).lineLimit(1).allowsHitTesting(false).accessibilityHidden(true) }
                }
                .opacity(isRecording || hold.drag != nil ? 0 : 1)
                .overlay {
                    if let drag = hold.drag { HoldLine(recorder: model.recorder, drag: drag).transition(.opacity) } else if isRecording { RecordingLine(recorder: model.recorder).transition(.opacity) }
                }
        }
        .clipShape(.rect(cornerRadius: Radius.field, style: .continuous))
        .floating(in: .rect(cornerRadius: Radius.field, style: .continuous))
    }

    private var plus: some View {
        Menu {
            Button("Photos and videos", systemImage: "photo.on.rectangle") { showsLibrary = true }
            if Camera.isThere { Button("Camera", systemImage: "camera") { showsCamera = true } }
        } label: {
            ComposerSymbol(name: "plus").foregroundStyle(Color(.label))
        }
        // No plain button style: with it the entries of the menu ignore every tap (iOS 27.2).
        .accessibilityLabel("Add")
        .accessibilityShowsLargeContentViewer { Label("Add", systemImage: "plus") }
        .transition(.opacity)
    }

    /// Large letters need its room; the plus offers it too.
    private var showsCameraButton: Bool { (Camera.isThere || !Demo.isOff) && !typeSize.isAccessibilitySize }

    private var cameraButton: some View {
        Button { showsCamera = Camera.isThere } label: { ComposerSymbol(name: "camera").foregroundStyle(Color(.label)) }
            .buttonStyle(.plain)
            .accessibilityLabel("Take photo")
            .accessibilityShowsLargeContentViewer { Label("Take photo", systemImage: "camera") }
            .transition(.opacity)
    }

    private var trash: some View {
        Button(action: cancelRecording) { ComposerSymbol(name: "trash").foregroundStyle(Color.danger) }
            .buttonStyle(.plain)
            .accessibilityLabel("Delete recording")
            .accessibilityShowsLargeContentViewer { Label("Delete recording", systemImage: "trash") }
            .transition(.opacity)
    }

    /// What is written answers an open question.
    private var placeholder: String { thread.takesWords ? String(localized: "Write an answer") : String(localized: "Message") }
    private var showsSend: Bool { isRecording ? hold.drag == nil : hasContent }
    private var hasContent: Bool { !text.trimmed.isEmpty || !thread.photos.isEmpty || coming > 0 }

    // MARK: Text and photos

    private func send() {
        let sent = text, photos = thread.photos
        text = ""
        thread.photos = []
        problem = nil
        Task {
            guard let problem = await model.send(sent, photos: photos, to: thread.id) else { return }
            // The user may have gone on writing.
            text = text.isEmpty ? sent : sent + "\n" + text
            thread.photos = Array((photos + thread.photos).prefix(OutgoingPhoto.maxCount))
            self.problem = problem
        }
    }

    private static let tooMany = String(localized: "Up to \(OutgoingPhoto.maxCount) photos or videos")

    private func add(_ pictures: [Task<Chosen?, Never>]) {
        let taken = pictures.prefix(max(0, OutgoingPhoto.maxCount - thread.photos.count - coming))
        problem = taken.count < pictures.count ? Self.tooMany : nil
        coming += taken.count
        Task {
            for picture in taken {
                do throws(MediaRefusal) {
                    guard let chosen = await picture.value else { throw MediaRefusal(String(localized: "Couldn't add the file")) }
                    thread.photos.append(try await chosen.prepared())
                } catch { problem = error.reason }
                coming -= 1
            }
        }
    }

    // MARK: Voice

    /// A recording that waits in another chat is not shown here.
    private var isRecording: Bool { model.recorder.phase != .idle && model.recorder.chat == thread.id }

    private func follow(_ action: HoldToRecord.Action) {
        switch action {
        case .start: record()
        // Too short to be meant, or the microphone was not open yet: it goes on without the finger instead of being lost.
        case .send: if isRecording, model.recorder.phase == .stopped || model.recorder.isLongEnough { sendRecording() } else { Haptic.rigid.play() }
        case .cancel:
            cancelRecording()
            Haptic.light.play()
        case .lock: Haptic.rigid.play()
        }
    }

    private func record() {
        problem = nil
        switch model.permissions.microphone {
        case .granted: break
        case .denied:
            hold.letGo()
            return model.needsMicrophone = true
        case .unknown:
            // The question of iOS takes the finger away. Afterwards it records without it.
            hold.letGo()
            Task { if await model.permissions.askMicrophone() { record() } }
            return
        }
        // Also what is still loading: it would take the sound away in the middle of a sentence.
        model.player.stop()
        model.video.stop()
        Haptic.medium.prepare()
        Task {
            do throws(VoiceRecorder.Problem) {
                try await model.recorder.start(for: thread.id)
                // Now, and not when the finger came: what is said before is not heard.
                if model.recorder.phase == .recording { Haptic.medium.play() }
            } catch {
                hold.letGo()
                if error == .noPermission { model.needsMicrophone = true } else { problem = String(localized: "Couldn't start recording") }
            }
        }
    }

    private func sendRecording() {
        model.player.stop()
        // Not inside the task: until then the send button would stand in the way of the next press.
        let made = model.recorder.finish()
        Task {
            guard let recording = await made.value else { return problem = String(localized: "The recording was too short") }
            problem = await model.send(recording, to: thread.id)
        }
    }

    private func cancelRecording() {
        model.player.stop()
        model.recorder.cancel()
    }
}

struct ComposerSymbol: View {
    @Environment(\.isEnabled) private var isEnabled
    let name: String

    var body: some View {
        Image(systemName: name)
            .font(.title3)
            // Glass takes no part in the opacity of the view around it.
            .opacity(isEnabled ? 1 : 0.4)
            .frame(width: Hit.min, height: Hit.min)
            .floating(in: .circle)
            .contentShape(.circle)
            .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
    }
}

private struct SendButton: View {
    @Environment(\.isEnabled) private var isEnabled
    let label: LocalizedStringKey
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: "arrow.up")
                .font(.title3.weight(.bold))
                .foregroundStyle(Color.onAccent)
                .frame(width: Hit.min, height: Hit.min)
                .background(Color.accentColor, in: .circle)
                .contentShape(.circle)
        }
        .buttonStyle(.plain)
        .opacity(isEnabled ? 1 : 0.4)
        .keyboardShortcut(.return, modifiers: .command)
        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
        .accessibilityLabel(label)
        .accessibilityShowsLargeContentViewer { Label(label, systemImage: "arrow.up") }
        .transition(.scale(scale: 0.6).combined(with: .opacity))
    }
}

/// Holds the message field at the bottom; messages fade out behind it.
struct ComposerBar<Bar: View>: ViewModifier {
    @ViewBuilder let bar: Bar

    func body(content: Content) -> some View {
        if #available(iOS 26, *) {
            content.safeAreaBar(edge: .bottom, spacing: 0) { bar }.scrollEdgeEffectStyle(.soft, for: .bottom)
        } else {
            content.safeAreaInset(edge: .bottom, spacing: 0) { bar.background(.bar) }
        }
    }
}

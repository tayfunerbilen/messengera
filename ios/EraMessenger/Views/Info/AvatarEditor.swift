import EraCore
import PhotosUI
import SwiftUI

/// Name and picture while they are being changed. Nothing is kept before "Bitti".
struct ChatEdit {
    enum Picture { case kept, photo(UIImage), look(ChatAvatar) }
    var name = ""
    var picture = Picture.kept
}

extension AppModel {
    /// The name the session gave itself. An empty field brings it back.
    func ownName(of session: String) -> String { store.state.sessions[session]?.name ?? store.thread(session).name }

    /// False when the picture could not be stored.
    func keep(_ edit: ChatEdit, of session: String) -> Bool {
        switch edit.picture {
        case .kept: break
        case .photo(let image): guard setAvatar(photo: image, of: session) else { return false }
        case .look(let look): setAvatar(look, of: session)
        }
        let name = edit.name.oneLine
        if name != store.thread(session).name { rename(session, to: name == ownName(of: session) ? "" : name) }
        return true
    }
}

/// Stands in place of everything else in the info of a chat.
struct ChatInfoEditor: View {
    @Environment(AppModel.self) private var model
    let session: String
    @Binding var edit: ChatEdit
    let problem: String?
    let onSubmit: () -> Void

    var body: some View {
        let own = model.ownName(of: session)
        Section {
            HStack {
                TextField(text: $edit.name, prompt: Text(verbatim: own)) { Text("Ad") }
                    .minimumScaleFactor(0.6)
                    .submitLabel(.done)
                    .onSubmit(onSubmit)
                    .onChange(of: edit.name) { if edit.name.count > ChatSettings.maxName { edit.name = String(edit.name.prefix(ChatSettings.maxName)) } }
                if !edit.name.isEmpty {
                    Button("Temizle", systemImage: "xmark.circle.fill") { edit.name = "" }
                        .labelStyle(.iconOnly).foregroundStyle(Color(.tertiaryLabel)).buttonStyle(.borderless)
                        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                }
            }
        } header: {
            AvatarEditor(session: session, name: edit.name.trimmed.isEmpty ? own : edit.name, picture: $edit.picture).padding(.bottom, Space.l).infoHeader()
        } footer: {
            if let problem { Text(verbatim: problem).foregroundStyle(Color.danger) }
        }
    }
}

/// The picture is a menu: photo, camera, emoji, or none.
struct AvatarEditor: View {
    private enum Page: String, Identifiable {
        case camera, emoji
        var id: Self { self }
    }

    @Environment(AppModel.self) private var model
    let session: String
    /// For the initials; follows what is typed.
    let name: String
    @Binding var picture: ChatEdit.Picture
    var hasCaption = true
    @State private var isChoosing = false
    @State private var chosen: PhotosPickerItem?
    @State private var isTaking = false
    @State private var isEmoji = false
    /// Read and waiting for its round part to be chosen.
    @State private var cropped: CropSource?
    @State private var isUnreadable = false

    var body: some View {
        VStack(spacing: Space.s) {
            Menu {
                Button("Fotoğraf seç", systemImage: "photo.on.rectangle") { isChoosing = true }
                if Camera.isThere { Button("Fotoğraf çek", systemImage: "camera") { isTaking = true } }
                Button("Emoji seç", systemImage: "face.smiling") { isEmoji = true }
                if look != ChatAvatar() {
                    Divider()
                    Button("Kaldır", systemImage: "trash", role: .destructive) { picture = .look(ChatAvatar()) }
                }
            } label: {
                VStack(spacing: Space.m) {
                    face
                    if hasCaption { Text("Fotoğrafı düzenle").font(.rowText).foregroundStyle(Color.accentText) }
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Fotoğrafı düzenle")
            if isUnreadable { Text("Fotoğraf açılamadı").font(.quoteText).foregroundStyle(Color.danger) }
        }
        .frame(maxWidth: .infinity)
        .photosPicker(isPresented: $isChoosing, selection: $chosen, matching: .images)
        .task(id: chosen) { await read() }
        .camera(isPresented: $isTaking) { taken in Task { await crop(taken.jpegData(compressionQuality: 0.9)) } }
        .fullScreenCover(item: $cropped) { source in RoundCrop(image: source.image) { picture = .photo($0) } }
        .sheet(isPresented: $isEmoji) { EmojiSheet(look: emojiLook) }
        .onChange(of: model.chatRequests) { (isChoosing, cropped, isEmoji) = (false, nil, false) }
        #if DEBUG
        .onAppear {
            if Demo.screen == "info-emoji" { isEmoji = true }
            if Demo.screen == "info-crop" { cropped = Demo.picture(1).map(CropSource.init) }
        }
        #endif
    }

    /// What the chat would show now. Nothing is set while there is a new photo, which has no file yet.
    private var look: ChatAvatar? {
        switch picture {
        case .kept: model.store.avatars[session] ?? ChatAvatar()
        case .photo: nil
        case .look(let look): look
        }
    }

    @ViewBuilder private var face: some View {
        if case .photo(let image) = picture {
            Image(uiImage: image).resizable().scaledToFill().frame(width: AvatarSize.info, height: AvatarSize.info).clipShape(.circle)
        } else {
            Avatar(id: session, name: name, look: look, size: AvatarSize.info)
        }
    }

    private var emojiLook: Binding<ChatAvatar> {
        Binding {
            ChatAvatar(emoji: look?.emoji, color: look?.color ?? AvatarColor.index(of: session))
        } set: { picture = .look($0) }
    }

    private func read() async {
        guard let item = chosen else { return }
        let data = try? await item.loadTransferable(type: Data.self)
        if Task.isCancelled { return }
        await crop(data)
        // The same photo may be chosen again.
        chosen = nil
    }

    private func crop(_ data: Data?) async {
        let image = await Task.detached(priority: .userInitiated) { data.flatMap { ImageStore.decode($0, maxPixels: OutgoingPhoto.maxPixels) } }.value
        isUnreadable = image == nil
        cropped = image.map { CropSource(image: UIImage(cgImage: $0)) }
    }
}

private struct CropSource: Identifiable {
    let id = UUID()
    let image: UIImage
}

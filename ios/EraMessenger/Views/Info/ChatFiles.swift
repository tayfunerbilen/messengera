import EraCore
import SwiftUI

/// The newest sounds and documents in the info of a chat, and the way to all of them.
struct FileSection: View {
    let thread: ThreadModel
    private static let count = 5

    var body: some View {
        let files = thread.allFiles
        if !files.isEmpty {
            Section("Dosyalar") {
                ForEach(files.prefix(Self.count)) { KeptFileRow(file: $0) }
                if files.count > Self.count {
                    NavigationLink("Tümünü gör") { AllFilesView(thread: thread) }.foregroundStyle(Color.accentColor)
                }
            }
        }
    }
}

struct AllFilesView: View {
    let thread: ThreadModel

    var body: some View {
        List(thread.allFiles) { KeptFileRow(file: $0) }
            .navigationTitle("Dosyalar")
            .navigationBarTitleDisplayMode(.inline)
    }
}

private struct KeptFileRow: View {
    @Environment(AppModel.self) private var model
    let file: KeptFile

    var body: some View {
        let date = When.short(file.at, now: model.today)
        Group {
            if file.attachment.kind == .audio { SoundRow(sound: file.attachment, date: date) } else { FileRow(file: file.attachment, date: date) }
        }
        .contextMenu {
            ShareFilesButton(files: [file.attachment])
            SaveButtons(files: [file.attachment])
        }
    }
}

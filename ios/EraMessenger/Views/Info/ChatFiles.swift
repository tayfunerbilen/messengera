import EraCore
import SwiftUI

/// A sound or a document of a chat, with the day it came.
struct KeptFileRow: View {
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

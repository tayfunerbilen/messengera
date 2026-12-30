import SwiftUI

/// The calls with one chat, the newest first.
struct ChatCallsView: View {
    @Environment(AppModel.self) private var model
    let session: String

    var body: some View {
        List(model.store.calls.filter { $0.call.sessionId == session }) { row in
            LabeledContent {
                Text(verbatim: When.short(row.call.at, now: model.today)).foregroundStyle(Color.meta)
            } label: {
                Label {
                    Text(verbatim: row.count > 1 ? "\(row.call.detail) (\(row.count))" : row.call.detail)
                } icon: {
                    Image(systemName: row.call.isOutgoing ? "phone.arrow.up.right" : "phone.arrow.down.left")
                }
                .foregroundStyle(row.call.isMissed ? Color.danger : Color(.label))
            }
            .accessibilityElement(children: .combine)
        }
        .onCanvas()
        .navigationTitle("Aramalar")
        .navigationBarTitleDisplayMode(.inline)
    }
}

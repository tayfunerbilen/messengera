import EraCore
import SwiftUI

/// Like Recents on the iPhone: a tap calls, the small i tells more. In a wide window that stands beside the list.
struct CallsView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.horizontalSizeClass) private var width
    /// The chat whose info is open.
    @State private var info: String?
    @State private var column = NavigationSplitViewColumn.sidebar
    @State private var isCalling = false

    var body: some View {
        NavigationSplitView(columnVisibility: .constant(.all), preferredCompactColumn: $column) {
            CallList(info: width == .regular ? info : nil) { info = $0; column = .detail } onNew: { isCalling = true }
                .navigationSplitViewColumnWidth(min: 300, ideal: 340, max: 420)
        } detail: {
            NavigationStack {
                if let info, exists(info) {
                    ChatInfoView(session: info, showsMessage: true).id(info)
                } else {
                    Color(.systemGroupedBackground).ignoresSafeArea()
                }
            }
        }
        .navigationSplitViewStyle(.balanced)
        // The chat may have been deleted on that page.
        .onChange(of: info.map(exists)) { _, exists in if exists == false { info = nil; column = .sidebar } }
        .modifier(NewCallSheet(isPresented: $isCalling))
        #if DEBUG
        .onAppear {
            if Demo.screen == "new-call" { isCalling = true }
            if Demo.screen == "calls-info" { info = model.store.calls.first?.call.sessionId; column = .detail }
        }
        #endif
    }

    private func exists(_ chat: String) -> Bool { model.store.rows.contains { $0.id == chat } }
}

private struct CallList: View {
    @Environment(AppModel.self) private var model
    let info: String?
    let onInfo: (String) -> Void
    let onNew: () -> Void

    var body: some View {
        let calls = model.store.calls
        List {
            ForEach(calls) { CallListRow(row: $0, isFirst: $0.id == calls.first?.id, isInfoOpen: $0.call.sessionId == info, onInfo: onInfo) }
        }
        .listStyle(.plain)
        .overlay {
            if calls.isEmpty {
                ContentUnavailableView {
                    Text("Henüz arama yok").font(.title3.bold())
                } actions: {
                    Button("Yeni arama", action: onNew).fontWeight(.semibold)
                }
            }
        }
        .scrollsToTop(.calls)
        .tabTitle("Aramalar")
        .toolbar(removing: .sidebarToggle)
        .toolbar { ToolbarItem(placement: .primaryAction) { Button("Yeni arama", systemImage: "phone.badge.plus", action: onNew) } }
    }
}

private struct CallListRow: View {
    @Environment(AppModel.self) private var model
    let row: CallRow
    let isFirst: Bool
    let isInfoOpen: Bool
    let onInfo: (String) -> Void

    var body: some View {
        // Not inside the button that calls: a row may only have one that fills it.
        Button(action: call) { CallRowView(row: row) }
            .buttonStyle(RowButtonStyle())
            .disabled(!row.canCall)
            .overlay(alignment: .trailing) {
                Button("Bilgi", systemImage: "info.circle") { onInfo(row.call.sessionId) }
                    .labelStyle(.iconOnly).font(.title3).dynamicTypeSize(...DynamicTypeSize.xxxLarge).foregroundStyle(.tint)
                    .frame(width: Hit.min, alignment: .trailing).frame(maxHeight: .infinity)
                    .contentShape(.rect)
                    .buttonStyle(.borderless)
                    .accessibilityHidden(true)
            }
            .accessibilityElement(children: .combine)
            .accessibilityAction(named: "Bilgi") { onInfo(row.call.sessionId) }
            .rowInsets(vertical: CallRowView.margin)
            .listRowBackground(isInfoOpen ? Color(.tertiarySystemFill) : nil)
            .listRowSeparator(isFirst ? .hidden : .automatic, edges: .top)
            .alignmentGuide(.listRowSeparatorLeading) { _ in AvatarSize.call + Space.l }
            .swipeActions { Button("Sil", systemImage: "trash.fill", role: .destructive, action: remove) }
            .contextMenu {
                if row.canCall { Button("Ara", systemImage: "phone", action: call) }
                Button("Mesaj", systemImage: "message") { model.open(session: row.call.sessionId) }
                Divider()
                Button("Sil", systemImage: "trash", role: .destructive, action: remove)
            }
    }

    private func call() { model.call(row.call.sessionId, about: row.call.requestId) }
    private func remove() { model.store.update { $0.removeCalls(row.ids) } }
}

/// The whole row answers the finger, as in every list of the iPhone.
private struct RowButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .contentShape(.rect)
            .background { if configuration.isPressed { Color(.systemFill).padding(.horizontal, -100).padding(.vertical, -CallRowView.margin) } }
    }
}

private struct CallRowView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dynamicTypeSize) private var typeSize
    let row: CallRow

    /// Above and below.
    static let margin: CGFloat = 9

    var body: some View {
        let isLarge = typeSize.isAccessibilitySize, color = row.call.isMissed ? Color.danger : .meta
        let line = isLarge ? AnyLayout(VStackLayout(alignment: .leading, spacing: Space.xs)) : AnyLayout(HStackLayout(spacing: Space.m))
        HStack(alignment: isLarge ? .top : .center, spacing: Space.l) {
            Avatar(id: row.call.sessionId, name: row.name, size: AvatarSize.call)
            line {
                VStack(alignment: .leading, spacing: Space.xs) {
                    Text(verbatim: row.count > 1 ? "\(row.name) (\(row.count))" : row.name)
                        .font(.rowTitle).lineLimit(isLarge ? 3 : 1)
                        .foregroundStyle(row.call.isMissed ? Color.danger : Color(.label))
                    HStack(spacing: 5) {
                        Image(systemName: row.call.isOutgoing ? "phone.arrow.up.right.fill" : "phone.arrow.down.left.fill").imageScale(.small).accessibilityHidden(true)
                        Text(verbatim: row.call.detail)
                    }
                    .font(.rowText).foregroundStyle(color)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                Text(verbatim: When.short(row.call.at, now: model.today)).font(.rowText).foregroundStyle(Color.meta)
            }
        }
        // For the button that tells more.
        .padding(.trailing, 38)
    }
}

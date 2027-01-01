import EraCore
import SwiftUI

/// With which model and how hard Claude works in this chat, and the way to change it while the chat goes on.
struct TuningSection: View {
    @Environment(AppModel.self) private var model
    let thread: ThreadModel
    /// Chosen a moment ago; the Mac has not said that it knows.
    @State private var asked: Tuning?

    var body: some View {
        if thread.tuning != nil || thread.nextTuning != nil {
            let waits = thread.nextTuning, shown = (thread.tuning ?? Tuning()).with(waits).with(asked), choice = shown.model.flatMap { model.models?.choice($0) }
            Section {
                if let name = shown.model {
                    let row = InfoRow(title: "Model", symbol: "cpu", value: Tuning.title(ofModel: name, in: model.models), hasMenu: model.models != nil)
                    if let options = model.models { ModelMenu(options: options, model: name) { ask(Tuning(model: $0.id)) } row: { row } } else { row }
                }
                if let choice, !choice.efforts.isEmpty {
                    // Not every model has the level of the last one.
                    let effort = shown.effort.flatMap { choice.efforts.contains($0) ? $0 : nil }
                    EffortMenu(levels: choice.efforts, effort: effort) { ask(Tuning(effort: $0)) } row: {
                        InfoRow(title: "Effort", symbol: "gauge.with.dots.needle.67percent", value: effort.map(Tuning.title(ofEffort:)) ?? String(localized: "Default"), hasMenu: true)
                    }
                }
                if model.models?.hasUltracode == true, choice?.efforts.isEmpty != true {
                    Toggle(isOn: Binding { shown.ultracode == true } set: { ask(Tuning(ultracode: $0)) }) { InfoLabel(title: "Ultracode", symbol: "sparkles", color: shown.ultracode == true ? .ultracode : nil) }
                        .tint(Color.ultracode)
                }
            } footer: {
                Text(verbatim: note(waits: waits, isUltracode: shown.ultracode == true)).foregroundStyle(Color.meta)
            }
            .foregroundStyle(Color(.label))
            .disabled(!model.link.isMacReachable || thread.status.isOff)
            .task(id: model.link.isMacReachable) { if model.link.isMacReachable { model.askModels() } }
            .onChange(of: [thread.tuning, thread.nextTuning]) { asked = nil }
            .task(id: asked) {
                guard asked != nil, (try? await Task.sleep(for: .seconds(8))) != nil else { return }
                asked = nil
            }
        }
    }

    private func ask(_ wish: Tuning) {
        asked = (asked ?? Tuning()).with(wish)
        model.tune(wish, of: thread.id)
    }

    private func note(waits: Tuning?, isUltracode: Bool) -> String {
        if waits != nil {
            return thread.status.isInTurn ? String(localized: "Claude switches when it's done with its current work.") : thread.status.isOnline ? String(localized: "Changing…") : String(localized: "Changes when the chat is opened again.")
        }
        return isUltracode ? Tuning.ultracodeMeaning : String(localized: "Only for this chat.")
    }
}

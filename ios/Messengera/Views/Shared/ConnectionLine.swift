import SwiftUI

/// Above the first chat, only while something is wrong.
struct ConnectionLine: View {
    let problem: ConnectionProblem

    var body: some View {
        HStack(spacing: Space.m) {
            if problem == .connecting { ProgressView().controlSize(.small) }
            Text(problem == .connecting ? "Connecting…" : problem == .noNetwork ? "No internet" : "Mac offline")
        }
        .font(.rowText)
        .foregroundStyle(Color.meta)
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .combine)
    }
}

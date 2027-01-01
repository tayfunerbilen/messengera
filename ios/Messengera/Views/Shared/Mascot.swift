import SwiftUI

/// The bubble of the icon, alive: two eyes and a nose, which are also the three bars of a voice and the three dots of somebody who is writing.
/// `size` is the bubble itself; when it jumps or rings it goes past its frame.
struct Mascot: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var mood = MascotMood.idle
    var size: CGFloat
    /// Of the voice that is heard, from 0 to 1. Read for every picture and not before.
    var loudness: @MainActor () -> Float = { 0 }
    @State private var motion = MascotMotion()

    var body: some View {
        Group {
            if reduceMotion {
                MascotDrawing(pose: .still(mood), rings: [], isLarge: isLarge).id(mood).transition(.opacity).animation(.fade, value: mood)
            } else {
                // Small ones move little, and a chat scrolls while they do.
                TimelineView(.animation(minimumInterval: isLarge ? 1 / 60 : 1 / 30)) { c in
                    let now = c.date.timeIntervalSinceReferenceDate, pose = motion.pose(mood, at: now, loudness: Double(loudness()))
                    MascotDrawing(pose: pose, rings: motion.rings(at: now), isLarge: isLarge)
                }
            }
        }
        .frame(width: size * MascotDrawing.canvas / MascotDrawing.body, height: size * MascotDrawing.canvas / MascotDrawing.body)
        .frame(width: size, height: size)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private var isLarge: Bool { size >= 64 }
}

/// Above the title of a screen on which there is nothing else.
struct MascotTitle: View {
    @Environment(\.verticalSizeClass) private var height
    let title: Text
    var mood = MascotMood.idle

    var body: some View {
        // Beside a keyboard on its side the words need the room.
        let isLow = height == .compact
        VStack(spacing: isLow ? Space.m : Space.xxl) {
            Mascot(mood: mood, size: isLow ? MascotSize.small : MascotSize.empty)
            title.font(.title3.bold())
        }
    }
}

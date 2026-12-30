import SwiftUI

extension AgentText {
    static func styled(_ text: String) -> AttributedString { coloured(parsed(text)) }

    /// What the user wrote themselves: only the addresses can be tapped.
    static func linked(_ text: String) -> AttributedString { coloured(addresses(text)) }

    private static func coloured(_ text: AttributedString) -> AttributedString {
        var out = text
        for run in text.runs {
            if run.link != nil {
                out[run.range].foregroundColor = .accentColor
                out[run.range].underlineStyle = .single
            }
            // Shows where the code begins and ends, as the marks did.
            if run.inlinePresentationIntent?.contains(.code) == true, run.presentationIntent == nil { out[run.range].backgroundColor = .gray.opacity(0.2) }
        }
        return out
    }
}

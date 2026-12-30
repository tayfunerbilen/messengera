import SwiftUI

extension AgentText {
    static func styled(_ text: String) -> AttributedString { joined(styledParts(text).map(\.text)) }

    static func styledParts(_ text: String) -> [Part] {
        parts(text).map { part in
            var p = part
            if part.isCode {
                let code = String(part.text.characters)
                p.text = CodeText.styled(code, CodeText.language(part.language) ?? CodeText.guess(code))
                    .mergingAttributes(part.text.runs.first?.attributes ?? AttributeContainer())
            } else {
                p.text = coloured(part.text)
            }
            return p
        }
    }

    /// What the user wrote themselves: only the addresses can be tapped.
    static func linked(_ text: String) -> AttributedString { coloured(addresses(text)) }

    private static func coloured(_ text: AttributedString) -> AttributedString {
        var out = text
        for run in text.runs {
            if run.link != nil {
                out[run.range].foregroundColor = .accentText
                out[run.range].underlineStyle = .single
            }
            // Shows where the code begins and ends, as the marks did.
            if run.inlinePresentationIntent?.contains(.code) == true, run.presentationIntent == nil {
                out[run.range].backgroundColor = .gray.opacity(0.2)
                if run.link == nil { out[run.range].foregroundColor = .codeKeyword }
            }
        }
        return out
    }
}

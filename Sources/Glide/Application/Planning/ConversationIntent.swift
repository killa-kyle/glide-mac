import Foundation

/// Literal commands can be reviewed offline even when Foundation Models is loading.
/// Bind the entire displayed name, never a substring or a generated recipient.
struct ConversationIntent: Equatable {
    let header: String
    let body: String

    init?(goal: String, header: String, windowTitle: String) {
        let name = String(header.prefix { $0 != "," }).trimmingCharacters(in: .whitespaces)
        // The AX header may include a location. Require independent confirmation
        // from the document title, and show the complete title at review.
        guard !name.isEmpty, !header.contains(where: { $0.isNewline }),
              !windowTitle.contains(where: { ",&+".contains($0) || $0.isNewline }),
              !windowTitle.localizedCaseInsensitiveContains(" and "),
              windowTitle == name || windowTitle.hasPrefix(name + " "),
              header == name || header.range(of: #", [^,]+, [A-Z]{2}$"#, options: .regularExpression)?.lowerBound == header.firstIndex(of: ","),
              goal.range(of: #"(?i)\b(draft|unsent|unsaved|do not send|don['’]t send|never send|not yet)\b"#, options: .regularExpression) == nil else { return nil }
        let prefix = #"(?i)^(?:please\s+)?(?:text|message|send a (?:text|message) to)\s+"#
        let separator = #"(?:\s+(?:that|saying)\s+|\s*[:,]\s*|\s+(?=["“]))"#
        let pattern = prefix + NSRegularExpression.escapedPattern(for: name) + separator
        guard let start = goal.range(of: pattern, options: .regularExpression) else { return nil }
        var text = goal[start.upperBound...].trimmingCharacters(in: .whitespaces)
        if text.first == "“" || text.first == "\"" {
            let closing: Character = text.first == "“" ? "”" : "\""
            guard text.count >= 2, text.dropFirst().firstIndex(of: closing) == text.index(before: text.endIndex) else { return nil }
            text = String(text.dropFirst().dropLast())
        }
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, text.count <= 800,
              !text.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains) else { return nil }
        self.header = windowTitle
        self.body = text
    }
}

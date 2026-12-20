import SwiftUI
import AppKit

/// Render only assistant replies. The underlying message stays intact for
/// copying, history and follow-up turns. No remote resources are loaded.
enum ReplyMarkdown {
    private struct Span {
        var text: String
        var font: NSFont
        var link: URL?
        var strike: Bool
    }

    private static func spans(_ source: String, size: CGFloat) -> [Span] {
        var spans: [Span] = []
        var fence: String?
        let base = NSFont.systemFont(ofSize: size)
        let mono = NSFont.monospacedSystemFont(ofSize: size * 0.91, weight: .regular)
        let lines = source.components(separatedBy: "\n")
        for (index, raw) in lines.enumerated() {
            let trimmed = raw.trimmingCharacters(in: .whitespaces)
            if let marker = fence {
                if trimmed == marker { fence = nil; continue }
            } else if trimmed.hasPrefix("```") || trimmed.hasPrefix("~~~") {
                let marker = String(trimmed.prefix(3))
                if lines[(index + 1)...].contains(where: { $0.trimmingCharacters(in: .whitespaces) == marker }) {
                    fence = marker
                    continue
                }
            }
            if !spans.isEmpty { spans.append(Span(text: "\n", font: base, strike: false)) }
            if fence != nil {
                spans.append(Span(text: raw, font: mono, strike: false))
                continue
            }
            var line = raw
            var scale: CGFloat = 1
            let marks = line.prefix { $0 == "#" }.count
            if (1...6).contains(marks), line.dropFirst(marks).first == " " {
                line.removeFirst(marks + 1)
                scale = marks == 1 ? 1.24 : marks == 2 ? 1.14 : 1.06
            } else if ["- ", "* ", "+ "].contains(String(trimmed.prefix(2))) {
                line = String(raw.prefix(while: { $0.isWhitespace })) + "•  " + trimmed.dropFirst(2)
            } else if line.hasPrefix("> ") {
                line = "│  " + line.dropFirst(2)
            }
            let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
            guard !line.isEmpty, let parsed = try? AttributedString(markdown: line, options: options), !parsed.characters.isEmpty else {
                spans.append(Span(text: line, font: base, strike: false))
                continue
            }
            for run in parsed.runs {
                let intent = run.inlinePresentationIntent ?? []
                let strong = scale > 1 || intent.contains(.stronglyEmphasized)
                var font = intent.contains(.code) ? mono : NSFont.systemFont(ofSize: size * scale, weight: strong ? .semibold : .regular)
                if intent.contains(.emphasized) {
                    font = NSFontManager.shared.convert(font, toHaveTrait: .italicFontMask)
                }
                let url = run.link.flatMap { ["https","http"].contains($0.scheme?.lowercased() ?? "") ? $0 : nil }
                spans.append(Span(text: String(parsed.characters[run.range]), font: font, link: url,
                                  strike: intent.contains(.strikethrough)))
            }
        }
        return spans
    }

    static func text(_ source: String, size: CGFloat = 15) -> AttributedString {
        var result = AttributedString()
        for span in spans(source, size: size) {
            var part = AttributedString(span.text)
            part.font = Font(span.font)
            part.link = span.link
            if span.strike { part.strikethroughStyle = .single }
            result.append(part)
        }
        return result
    }

    static func bubble(_ source: String) -> NSAttributedString {
        let result = NSMutableAttributedString()
        for span in spans(source, size: 20) {
            var attrs: [NSAttributedString.Key: Any] = [.font: span.font, .foregroundColor: NSColor.white]
            if span.strike { attrs[.strikethroughStyle] = NSUnderlineStyle.single.rawValue }
            result.append(NSAttributedString(string: span.text, attributes: attrs))
        }
        return result
    }
}

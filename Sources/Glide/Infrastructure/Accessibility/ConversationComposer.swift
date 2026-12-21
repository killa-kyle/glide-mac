import AppKit

extension DesktopWindow {
    // Some native empty editors return AXError.noValue. A timeout, a masked
    // value or a missing character count is never evidence of an empty field.
    func editorText(_ node: AXUIElement) -> String? {
        var raw: CFTypeRef?
        let result = AXUIElementCopyAttributeValue(node, kAXValueAttribute as CFString, &raw)
        if result == .success { return raw as? String }
        guard result == .noValue,
              attr(node, kAXNumberOfCharactersAttribute) as? Int == 0,
              attr(node, kAXSubroleAttribute) as? String != "AXSecureTextField" else { return nil }
        return ""
    }
}

extension TaskScreen {
    @MainActor struct Composer {
        let field: Control
        let title: Control
        let index: Int

        func same(as other: Composer?) -> Bool {
            guard let other else { return false }
            return field.owner === other.field.owner && title.label == other.title.label &&
                CFEqual(field.node, other.field.node) && CFEqual(title.node, other.title.node)
        }

        func validate(text: String) throws {
            let app = field.owner
            try app.validate()
            try app.checkOverlay()
            guard app.menuSheet == nil, app.owner.isActive,
                  GlideAccessibility.isFrontDocument(app.window, in: app.root),
                  try app.title() == field.title,
                  app.strings(title.node).first(where: { !$0.isEmpty }) == title.label,
                  let focused = app.attr(app.root, kAXFocusedUIElementAttribute),
                  CFEqual(focused, field.node),
                  app.attr(field.node, kAXFocusedAttribute) as? Bool == true,
                  app.editorText(field.node) == text else {
                throw Problem("The conversation or draft changed. Nothing was submitted.")
            }
        }

        // Never issue Return globally or retry a send. A cleared editor alone
        // cannot establish that the text appeared in the conversation.
        func submit(_ body: String, ticket: GlideInterruption.Ticket) async throws -> String {
            let app = field.owner
            let command = try app.menuItem(["Edit", "Send Message"])
            guard app.attr(command, kAXIdentifierAttribute) as? String == "send_message" else {
                throw Problem("Your draft is ready. Send it in the conversation.")
            }
            let before = try TaskScreen([app])
            try validate(text: body)
            try ticket.check()
            try app.activate(command)
            for _ in 0..<12 {
                try await Task.sleep(for: .milliseconds(120))
                guard (try? validate(text: "")) != nil else { continue }
                let after = try TaskScreen([app])
                if after.occurrences(of: body) > before.occurrences(of: body) {
                    return "Your message appeared in the conversation with " + title.label + "."
                }
            }
            return "I pressed Send once. Check the conversation for confirmation."
        }
    }

    private func occurrences(of body: String) -> Int {
        (staticLines + controls.filter { $0.verb == "press" }.map(\.label))
            .filter { $0 == body }.count
    }

    var composer: Composer? {
        let fields = controls.indices.filter {
            let c = controls[$0]
            return c.verb == "fill" && c.owner.attr(c.node, kAXIdentifierAttribute) as? String == "messageBodyField"
        }
        guard fields.count == 1, let i = fields.first else { return nil }
        let field = controls[i]
        let headers = controls.filter {
            $0.owner === field.owner && $0.verb == "press" &&
                $0.owner.attr($0.node, kAXIdentifierAttribute) as? String == "ConversationTitle"
        }
        guard headers.count == 1, let header = headers.first else { return nil }
        return Composer(field: field, title: header, index: i + 1)
    }
}

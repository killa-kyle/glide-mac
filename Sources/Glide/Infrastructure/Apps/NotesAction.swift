import AppKit

struct NotesAction {
    let text:String
    init?(_ instruction:String) throws {
        if ["create a new note","new note","create a note","make a new note"].contains(Conversation.phrase(instruction)) {
            text = ""
            return
        }
        guard let body = TaskGrounding.match(instruction,#"^(?:please )?(?:write|type|jot down|create a note saying)\s+(.+)$"#)?.first else {return nil}
        let literal = TaskGrounding.match(body,#"^["“]([^"”]+)["”][.!]?$"#)?.first
        text = literal ?? (Conversation.phrase(body) == "something" ? "A quick note from Glide." : body)
        guard text.count <= 200, !text.trimmingCharacters(in:.whitespaces).isEmpty,
              !text.unicodeScalars.contains(where:CharacterSet.controlCharacters.contains) else {
            throw Problem("Use one line of up to 200 characters for a new note.")
        }
    }
    @MainActor func save() async throws {
        try Task.checkCancellation()
        let app = try await NSWorkspace.shared.openApplication(at:URL(fileURLWithPath:"/System/Applications/Notes.app"),configuration:.init())
        guard app.bundleIdentifier == "com.apple.Notes", app.bundleURL?.resolvingSymlinksInPath().path == "/System/Applications/Notes.app" else {throw Problem("Couldn’t open Apple Notes.")}
        for _ in 0..<30 {
            try Task.checkCancellation()
            if let window = try? DesktopWindow(app), let button = try newButton(window) {
                try await create(in:window,button:button)
                return
            }
            try await Task.sleep(for:.milliseconds(100))
        }
        throw Problem("Couldn’t find New Note. Bring the Notes window forward.")
    }
    @MainActor private func newButton(_ window:DesktopWindow) throws -> AXUIElement? {
        let buttons = try window.find(["AXButton"]).filter {window.strings($0).contains("New Note")}
        return buttons.count == 1 ? buttons.first : nil
    }
    @MainActor private func blankEditor(_ window:DesktopWindow) throws -> AXUIElement? {
        guard let button = try newButton(window), window.attr(button,kAXEnabledAttribute) as? Bool == false,
              let editor = window.attr(window.root,kAXFocusedUIElementAttribute),
              CFGetTypeID(editor) == AXUIElementGetTypeID() else {return nil}
        let node = editor as! AXUIElement
        guard window.attr(node,kAXIdentifierAttribute) as? String == "Note Body Text View",
              window.attr(node,kAXRoleAttribute) as? String == "AXTextArea",
              window.attr(node,kAXNumberOfCharactersAttribute) as? Int == 0,
              try window.find(["AXTextArea"]).contains(where:{CFEqual($0,node)}) else {return nil}
        return node
    }
    @MainActor private func create(in window:DesktopWindow,button:AXUIElement) async throws {
        if window.attr(button,kAXEnabledAttribute) as? Bool == true {
            try window.activate(button)
        }
        for _ in 0..<18 {
            try await Task.sleep(for:.milliseconds(120))
            guard let editor = try blankEditor(window) else {continue}
            if text.isEmpty {return}
            try window.validate()
            guard window.attr(editor,kAXNumberOfCharactersAttribute) as? Int == 0,
                  AXUIElementSetAttributeValue(editor,kAXValueAttribute as CFString,text as CFString) == .success else {
                throw Problem("Couldn’t type in the blank note. Check Notes.")
            }
            for _ in 0..<12 {
                try await Task.sleep(for:.milliseconds(120))
                try window.validate()
                if window.attr(editor,kAXValueAttribute) as? String == text {return}
            }
            break
        }
        throw Problem("Couldn’t verify the new note. Check Notes before retrying.")
    }
}

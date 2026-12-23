import AppKit
import UniformTypeIdentifiers

extension MacAgentHost.UIAction {
    var requestsSave: Bool {
        if type == "menu" {
            guard let label = path?.last?.lowercased() else { return false }
            return ["save", "save…", "save..."].contains(label)
        }
        guard type == "key", let key,
              let stroke = KeyStroke(((modifiers ?? []) + [key]).joined(separator: "+")) else { return false }
        return stroke.code == 1 && stroke.flags == .maskCommand
    }
}

extension MacAgentHost {
    /// Only check the document attached to the window receiving the save.
    /// Never resolve a path from model output or return file contents.
    func documentURL(_ target: ResolvedWindow) -> URL? {
        documentURL(window: target.window)
    }

    func documentURL(window: AXUIElement) -> URL? {
        let raw = GlideAccessibility.attribute(window, kAXDocumentAttribute)
        guard let url = (raw as? URL) ?? (raw as? String).flatMap({ URL(string: $0) }),
              url.isFileURL, (url.host ?? "").isEmpty else { return nil }
        return url.standardizedFileURL
    }

    // A posted key event is not a receipt. Native text views can still be
    // processing the insertion when a following Save reaches their menu.
    func awaitEditorCommit(_ inserted: String, in target: ResolvedWindow, document: URL,
                           ticket: GlideInterruption.Ticket) async throws {
        guard let raw = GlideAccessibility.attribute(target.root, kAXFocusedUIElementAttribute),
              CFGetTypeID(raw) == AXUIElementGetTypeID() else {
            throw Problem("The editor stopped responding before Save.")
        }
        let field = raw as! AXUIElement
        guard GlideAccessibility.attribute(field, kAXRoleAttribute) as? String == "AXTextArea",
              GlideAccessibility.attribute(field, kAXSubroleAttribute) as? String != "AXSecureTextField" else { return }
        let expected = inserted.replacingOccurrences(of: "\r\n", with: "\n")
        var previous: String?
        for _ in 0..<10 {
            try await Task.sleep(for: .milliseconds(70))
            try checkAccess(ticket)
            guard target.app.isActive, target.hasKeyboardFocus,
                  documentURL(target) == document, focusedSheet(target) == nil,
                  let focused = GlideAccessibility.attribute(target.root, kAXFocusedUIElementAttribute),
                  CFEqual(focused, field) else {
                throw Problem("The document changed before Save. Check where the edit landed.")
            }
            guard let value = GlideAccessibility.attribute(field, kAXValueAttribute) as? String else { continue }
            if previous == value && value.replacingOccurrences(of: "\r\n", with: "\n").contains(expected) {
                try checkAccess(ticket)
                return
            }
            previous = value
        }
        throw Problem("I couldn’t verify the new text in the editor, so I held off on saving.")
    }

    func editorSelection(_ field: AXUIElement) -> NSRange? {
        guard let value = GlideAccessibility.attribute(field, kAXSelectedTextRangeAttribute),
              CFGetTypeID(value) == AXValueGetTypeID() else { return nil }
        var range = CFRange()
        guard AXValueGetValue(value as! AXValue, .cfRange, &range),
              range.location >= 0, range.length >= 0 else { return nil }
        return NSRange(location: range.location, length: range.length)
    }

    func focusedEditor(_ target: ResolvedWindow) -> AXUIElement? {
        guard target.hasKeyboardFocus,
              let raw = GlideAccessibility.attribute(target.root, kAXFocusedUIElementAttribute),
              CFGetTypeID(raw) == AXUIElementGetTypeID() else { return nil }
        let field = raw as! AXUIElement
        guard GlideAccessibility.attribute(field, kAXRoleAttribute) as? String == "AXTextArea",
              GlideAccessibility.attribute(field, kAXSubroleAttribute) as? String != "AXSecureTextField",
              let window = GlideAccessibility.attribute(field, kAXWindowAttribute), CFEqual(window, target.window)
        else { return nil }
        return field
    }

    func canCompareText(_ document: URL, size: Int) -> Bool {
        size <= 1_048_576 && UTType(filenameExtension: document.pathExtension)?.conforms(to: .plainText) == true
    }

    func rememberEditor(_ target: ResolvedWindow, value: String? = nil) {
        guard editBaselines.count < 4, let document = documentURL(target) else { return }
        let key = EditKey(pid: target.app.processIdentifier, window: target.windowID, document: document)
        guard editBaselines[key] == nil, let field = focusedEditor(target),
              let text = value ?? (GlideAccessibility.attribute(field, kAXValueAttribute) as? String),
              text.utf8.count <= 1_048_576 else { return }
        editBaselines[key] = text
    }

    func editSummary(_ target: ResolvedWindow, value: String) -> String {
        guard let doc = documentURL(target), value.utf8.count <= 1_048_576,
              let original = editBaselines[EditKey(pid: target.app.processIdentifier, window: target.windowID, document: doc)],
              original != value else { return "" }
        let span = GlideEditSpan(original: original, current: value)
        var change = "Net change since first editor observation (UTF-16): original length \(span.originalLength), changed span \(span.offset)+\(span.removed) now length \(span.inserted). "
        if !original.isEmpty && span.removed == span.originalLength {
            change += "No unchanged prefix or suffix remains. "
        }
        return change
    }

    // Only echo text the agent just entered, never unrelated editor contents.
    func editorSummary(_ target: ResolvedWindow, inserted: String, document: URL) -> String? {
        guard documentURL(target) == document, let field = focusedEditor(target),
              let value = GlideAccessibility.attribute(field, kAXValueAttribute) as? String else { return nil }
        let typed = GlideTextReadback(editor: inserted, inserted: inserted)
        let check = GlideTextReadback(editor: value, inserted: inserted)
        let excerpt = check.matchesInsertion ? "Submitted text matches editor (untrusted): " + String(value.prefix(500))
            : "Editor differs from the last insertion. Verify the full document if replacing."
        let change = editSummary(target, value: value)
        return change + "Saved \(document.lastPathComponent) in place (verified on disk). Last insertion: \(typed.lineCount) lines, \(typed.characterCount) characters. Post-save editor: \(check.lineCount) lines, \(check.characterCount) characters. Check requested structure and order. " + excerpt
    }

    func saveReceipt(for target: ResolvedWindow, document: URL, expectingText: Bool) -> GlideEffectReceipt {
        let id = "\(target.app.processIdentifier):\(target.windowID):\(document.path)"
        let pending = GlideEffectReceipt.pending(target: id, reason:
            "I couldn’t confirm the save in \(document.lastPathComponent). Check the open document and its saved contents before repeating any edits.")
        guard target.windowID != 0, GlideAccessibility.windowID(for: target.window) == target.windowID,
              documentURL(target) == document,
              focusedSheet(target) == nil,
              GlideAccessibility.attribute(target.window, "AXDocumentEdited") as? Bool != true,
              let info = try? document.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
              info.isRegularFile == true, let size = info.fileSize else { return pending }
        if expectingText && size == 0 { return pending }

        // Check the actual saved bytes against the live editor, including when
        // AXDocumentEdited is missing. No path or contents go to the provider.
        if canCompareText(document, size: size), expectingText || focusedEditor(target) != nil {
            guard let field = focusedEditor(target),
                  let live = GlideAccessibility.attribute(field, kAXValueAttribute) as? String,
                  let file = try? FileHandle(forReadingFrom: document) else { return pending }
            defer { try? file.close() }
            let data = (try? file.read(upToCount: 1_048_577)) ?? Data()
            guard data.count == size, let saved = String(data: data, encoding: .utf8),
                  GlideTextReadback(editor: live, inserted: live, saved: saved).matchesStorage == true
            else { return pending }
        }
        return .verified(target: id)
    }
}

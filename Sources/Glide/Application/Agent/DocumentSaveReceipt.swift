import AppKit

extension MacAgentHost.UIAction {
    var requestsSave: Bool {
        if type == "menu" { return path?.last?.lowercased() == "save" }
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
        if target.app.bundleURL?.path == "/System/Applications/TextEdit.app",
           document.pathExtension.lowercased() == "txt", size <= 1_048_576 {
            guard target.hasKeyboardFocus,
                  let raw = GlideAccessibility.attribute(target.root, kAXFocusedUIElementAttribute),
                  CFGetTypeID(raw) == AXUIElementGetTypeID() else { return pending }
            let field = raw as! AXUIElement
            guard GlideAccessibility.attribute(field, kAXRoleAttribute) as? String == "AXTextArea",
                  GlideAccessibility.attribute(field, kAXSubroleAttribute) as? String != "AXSecureTextField",
                  let live = GlideAccessibility.attribute(field, kAXValueAttribute) as? String,
                  let file = try? FileHandle(forReadingFrom: document) else { return pending }
            defer { try? file.close() }
            let data = (try? file.read(upToCount: 1_048_577)) ?? Data()
            guard data.count == size, let saved = String(data: data, encoding: .utf8),
                  saved.replacingOccurrences(of: "\r\n", with: "\n") == live.replacingOccurrences(of: "\r\n", with: "\n")
            else { return pending }
        }
        return .verified(target: id)
    }
}

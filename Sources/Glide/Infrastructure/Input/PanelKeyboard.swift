import AppKit

/// Only foreground system panel navigation uses this route. Never replay a
/// process event, type text globally, or send a key to an inactive sibling.
@MainActor enum PanelKeyboard {
    static func send(_ code:CGKeyCode, flags:CGEventFlags, field:AXUIElement,
                     sheet:AXUIElement, app:NSRunningApplication, root:AXUIElement,
                     document:AXUIElement, ticket:GlideInterruption.Ticket) throws {
        try Task.checkCancellation()
        guard let path = GlideAccessibility.panelPath(in:root,document:document),
              CFEqual(path.field,field), CFEqual(path.sheet,sheet),
              let front = GlideAccessibility.attribute(root,kAXFocusedWindowAttribute),
              CFEqual(front,sheet),
              let role = GlideAccessibility.attribute(field,kAXRoleAttribute) as? String,
              ["AXTextField","AXComboBox"].contains(role),
              (code == 5 && flags == [.maskCommand,.maskShift] ||
               [36,44].contains(code) && flags.isEmpty && !path.ancestors.isEmpty),
              app.isActive, NSWorkspace.shared.frontmostApplication?.processIdentifier == app.processIdentifier,
              let down = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: true),
              let up = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: false) else {
            throw Problem("Dialog focus changed. Inspect the active panel before continuing.")
        }
        for event in [down, up] {
            event.flags = flags
            event.setIntegerValueField(.eventSourceUserData, value: VirtualInput.tag)
        }
        try ticket.post {
            EventDestination.desktop.send(down)
            EventDestination.desktop.send(up)
        }
    }

    // A value change alone does not trigger native directory completion.
    static func enterDirectory(_ text:String,field:AXUIElement,sheet:AXUIElement,app:NSRunningApplication,
                               root:AXUIElement,document:AXUIElement,ticket:GlideInterruption.Ticket) async throws {
        try ticket.check()
        guard app.isActive, let path = GlideAccessibility.panelPath(in:root,document:document),
              !path.ancestors.isEmpty, CFEqual(path.sheet,sheet),CFEqual(path.field,field),
              let front = GlideAccessibility.attribute(root,kAXFocusedWindowAttribute), CFEqual(front,sheet)
        else {throw Problem("Panel changed.")}
        let prefix = text.hasSuffix("/") ? String(text.dropLast()) : text
        guard AXUIElementSetAttributeValue(field, kAXValueAttribute as CFString, prefix as CFString) == .success,
              GlideAccessibility.attribute(field, kAXValueAttribute) as? String == prefix else {
            throw Problem("The nested field did not accept the folder path. Reinspect before continuing.")
        }
        var range = CFRange(location: prefix.utf16.count, length: 0)
        guard let caret = AXValueCreate(.cfRange, &range),
              AXUIElementSetAttributeValue(field, kAXSelectedTextRangeAttribute as CFString, caret) == .success else {
            throw Problem("Folder field selection changed. Verify the path before continuing.")
        }
        try send(44,flags:[],field:field,sheet:sheet,app:app,root:root,document:document,ticket:ticket)
        try await Task.sleep(for: .milliseconds(500))
        guard (GlideAccessibility.attribute(field, kAXValueAttribute) as? String) == prefix + "/" else {
            throw Problem("Folder completion changed the entered path. Inspect the selected location.")
        }
    }
}

import AppKit

struct SystemShortcut {
    let key:SymbolicKey
    var query:String?
    var review:String {
        if let query {return "Search this Mac in Spotlight for “"+query+"”. Leave the results open."}
        return "Use the macOS shortcut for "+key.name+"."
    }
    static func parse(_ text:String) throws -> Self? {
        let match = TaskGrounding.match
        let request = text.trimmingCharacters(in:.whitespacesAndNewlines)
        if let parts = match(request,#"^(?:please )?(?:search (?:my mac|this mac|spotlight) for|find in spotlight|spotlight search for) (.+)$"#) {
            guard parts[0].rangeOfCharacter(from:.controlCharacters) == nil else {throw Problem("Use a single search phrase.")}
            return Self(key:.spotlight,query:parts[0])
        }
        if let parts = match(request,#"^(?:please )?(?:open|show) (spotlight|mission control|desktop|the desktop|character viewer)[.!]?$"#) {
            let name = parts[0].lowercased()
            return Self(key:name.hasSuffix("desktop") ? .show_desktop : name == "mission control" ? .mission_control : name == "character viewer" ? .character_viewer : .spotlight)
        }
        guard let parts = match(request,#"^hotkey ([A-Za-z_ ]+)$"#) else {
            if match(request,#"(?:^|[;\n]\s*)hotkey\b"#) != nil {throw Problem("Release held inputs and run the system shortcut separately.")}
            return nil
        }
        let name = parts[0].lowercased().replacingOccurrences(of:"_",with:" ")
        guard let key = SymbolicKey.allCases.first(where:{$0.name == name}) else {throw Problem("Unknown macOS shortcut.")}
        return Self(key:key)
    }

    func binding() throws -> SymbolicKey.Binding {
        do {return try key.resolve()}
        catch SymbolicKey.Failure.disabled {throw Problem("Enable "+key.name+" in System Settings → Keyboard → Keyboard Shortcuts.")}
        catch SymbolicKey.Failure.unassigned {throw Problem("Assign "+key.name+" in System Settings → Keyboard → Keyboard Shortcuts.")}
        catch {throw Problem("Couldn’t read the macOS shortcut for "+key.name+".")}
    }

    @MainActor func run(expected:SymbolicKey.Binding) async throws -> String {
        try Task.checkCancellation()
        guard AXIsProcessTrusted() else {throw Problem("Enable Accessibility for Glide first.")}
        let current = try binding()
        guard current == expected else {throw Problem("The system shortcut changed. Start again.")}
        if key != .spotlight || Self.searchField() == nil {
            guard let down = CGEvent(keyboardEventSource:nil,virtualKey:current.code,keyDown:true),
                  let up = CGEvent(keyboardEventSource:nil,virtualKey:current.code,keyDown:false) else {throw Problem("Couldn’t prepare the system shortcut.")}
            for event in [down,up] {
                event.flags = current.flags
                event.setIntegerValueField(.eventSourceUserData,value:VirtualInput.tag)
            }
            try Task.checkCancellation()
            EventDestination.desktop.send(down)
            defer {EventDestination.desktop.send(up)}
            try await Task.sleep(for:.milliseconds(30))
        }
        guard key == .spotlight else {return "Sent the macOS shortcut for "+key.name+"."}
        for _ in 0..<35 {
            try await Task.sleep(for:.milliseconds(60))
            guard let field = Self.searchField() else {continue}
            guard let query else {return "Opened Spotlight."}
            try Task.checkCancellation()
            guard let fresh = Self.searchField(), CFEqual(fresh,field),
                  AXUIElementSetAttributeValue(field,kAXValueAttribute as CFString,query as CFString) == .success else {
                throw Problem("Couldn’t enter the search in Spotlight.")
            }
            try await Task.sleep(for:.milliseconds(150))
            guard let after = Self.searchField(), CFEqual(after,field), Self.attr(after,kAXValueAttribute) as? String == query else {
                throw Problem("Couldn’t verify the Spotlight search.")
            }
            return "Entered “"+query+"” in Spotlight."
        }
        throw Problem("Couldn’t verify Spotlight focus. No text was entered.")
    }

    private static func attr(_ node:AXUIElement,_ key:String) -> CFTypeRef? {
        var result:CFTypeRef?
        guard AXUIElementCopyAttributeValue(node,key as CFString,&result) == .success else {return nil}
        return result
    }
    private static func searchField() -> AXUIElement? {
        let root = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(root,0.15)
        guard let raw = attr(root,kAXFocusedUIElementAttribute), CFGetTypeID(raw) == AXUIElementGetTypeID() else {return nil}
        let field = raw as! AXUIElement
        var pid:pid_t = 0
        guard AXUIElementGetPid(field,&pid) == .success, let app = NSRunningApplication(processIdentifier:pid),
              app.bundleIdentifier == "com.apple.Spotlight",
              app.bundleURL?.path == "/System/Library/CoreServices/Spotlight.app",
              attr(field,kAXRoleAttribute) as? String == kAXTextFieldRole,
              attr(field,kAXSubroleAttribute) as? String != kAXSecureTextFieldSubrole else {return nil}
        return field
    }
}

import ApplicationServices

struct UnidentifiedWindow: LocalizedError {
    var errorDescription: String? { "I couldn’t identify a window. Try again when the app is ready." }
}

/// Retry a read-only menu lookup once if AX lost a window subrole. The
/// caller revalidates the pinned target on each read. Never retry a press.
func resolveMenuTarget<T>(_ lookup: () throws -> T) throws -> T {
    do { return try lookup() }
    catch is UnidentifiedWindow {
        try Task.checkCancellation()
        return try lookup()
    }
}

struct WindowLookupTimeout: LocalizedError {
    var errorDescription:String? {"The app is busy. Wait for its windows to load and try again."}
}

// Some apps expose auxiliary windows alongside the main document.
func documentWindows(_ app: AXUIElement) throws -> [AXUIElement] {
    // A busy application can time out while enumerating a newly raised
    // window. Retry only the read. Never repeat an action or accept a
    // previous snapshot in place of a current role or modal state.
    func read(_ element:AXUIElement,_ name:String,_ result:inout CFTypeRef?) -> AXError {
        let status = AXUIElementCopyAttributeValue(element,name as CFString,&result)
        guard status == .cannotComplete, !Task.isCancelled else {return status}
        result = nil
        return AXUIElementCopyAttributeValue(element,name as CFString,&result)
    }
    return try lookupDocumentWindows(app,read:read)
}

func lookupDocumentWindows(_ app:AXUIElement,
                           read:(AXUIElement,String,inout CFTypeRef?) -> AXError) throws -> [AXUIElement] {
    // A transient dialog may disappear between AXWindows and AXModal.
    // Discard the entire snapshot, including previously accepted documents.
    for attempt in 0...1 {
        try Task.checkCancellation()
        var raw:CFTypeRef?
        let status = read(app,kAXWindowsAttribute,&raw)
        if status == .cannotComplete {throw WindowLookupTimeout()}
        guard status == .success, let windows = raw as? [AXUIElement] else {
            throw Problem("Window lookup failed (AX \(status.rawValue)).")
        }
        var documents = [AXUIElement]()
        var stale = false
        for window in windows {
            var value:CFTypeRef?
            let roleStatus = read(window,kAXSubroleAttribute,&value)
            if roleStatus == .invalidUIElement {stale = true; break}
            // Address-field suggestions can appear directly in AXWindows as
            // an unfocused AXScrollArea with no window subrole.
            if roleStatus == .attributeUnsupported || roleStatus == .noValue {
                var kind:CFTypeRef?
                let status = read(window,kAXRoleAttribute,&kind)
                if status == .invalidUIElement {stale = true; break}
                // Separate inline editors are verified against the main window
                // and focus at dispatch. Never count one as a document.
                if status == .success, kind as? String == kAXTextFieldRole {continue}
                if status == .success, kind as? String == kAXScrollAreaRole {
                    var focused:CFTypeRef?
                    let focusStatus = read(window,kAXFocusedAttribute,&focused)
                    if focusStatus == .invalidUIElement {stale = true; break}
                    if focusStatus == .success, focused as? Bool == false {continue}
                }
            }
            guard roleStatus == .success, let role = value as? String else {
                throw UnidentifiedWindow()
            }
            if role == kAXStandardWindowSubrole {
                documents.append(window)
                continue
            }
            var modal:CFTypeRef?
            let modalStatus = read(window,kAXModalAttribute,&modal)
            if modalStatus == .invalidUIElement {stale = true; break}
            guard modalStatus == .success, (modal as? Bool) == false else {
                throw OverlayBlock(kind:.dialog)
            }
            // A focused preview can be a separate nonmodal window. Track
            // that exact surface while it owns focus. Never substitute it
            // for a named document or include background utility panels.
            if role != kAXDialogSubrole, role != "AXSystemDialog" {
                var focused:CFTypeRef?
                var kind:CFTypeRef?
                var title:CFTypeRef?
                if read(app,kAXFocusedWindowAttribute,&focused) == .success,
                   let focused, CFEqual(focused,window),
                   read(window,kAXRoleAttribute,&kind) == .success, kind as? String == kAXWindowRole,
                   read(window,kAXTitleAttribute,&title) == .success,
                   let title = title as? String, !title.isEmpty {
                    documents.append(window)
                }
            }
        }
        if stale && attempt == 0 {
            if CommandLine.arguments.contains("--test") {print("Refreshing expired AX window list")}
            continue
        }
        guard !stale, !documents.isEmpty else {break}
        return documents
    }
    throw Problem("Bring a document forward and close any open dialog.")
}

// Keep the stricter contract for the legacy single-window tools.
func standardWindow(_ app:AXUIElement) throws -> AXUIElement {
    let windows = try documentWindows(app)
    guard windows.count == 1 else {throw Problem("Choose one standard window.")}
    return windows[0]
}

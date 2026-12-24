import ApplicationServices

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
                if status == .success, kind as? String == kAXScrollAreaRole {
                    var focused:CFTypeRef?
                    let focusStatus = read(window,kAXFocusedAttribute,&focused)
                    if focusStatus == .invalidUIElement {stale = true; break}
                    if focusStatus == .success, focused as? Bool == false {continue}
                }
            }
            guard roleStatus == .success, let role = value as? String else {
                throw Problem("I couldn’t identify a window. Try again when the app is ready.")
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
            // Auxiliary panels can stay registered after the user leaves them.
            // Ignore only a positively nonmodal, unfocused sibling. Never target it.
            if role != kAXDialogSubrole {
                var focused:CFTypeRef?
                let status = read(window,kAXFocusedAttribute,&focused)
                if status == .invalidUIElement {stale = true; break}
                guard status == .success, focused as? Bool == false else {
                    throw Problem("Bring a document forward and close any open dialog.")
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

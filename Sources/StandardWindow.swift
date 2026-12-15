import ApplicationServices

// Some apps expose auxiliary windows alongside the main document.
func standardWindow(_ app: AXUIElement) throws -> AXUIElement {
    var raw: CFTypeRef?
    let status = AXUIElementCopyAttributeValue(app, kAXWindowsAttribute as CFString, &raw)
    guard status == .success, let windows = raw as? [AXUIElement] else {
        throw Problem("Window lookup failed (AX \(status.rawValue)).")
    }
    let roles = windows.map { window -> String in
        var value: CFTypeRef?
        AXUIElementCopyAttributeValue(window, kAXSubroleAttribute as CFString, &value)
        return value as? String ?? "unknown"
    }
    let candidates = windows.indices.filter { roles[$0] == kAXStandardWindowSubrole }
    let safe = windows.indices.allSatisfy { i in
        if roles[i] == kAXStandardWindowSubrole { return true }
        guard roles[i] == kAXDialogSubrole else { return false }
        var modal: CFTypeRef?
        return AXUIElementCopyAttributeValue(windows[i], kAXModalAttribute as CFString, &modal) == .success
            && (modal as? Bool) == false
    }
    guard candidates.count == 1, let index = candidates.first,
          safe else {
        throw Problem("Expected one standard window. Found \(windows.count) · \(roles.prefix(4).joined(separator: ", "))")
    }
    return windows[index]
}

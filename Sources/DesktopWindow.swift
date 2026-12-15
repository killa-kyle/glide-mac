import AppKit

@MainActor final class DesktopWindow {
    var trace: (String)->Void = {_ in}
    let owner: NSRunningApplication
    let root: AXUIElement
    let window: AXUIElement
    typealias Element = AXUIElement
    init(_ app: NSRunningApplication) throws {
        owner = app
        root = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(root,0.25)
        window = try standardWindow(root)
    }
    func attr(_ e: Element,_ k: String) -> CFTypeRef? {
        var v: CFTypeRef?
        guard AXUIElementCopyAttributeValue(e,k as CFString,&v) == .success else { return nil }
        return v
    }
    func validate() throws {
        try Task.checkCancellation()
        guard !owner.isTerminated, CFEqual(try standardWindow(root),window) else { throw Problem("Window changed") }
    }
    func title() throws -> String {
        try validate()
        guard let t = attr(window,kAXTitleAttribute) as? String else { throw Problem("Missing title") }
        return t
    }
    func strings(_ e: Element) -> [String] {
        [kAXTitleAttribute,kAXDescriptionAttribute].compactMap {attr(e,$0) as? String}
    }
    func find(_ roles:[String]) throws -> [Element] {
        try validate()
        var matches = [Element]()
        var queue = [window]
        var i = 0
        while i < queue.count {
            guard queue.count <= 1800 else { throw Problem("Too many elements") }
            let e = queue[i]
            i += 1
            let role = attr(e,kAXRoleAttribute) as? String ?? ""
            if roles.contains(role) { matches.append(e) }
            if ["AXStaticText","AXButton","AXCheckBox","AXTextField","AXRadioButton","AXSecureTextField"].contains(role) { continue }
            if let children = attr(e,kAXChildrenAttribute) as? [Element] {queue += children}
        }
        trace("AXWindow  →  "+roles.joined(separator:" / ")+"  ·  "+String(matches.count)+" candidates")
        return matches
    }
    func activate(_ e:Element) throws {
        try validate()
        guard attr(e,kAXEnabledAttribute) as? Bool != false,
              AXUIElementPerformAction(e,kAXPressAction as CFString) == .success else { throw Problem("Press refused") }
    }
    func press(_ name:String,check:Bool) async throws {
        let roles = check ? ["AXCheckBox"] : ["AXRadioButton","AXLink","AXButton","AXTab"]
        var candidates = [Element]()
        var targets = [Element]()
        // Web views can publish the new title before the controls arrive.
        // Retry only discovery. A press is never repeated.
        for attempt in 0..<7 {
            if attempt > 0 { try await Task.sleep(for:.milliseconds(200)) }
            candidates = try find(roles)
            targets = candidates.filter { strings($0).contains(name) }
            if !targets.isEmpty { break }
        }
        guard targets.count == 1, let e = targets.first else {
            throw Problem("Matched \(targets.count) of \(candidates.count) controls for "+name)
        }
        if check {
            guard (attr(e,kAXValueAttribute) as? NSNumber)?.intValue == 0 else { throw Problem("Box isn't unchecked") }
        }
        trace("Unique label  →  "+name)
        try activate(e)
        if check {
            for _ in 0..<6 {
                try await Task.sleep(for:.milliseconds(120))
                let updated = try find(roles).filter { strings($0).contains(name) }
                if updated.count == 1, (attr(updated[0],kAXValueAttribute) as? NSNumber)?.intValue == 1 { trace("Verified checked  →  "+name); return }
            }
            throw Problem("Checkbox change unverified")
        }
    }
    func openNewest() throws {
        let pattern = #"\b[0-9]{4}-[0-9]{2}-[0-9]{2}\b"#
        var dated = [(String,Element)]()
        for e in try find(["AXLink"]) {
            let captions = strings(e) + ((attr(e,kAXChildrenAttribute) as? [Element]) ?? []).compactMap { attr($0,kAXValueAttribute) as? String }
            for caption in captions {
                if let range = caption.range(of:pattern,options:.regularExpression) {
                    dated.append((String(caption[range]),e))
                    break
                }
            }
        }
        dated.sort { $0.0 > $1.0 }
        guard let first = dated.first, dated.dropFirst().first?.0 != first.0 else { throw Problem("Missing or tied dates") }
        trace("Newest of "+String(dated.count)+" links  →  "+first.0)
        try activate(first.1)
    }
    func read(_ label:String) throws -> (String,Double) {
        let pattern = #"\b"# + NSRegularExpression.escapedPattern(for:label) + #"\s*:?\s*([$€£]?[0-9]+(?:\.[0-9]+)?)"#
        let re = try NSRegularExpression(pattern:pattern,options:.caseInsensitive)
        var results = [String]()
        for e in try find(["AXStaticText"]) {
            guard let text = attr(e,kAXValueAttribute) as? String else { continue }
            for match in re.matches(in:text,range:NSRange(text.startIndex...,in:text)) {
                results.append((text as NSString).substring(with:match.range(at:1)))
            }
        }
        guard results.count == 1,let s=results.first,let number=Double(s.filter { $0.isNumber || $0=="." }) else { throw Problem("Found \(results.count) numeric matches for "+label) }
        trace(label+"  →  "+s)
        return (s,number)
    }
    func fill(_ label:String,_ value:String) async throws {
        let matches = try find(["AXTextArea","AXTextField"]).filter { strings($0).contains(label) }
        guard matches.count == 1, let e = matches.first, !value.isEmpty, value.count <= 100,
              attr(e,kAXSubroleAttribute) as? String != "AXSecureTextField",
              attr(e,kAXValueAttribute) as? String == "" else {throw Problem("Need one empty field and a value · \(matches.count) matches")}
        try validate()
        owner.activate(options:[])
        AXUIElementSetAttributeValue(e,kAXFocusedAttribute as CFString,kCFBooleanTrue)
        try await Task.sleep(for:.milliseconds(150))
        try validate()
        guard attr(e,kAXFocusedAttribute) as? Bool == true,
              attr(e,kAXValueAttribute) as? String == "" else {throw Problem("Field focus changed")}
        let code = AXUIElementSetAttributeValue(e,kAXValueAttribute as CFString,value as CFString)
        for _ in 0..<6 {
            try await Task.sleep(for:.milliseconds(90))
            try validate()
            if attr(e,kAXValueAttribute) as? String == value {trace("Verified  →  "+label+" = "+value);return}
        }
        throw Problem("Field value unverified · AX \(code.rawValue)")
    }
}

import AppKit

@MainActor final class DesktopWindow {
    var trace: (String)->Void = {_ in}
    let owner: NSRunningApplication
    let root: AXUIElement
    let window: AXUIElement
    typealias Element = AXUIElement
    private(set) var pinnedTitle:String?
    private let followsFocus:Bool
    // Transfer only a retained AX identity. The worker never touches it
    // after handoff. Always recheck live window membership and focus.
    struct Candidate: @unchecked Sendable {
        fileprivate let element:AXUIElement
        @MainActor func resolve(in app:NSRunningApplication,title:String) throws -> DesktopWindow? {
            if title.isEmpty {return try DesktopWindow(app,candidate:self)}
            let documents = try documentWindows(AXUIElementCreateApplication(app.processIdentifier))
            let matches = documents.filter {DesktopWindow.name($0) == title}
            guard matches.count == 1, CFEqual(matches[0],element) else {return nil}
            return try DesktopWindow(app,selected:element)
        }
        static func preview(pid:pid_t) async -> Candidate? {
            guard !Task.isCancelled else {return nil}
            let root = AXUIElementCreateApplication(pid)
            AXUIElementSetMessagingTimeout(root,0.12)
            guard let list = try? documentWindows(root) else {return nil}
            if list.count == 1 {return Candidate(element:list[0])}
            guard let window = GlideAccessibility.focusedWindow(in:root,among:list) else {return nil}
            return Candidate(element:window)
        }
    }
    init(_ app:NSRunningApplication, candidate:Candidate) throws {
        owner = app
        root = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(root,0.25)
        window = candidate.element
        followsFocus = true
        try validate()
    }
    init(_ app: NSRunningApplication, selected:AXUIElement? = nil) throws {
        owner = app
        root = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(root,0.25)
        let list = try documentWindows(root)
        if let selected {
            guard list.contains(where:{CFEqual($0,selected)}) else {throw Problem("Window closed.")}
            window = selected
        } else if list.count == 1 {
            window = list[0]
        } else {
            guard let focused = Self.focused(root,list) else {throw Problem("Bring the window you want forward.")}
            window = focused
        }
        followsFocus = selected == nil
        pinnedTitle = selected == nil ? nil : Self.name(window)
        try validate()
    }
    static func name(_ window:AXUIElement) -> String? {
        GlideAccessibility.attribute(window,kAXTitleAttribute) as? String
    }
    static func focused(_ root:AXUIElement,_ list:[AXUIElement]) -> AXUIElement? {
        GlideAccessibility.focusedWindow(in:root,among:list)
    }
    // A prepared app can have acquired a different front document while
    // the model was thinking. Resolve identity from the live AX file URL.
    // Only use this before binding input to an initial open or blank draft.
    static func requestedFile(in app:NSRunningApplication,goal:String) throws -> DesktopWindow? {
        let root = AXUIElementCreateApplication(app.processIdentifier)
        let documents = try documentWindows(root)
        let matches = documents.filter { item in
            guard let raw = GlideAccessibility.attribute(item,kAXDocumentAttribute) as? String,
                  let url = URL(string:raw), url.isFileURL, !url.pathExtension.isEmpty,
                  let title = DesktopWindow.name(item) else {return false}
            let name = url.lastPathComponent
            guard title == name || title.hasPrefix(name+" ") else {return false}
            let literal = NSRegularExpression.escapedPattern(for:name)
            return goal.range(of:#"(?<![\p{L}\p{N}._/\-])"#+literal+#"(?![\p{L}\p{N}_/\-]|\.[\p{L}\p{N}])"#,
                              options:.regularExpression) != nil
        }
        guard matches.count == 1 else {return nil}
        return try DesktopWindow(app,selected:matches[0])
    }

    var isFocusedBlankEditor:Bool {isBlankEditor(namedIn:nil)}

    func isBlankEditor(namedIn goal:String?) -> Bool {
        if attr(window,kAXDocumentAttribute) != nil {
            guard let goal, let named = try? Self.requestedFile(in:owner,goal:goal),
                  CFEqual(window,named.window) else {return false}
        }
        guard owner.isActive,
              let front = attr(root,kAXFocusedWindowAttribute), CFEqual(front,window),
              let raw = attr(root,kAXFocusedUIElementAttribute), CFGetTypeID(raw) == AXUIElementGetTypeID() else {return false}
        let field = raw as! AXUIElement
        guard let parent = attr(field,kAXWindowAttribute), CFEqual(parent,window),
              attr(field,kAXRoleAttribute) as? String == "AXTextArea",
              attr(field,kAXValueAttribute) as? String == "" else {return false}
        return true
    }
    func reveal() async throws {
        try validate()
        // Raising the current window repaints the title bar and invalidates
        // the observation that authorized this batch.
        if menuSheet != nil {return}
        if owner.isActive, GlideAccessibility.isFrontDocument(window,in:root) {return}
        if !owner.isActive, let url = owner.bundleURL, let id = owner.bundleIdentifier {
            guard NSRunningApplication.runningApplications(withBundleIdentifier:id).count == 1 else {
                throw Problem("Close duplicate copies of the app first.")
            }
            let app = try await NSWorkspace.shared.openApplication(at:url,configuration:.init())
            guard app.processIdentifier == owner.processIdentifier else {throw Problem("The app restarted.")}
            try validate()
            // Launch Services often completed both activation and selection.
            if owner.isActive, GlideAccessibility.isFrontDocument(window,in:root) {return}
        }
        AXUIElementPerformAction(window,kAXRaiseAction as CFString)
        for attempt in 0...30 {
            if attempt > 0 {try await Task.sleep(for:.milliseconds(40))}
            let documents = try validatedDocuments(afterPress:false)
            if owner.isActive, let front = Self.focused(root,documents), CFEqual(front,window) {return}
        }
        throw Problem("Bring the requested window forward and try again.")
    }
    func attr(_ e: Element,_ k: String) -> CFTypeRef? {
        GlideAccessibility.attribute(e,k)
    }
    // A delivered menu action can present a sheet inside its original window.
    // Bind the exact sheet and focused plain field between observations.
    private(set) var menuSheet:(sheet:Element,field:Element)?
    private func sheets() -> [Element] {
        (attr(window,kAXChildrenAttribute) as? [Element] ?? []).filter {attr($0,kAXRoleAttribute) as? String == "AXSheet"}
    }
    var hasMenuPopover:Bool {
        guard let bound = menuSheet else {return false}
        return attr(bound.sheet,kAXRoleAttribute) as? String == "AXPopover"
    }
    private func attachedFields() -> [Element] {
        var result = [Element]()
        for child in (attr(window,kAXChildrenAttribute) as? [Element]) ?? [] {
            if let role = attr(child,kAXRoleAttribute) as? String, ["AXSheet","AXPopover"].contains(role) {result.append(child)}
            if attr(child,kAXRoleAttribute) as? String == "AXToolbar" {
                result += ((attr(child,kAXChildrenAttribute) as? [Element]) ?? []).filter {
                    attr($0,kAXRoleAttribute) as? String == "AXPopover"
                }
            }
        }
        return result
    }
    func verifyMenuSheet() throws {
        guard let bound = menuSheet else {return}
        let current = attachedFields()
        guard owner.isActive, current.count == 1, CFEqual(current[0],bound.sheet),
              let front = attr(root,kAXFocusedWindowAttribute),
              CFEqual(front,window) || CFEqual(front,bound.sheet),
              let fields = attr(bound.sheet,kAXChildrenAttribute) as? [Element],
              fields.contains(where:{CFEqual($0,bound.field)}),
              let focus = attr(root,kAXFocusedUIElementAttribute), CFEqual(focus,bound.field),
              attr(bound.field,kAXSubroleAttribute) as? String != "AXSecureTextField"
        else {throw OverlayBlock(kind:.sheet)}
    }
    func observeMenuTransition(afterMenu:Bool) throws -> Bool {
        if menuSheet != nil {
            if attachedFields().isEmpty {menuSheet = nil;return true}
            try verifyMenuSheet()
            return false
        }
        guard afterMenu, owner.isActive else {return false}
        let children = attachedFields()
        guard children.count == 1, let sheet = children.first,
              let raw = attr(root,kAXFocusedUIElementAttribute), CFGetTypeID(raw) == AXUIElementGetTypeID()
        else {return false}
        let field = raw as! Element
        guard attr(field,kAXRoleAttribute) as? String == "AXTextField",
              attr(field,kAXSubroleAttribute) as? String != "AXSecureTextField",
              let value = attr(field,kAXValueAttribute) as? String,
              (value == "" ||
               (attr(sheet,kAXRoleAttribute) as? String == "AXPopover" &&
                value == Self.name(window))),
              let fields = attr(sheet,kAXChildrenAttribute) as? [Element],
              fields.contains(where:{CFEqual($0,field)}) else {return false}
        menuSheet = (sheet,field)
        try verifyMenuSheet()
        return true
    }
    /// A changed title, sheet, minimization or failed AX read is not evidence
    /// of removal. Compare the original identity with the unfiltered window list.
    func confirmedAbsent() -> Bool {
        if owner.isTerminated {return true}
        var raw:CFTypeRef?
        guard AXUIElementCopyAttributeValue(root,kAXWindowsAttribute as CFString,&raw) == .success,
              let windows = raw as? [AXUIElement] else {return false}
        return !windows.contains {CFEqual($0,window)}
    }

    func validate(afterPress:Bool = false) throws {
        _ = try validatedDocuments(afterPress:afterPress)
    }
    func validatedDocuments(afterPress:Bool) throws -> [AXUIElement] {
        try Task.checkCancellation()
        guard !owner.isTerminated else {throw Problem("The app closed.")}
        let list = try documentWindows(root)
        if menuSheet != nil {try verifyMenuSheet()}
        else if !sheets().isEmpty {throw OverlayBlock(kind:.sheet)}
        guard list.contains(where:{CFEqual($0,window)}),
              attr(window,kAXMinimizedAttribute) as? Bool != true,
              afterPress || pinnedTitle == nil || Self.name(window) == pinnedTitle,
              !followsFocus || list.count == 1 || Self.focused(root,list).map({CFEqual($0,window)}) == true
        else {throw Problem("The target window changed. Check the app before continuing.")}
        if afterPress && pinnedTitle != nil {pinnedTitle = Self.name(window)}
        return list
    }
    func title() throws -> String {
        try validate()
        guard let t = attr(window,kAXTitleAttribute) as? String else { throw Problem("Missing title") }
        return t
    }
    func strings(_ e: Element) -> [String] {
        [kAXTitleAttribute,kAXDescriptionAttribute].compactMap {attr(e,$0) as? String}
    }
    func find(_ roles:[String],deadline:ContinuousClock.Instant? = nil) throws -> [Element] {
        try scan(roles,deadline:deadline,observing:false).nodes
    }
    // Observation can be paired with pixels when AX is incomplete. Exact
    // selectors still need the whole tree to establish uniqueness.
    func scan(_ roles:[String],deadline:ContinuousClock.Instant?,observing:Bool) throws -> (nodes:[Element],partial:Bool) {
        try validate()
        var partial = false
        var matches = [Element]()
        var queue = [menuSheet?.sheet ?? window]
        var i = 0
        while i < queue.count {
            if let deadline, ContinuousClock.now >= deadline {throw CancellationError()}
            guard queue.count <= 1800 else { throw Problem("I couldn’t check every control in this window. Try a smaller view or name the window you want.") }
            let e = queue[i]
            i += 1
            let role = attr(e,kAXRoleAttribute) as? String ?? ""
            if roles.contains(role) { matches.append(e) }
            if ["AXStaticText","AXButton","AXCheckBox","AXTextField","AXRadioButton","AXSecureTextField"].contains(role) { continue }
            if observing && ["AXOutline","AXTable","AXList","AXBrowser","AXGrid"].contains(role) {
                // Asking a virtualized outline for AXChildren can materialize
                // the entire document, even when only a few rows are visible.
                var count = 0
                let remaining = 1800 - queue.count
                if AXUIElementGetAttributeValueCount(e,kAXChildrenAttribute as CFString,&count) == .success {
                    if count > 300, ["AXOutline","AXTable"].contains(role),
                       let rows = attr(e,kAXVisibleRowsAttribute) as? [Element], !rows.isEmpty {
                        partial = true
                        queue += rows.prefix(remaining)
                        continue
                    }
                    if count > remaining {partial = true; continue}
                }
            }
            if let children = attr(e,kAXChildrenAttribute) as? [Element] {
                if observing && children.count > 1800 - queue.count {partial = true; continue}
                queue += children
            }
        }
        trace("AXWindow  →  "+roles.joined(separator:" / ")+"  ·  "+String(matches.count)+" candidates")
        return (matches,partial)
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
        try await writeVerified(e,expected:"",value:value)
        trace("Verified  →  "+label+" = "+value)
    }

    /// Pin a non-secure editable field to this window and compare its exact
    /// value immediately before delivery. Never repeat an unverified write.
    func writeVerified(_ field:AXUIElement,expected:String,value:String) async throws {
        try Task.checkCancellation()
        try validate()
        try checkOverlay()
        guard let parent = attr(field,kAXWindowAttribute), CFEqual(parent,window),
              let role = attr(field,kAXRoleAttribute) as? String, ["AXTextArea","AXTextField"].contains(role),
              attr(field,kAXSubroleAttribute) as? String != "AXSecureTextField",
              let before = attr(field,kAXValueAttribute) as? String, before.utf8.elementsEqual(expected.utf8)
        else {throw Problem("Field changed before delivery.")}
        let code = AXUIElementSetAttributeValue(field,kAXValueAttribute as CFString,value as CFString)
        for attempt in 0...6 {
            if attempt > 0 {try await Task.sleep(for:.milliseconds(90))}
            try validate()
            if let parent = attr(field,kAXWindowAttribute), CFEqual(parent,window),
               let after = attr(field,kAXValueAttribute) as? String, after.utf8.elementsEqual(value.utf8) {return}
        }
        throw Problem("Field value unverified · AX \(code.rawValue)")
    }
}

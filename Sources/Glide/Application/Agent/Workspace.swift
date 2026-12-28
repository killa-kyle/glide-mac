import AppKit

// Discover scope from the user's words. Only read controls in the resulting windows.
@MainActor enum Workspace {
    static func mentions(_ name:String,in request:String) -> Bool {
        guard !name.isEmpty else {return false}
        let token = NSRegularExpression.escapedPattern(for:name)
        return request.range(of:#"(?<![\p{L}\d])"# + token + #"(?![\p{L}\d])"#,
                             options:[.caseInsensitive,.regularExpression]) != nil
    }

    static func mentionedApps(_ request:String) throws -> [NSRunningApplication] {
        let text = request.replacingOccurrences(of:#"["“][^"”]*["”]"#,with:"",options:.regularExpression)
        // An app name inside dictated prose is content, not another workspace.
        if text.range(of:#"^(?:please )?(?:in .+? only,|(?:open|launch|start) .+? (?:and |then |and then )?(?:write|type|enter|dictate)\b)"#,options:[.regularExpression,.caseInsensitive]) != nil {return []}
        let matches = NSWorkspace.shared.runningApplications.filter { app in
            guard app.activationPolicy == .regular, let id = app.bundleIdentifier,
                  id != Bundle.main.bundleIdentifier, let name = app.localizedName else {return false}
            let prefix = #"(?:^|\b(?:from|to|in|into|using|between|and|with|open|launch|start|on|across|switch to)\s+)(?:the )?"#
            return text.range(of:prefix+NSRegularExpression.escapedPattern(for:name)+#"(?![\p{L}\d])"#,
                              options:[.regularExpression,.caseInsensitive]) != nil
        }
        guard matches.count <= 6, Set(matches.compactMap(\.bundleIdentifier)).count == matches.count else {
            throw Problem("Several apps match. Use their full names or close duplicate copies.")
        }
        return matches
    }

    // Resolve only within an existing process. A spoken "other window"
    // must identify a unique alternative, independent of current focus.
    static func redirected(_ windows:[DesktopWindow],by correction:String) throws -> [DesktopWindow]? {
        let pattern = #"(?i)\bwindow\s+["“]([^"”]+)["”]"#
        let regex = try NSRegularExpression(pattern:pattern)
        let matches = regex.matches(in:correction,range:NSRange(correction.startIndex...,in:correction))
        let ambiguous = Problem("Name one replacement window in an app already in this task.")
        let other = #"(?i)\b(?:use|from|to|in|meant)\s+(?:the\s+)?other\s+([^,.“”"]{1,80}?)\s+window\b"#
        if let mention = correction.range(of:other,options:.regularExpression) {
            guard matches.isEmpty,
                  correction[mention.upperBound...].range(of:#"(?i)\bwindow\b"#,options:.regularExpression) == nil
            else {throw ambiguous}
            let phrase = correction[mention].lowercased().filter {!$0.isWhitespace}
            let indices = windows.indices.filter { i in
                guard let name = windows[i].owner.localizedName else {return false}
                return phrase.hasSuffix("other"+name.lowercased().filter {!$0.isWhitespace}+"window")
            }
            guard indices.count == 1, let index = indices.first else {throw ambiguous}
            let current = windows[index]
            let list = try documentWindows(current.root)
            guard list.count == 2, list.contains(where:{CFEqual($0,current.window)}),
                  let alternate = list.first(where:{!CFEqual($0,current.window)}) else {throw ambiguous}
            let next = try DesktopWindow(current.owner,selected:alternate)
            guard let title = next.pinnedTitle, !title.isEmpty,
                  try current.title().caseInsensitiveCompare(title) != .orderedSame else {throw ambiguous}
            var result = windows
            result[index] = next
            return result
        }
        guard !matches.isEmpty else {return nil}
        guard matches.count == 1, let match = matches.first else {throw ambiguous}
        let prefix = (correction as NSString).substring(to:match.range.location)
        let indices = windows.indices.filter { index in
            guard let name = windows[index].owner.localizedName else {return false}
            let app = NSRegularExpression.escapedPattern(for:name)
            return prefix.range(of:#"(?i)(?:^|\b(?:use|from|in|into|to|using|with|meant|actually|instead)\s+)(?:the )?"#
                + app + #"\s+$"#,options:.regularExpression) != nil
        }
        guard indices.count == 1, let index = indices.first else {throw ambiguous}
        let original = windows[index]
        let selected = try select([original.owner],for:correction)
        guard selected.count == 1, let replacement = selected.first, replacement.pinnedTitle != nil else {throw ambiguous}
        if CFEqual(original.window,replacement.window) {return nil}
        var result = windows
        result[index] = replacement
        return result
    }

    static func select(_ apps:[NSRunningApplication],for request:String) throws -> [DesktopWindow] {
        var result:[DesktopWindow] = []
        for app in apps {
            let root = AXUIElementCreateApplication(app.processIdentifier)
            AXUIElementSetMessagingTimeout(root,0.25)
            let all = try documentWindows(root)
            let appName = NSRegularExpression.escapedPattern(for:app.localizedName ?? "")
            let pattern = appName + #"\s+window\s+["“]([^"”]+)["”]"#
            let regex = try NSRegularExpression(pattern:pattern,options:.caseInsensitive)
            let titles = regex.matches(in:request,range:NSRange(request.startIndex...,in:request)).map {
                (request as NSString).substring(with:$0.range(at:1)).lowercased()
            }
            let named = all.filter { window in
                guard let name = DesktopWindow.name(window), !name.isEmpty else {return false}
                if !titles.isEmpty {return titles.contains(name.lowercased())}
                return name != app.localizedName && mentions(name,in:request)
            }
            guard Set(titles).isSubset(of:Set(named.compactMap(DesktopWindow.name).map {$0.lowercased()})) else {
                throw Problem("I couldn’t find that window in "+(app.localizedName ?? "the app")+". Check its title.")
            }
            let names = named.compactMap(DesktopWindow.name).map {$0.lowercased()}
            guard Set(names).count == names.count else {throw Problem("Two windows have the same title. Rename one so I can tell them apart.")}
            if named.isEmpty {
                result.append(try DesktopWindow(app))
            } else {
                for window in named {result.append(try DesktopWindow(app,selected:window))}
            }
        }
        guard !result.isEmpty, result.count <= 8 else {throw Problem("Narrow the task to eight windows or fewer.")}
        return result
    }

    struct Reading {
        let source:DesktopWindow
        let label:String
        let text:String
        let identity: TaskDocumentIdentity
        let node: AXUIElement
        let document: AXUIElement?
        @MainActor func check() throws {
            let fresh = try Workspace.read(label,from:source,identity:identity,document:document)
            guard CFEqual(fresh.node,node), fresh.text == text else {
                throw Problem("The source changed. Review the new value before copying.")
            }
        }
    }
    static func read(_ label:String,from source:DesktopWindow,identity:TaskDocumentIdentity,document:AXUIElement? = nil) throws -> Reading {
        guard identity == .current(source) else { throw Problem("The source document changed.") }
        try source.validate()
        let selection = ["selected text","selection","highlighted text"].contains(label.lowercased())
        var values:[(AXUIElement,String)] = []
        let nodes = try source.find(["AXWebArea","AXSecureTextField","AXTextArea","AXTextField","AXStaticText"])
        let editor = selection ? nil : TaskScreen.nativeEditor(in:source,among:nodes)
        if let document {
            guard let editor, CFEqual(document,editor) else {throw Problem("The source document changed.")}
        }
        for node in nodes {
            if let document, !CFEqual(document,node) {continue}
            guard let role = source.attr(node,kAXRoleAttribute) as? String,
                  ["AXTextArea","AXTextField","AXStaticText"].contains(role),
                  source.attr(node,kAXSubroleAttribute) as? String != "AXSecureTextField",
                  source.attr(node,"AXProtectedContent") as? Bool != true else {continue}
            if !selection && role == "AXTextField" {continue}
            if !selection && role == "AXTextArea" {
                guard let editor, CFEqual(editor,node) else {continue}
            }
            guard let text = source.attr(node,selection ? kAXSelectedTextAttribute : kAXValueAttribute) as? String,
                  !text.isEmpty else {continue}
            if selection {values.append((node,text));continue}
            let lines = text.components(separatedBy:.newlines)
            if let value = try TaskGrounding.number(label,lines:lines) {values.append((node,value))}
            else {
                let pattern = "^"+NSRegularExpression.escapedPattern(for:label)+#"\s*:\s*(.+)$"#
                values += lines.compactMap {TaskGrounding.match($0,pattern)?.first}.map { (node,$0) }
            }
        }
        guard values.count == 1, let (node,text) = values.first, text.count <= 800,
              identity == .current(source), TaskDocumentIdentity.readable(node, in:source) else {
            throw Problem("I need one clear value for “"+label+"” in "+(try source.title())+".")
        }
        return Reading(source:source,label:label,text:text,identity:identity,node:node,document:document)
    }

    // A local fast path for common transfers. More open-ended requests use the same
    // multi-window observation with the user's configured planner.
    static func transfer(_ goal:String,windows:[DesktopWindow],screen:TaskScreen) throws -> (Reading,NextMove)? {
        guard let parts = TaskGrounding.match(goal,#"^(?:please )?(?:copy|put|take|transfer) (?:the )?(.+?) from (.+?) (?:and (?:put|paste) (?:it )?)?(?:to|into|in) (.+?)[.!]?$"#) else {return nil}
        func matches(_ window:DesktopWindow,_ phrase:String) throws -> Bool {
            let title = try window.title()
            return mentions(title,in:phrase) || mentions(window.owner.localizedName ?? "",in:phrase)
        }
        let possible = try windows.filter {try matches($0,parts[1])}
        let explicit = try possible.filter {mentions(try $0.title(),in:parts[1])}
        let sources = explicit.isEmpty ? possible : explicit
        guard sources.count == 1, let source = sources.first else {throw Problem("Name the source app and the window to copy from.")}
        let candidates = try windows.filter {try matches($0,parts[2])}
        let exact = try candidates.filter {mentions(try $0.title(),in:parts[2])}
        let destinations = exact.isEmpty ? candidates : exact
        guard destinations.count == 1, let destination = destinations.first else {throw Problem("Which app and window should receive the text?")}
        let fields = screen.controls.indices.filter { index in
            let c = screen.controls[index]
            return c.owner === destination && c.verb == "fill" &&
                (mentions(c.label,in:parts[2]) || screen.documentEditor(in:destination).map {CFEqual($0,c.node)} == true)
        }
        guard fields.count == 1, let index = fields.first else {
            throw Problem("Choose one empty field in "+(try destination.title())+". I won’t replace existing text.")
        }
        _ = try screen.documentIdentity(in:destination)
        let reading = try read(parts[0],from:source,identity:screen.documentIdentity(in:source))
        return (reading,NextMove(target:index+1,text:reading.text))
    }
}

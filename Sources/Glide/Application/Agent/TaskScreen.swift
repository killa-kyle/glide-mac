import AppKit
import CryptoKit

@MainActor struct TaskScreen {
    struct Control {
        let owner:DesktopWindow
        let node:AXUIElement
        let verb:String
        let label:String
        let title:String
        var name:String { "\(verb) \(label)" }
        var location:String {
            let app = owner.owner.localizedName ?? ""
            return title.isEmpty ? app : (app.isEmpty || title.localizedCaseInsensitiveContains(app) ? title : app+" · "+title)
        }
    }
    var controls:[Control] = []
    var staticLines:[String] = []
    // Local-only fingerprints allow recovery to detect a new value even
    // when Return commits a row and moves focus to a new, empty editor.
    private var values = Set<SHA256.Digest>()
    func containsValue(_ fingerprint:Data) -> Bool {
        values.contains {Data($0) == fingerprint}
    }
    func gainedText(from before:TaskScreen, actions:[String]) -> Bool {
        guard !partial, !before.partial, values != before.values,
              let batch = try? InputBatch.parse(actions.joined(separator:"\n"),explicitActions:true) else {return false}
        return batch.steps.contains { step in
            guard case .text(let text) = step, !text.isEmpty else {return false}
            let value = SHA256.hash(data:Data(text.utf8))
            return values.contains(value) && !before.values.contains(value)
        }
    }
    private var evidence:[(AXUIElement,String)] = []

    // Prefer substantive labels to navigation chrome. Preserve the original
    // element identities and skip missing values rather than guessing at changes.
    func probe(_ window:DesktopWindow) -> (facts:String,changed:Bool)? {
        if fileArea?.changed(in:window) == true {return ("Document changed",true)}
        var values = [String]()
        var changed = false
        for (element,original) in evidence {
            guard let value = GlideAccessibility.staticEvidence(element,in:window.window) else {continue}
            values.append(String(value.prefix(400)))
            if value != original {changed = true}
        }
        guard !values.isEmpty else {return nil}
        return (values.joined(separator:"\n"),changed)
    }
    // A display value can change while the last response bytes arrive.
    // Require the changed AX label itself to survive the second observation.
    func sameReadout(as next:TaskScreen,in target:DesktopWindow) -> Bool {
        guard !partial, !next.partial, !maskedField, !next.maskedField,
              fields.isEmpty, next.fields.isEmpty, fileArea == nil, next.fileArea == nil,
              target.attr(target.window,kAXDocumentAttribute) == nil else {return false}
        return evidence.contains { node,old in
            next.evidence.contains { current,new in
                old != new && CFEqual(node,current) && GlideAccessibility.staticEvidence(current,in:target.window) == new
            }
        }
    }
    func changedReadings(to next:TaskScreen) -> [GlideReadingChange] {
        guard !partial, !next.partial else {return []}
        return evidence.compactMap { node,old in
            guard let (_,new) = next.evidence.first(where:{CFEqual(node,$0.0)}),
                  !next.staticLines.contains(old) else {return nil}
            return GlideReadingChange(previous:old,current:new)
        }
    }
    var partial = false
    private var fields:[Control] = []
    private var pressLabels:[String] = []
    private(set) var maskedField = false
    // Separate file-backed document contents from window labels and controls.
    private(set) var documentReadings:[String] = []
    // Local identity only. Never use background document identity to permit input.
    struct FileArea {
        let window:AXUIElement
        let field:AXUIElement
        let source:SHA256.Digest
        // Keep the content fingerprint out of provider facts and identity.
        let content:SHA256.Digest?
        @MainActor func changed(in target:DesktopWindow) -> Bool {
            guard let content, CFEqual(window,target.window), target.menuSheet == nil,
                  let path = target.attr(window,kAXDocumentAttribute) as? String,
                  SHA256.hash(data:Data(path.utf8)) == source,
                  let role = target.attr(field,kAXRoleAttribute) as? String, role == "AXTextArea",
                  target.attr(field,kAXSubroleAttribute) as? String != "AXSecureTextField",
                  let value = target.attr(field,kAXValueAttribute) as? String else {return false}
            return SHA256.hash(data:Data(value.utf8)) != content
        }
        // Only a verified search selection with an active app-text grant
        // requests this. Never imply a truncated excerpt is the full file.
        @MainActor func approvedText(in target:DesktopWindow) -> String? {
            guard target.owner.isActive, target.menuSheet == nil, CFEqual(window,target.window),
                  let focus = target.attr(target.root,kAXFocusedUIElementAttribute), CFEqual(field,focus),
                  target.attr(field,kAXRoleAttribute) as? String == "AXTextArea",
                  target.attr(field,kAXSubroleAttribute) as? String != "AXSecureTextField",
                  let path = target.attr(window,kAXDocumentAttribute) as? String,
                  SHA256.hash(data:Data(path.utf8)) == source,
                  let value = target.attr(field,kAXValueAttribute) as? String,
                  value.utf8.count <= 4096, SHA256.hash(data:Data(value.utf8)) == content,
                  !value.isEmpty else {return nil}
            return value
        }
        func matches(_ other:Self?) -> Bool {
            guard let other else {return false}
            return source == other.source && CFEqual(window,other.window) && CFEqual(field,other.field)
        }
    }
    private(set) var fileArea:FileArea?
    // Local identity only. Do not add the page URL to the model prompt.
    private(set) var observedPage:URL?
    var current = ""
    var facts = ""
    init(_ windows:[DesktopWindow],deadline:ContinuousClock.Instant? = nil,includeFieldText:Bool = false,includeDocumentText:Bool = false) throws {
        for owner in windows {
            let title = try owner.title()
            let heading = "\(owner.owner.localizedName ?? "App") — \(String(title.prefix(100)))"
            current += "\n"+heading+"\n"
            facts += "Application: "+(owner.owner.localizedName ?? "App")+"\nWindow title: "+String(title.prefix(100))+"\nContent:\n"
            let roles = ["AXWebArea","AXButton","AXLink","AXCheckBox","AXTextField","AXTextArea","AXTab","AXRadioButton","AXStaticText"]
            if owner.menuSheet != nil {
                let notice = "Attached panel. Only its controls are active.\n"
                current += notice
                facts += notice
            }
            let end = deadline ?? .now.advanced(by:.seconds(2))
            let start = ContinuousClock.now
            // Preserve time for labels. A sparse tree is still useful to
            // the planner, but is never a complete selector index.
            let scanEnd = start.advanced(by:start.duration(to:end) * 2 / 3)
            let scan = try owner.scan(roles,deadline:scanEnd,observing:true)
            let nodes = scan.nodes
            var incomplete = scan.partial
            var lines = [String]()
            var pending = [Control]()
            var budget = max(900,2700 / windows.count)
            var areas = [AXUIElement]()
            var areaValue:String?
            for node in nodes.prefix(300) {
                if ContinuousClock.now >= end {incomplete = true;break}
                try Task.checkCancellation()
                let metadata = GlideAccessibility.controlMetadata(node)
                guard let role = metadata[kAXRoleAttribute] as? String,
                      metadata[kAXSubroleAttribute] as? String != "AXSecureTextField" else {continue}
                if role == "AXWebArea" {
                    if windows.count == 1, observedPage == nil,
                       let url = owner.attr(node,kAXURLAttribute) as? URL,
                       url.scheme == "https", url.host != nil, url.user == nil, url.password == nil {
                        observedPage = url
                    }
                    continue
                }
                if role == "AXStaticText" {
                    if let value=owner.attr(node,kAXValueAttribute) as? String, !value.isEmpty {
                        if value.utf8.count <= 4096 {values.insert(SHA256.hash(data:Data(value.utf8)))}
                        if windows.count == 1, value.utf8.count <= 4096,
                           evidence.count < 4 || value.utf8.count > (evidence.last?.1.utf8.count ?? 0) {
                            evidence.append((node,value))
                            evidence.sort {$0.1.utf8.count > $1.1.utf8.count}
                            if evidence.count > 4 {evidence.removeLast()}
                        }
                        staticLines += value.components(separatedBy:.newlines)
                        // Preserve source context for compact values such as
                        // prior and current readings. Keep raw evidence intact.
                        var displayed = value
                        if lines.count < 28, value.utf8.count <= 160, value.contains(where:{$0.isNumber}),
                           let label = GlideAccessibility.containerLabel(forStaticText:node,in:owner.window), label != value {
                            displayed = label+" · "+value
                        }
                        if !lines.contains(displayed) {lines.append(displayed)}
                    }
                    continue
                }
                guard metadata[kAXEnabledAttribute] as? Bool != false else { continue }
                if role == "AXTextArea" {areas.append(node)}
                let labels = role == "AXTextArea" && owner.owner.bundleIdentifier == "com.apple.TextEdit" ? ["Document"] : [kAXTitleAttribute,kAXDescriptionAttribute].compactMap {metadata[$0] as? String}
                let placeholder = metadata[kAXPlaceholderValueAttribute] as? String
                guard let label = (labels+[placeholder ?? ""]).first(where:{!$0.isEmpty}),
                      label.count <= 125 else {continue}
                let verb:String
                if ["AXTextField","AXTextArea","AXCheckBox"].contains(role) {
                    fields.append(Control(owner:owner,node:node,verb:role == "AXCheckBox" ? "toggle":"fill",label:label,title:title))
                }
                switch role {
                case "AXTextField","AXTextArea":
                    guard let value=owner.editorText(node) else {continue}
                    if role == "AXTextArea" {areaValue = value}
                    if includeDocumentText && role == "AXTextArea" {
                        documentReadings.append(String(value.prefix(400)))
                    }
                    if !value.isEmpty {
                        if value.utf8.count <= 4096 {values.insert(SHA256.hash(data:Data(value.utf8)))}
                        if !includeFieldText {maskedField = true}
                        // The shared excerpt budget marks omissions and preserves both ends.
                        // Pre-clipping here silently hid fields and bypassed the partial flag.
                        lines.append(includeFieldText ? label+" = "+value : label+" [occupied]")
                        continue
                    }
                    var writable = DarwinBoolean(false)
                    guard AXUIElementIsAttributeSettable(node,kAXValueAttribute as CFString,&writable) == .success,
                          writable.boolValue else {continue}
                    verb = "fill"
                case "AXCheckBox":
                    guard let state = owner.attr(node,kAXValueAttribute) as? NSNumber,
                          [0,1].contains(state.intValue) else { continue }
                    verb = state.boolValue ? "uncheck" : "check"
                default:
                    if metadata[kAXSelectedAttribute] as? Bool == true {lines.append(label+" [selected]");continue}
                    pressLabels.append(label)
                    verb = "press"
                }
                pending.append(Control(owner:owner,node:node,verb:verb,label:label,title:title))
            }
            let keyed = Dictionary(grouping:pending,by: { $0.name })
            var omittedControls = false
            for c in pending where keyed[c.name]?.count == 1 {
                let line = "\(controls.count+1) \(c.name)\n"
                guard budget >= line.count, controls.count < 60 else {omittedControls = true; break}
                budget -= line.count
                controls.append(c)
                current += line
            }
            if windows.count == 1, owner.menuSheet == nil, !incomplete, nodes.count <= 300,
               areas.count == 1, let area = areas.first,
               let source = owner.attr(owner.window,kAXDocumentAttribute) as? String,
               let url = URL(string:source), url.isFileURL, !url.path.isEmpty {
                fileArea = FileArea(window:owner.window,field:area,source:SHA256.hash(data:Data(source.utf8)),
                                    content:areaValue.map {SHA256.hash(data:Data($0.utf8))})
            }
            let excerpt = GlideDesktopPrompt.excerpts(Array(lines.prefix(28)),budget:budget)
            current += excerpt.text
            facts += excerpt.text
            if incomplete || nodes.count > 300 || lines.count > 28 || excerpt.omitted || omittedControls || controls.count >= 60 {
                facts += "[Partial view]\n"
                partial = true
                current += "[Partial view]\n"
            }
        }
    }
    // Report state separately from action names. Keep pre-existing field values private.
    func modelObservation(excluding blocked:Set<Int>) -> String {
        // Preserve original IDs for execution. Do not offer a button the repeat guard will reject.
        var view = current
        for (index,c) in controls.enumerated() where blocked.contains(index+1) {
            view = view.replacingOccurrences(of:"\n"+String(index+1)+" "+c.name+"\n",with:"\n")
        }
        let toggles = controls.filter { $0.verb == "check" || $0.verb == "uncheck" }
        let states = toggles.map { $0.title+" · "+$0.label+($0.verb == "uncheck" ? " is checked" : " is unchecked") }
        return view + (states.isEmpty ? "" : "Checkbox states\n"+states.joined(separator:"\n")+"\n")
    }

    func containsField(_ label:String,_ expected:TaskChain.Expected) -> Bool {
        fields.contains { $0.owner === expected.owner && $0.title == expected.title && $0.label == label }
    }

    func uniqueLabel(_ label:String,verb:String) -> Bool {
        let names = verb == "press" ? pressLabels : fields.map(\.label)
        return names.filter { $0.caseInsensitiveCompare(label) == .orderedSame }.count == 1
    }
    // Read only the requested control. Never put occupied values in provider context.
    func matches(_ label:String,_ expected:TaskChain.Expected,node:AXUIElement? = nil) throws -> Bool {
        let matches = fields.filter { $0.owner === expected.owner && $0.label.caseInsensitiveCompare(label) == .orderedSame }
        guard matches.count == 1, let field = matches.first, field.title == expected.title,
              node.map({CFEqual(field.node,$0)}) ?? true, (field.verb == "toggle") == expected.checkbox else {return false}
        try field.owner.validate()
        let value = field.owner.attr(field.node,kAXValueAttribute)
        if expected.checkbox {return (value as? NSNumber)?.stringValue == expected.value}
        return value as? String == expected.value
    }
    // Only expose repeatable, unambiguous numeric controls. Unrelated
    // buttons and navigation never participate in a model-generated batch.
    var keypadLabels:[String] {
        guard !partial else {return []}
        let digits = (0...9).map(String.init)
        let allowed = Set(digits + ["Point","All Clear","Clear","Add","Subtract","Multiply","Divide","Equals"])
        let labels = controls.filter {$0.verb == "press" && allowed.contains($0.label) &&
            uniqueLabel($0.label,verb:"press")}.map(\.label)
        return labels.contains("Equals") && digits.allSatisfy(labels.contains) ? labels : []
    }

    func resolve(_ move:NextMove) throws -> Control {
        guard move.target > 0, move.target <= controls.count else { throw Problem("No matching control. Nothing executed.") }
        let control = controls[move.target-1]
        if control.verb == "fill" {
            guard !move.text.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty, move.text.count <= 800,
                  !move.text.unicodeScalars.contains(where:{ CharacterSet.controlCharacters.contains($0) && $0 != "\n" })
            else {throw Problem("Missing or invalid field value.")}
        }
        return control
    }
    struct Outcome {
        let message:String
        let observed:TaskScreen?
    }

    func fileChanged(since original:TaskScreen) -> Bool {
        guard let before = original.fileArea, before.matches(fileArea),
              let old = before.content, let new = fileArea?.content else {return false}
        return old != new
    }

    func sameView(as other:TaskScreen) -> Bool {
        current == other.current && partial == other.partial &&
            controls.elementsEqual(other.controls) { CFEqual($0.node,$1.node) }
    }

    func execute(_ move:NextMove,windows:[DesktopWindow],reviewedPicture:Bool = false,ticket:GlideInterruption.Ticket? = nil,attempt:GlideCommandBatch.Attempt? = nil,beforeInput:(() async throws -> Void)? = nil) async throws -> Outcome {
        let old = try resolve(move)
        let fresh = try TaskScreen(windows)
        if reviewedPicture && !sameView(as:fresh) {throw AgentPicture.ContentChanged()}
        let c = try fresh.resolve(move)
        guard current == fresh.current, CFEqual(c.node,old.node), c.title == old.title,
              c.owner === old.owner, c.name == old.name else {
            throw Problem("The screen changed. Inspect it again before acting.")
        }
        let owner = c.owner
        let element = c.node
        let prior = try TaskScreen([owner]).current
        try await beforeInput?()
        try owner.validate()
        try owner.checkOverlay()
        try ticket?.check()
        if c.verb == "fill" {
            guard owner.editorText(element) == "" else {throw Problem("The field changed.")}
            try ticket?.check()
            guard AXUIElementSetAttributeValue(element,kAXValueAttribute as CFString,move.text as CFString) == .success else {
                throw Problem("Couldn't fill the empty field. Check the app.")
            }
        } else {
            try owner.activate(element)
        }
        attempt?.markIssued()
        // Input has been issued exactly once. Only poll observations from here.
        let deadline = ContinuousClock.now.advanced(by:.milliseconds(2800))
        var delay = 40
        var candidate:String?
        while ContinuousClock.now < deadline {
            try await Task.sleep(for:.milliseconds(delay))
            delay = min(175,delay * 2)
            try Task.checkCancellation()
            guard ContinuousClock.now < deadline else {break}
            try owner.validate(afterPress:c.verb == "press")
            let message:String
            if c.verb == "fill" {
                guard owner.attr(element,kAXValueAttribute) as? String == move.text else {continue}
                message = c.name+" = "+move.text
            } else if c.verb == "press" {
                let updated = try TaskScreen([owner])
                // A title may change before the replacement controls arrive.
                guard updated.current != prior else {candidate = nil;continue}
                guard candidate == updated.current else {
                    candidate = updated.current
                    continue
                }
                message = c.name+" (window changed)"
                if windows.count == 1, ContinuousClock.now < deadline {
                    return Outcome(message:message,observed:updated)
                }
            } else {
                guard let value = owner.attr(element,kAXValueAttribute) as? NSNumber,
                      value.intValue == (c.verb == "check" ? 1 : 0) else {continue}
                message = c.name
            }
            // A verified field mutation is complete. Only the next decision
            // requires an all-window scan, after releasing the input lease.
            return Outcome(message:message,observed:nil)
        }
        throw Problem("Couldn’t verify “"+c.label+"” in "+(owner.owner.localizedName ?? "the app")+". Check before retrying.")
    }
}

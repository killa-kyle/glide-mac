import AppKit

enum InputCommand:GlideIdentifiedCommand {
    var commandKind:GlideCommandKind? {
        switch self {
        case .pointer(.move),.move: return .move
        case .pointer(.release): return .release
        case .pointer(.wheel),.scroll: return .scroll
        case .pointer(.pause): return .sleep
        case .pointer(.angle): return .angle
        case .pointer(.mark(let mark)): return mark.kind
        case .pointer(.down),.menu: return nil
        case .hold,.modifier: return .hold
        case .tapModifier: return .press
        case .click: return .click
        case .drag: return .drag
        case .key(let key,_): return key.flags.isEmpty ? .press : .hotkey
        case .text: return .text
        case .wait: return .wait
        }
    }

    case pointer(PointerCommand)
    case hold(KeyStroke), modifier(NativeModifier), tapModifier(NativeModifier)
    case move(String), click(String,Int), drag(String,String), scroll(Int32,Int32,String)
    case menu([String]), key(KeyStroke,Int), text(String), wait(Int)
}

struct InputBatch {
    let steps:[InputCommand]
    let lines:[String]
    var isSheetInput:Bool {
        for (index,step) in steps.enumerated() {
            switch step {
            case .text(let value) where index == 0 && value.rangeOfCharacter(from:.controlCharacters) == nil: break
            case .key(let key,_) where index == steps.count-1 && key.flags.isEmpty && [36,53].contains(key.code): break
            default: return false
            }
        }
        return !steps.isEmpty
    }
    static func parse(_ request:String,explicitActions:Bool = false) throws -> InputBatch? {
        let match = TaskGrounding.match
        let raw = request.replacingOccurrences(of:"\r\n",with:"\n").replacingOccurrences(of:#"(?i)^please\s+"#,with:"",options:.regularExpression)
            .trimmingCharacters(in:explicitActions ? .whitespacesAndNewlines : .whitespacesAndNewlines.union(CharacterSet(charactersIn:".!")))
        let visual = explicitActions && (raw.hasPrefix("angle ") || raw.hasPrefix("annotate ") || raw.hasPrefix("annotations.clear"))
        guard visual || match(raw,#"^(?:move|scroll|sleep)\s*[+\d-]"#) != nil || match(raw,#"^(?:move (?:the )?(?:cursor |pointer )?to|hover|choose menu|drag|scroll|hold|tap|press|hit|click|double[ -]click|type|wait)\s+"#) != nil else {return nil}
        let split = try NSRegularExpression(pattern:#"["“][^"”]*["”]|[;\n]\s*|,?\s+(?:and then|then|and)\s+(?=(?:move(?=[+\d-])|scroll(?=[+\d-])|sleep(?=\d)|release|move|hover|choose menu|drag|scroll|hold|tap|press|hit|click|double[ -]click|type|wait)(?:\b|(?=[+\d-])))"#,options:.caseInsensitive)
        var lines:[String] = [], start = raw.startIndex
        for m in split.matches(in:raw,range:NSRange(raw.startIndex...,in:raw)) {
            guard let r = Range(m.range,in:raw), !#""“"#.contains(raw[r.lowerBound]) else {continue}
            lines.append(String(raw[start..<r.lowerBound]))
            start = r.upperBound
        }
        lines.append(String(raw[start...]))
        lines = lines.map {$0.trimmingCharacters(in:.whitespaces)}
        let invalid = Problem("Use one clear action per step, joined with “then”. No input was sent.")
        var steps:[InputCommand] = []
        var native = false
        var unsupported = false
        var heldFlags:CGEventFlags = []
        var heldKeys = Set<CGKeyCode>()
        for line in lines {
            if explicitActions, let visual = try PointerCommand.visual(line) {
                steps.append(.pointer(visual))
                native = true
            } else if let command = try PointerCommand.parse(line) {
                if case .release = command {
                    heldFlags = []
                    heldKeys.removeAll()
                }
                steps.append(.pointer(command));native = true
            } else if let p = match(line,#"^choose menu (.+)$"#) {
                let path = p[0].components(separatedBy:CharacterSet(charactersIn:">›")).map {$0.trimmingCharacters(in:.whitespaces)}
                guard (2...6).contains(path.count), !path.contains("") else {throw invalid}
                steps.append(.menu(path));native = true
            } else if let p = match(line,#"^(?:move (?:the )?(?:cursor |pointer )?to|hover (?:over|on)) (.+)$"#) {
                steps.append(.move(p[0]));native = true
            } else if let p = match(line,#"^drag (?:from )?(.+?) (?:to|onto) (.+)$"#) {
                steps.append(.drag(p[0],p[1]));native = true
            } else if let p = match(line,#"^(double[ -])?click (?:on )?(.+)$"#) {
                steps.append(.click(p[1],p[0].isEmpty ? 1:2))
                // A standalone label normally goes through the agent's grounding path.
                // An explicit host action has no secondary planner.
                if explicitActions || !p[0].isEmpty || p[1].hasPrefix("(") {native = true}
            } else if let p = match(line,#"^scroll (up|down|left|right)(?: (\d{1,4})(?: (pixels?|lines?|pages?))?)?(?: (?:over|on|at) (.+))?$"#) {
                let unit = p[2].lowercased()
                let amount = p[1].isEmpty ? 420 : (Int(p[1]) ?? 0) * (unit.hasPrefix("line") ? 30 : unit.hasPrefix("page") ? 600 : 1)
                guard (1...4000).contains(amount) else {throw invalid}
                let dir = p[0].lowercased(), delta = Int32(amount) * (["down","right"].contains(dir) ? -1 : 1)
                let vertical = ["up","down"].contains(dir)
                steps.append(.scroll(vertical ? delta:0,vertical ? 0:delta,p[3].isEmpty ? "center":p[3]));native = true
            } else if let p = match(line,#"^tap (.+)$"#) {
                if let modifier = NativeModifier.named(p[0]) {
                    guard !heldFlags.contains(modifier.flags) else {throw invalid}
                    steps.append(.tapModifier(modifier))
                } else {
                    guard let key = KeyStroke.physical(p[0]), !heldKeys.contains(key.code) else {throw invalid}
                    steps.append(.key(key,25))
                }
                native = true
            } else if let p = match(line,#"^(?:press|hit) (?:the )?(.+?)(?: key)?$"#), let stroke = KeyStroke(p[0],commandHeld:heldFlags.contains(.maskCommand)) {
                if lines.count == 1 && stroke.flags.isEmpty && !line.lowercased().hasSuffix(" key") &&
                    ["home","end","delete","space"].contains(p[0].lowercased()) {return nil}
                guard !heldKeys.contains(stroke.code) else {throw invalid}
                steps.append(.key(stroke,25));native = true
            } else if let p = match(line,#"^hold (.+?) for (\d{1,4}) (ms|milliseconds?|seconds?)$"#),
                      let stroke = KeyStroke(p[0],commandHeld:heldFlags.contains(.maskCommand)), let amount = Int(p[1]) {
                let ms = amount * (p[2].lowercased().hasPrefix("s") ? 1000:1)
                guard (25...3000).contains(ms) else {throw invalid}
                guard !heldKeys.contains(stroke.code) else {throw invalid}
                steps.append(.key(stroke,ms));native = true
            } else if let p = match(line,#"^hold (?:key )?(.+)$"#) {
                let token = p[0].lowercased()
                if let modifier = NativeModifier.named(token) {
                    guard !heldFlags.contains(modifier.flags) else {throw invalid}
                    heldFlags.formUnion(modifier.flags)
                    steps.append(.modifier(modifier))
                } else {
                    guard let key = KeyStroke.physical(token) ?? KeyStroke(token,commandHeld:heldFlags.contains(.maskCommand)),
                          heldKeys.insert(key.code).inserted else {throw invalid}
                    for modifier in NativeModifier.additions(for:key.flags,active:heldFlags) {
                        heldFlags.formUnion(modifier.flags)
                    }
                    steps.append(.hold(key))
                }
                native = true
            } else if explicitActions, let literal = GlideEngineCommand.multilineLiteral(line) {
                guard heldFlags.isEmpty, heldKeys.isEmpty else {throw invalid}
                steps.append(.text(literal)); native = true
            } else if let p = match(line,#"^type ["“]([^"”]+)["”]$"#) {
                guard line.utf8.count <= GlideRequest.actionByteLimit, p[0].allSatisfy({String($0).utf16.count <= 20}), p[0].rangeOfCharacter(from:.controlCharacters) == nil else {throw invalid}
                steps.append(.text(p[0]));native = true
            } else if let p = match(line,#"^wait (\d+) (ms|milliseconds?|seconds?)$"#), let value = Int(p[0]), (1...3000).contains(value) {
                let ms = p[1].lowercased().hasPrefix("s") ? value*1000 : value
                guard ms <= 3000 else {throw invalid}
                steps.append(.wait(ms))
            } else {unsupported = true}
        }
        if !native {
            if match(raw,#"^type ["“]"#) != nil && match(raw,#"^type ["“][^"”]+["”] (?:in|into) .+$"#) == nil {throw invalid}
            if match(raw,#"^(drag|scroll|hold|hover|double[ -]click)\b"#) != nil {throw invalid}
            return nil
        }
        guard !unsupported, (1...GlideDecision.actionLimit).contains(steps.count) else {throw invalid}
        // A structured menu path contains literal labels. Words such as
        // "or" are not alternatives in a label. The executor still requires
        // one exact, enabled item at that path.
        let literalMenu = explicitActions && lines.count == 1 && steps.count == 1 && {
            if case .menu = steps[0] {return true}
            return false
        }()
        if !literalMenu {
            guard !TaskGrounding.readOnly(raw), !TaskGrounding.clauses(raw).isEmpty else {throw invalid}
        }
        return InputBatch(steps:try PointerCommand.resolve(steps,lines:lines),lines:lines)
    }
}

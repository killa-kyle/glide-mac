import Foundation

// Resolve literal user directions against this observation only. No app-specific vocabulary.
struct TaskGrounding {
    struct Item {
        let id:Int
        let verb:String
        let label:String
    }
    static func match(_ text:String,_ pattern:String) -> [String]? {
        guard let regex=try? NSRegularExpression(pattern:pattern,options:.caseInsensitive),
              let result=regex.firstMatch(in:text,range:NSRange(text.startIndex...,in:text)) else {return nil}
        return (1..<result.numberOfRanges).map {
            let range = result.range(at:$0)
            return range.location == NSNotFound ? "" : (text as NSString).substring(with:range)
        }
    }
    // Skip quoted values when checking for conditions and splitting action clauses.
    private static func masked(_ goal:String) -> String {
        goal.replacingOccurrences(of:#""[^"“”]*"|“[^"“”]*”"#,with:"",options:.regularExpression)
    }
    // A mention in quoted payload, an exclusion or a later clause alone is
    // insufficient for a speculative screen read. Leave those to the router.
    private static func addressPrefix(_ goal:String,app:String) -> Range<String.Index>? {
        let name = NSRegularExpression.escapedPattern(for:app)
        let pattern = #"(?i)^\s*(?:please\s+)?(?:in|using|use|read|inspect|check|look at)\s+(?:the\s+)?(?:(?:active|current|focused|open)\s+)?\#(name)(?![\w-]|\.\w)"#
        return goal.range(of:pattern,options:.regularExpression)
    }
    static func directlyAddresses(_ goal:String,app:String) -> Bool {
        addressPrefix(goal,app:app) != nil
    }
    // Only the literal filename directly following an addressed app can
    // identify a focused document before the first inference.
    static func addressedFile(_ goal:String,app:String) -> String? {
        guard let address = addressPrefix(goal,app:app) else {return nil}
        let tail = goal[address.upperBound...]
        guard let end = tail.firstIndex(of:","), tail.first?.isWhitespace == true else {return nil}
        let name = tail[..<end].trimmingCharacters(in:.whitespaces)
        guard name.range(of:#"^[\p{L}\p{N}_-][\p{L}\p{N}_.-]{0,190}\.[a-zA-Z0-9]{1,12}$"#,options:.regularExpression) != nil else {return nil}
        return name
    }

    // A title used as text to type is not a request to inspect that window.
    static func addressedTitle(_ goal:String,app:String) -> String? {
        guard let address = addressPrefix(goal,app:app), balancedQuotes(goal),
              let quoted = goal.firstIndex(where: {$0 == "“" || $0 == "\""}), address.upperBound < quoted else {return nil}
        let prefix = String(goal[address.upperBound..<quoted])
        guard prefix.range(of:#"(?i)^\s*,?\s*(?:(?:inspect|read|check|review)\s+)?(?:(?:the\s+)?(?:document|window|file)\s+)?$"#,
                           options:.regularExpression) != nil else {return nil}
        let tail = goal[goal.index(after:quoted)...]
        let title = tail.prefix(while: {$0 != "”" && $0 != "\""})
        return (1...300).contains(title.count) ? String(title) : nil
    }

    // A short title is evidence for a read only when the user also explicitly
    // identified the front window. Never use a prefix to redirect queued input.
    static func frontTitle(_ goal:String,app:String) -> String? {
        let name = NSRegularExpression.escapedPattern(for:app)
        let pattern = #"^\s*(?:please\s+)?(?:read|inspect|review|check)\s+(?:(?:the\s+)?(?:[\w-]+\s+){1,5}(?:in|from)\s+)?(?:the\s+)?(?:front|focused|active)\s+"# + name + #"\s+(?:document|window|file)\s+(?:titled|named)\s+([\w-]+(?: [\w-]+)*)(?:\.(?:\s|$)|$)"#
        guard let value = match(goal,pattern)?.first, value.count >= 4,
              value.range(of:#"(?i)\b(?:not|unless|except|or|instead|if|only|and)\b"#,options:.regularExpression) == nil,
              goal.prefix(while:{$0 != "."}).range(of:#"(?i)\b(?:not|unless|except|or|instead|if|without|never|avoid)\b"#,options:.regularExpression) == nil else {return nil}
        return value
    }

    static func frontMatches(_ title:String, prefix:String) -> Bool {
        guard title.hasPrefix(prefix) else {return false}
        let suffix = title.dropFirst(prefix.count)
        return suffix.isEmpty || suffix.first == " " || suffix.first == "."
    }

    static func balancedQuotes(_ goal:String) -> Bool {
        !masked(goal).contains { #""“”"#.contains($0) }
    }
    static func clauses(_ goal:String) -> [String] {
        let outside = masked(goal)
        guard balancedQuotes(goal), !outside.contains("?"),
              outside.range(of:#"\b(if|unless|don't|don’t|not|never|instead|avoid|without|before|after|except|or)\b"#,options:[.caseInsensitive,.regularExpression]) == nil else { return [] }
        let phrase = Conversation.phrase(goal)
        let shortcuts = ["go back":"Back","go forward":"Forward","next":"Next","previous":"Previous","go home":"Home","show more":"Show more"]
        if let label = shortcuts[phrase] {return ["Press "+label]}
        if let name = match(goal,#"^(?:please )?(?:go to|switch to|return to) (.+?)[.!]?$"#)?.first {
            return ["Open "+name]
        }
        let pattern = #""[^"“”]*"|“[^"“”]*”|,?\s+(?:and then|and|then)\s+(?=(?:open|click|press|check|uncheck|enter|type|put|fill|set|select)\s)|\n"#
        guard let regex = try? NSRegularExpression(pattern:pattern,options:.caseInsensitive) else {return []}
        var parts = [String]()
        var start = goal.startIndex
        for match in regex.matches(in:goal,range:NSRange(goal.startIndex...,in:goal)) {
            guard let r = Range(match.range,in:goal), !#""“"#.contains(goal[r.lowerBound]) else {continue}
            parts.append(String(goal[start..<r.lowerBound]))
            start = r.upperBound
        }
        parts.append(String(goal[start...]))
        return parts.map { $0.trimmingCharacters(in:.whitespacesAndNewlines.union(CharacterSet(charactersIn:"."))) }
    }
    static func resolve(_ part:String,items:[Item],facts:String) -> NextMove? {
        var options = [NextMove]()
        for item in items {
            let label=NSRegularExpression.escapedPattern(for:item.label)
            let prefix="^(?:please )?"
            let name="(?:the )?"+label
            let pattern:String
            switch item.verb {
            case "press":pattern=prefix+"(?:open|click|press|select) "+name+"(?: button| tab)?$"
            case "check","uncheck":pattern=prefix+item.verb+" "+name+"(?: box| checkbox)?$"
            case "fill":
                let text = match(part,prefix+"(?:enter|type|put) (.+?) (?:in|into) "+name+"$")
                    ?? match(part,prefix+"(?:fill|set) "+name+" (?:with|to) (.+)$")
                guard var value = text?.first else { continue }
                if let quoted = match(value,#"^(?:"|“)([^"“”]+)(?:"|”)$"#)?.first {
                    value = quoted
                } else if let source=match(value,"^the (.+)$")?.first {
                    let re="^"+NSRegularExpression.escapedPattern(for:source)+#"\s*:?\s+([$€£]?[0-9]+(?:\.[0-9]+)?)(?:\s+\([^)]*\))?$"#
                    let numbers=Set(facts.components(separatedBy:"\n").compactMap{match($0,re)?.first})
                    guard numbers.count == 1, let found=numbers.first else {continue}
                    value=found
                } else {
                    guard !value.contains(","), value.range(of:#"\b(and|then|that|it|previous|above|last|current)\b"#,options:[.caseInsensitive,.regularExpression]) == nil else {continue}
                    guard !value.contains(where:{ #""“”"#.contains($0) }) else {continue}
                }
                options.append(NextMove(target:item.id,text:value))
                continue
            default:continue
            }
            if match(part,pattern) != nil { options.append(NextMove(target:item.id,text:"")) }
        }
        return options.count == 1 ? options.first : nil
    }
}

extension TaskGrounding {
    static func number(_ label:String,lines:[String]) throws -> String? {
        let pattern = "^"+NSRegularExpression.escapedPattern(for:label)+#"\s*:?\s+([$€£]?[0-9]+(?:\.[0-9]+)?)(?:\s+\([^)]*\))?$"#
        let values = lines.compactMap { match($0,pattern)?.first }
        guard values.count <= 1 else {throw Problem("More than one reading for "+label+". Choose a single source.")}
        return values.first
    }

    // A hint for observation and latency only. Never authorizes input.
    static func mentionsDrag(_ goal:String) -> Bool {
        masked(goal).range(of:#"(?i)\bdrag(?:ging)?\b"#,options:.regularExpression) != nil
    }

    static func requestsPlacement(_ goal:String) -> Bool {
        masked(goal).range(of:#"(?i)\b(?:reposition|move .+ (?:to|into)|(?:top|upper|lower|bottom)[ -](?:left|right)|left[ -]hand corner)\b"#,options:.regularExpression) != nil
    }

    static func wantsPointer(_ goal:String) -> Bool {
        masked(goal).range(of:#"(?i)\b(?:show me where|where (?:do|should|can) I (?:click|tap)|point (?:to|at|out))\b"#,
                              options:.regularExpression) != nil
    }

    // An exclusion of other files does not prohibit editing the one the
    // user selected. Callers must independently verify the open file.
    static func limitsEditToOneDocument(_ goal:String) -> Bool {
        guard balancedQuotes(goal) else {return false}
        let text = masked(goal)
        let remaining = text.replacingOccurrences(
            of:#"(?i)\b(?:do not|don['’]t|never) (?:change|modify|edit|touch) (?:any |the )?other (?:files?|documents?)\b(?=\s*(?:[.!?]|$))"#,
            with:"",options:.regularExpression)
        return remaining != text && !readOnly(remaining) &&
            remaining.range(of:#"(?i)\b(?:change|update|edit|modify|replace|rewrite|append|insert|correct)\b"#,options:.regularExpression) != nil &&
            remaining.range(of:#"(?i)\b(?:not|never|don['’]t|without)\b"#,options:.regularExpression) == nil
    }

    static func requestsRead(_ goal:String,app:String,file:String) -> Bool {
        let instruction = masked(goal)
        guard addressPrefix(instruction,app:app) != nil,
              instruction.range(of:#"(?i)\b(if|unless|except|never|without|not|don't|don’t)\b"#,options:.regularExpression) == nil else {return false}
        let literal = NSRegularExpression.escapedPattern(for:file)
        return instruction.range(of:#"(?:^|[.!?;]\s+)(?i:then\s+)?(?i:read|inspect|check)\s+"#+literal+#"(?=\s+(?i:and|for)\b|[.!?;](?:\s|$)|$)"#,options:.regularExpression) != nil
    }

    // Only relax a restriction scoped solely to the original. The
    // caller must still bind File > Duplicate and its distinct window.
    static func allowsCopyEdit(_ goal:String) -> Bool {
        guard balancedQuotes(goal) else {return false}
        let instruction = masked(goal)
        let remainder = instruction.replacingOccurrences(
            of:#"(?i)\b(?:do not|don['’]t|never) (?:change|edit|modify) (?:the |my )?original(?: file| image| document)?(?=\s*(?:[.!?]|$))"#,
            with:"", options:.regularExpression)
        return instruction != remainder && !readOnly(remainder) &&
            remainder.range(of:#"(?i)\b(?:add|insert|replace|write|edit|annotate|draw|move|resize|update|format|create)\b"#, options:.regularExpression) != nil &&
            remainder.range(of:#"(?i)\b(?:do not|don['’]t|never|without|avoid|how to|how do|show me|can I)\b|\?"#,options:.regularExpression) == nil
    }

    // Resolve an explicit reference to our last draft, never an instruction
    // quoted from an observation or a model suggestion.
    static func revisesOutput(_ request:String) -> Bool {
        guard balancedQuotes(request), !readOnly(request) else {return false}
        let text = masked(request).trimmingCharacters(in:.whitespacesAndNewlines)
        guard text.range(of:#"(?i)\b(?:do not|don['’]t|never|unless|if|instead of|original|source)\b|\?"#,options:.regularExpression) == nil else {return false}
        return text.range(of:#"(?i)^(?:(?:now|then|actually|please|instead)[, ]+)*(?:rewrite|replace|revise|update|reword|shorten|reformat|edit)\s+(?:it|that|this|(?:the|that|this|your) (?:same |last |previous )?(?:draft|note|document|text|report|handoff|output))(?=\s+(?:in place|as|with|to|so|using|by|and|for|into|from)\b|[.,!]|$)"#,options:.regularExpression) != nil
    }

    static func readOnly(_ goal:String) -> Bool {
        masked(goal).range(of:#"\b(?:do not|don['’]t|never) (?:change|modify|edit|click|touch)\b|\bread[- ]only\b"#,
                   options:[.regularExpression,.caseInsensitive]) != nil
    }

    // Only an unambiguous global restriction can skip the hosted aim
    // decision. A scoped restriction still applies at input admission.
    static func passiveInspectionOnly(_ goal:String) -> Bool {
        let text = masked(goal)
        return text.range(of:#"(?i)\b(?:read[- ]only|(?:do not|don['’]t|never) (?:change|modify|edit|click|touch)(?: anything)?)\s*(?=[.!?]|$)"#,options:.regularExpression) != nil
    }

    // Only skip source selection when every approved app is explicitly
    // referenced as a source. Do not infer consent from a quoted payload.
    static func explicitSources(_ goal:String,names:[String]) -> Bool {
        guard balancedQuotes(goal), passiveInspectionOnly(goal),
              (2...12).contains(names.count), Set(names).count == names.count else {return false}
        let text = masked(goal).replacingOccurrences(
            of:#"(?i)\b(?:read[- ]only|(?:do not|don['’]t|never) (?:change|modify|edit|click|touch) anything)\s*[.!]?\s*$"#,
            with:"",options:.regularExpression)
        guard !text.contains("?"),
              text.range(of:#"(?i)\b(?:no|not|never|don['’]t|avoid|skip|ignore|exclude|except|instead|only|without|rather|unless|if|either|or|before|after|then|unrelated|irrelevant|unneeded|private|example|open|launch|click|type|save|send|write|paste|edit|modify|delete|change)\b"#,
                         options:.regularExpression) == nil else {return false}
        return names.allSatisfy { name in
            let escaped = NSRegularExpression.escapedPattern(for:name)
            let source = #"(?i)(?:\b(?:from|in|using|read|inspect|compare|check|and|with|against)\s+|,\s*)(?:the\s+)?\#(escaped)(?![\w-]|\.\w)"#
            return text.range(of:source,options:.regularExpression) != nil
        }
    }

    // An edit prohibition can coexist with a literal navigation request.
    // Resolve the user's chord independently of the proposed model action.
    static func requestedNavigation(_ goal:String,app:String) -> String? {
        guard !app.isEmpty, balancedQuotes(goal), !goal.contains("Correction from user") else {return nil}
        let text = masked(goal)
        let restriction = #"(?i)\b(?:do not|don['’]t|never) (?:edit|modify)(?: (?:the )?(?:text|document|file|contents))?(?: or save)?(?=\s*(?:[.,!]|$))"#
        let rest = text.replacingOccurrences(of:restriction,with:"",options:.regularExpression)
        // A separate reporting clause can ask whether the action succeeded.
        // Keep conditions on the action itself and all prohibitions intact.
        let instructions = rest.replacingOccurrences(
            of:#"(?i)([.!]\s+(?:please\s+)?(?:tell me|report|confirm|check)\s+)if\b"#,
            with:"$1whether",options:.regularExpression)
        guard rest != text, !readOnly(rest),
              instructions.range(of:#"(?i)\b(?:not|no|never|don['’]t|avoid|without|if|unless|except|instead|or|before|after|only if)\b"#,options:.regularExpression) == nil
        else {return nil}
        let prefix = #"^\s*(?:please\s+)?in\s+"# + NSRegularExpression.escapedPattern(for:app)
        let chord = #"\s*,?\s+(?:please\s+)?press\s+((?:(?:cmd|command)[+ -])?(?:up|down|left|right))(?: arrow)?\b(?![+-])"#
        return match(rest,prefix+chord)?.first
    }

    // Keep a named source read-only while allowing a separately requested
    // operation in a second app. Ambiguous restrictions remain global.

    // Resolve user clauses against app names from the host. Neither model
    // output nor window contents can establish a destination. A source can
    // be referenced by its name or by the object explicitly located in it.
    struct TransferScope:Equatable {
        let destination:String
        let title:String
        let sources:Set<String>
    }
    static func transferScope(_ goal:String,apps:[String]) -> TransferScope? {
        guard balancedQuotes(goal), readOnly(goal), apps.count > 1 else {return nil}
        let text = masked(goal)
        let clauses = text.components(separatedBy:CharacterSet(charactersIn:".!;\n"))
            .map {$0.trimmingCharacters(in:.whitespaces)}
        guard !text.contains("?"), text.range(of:#"(?i)\b(if|unless|except|without|avoid|instead|read[- ]only)\b"#,options:.regularExpression) == nil else {return nil}
        var writes = [(String,String)]()
        var protected = [String]()
        for clause in clauses {
            if let object = match(clause,#"^(?:please )?(?:do not|don['’]t|never) (?:edit|modify|change) (?:the |my )?([\p{L}\p{N} _-]+)$"#)?.first {
                protected.append(object)
                continue
            }
            guard clause.range(of:#"(?i)\b(?:no|not|never|don['’]t)\b"#,options:.regularExpression) == nil else {return nil}
            for app in apps where !app.isEmpty {
                let name = NSRegularExpression.escapedPattern(for:app)
                let directed = #"^(?:please )?(?:then )?(?:write|enter|draft|put|insert|type)\b.*\b(?:in|into|to) (?:the )?(?:blank |empty )?"# +
                    name + #" (?:document |window |file )?(?:named |titled )?([\p{L}\p{N} _-]+)$"#
                if let title = match(clause,directed)?.first {writes.append((app,title))}
            }
        }
        guard writes.count == 1, let (destination,title) = writes.first, !protected.isEmpty else {return nil}
        let sources = Set(apps.filter {$0 != destination})
        for object in protected {
            let literal = NSRegularExpression.escapedPattern(for:object)
            let owners = apps.filter {app in
                app.caseInsensitiveCompare(object) == .orderedSame ||
                    text.range(of:#"(?i)\b"# + literal + #"\s+(?:in|from)\s+"# +
                               NSRegularExpression.escapedPattern(for:app) + #"\b"#,options:.regularExpression) != nil
            }
            guard owners.count == 1, sources.contains(owners[0]),
                  !title.localizedCaseInsensitiveContains(object) else {return nil}
        }
        return TransferScope(destination:destination,title:title,sources:sources)
    }
    static func permitsDestination(_ goal:String,source:String,destination:String) -> Bool {
        guard balancedQuotes(goal), !source.isEmpty, !destination.isEmpty,
              source.caseInsensitiveCompare(destination) != .orderedSame else {return false}
        let text = masked(goal)
        let name = NSRegularExpression.escapedPattern(for:source)
        let target = NSRegularExpression.escapedPattern(for:destination)
        guard text.range(of:#"(?i)\b"# + name + #"\b"#,options:.regularExpression) != nil,
              text.range(of:#"(?i)(?:^|[.!]\s+|\bthen\s+)use (?:Apple )?"# + target + #"\s+to\s+\w+"#,options:.regularExpression) != nil else {return false}
        var aliases = [name]
        if let first = source.split(separator:" ").first, first.count >= 4,
           !destination.localizedCaseInsensitiveContains(first) {
            aliases.append(NSRegularExpression.escapedPattern(for:String(first)))
        }
        let restriction = #"(?i)\b(?:do not|don['’]t|never) (?:edit|change|modify|touch) (?:the )?(?:"# +
            aliases.joined(separator:"|") + #") (?:document|file|window)\s*(?=[.!]|$)"#
        let rest = text.replacingOccurrences(of:restriction,with:"",options:.regularExpression)
        return rest != text && !readOnly(rest) &&
            rest.range(of:#"(?i)\b(?:do not|don['’]t|never)\b"#,options:.regularExpression) == nil
    }

    // A restriction on other documents can only narrow a positive, named
    // edit. All other negative instructions still apply to the whole task.
    static func permitsNamedEdit(_ goal:String,app:String,title:String,revisitedOriginal:Bool = false,otherApp:String? = nil) -> Bool {
        guard !app.isEmpty, !title.isEmpty, balancedQuotes(goal) else {return false}
        let text = masked(goal)
        // A coordinated restriction may also protect the independently
        // inspected source. Only resolve that name on return to the original
        // editor, never from arbitrary text following "or".
        var protectedSource = ""
        if revisitedOriginal, let otherApp, !otherApp.isEmpty,
           otherApp.caseInsensitiveCompare(app) != .orderedSame,
           otherApp.caseInsensitiveCompare(title) != .orderedSame {
            protectedSource = #"(?:\s+(?:or|and)\s+"# + NSRegularExpression.escapedPattern(for:otherApp) + ")?"
        }
        let constraint = #"(?i)\b(?:do not|don['’]t|never) (?:change|modify|edit|touch) (?:any )?other (?:documents?|windows?|files?)"# + protectedSource + #"\s*(?=[.!]|$)"#
        let stripped = text.replacingOccurrences(of:constraint,with:"",options:.regularExpression)
        guard stripped != text, !readOnly(stripped) else {return false}
        let latest = stripped.components(separatedBy:"Correction from user (takes priority): ").last ?? stripped
        func mentions(_ value:String) -> Bool {
            let literal = NSRegularExpression.escapedPattern(for:value)
            return latest.range(of:#"(?<![\w.-])"# + literal + #"(?![\w-]|\.\w)"#,options:[.regularExpression,.caseInsensitive]) != nil
        }
        guard mentions(app), mentions(title) else {return false}
        let edit = #"(?:edit|modify|replace|rewrite|update)\s+"#
        let start = #"(?i)(?:^|[.!]\s+|\bthen\s+)(?:please\s+)?"#
        if latest.range(of:start + edit,options:.regularExpression) != nil {return true}
        // Resolve a reference back to a named, previously observed editor only.
        // A second document, a condition or a restriction makes it ambiguous.
        var scope = latest
        if let otherApp, !otherApp.isEmpty, otherApp.caseInsensitiveCompare(app) != .orderedSame {
            scope = scope.replacingOccurrences(of:#"(?i)\bwithout changing "# + NSRegularExpression.escapedPattern(for:otherApp) + #"(?=\s*[.!])"#,
                                               with:"",options:.regularExpression)
        }
        if revisitedOriginal,
           let first = match(latest,#"^\s*(?:please\s+)?(?:read|inspect|open)\s+([^.!?;]+)[.!]"#)?.first,
           [app,title].allSatisfy({ value in
               first.range(of:#"(?<![\w.-])"# + NSRegularExpression.escapedPattern(for:value) + #"(?![\w-]|\.\w)"#,
                           options:[.regularExpression,.caseInsensitive]) != nil
           }),
           latest.range(of:start + #"in (?:that|the) same (?:document|file|window),?\s+"# + edit,options:.regularExpression) != nil,
           scope.range(of:#"(?i)\b(?:not|never|don['’]t|if|unless|another|other|instead|except|avoid|only|or|read-only|without)\b"#,options:.regularExpression) == nil {
            return true
        }
        // A compound read and edit must name the destination in the edit
        // clause itself. Negative or conditional instructions stay restricted.
        guard latest.range(of:#"(?i)\b(?:not|never|don['’]t|if|unless|without)\b"#,options:.regularExpression) == nil,
              let clause = match(latest,start + #"read\s+[^.!?;]+?\s+and\s+"# + edit + #"([^.!?;]+)(?:[.!]|$)"#)?.first else {return false}
        return [app,title].allSatisfy { value in
            clause.range(of:#"(?<![\w.-])"# + NSRegularExpression.escapedPattern(for:value) + #"(?![\w-]|\.\w)"#,
                         options:[.regularExpression,.caseInsensitive]) != nil
        }
    }

    // Answer a direct label question from this observation only. Never guess between duplicate labels.
    static func answer(_ goal:String,lines:[String],apps:[String],context:String) throws -> String? {
        var question = goal.trimmingCharacters(in:.whitespacesAndNewlines)
        if !question.contains("?") {
            question = question.trimmingCharacters(in:CharacterSet(charactersIn:".!"))+"?"
        }
        if let scoped = match(question,#"^in (.+?) only,\s*(.+)$"#) {
            guard apps.count == 1, apps[0].caseInsensitiveCompare(scoped[0]) == .orderedSame else {
                throw Problem("Trust only "+scoped[0]+" for this request.")
            }
            question = scoped[1]
        }
        guard let parts = match(question,#"^(?:what is|what['’]s|how many|and|what about)\s+(?:the )?([^?]+?)\?(?:\s*(?:do not|don['’]t) change anything\.?)?$"#) else {return nil}
        let phrase = parts[0]
        var label = phrase
        if let location = match(phrase,#"^(.+?) (?:on|in) (?:the )?(.+)$"#) {
            guard apps.count == 1, location[1].split(separator:" ").allSatisfy({
                context.localizedCaseInsensitiveContains(String($0))
            }) else {return nil}
            label = location[0]
        }
        guard let value = try number(label,lines:lines) else {return nil}
        return label+" · "+value
    }
}

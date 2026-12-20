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

    static func readOnly(_ goal:String) -> Bool {
        masked(goal).range(of:#"\b(?:do not|don['’]t|never) (?:change|modify|edit|click|touch)\b|\bread[- ]only\b"#,
                   options:[.regularExpression,.caseInsensitive]) != nil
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

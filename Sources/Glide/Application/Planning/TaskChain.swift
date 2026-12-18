import AppKit

/// Explicit read/copy/verify requests stay local. Compile the whole request before any input.
struct TaskChain {
    enum Step:Equatable {
        case read(String), press(String), enter(String,String), copy(String,String), toggle(String,Bool), verify(String)
    }
    struct Expected {
        let owner:DesktopWindow
        let title:String
        let value:String
        let checkbox:Bool
    }
    let steps:[Step]
    var index = 0
    var readings:[String:String] = [:]
    var expected:[String:Expected] = [:]
    var progress:String { "Step \(index+1) of \(steps.count)" }

    static func parse(_ goal:String) throws -> TaskChain? {
        let text = goal.trimmingCharacters(in:.whitespacesAndNewlines)
        guard text.range(of:#"^(?:please )?(?:read|enter)\s"#,options:[.regularExpression,.caseInsensitive]) != nil,
              text.range(of:#"\bverify\b"#,options:[.regularExpression,.caseInsensitive]) != nil else {return nil}
        let invalid = Problem("Use Read, Enter, Open, Copy … into …, Check or Uncheck, then Verify with exact labels.")
        guard !text.contains(where:{ #""“”"#.contains($0) }), !TaskGrounding.clauses(text).isEmpty else {throw invalid}
        let normalized = text.replacingOccurrences(of:#"^please\s+"#,with:"",options:[.regularExpression,.caseInsensitive])
            .replacingOccurrences(of:#"(?i)(?:\.(?=\s|$)|[;\n])+\s*(?:(?:and then|then|and)\s+)?|(?:,\s*|,?\s+(?:and then|then|and)\s+)(?=(?:read|enter|open|click|press|return to|reopen|copy|check|uncheck|verify)\s)"#,with:"\n",options:.regularExpression)
        var steps = [Step]()
        var sources = Set<String>(), destinations = Set<String>(), checks = Set<String>()
        var toggles = Set<String>()
        func labels(_ text:String) throws -> [String] {
            let labels = text.replacingOccurrences(of:#"(?i),\s*(?:and\s+)?|\s+and\s+"#,with:"\n",options:.regularExpression).components(separatedBy:"\n")
            guard labels.allSatisfy({!$0.isEmpty && $0.count <= 125}) else {throw invalid}
            return labels
        }
        for line in normalized.split(separator:"\n") {
            let part = line.trimmingCharacters(in:.whitespaces)
            guard let m = TaskGrounding.match(part,#"^(read|enter|open|click|press|return to|reopen|copy|check|uncheck|verify)\s+(.+)$"#) else { throw invalid }
            let verb = m[0].lowercased(), body = m[1]
            if !checks.isEmpty && verb != "verify" {throw invalid}
            switch verb {
            case "read":
                for name in try labels(body) {
                    guard sources.insert(name.lowercased()).inserted else {throw invalid}
                    steps.append(.read(name))
                }
            case "enter":
                guard let fields = TaskGrounding.match(body,#"^([$€£]?[0-9]+(?:\.[0-9]+)?)\s+(?:into|in)\s+(.+)$"#),
                      destinations.insert(fields[1].lowercased()).inserted else {throw invalid}
                steps.append(.enter(fields[0],fields[1]))
            case "copy":
                for pair in try labels(body) {
                    guard let fields = TaskGrounding.match(pair,#"^(?:copy )?(.+?)\s+(?:into|to|in)\s+(.+)$"#),
                          sources.contains(fields[0].lowercased()),
                          destinations.insert(fields[1].lowercased()).inserted else {throw invalid}
                    steps.append(.copy(fields[0],fields[1]))
                }
            case "check","uncheck":
                let key = body.lowercased()
                guard !destinations.contains(key) || toggles.contains(key) else {throw invalid}
                toggles.insert(key)
                destinations.insert(key)
                steps.append(.toggle(body,verb == "check"))
            case "verify":
                if body.lowercased() == "all" || (body.lowercased() == "all three" && destinations.count == 3) {
                    guard checks.isEmpty else {throw invalid}
                    checks = destinations
                    steps += checks.sorted().map { .verify($0) }
                    continue
                }
                for name in try labels(body) {
                    guard destinations.contains(name.lowercased()), checks.insert(name.lowercased()).inserted else {throw invalid}
                    steps.append(.verify(name))
                }
            default: steps.append(.press(body))
            }
        }
        guard !checks.isEmpty, checks == destinations, steps.count <= 32 else {
            throw Problem("Verify every edited label at the end. Maximum 32 steps.")
        }
        return TaskChain(steps:steps)
    }

    @MainActor mutating func next(_ screen:TaskScreen) throws -> NextMove? {
        guard !screen.partial else {throw Problem("Window view is incomplete. Narrow the task before continuing.")}
        func action(_ label:String,_ verb:String,_ value:String = "") throws -> NextMove {
            let candidates = screen.controls.indices.filter {
                let c = screen.controls[$0]
                return c.verb == verb && c.label.caseInsensitiveCompare(label) == .orderedSame
            }
            guard candidates.count == 1, let id = candidates.first,
                  screen.uniqueLabel(label,verb:verb) else {
                throw Problem("Cannot uniquely \(verb) \(label). Check the current view and field state.")
            }
            return NextMove(target:id+1,text:value)
        }
        switch steps[index] {
        case .read(let label):
            guard let value = try TaskGrounding.number(label,lines:screen.staticLines) else {
                throw Problem("Need one visible number for "+label+".")
            }
            readings[label.lowercased()] = value
            return nil
        case .press(let label): return try action(label,"press")
        case .toggle(let label,let on): return try action(label,on ? "check":"uncheck")
        case .enter(let value,let label): return try action(label,"fill",value)
        case .copy(let source,let label):
            guard let value = readings[source.lowercased()] else {throw Problem("Missing reading for "+source)}
            return try action(label,"fill",value)
        case .verify(let label):
            guard let target = expected[label.lowercased()], try screen.matches(label,target) else {
                throw Problem("Verification failed for "+label+". Review the form. No retry was made.")
            }
            return nil
        }
    }
}

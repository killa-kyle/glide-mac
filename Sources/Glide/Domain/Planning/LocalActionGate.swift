import Foundation

/// Stage one runs per hypothesis. It has no desktop or provider access.
/// Index once per AX snapshot. Shortlists retain original, one-based AX IDs.
struct LocalActionGate {
    typealias Item = TaskGrounding.Item
    private let index:[(Item,String)]
    init(_ items:[Item]) {
        index = items.filter {["press","check","uncheck"].contains($0.verb)}
            .map {($0,Self.key($0.label))}
    }
    private static func key(_ text:String) -> String {
        text.lowercased().split(whereSeparator:{$0.isWhitespace}).joined(separator:" ")
    }

    struct Shortlist {
        let part:String
        let items:[Item]

        // Stage two uses the local literal selector. Lexical similarity alone
        // never authorizes a control. Uncertain choices are left to review.
        func select() -> NextMove? {
            TaskGrounding.resolve(part,items:items,facts:"")
        }
    }

    enum Decision {
        case wait, ambiguous, ready(Shortlist), rank(Shortlist)
    }

    static func needsRestatement(_ text:String) -> Bool {
        text.range(of:#"^(?:please )?(?:do not|don['’]t|never)\b|^(?:please )?(?:open|go to|switch to|press|select|click|check|uncheck)\b.*\b(?:actually|instead|wait|cancel|no|never mind|i meant|don['’]t|do not)\b"#,options:[.caseInsensitive,.regularExpression]) != nil
    }

    func evaluate(_ text:String,final:Bool) -> Decision {
        guard text.count <= 700, !Self.needsRestatement(text), !TaskGrounding.readOnly(text) else {return .wait}
        let clauses = TaskGrounding.clauses(text)
        guard clauses.count == 1, let part = clauses.first,
              let pair = TaskGrounding.match(part,#"^(?:please )?(open|press|select|click|check|uncheck) (.+)$"#)
        else {return .wait}
        let verb = ["check","uncheck"].contains(pair[0].lowercased()) ? pair[0].lowercased() : "press"
        let query = Self.key(pair[1])
        guard !query.isEmpty else {return .wait}
        let bare = query.hasPrefix("the ") ? String(query.dropFirst(4)) : query
        let suffixes = verb == "press" ? [""," button"," tab"] : [""," box"," checkbox"]
        let tokens = Set(bare.split(separator:" "))
        var exact = [Item](), prefixes = [Item](), related = [Item]()
        for (item,label) in index where item.verb == verb {
            if suffixes.contains(where:{label+$0 == query || label+$0 == bare}) {exact.append(item)}
            else if !bare.isEmpty && label.hasPrefix(bare) {prefixes.append(item)}
            else if verb == "press", bare.count >= 3, tokens.isSubset(of:Set(label.split(separator:" "))) {
                related.append(item)
            }
        }
        guard exact.count <= 1 else {return .ambiguous}
        if !final && (exact.isEmpty || !prefixes.isEmpty) {return .wait}
        if exact.isEmpty {
            guard prefixes.isEmpty else {return .ambiguous}
            guard !related.isEmpty else {return .wait}
            guard related.count <= 4 else {return .ambiguous}
            return .rank(Shortlist(part:part,items:related))
        }
        return .ready(Shortlist(part:part,items:exact+prefixes.prefix(3)))
    }
}

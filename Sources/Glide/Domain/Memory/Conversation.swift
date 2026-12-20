import Foundation

struct Conversation {
    // This only resolves a reference. The engine still decides what to do.
    static func refersToLastReply(_ request:String) -> Bool {
        let text = request.lowercased().split(whereSeparator:\.isWhitespace).joined(separator:" ")
        return text.range(of:#"^(?:please,? )?(?:(?:can|could|would|will) )?(?:you )?(?:(?:go ahead|continue|show me how|what about|how (?:do i|did you)|why|instead)\b|(?:(?:now|then|just) )?(?:do|try|check|show|explain|change|confirm|verify|use|fix|repeat|open|switch to) (?:me )?(?:it|that|this|those|the same)\b)"#,options:.regularExpression) != nil
    }

    typealias History = GlideTaskHistory<Turn>
    struct Turn:Codable,Equatable {
        enum Source:String,Codable {case typed, spoken}
        let source:Source
        let created:Date
        // Readings are live input capabilities and never survive serialization.
        enum CodingKeys:String,CodingKey {case source,created,request,response,factKey}
        let request:String
        let response:String
        var reading:String? = nil
        let factKey:String?
    }
    private(set) var history = History()
    var source:Turn.Source = .typed
    private var liveFrom = 1
    init() {}
    init(restoring snapshot:Data,checkpoint:History.Checkpoint) throws {
        history = try History(snapshot:snapshot,matching:checkpoint)
        liveFrom = history.nextTaskID
    }
    @discardableResult mutating func expire(_ period:HistoryRetention,now:Date = Date()) throws -> Bool {
        guard period != .session else {return false}
        let cutoff = now.addingTimeInterval(-Double(period.rawValue)*86400)
        let deleted = history.entries.filter {$0.value.created <= cutoff}.map(\.id)
        guard !deleted.isEmpty else {return false}
        return try history.apply(.init(base:history.checkpoint,append:[],deletions:deleted))
    }

    // Use allocation order, not the last eight surviving rows. Removing a
    // corrected fact must never bring an expired field value back into scope.
    var turns:[Turn] {
        history.entries.suffix(8).filter {$0.id >= max(liveFrom,history.nextTaskID - 8)}.map(\.value)
    }

    func matches(_ query:String,limit:Int) -> [History.Entry] {
        let term = query.trimmingCharacters(in:.whitespacesAndNewlines)
        var found:[History.Entry] = []
        var before:Int?
        while found.count < limit {
            guard let page = try? history.page(at:history.checkpoint,before:before), !page.isEmpty else {break}
            found += page.filter {term.isEmpty || $0.value.request.localizedCaseInsensitiveContains(term)
                || $0.value.response.localizedCaseInsensitiveContains(term)}
            before = page.last?.id
        }
        return Array(found.prefix(max(0,limit)))
    }

    var context:String {
        let messages = turns.suffix(8).map { ["request":$0.request,"result":$0.response] }
        guard !messages.isEmpty, let data = try? JSONSerialization.data(withJSONObject:messages,options:.sortedKeys) else {return ""}
        return String(decoding:data,as:UTF8.self)
    }

    private static func sensitive(_ text:String) -> Bool {
        let sensitive = #"\b(password|passcode|secret|token|api key|credit card|pin)\b"#
        return text.range(of:sensitive,options:[.caseInsensitive,.regularExpression]) != nil
    }

    @discardableResult mutating func remember(_ request:String,_ response:String,reading:String? = nil,factKey:String? = nil) -> Bool {
        guard !Self.sensitive(request+" "+response+" "+(reading ?? "")) else {return false}
        let turn = Turn(source:source,created:Date(),request:String(request.prefix(240)),response:String(response.prefix(320)),reading:reading,factKey:factKey)
        let deleted = history.entries.filter {factKey != nil && $0.value.factKey == factKey}.map(\.id)
        return (try? history.apply(.init(base:history.checkpoint,append:[turn],deletions:deleted))) == true
    }

    // Explicit personal facts never need a model call or a desktop action.
    mutating func fact(_ request:String) -> String? {
        let text = request.trimmingCharacters(in:.whitespacesAndNewlines.union(.punctuationCharacters))
        if let pair = TaskGrounding.match(text,#"^(?:(?:please )?remember (?:that )?|actually,? |correction,? )?(?:my|our) (.{1,60}?) is (.{1,140})$"#) {
            guard !Self.sensitive(text) else {return "I won’t save that sensitive detail."}
            let key = pair[0].lowercased()
            let answer = pair[0]+" · "+pair[1]
            return remember(request,answer,factKey:key) ? answer : "I couldn’t save that detail."
        }
        let key:String?
        if let name = TaskGrounding.match(text,#"^what did (?:I|we) (?:name|call) (?:the |my |our )?(.+)$"#)?.first {
            key = name.lowercased()+" name"
        } else {
            key = TaskGrounding.match(text,#"^(?:what is|what was|what['’]s) (?:my|our) (.+?)(?: again)?$"#)?.first?.lowercased()
        }
        if let key, let answer = history.entries.last(where:{$0.value.factKey == key}) {return answer.value.response}
        if key?.hasSuffix(" name") == true {return "I don’t have that name in this conversation."}
        if Self.phrase(text).hasPrefix("remember ") {
            return "Try saying “Remember my project name is Juniper.”"
        }
        return nil
    }

    enum FollowUp {
        case answer(String)
        case reading(String,String)
        case lookup(String)
    }

    // Conversation cues never enter the action planner. A correction can
    // change a named fact or point to a number, but cannot issue a command.
    mutating func followUp(_ request:String) -> FollowUp? {
        let phrase = Self.phrase(request)
        let unknown = FollowUp.answer("Which one did you mean? Say the name or label.")
        if let term = TaskGrounding.match(request,#"^(?:search (?:our |this )?conversation for|what did (?:we|i) say about) (.{1,100}?)\??$"#)?.first {
            guard !Self.sensitive(term) else {return .answer("I won’t look up that sensitive detail.")}
            let results = matches(term,limit:3).map {$0.value.request+" — "+$0.value.response}
            return .answer(results.isEmpty ? "I couldn’t find that in this conversation." : results.joined(separator:"\n"))
        }
        switch phrase {
        case "what did we discuss","what were we talking about","summarize our conversation","what do you remember":
            let recent = history.entries.suffix(4).map {String($0.value.response.prefix(100))}
            return .answer(recent.isEmpty ? "There’s nothing saved yet." : recent.joined(separator:"\n"))
        case "what did i say","what did i just say","what was my last message","what did i just ask","what did i ask","what was my last question":
            return .answer(history.entries.last?.value.request ?? "I don’t have an earlier request yet.")
        case "what was my first question","what did i originally ask":
            return .answer(history.entries.first?.value.request ?? "I don’t have an earlier request yet.")
        case "what was your previous answer","what was your last answer","repeat your last reply","repeat that","say that again","what was that again","what did you say","repeat your last answer":
            return .answer(history.entries.last?.value.response ?? "I don’t have a previous answer yet.")
        case "you misunderstood me","that’s not what i meant","that's not what i meant","no i meant","no, i meant":
            return unknown
        default: break
        }
        let text = request.trimmingCharacters(in:.whitespacesAndNewlines.union(.punctuationCharacters))
        let correction = TaskGrounding.match(text,#"^(?:(?:no|actually|sorry)[, ]+)?(?:i meant|i was asking about|i was talking about)\s+(.+)$"#)?.first
        let other = ["the other one","no, the other one","no the other one","what about the other one"].contains(phrase)
        guard correction != nil || other else {return nil}
        guard !Self.sensitive(text) else {return .answer("I won’t save that sensitive detail.")}
        let target = correction ?? "the other one"
        let isOther = Self.phrase(target) == "the other one"
        guard let last = turns.last else {return unknown}
        if let key = last.factKey, !isOther {
            guard target.count <= 140, target.range(of:#"\b(?:click|open|type|send|press|delete|run|instead|and then)\b"#,options:[.caseInsensitive,.regularExpression]) == nil else {return unknown}
            let result = key+" · "+target
            return .answer(remember(request,result,factKey:key) ? result : "I couldn’t save that detail.")
        }
        guard last.reading != nil else {return unknown}
        let label = target.replacingOccurrences(of:"^the ",with:"",options:[.caseInsensitive,.regularExpression])
        var seen = Set<String>()
        let readings = turns.reversed().filter { turn in
            guard turn.reading != nil, let name = turn.response.components(separatedBy:" · ").first else {return false}
            return seen.insert(name.lowercased()).inserted
        }
        let selected:Turn?
        if isOther {
            guard readings.count == 2 else {return unknown}
            selected = readings.last
        } else {
            selected = readings.first { $0.response.lowercased().hasPrefix(label.lowercased()+" · ") }
        }
        if let selected, let number = selected.reading {return .reading(selected.response,number)}
        return .lookup(label)
    }

    func recall(_ request:String) -> String? {
        let phrase = Self.phrase(request)
        guard let label = TaskGrounding.match(phrase,#"^what was (?:the )?(.+?)(?: again)?$"#)?.first else {return nil}
        if let answer = turns.last(where: { $0.reading != nil && $0.response.lowercased().hasPrefix(label+" · ") }) {
            return answer.response
        }
        return nil
    }

    // Match only complete social turns. "Hey Glide, open Notes" must
    // still reach planning, and a greeting must not replace a prior reading.
    static func socialReply(_ words:String) -> String? {
        let text = words.lowercased().split { $0.isWhitespace || $0.isPunctuation }.joined(separator:" ")
        let greeting = #"(?:hello|hi|hey|good morning|good afternoon|good evening)(?: there| glide)?"#
        if text.range(of:"^"+greeting+"$",options:.regularExpression) != nil {
            return "Hello!"
        }
        let question = text.replacingOccurrences(of:"^"+greeting+" ",with:"",options:.regularExpression)
        switch question {
        case "can you hear me", "are you listening", "are you there", "is this working":
            return "I’m here. What would you like to do?"
        case "thank you", "thanks", "thanks glide", "thank you glide":
            return "You’re welcome!"
        case "what can you do", "how can you help me":
            return "I can open apps, find things on the web, and work across windows. Try “Open Notes.”"
        default: return nil
        }
    }

    static func phrase(_ words:String) -> String {
        words.lowercased().trimmingCharacters(in:.whitespacesAndNewlines.union(.punctuationCharacters))
    }

    // Only a directly observed number can become field input through a pronoun.
    func fill(_ request:String,items:[TaskGrounding.Item]) throws -> NextMove? {
        guard let label = TaskGrounding.match(request,#"^(?:please )?(?:put|enter|copy|type) (?:that|it|that amount|that number|that value) (?:in|into|to) (.+?)[.!]?$"#)?.first else {return nil}
        guard let value = turns.last(where:{$0.reading != nil})?.reading else {
            throw Problem("Ask for a labeled number first. I don’t have a reading to use.")
        }
        let fields = items.filter { $0.verb == "fill" && $0.label.caseInsensitiveCompare(label) == .orderedSame }
        guard fields.count == 1, let field = fields.first else {throw Problem("I need one empty field named "+label+".")}
        return NextMove(target:field.id,text:value)
    }
}

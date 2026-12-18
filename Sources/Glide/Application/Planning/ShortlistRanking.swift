import Foundation

extension LocalActionGate.Shortlist {
    func ranked(using route:TaskRoute) async throws -> NextMove {
        let clarify = Problem("Which control did you mean? Say its full label.")
        if items.count == 1, let item = items.first, item.verb == "press" {
            return NextMove(target:item.id,text:"")
        }
        // A spoken shortlist stays on device, including during OpenAI sessions.
        guard route.apple || route.provider == .openai else {throw clarify}
        let choices = items.map { "\($0.id) \($0.verb) \($0.label)" }.joined(separator:"\n")
        let prompt = TaskContext(goal:part,history:[],previous:"",current:choices).prompt
        let move = try await TaskRoute().decide(prompt)
        try Task.checkCancellation()
        guard move.text.isEmpty, items.contains(where:{$0.id == move.target && $0.verb == "press"})
        else {throw clarify}
        return NextMove(target:move.target,text:"")
    }
}

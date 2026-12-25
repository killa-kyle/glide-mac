import AppKit

extension TaskScreen {
    func selection(_ text:String,preview:SpeechPreview?,prepared:SpeechPreview.Prepared?,route:TaskRoute) async throws -> (move:NextMove,reused:Bool,review:Bool)? {
        guard !partial else {return nil}
        let gate = preview?.gate ?? localGate
        let move:NextMove
        let reused:Bool
        var review = false
        if let prepared, prepared.snapshot == preview?.captured, prepared.text == text {
            move = prepared.move
            reused = true
        } else {
            switch gate.evaluate(text,final:true) {
            case .wait: return nil
            case .ambiguous: throw Problem("Which control did you mean? Say its full label.")
            case .rank(let candidates):
                move = try await candidates.ranked(using:route)
                reused = false
                review = true
            case .ready(let candidates):
                guard let exact = candidates.select() else {return nil}
                move = exact
                reused = false
            }
        }
        let c = try resolve(move)
        guard uniqueLabel(c.label,verb:c.verb), (try? c.owner.title()) == c.title else {
            throw Problem("The control changed or is ambiguous. Say the full label again.")
        }
        return (move,reused,review)
    }
}

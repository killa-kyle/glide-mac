import AppKit

/// A short-lived, local AX observation. Only local press and toggle choices can skip
/// the initial scan. TaskScreen.execute still compares a fresh tree and node.
@MainActor struct SpeechPreview {
    let scope:[String]
    let windows:[DesktopWindow]
    let state:TaskScreen
    let gate:LocalActionGate
    let captured:ContinuousClock.Instant

    init(scope:[String]) throws {
        self.scope = scope
        captured = .now
        let deadline = captured.advanced(by:.milliseconds(80))
        windows = try scope.map { key in
            let apps = NSRunningApplication.runningApplications(withBundleIdentifier:key)
            guard apps.count == 1, ContinuousClock.now < deadline else {throw CancellationError()}
            return try DesktopWindow(apps[0])
        }
        state = try TaskScreen(windows,deadline:deadline)
        gate = state.localGate
        guard !state.partial, ContinuousClock.now < deadline else {throw CancellationError()}
    }

    func matches(_ trusted:[String],_ apps:[NSRunningApplication]) -> Bool {
        scope == trusted && windows.count == apps.count &&
        captured.duration(to:.now) < .milliseconds(900) &&
        zip(windows,apps).allSatisfy { window,app in
            window.owner.processIdentifier == app.processIdentifier && (try? window.validate()) != nil
        }
    }

    struct Prepared {
        let text:String
        let snapshot:ContinuousClock.Instant
        let move:NextMove
        let label:String
    }

    func prepare(_ text:String) -> Prepared? {
        guard captured.duration(to:.now) < .milliseconds(900),
              case .ready(let candidates) = gate.evaluate(text,final:false),
              let move = candidates.select(), let control = try? state.resolve(move),
              state.uniqueLabel(control.label,verb:control.verb) else {return nil}
        return Prepared(text:text,snapshot:captured,move:move,label:control.label)
    }

}

extension TaskScreen {
    var localGate:LocalActionGate {
        LocalActionGate(controls.enumerated().map {
            TaskGrounding.Item(id:$0.offset+1,verb:$0.element.verb,label:$0.element.label)
        })
    }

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

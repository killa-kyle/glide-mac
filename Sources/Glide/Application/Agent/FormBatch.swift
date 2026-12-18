import AppKit

/// Freeze the exact AX nodes before review. Filling an empty field removes
/// its action from CURRENT, so a later numeric ID must never be reused.
@MainActor struct FormBatch {
    struct Edit {
        let control:TaskScreen.Control
        let value:String
        var line:String {control.name + (control.verb == "fill" ? " → "+value : "")}
        var description:String {control.location+"\n"+line}
        var expected:TaskChain.Expected {
            .init(owner:control.owner,title:control.title,
                  value:control.verb == "fill" ? value : (control.verb == "check" ? "1":"0"),
                  checkbox:control.verb != "fill")
        }
    }
    /// A correction may arrive between AX delivery and its readback.
    /// Carry only attempted edits into the new turn, never pending commands.
    struct Progress {
        let initial:TaskScreen
        var issued:[Edit] = []
        var verified = 0

        @MainActor func reconcile(_ fresh:TaskScreen) throws -> Edit? {
            let changed = Problem("The form changed during the correction. Check earlier edits before continuing.")
            guard (verified...verified+1).contains(issued.count), !fresh.partial,
                  fresh.staticLines == initial.staticLines else {throw changed}
            let remaining = initial.controls.filter { control in
                !issued.contains { $0.control.verb == "fill" && CFEqual($0.control.node,control.node) }
            }
            guard remaining.elementsEqual(fresh.controls,by:{ old,new in
                guard CFEqual(old.node,new.node),old.owner === new.owner,old.title == new.title,
                      old.label == new.label else {return false}
                if issued.contains(where:{CFEqual($0.control.node,old.node)}) {
                    return old.verb == "check" ? new.verb == "uncheck" : new.verb == "check"
                }
                return old.verb == new.verb
            }) else {throw changed}
            for edit in issued {
                guard try fresh.matches(edit.control.label,edit.expected,node:edit.control.node) else {throw changed}
            }
            return verified < issued.count ? issued.last : nil
        }
    }

    let edits:[Edit]
    let initial:TaskScreen
    var owner:DesktopWindow {edits[0].control.owner}
    var review:String {edits[0].control.location+"\n"+edits.map(\.line).joined(separator:"\n")}

    init(_ moves:[NextMove],on screen:TaskScreen) throws {
        let invalid = Problem("The edits need separate reviews. Nothing was entered.")
        guard !screen.partial, (2...12).contains(moves.count) else {throw invalid}
        var items:[Edit] = []
        for (i,move) in moves.enumerated() {
            let c = try screen.resolve(move)
            let lastToggle = i == moves.count-1 && ["check","uncheck"].contains(c.verb) && move.text.isEmpty
            guard c.verb == "fill" || lastToggle, !move.text.contains(where: \.isNewline),
                  !c.label.contains(where: \.isNewline), screen.uniqueLabel(c.label,verb:c.verb),
                  items.first.map({$0.control.owner === c.owner}) ?? true,
                  !items.contains(where:{CFEqual($0.control.node,c.node)}) else {throw invalid}
            items.append(Edit(control:c,value:move.text))
        }
        edits = items
        initial = screen
    }

    func next(_ index:Int,on state:TaskScreen) throws -> NextMove {
        let invalid = Problem("The form changed. Check earlier edits before continuing.")
        guard edits.indices.contains(index), index > 0 || initial.sameView(as:state) else {throw invalid}
        let completed = edits.prefix(index)
        let remaining = initial.controls.filter { c in !completed.contains {CFEqual($0.control.node,c.node)} }
        guard !state.partial, state.staticLines == initial.staticLines,
              remaining.elementsEqual(state.controls,by:{
                  $0.owner === $1.owner && $0.title == $1.title && $0.name == $1.name && CFEqual($0.node,$1.node)
              }) else {throw invalid}
        for prior in completed {
            guard try state.matches(prior.control.label,prior.expected,node:prior.control.node) else {throw invalid}
        }
        let edit = edits[index]
        guard let current = state.controls.firstIndex(where:{CFEqual($0.node,edit.control.node)}) else {throw invalid}
        return NextMove(target:current+1,text:edit.value)
    }
}

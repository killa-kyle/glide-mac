import AppKit

/// Resolve every named window before approval. A scope boundary always
/// completes the previous gesture, including key and button releases.
struct InputScope {
    let app:String
    let title:String?
    let batch:InputBatch

    static func sequence(_ request:String) throws -> [InputScope]? {
        guard TaskGrounding.match(request,#"^(?:please )?in .+"#) != nil else {return nil}
        let separator = try NSRegularExpression(pattern:#""[^"]*"|“[^”]*”|,?\s+(?:and then|then)\s+(?=in\s)"#,options:.caseInsensitive)
        var parts:[String] = []
        var start = request.startIndex
        for m in separator.matches(in:request,range:NSRange(request.startIndex...,in:request)) {
            guard let r = Range(m.range,in:request), !#""“"#.contains(request[r.lowerBound]) else {continue}
            parts.append(String(request[start..<r.lowerBound]))
            start = r.upperBound
        }
        guard !parts.isEmpty else {return nil}
        parts.append(String(request[start...]))
        let invalid = Problem("Name each app and give its actions after a comma. Use up to 12 actions.")
        var scopes = [InputScope]()
        for part in parts {
            guard let fields = TaskGrounding.match(part,#"^(?:please )?in ([^,"“]+?)(?: window ["“]([^"”]+)["”])?,\s*(.+)$"#),
                  let batch = try InputBatch.parse(fields[2]) else {throw invalid}
            scopes.append(InputScope(app:fields[0],title:fields[1].isEmpty ? nil:fields[1],batch:batch))
        }
        guard scopes.reduce(0,{$0+$1.batch.steps.count}) <= 12 else {throw invalid}
        return scopes
    }

    @MainActor func application(in apps:[NSRunningApplication]) throws -> NSRunningApplication {
        let matches = apps.filter {$0.activationPolicy == .regular &&
            $0.bundleIdentifier != Bundle.main.bundleIdentifier &&
            $0.localizedName?.caseInsensitiveCompare(app) == .orderedSame}
        guard matches.count == 1, let owner = matches.first else {throw Problem("Open one copy of "+app+" and check its name.")}
        return owner
    }

    @MainActor func resolve(in apps:[NSRunningApplication],forHarness:Bool = false, previous:DesktopWindow? = nil) throws -> (DesktopWindow,InputBatch) {
        let owner = try application(in:apps)
        let root = AXUIElementCreateApplication(owner.processIdentifier)
        AXUIElementSetMessagingTimeout(root,0.25)
        let available = try documentWindows(root)
        let chosen:AXUIElement?
        if let title {
            let matches = available.filter {DesktopWindow.name($0)?.caseInsensitiveCompare(title) == .orderedSame}
            // After a rename, follow a previously observed window for a
            // read only. Never redirect an action to a reused title.
            if let previous, previous.owner.processIdentifier == owner.processIdentifier {
                guard let live = available.first(where:{CFEqual($0,previous.window)}),
                      matches.isEmpty || (matches.count == 1 && CFEqual(matches[0],live)),
                      batch.steps.isEmpty || matches.count == 1 else {
                    throw Problem("The selected window changed. Inspect its current title before acting.")
                }
                chosen = live
            } else {chosen = matches.count == 1 ? matches.first:nil}
        } else {
            chosen = available.count == 1 ? available.first:DesktopWindow.focused(root,available)
        }
        guard let chosen else {throw Problem("Choose one open window in "+app+" by its exact title.")}
        return (try DesktopWindow(owner,selected:chosen,bindPanel:forHarness),batch)
    }
}

@MainActor final class WindowSequence {
    let targets:[DesktopWindow]
    private let segments:[VirtualInput]
    func verifySelectionDrag() {if segments.count == 1 {segments[0].verifySelectionDrag = true}}
    var selectionAfterDrag:GlideEditorSnapshot? {segments.count == 1 ? segments[0].selectionAfterDrag : nil}
    var deliveredDestination:URL? {segments.count == 1 ? segments[0].deliveredDestination : nil}
    var batches:[GlideCommandBatch] {segments.map(\.commands)}
    func skipRemaining() {for part in segments {part.commands.skipRemaining()}}
    func results(captures:[ContinuousClock.Instant]) -> [GlideCommandResult] {
        segments.enumerated().flatMap { index,segment in
            segment.commands.results(captured:captures.indices.contains(index) ? captures[index] : nil)
        }
    }
    func issuedInput(at index:Int) -> Bool {segments[index].sent > 0}
    var count:Int {segments.reduce(0,{$0+$1.count})}
    var completed:Int {segments.reduce(0,{$0+$1.completed})}
    var sent:Int {segments.reduce(0,{$0+$1.sent})}
    let review:String
    init(_ selections:[(DesktopWindow,InputBatch)]) throws {
        targets = selections.map {$0.0}
        segments = try selections.map {try VirtualInput($0.1,target:$0.0)}
        var index = 0
        var rows = [String]()
        for (part,(window,batch)) in zip(segments,selections) {
            let title = part.title
            rows.append(selections.count == 1 ? title : (window.owner.localizedName ?? "App")+" · "+title)
            for line in batch.lines {
                index += 1
                rows.append("\(index).  "+line)
            }
        }
        review = rows.joined(separator:"\n")
    }
    func checkDependency(_ check:@escaping () throws -> Void) {
        for part in segments {part.checkDependency = check}
    }
    func guardInput(_ ticket:GlideInterruption.Ticket) {for part in segments {part.ticket = ticket}}
    func release() {for part in segments {part.release()}}
    func run(settlesAfterInput:Bool = false,activate:((Int) async throws -> Void)? = nil,beforeWindow:((Int) async throws -> Void)? = nil,progress:(Int,String)->Void) async throws {
        defer {skipRemaining()}
        // The first segment checks itself immediately on entry. Check all
        // later targets before any input, then again when their turn arrives.
        for part in segments.dropFirst() {try part.checkWindow()}
        for (index,part) in segments.enumerated() {
            let offset = completed
            try await part.run(settlesAfterInput:settlesAfterInput && segments.count == 1,activate:{
                if let activate {try await activate(index)}
                else {try await self.targets[index].reveal()}
            },beforeFirstInput:{try await beforeWindow?(index)}) {progress(offset+$0,$1)}
        }
    }
}

import AppKit
import CoreServices

/// Resolve a filename or description locally. Never launch a ranked result or
/// expose other indexed filenames to the model.
struct FinderReveal {
    let name:String
    let exact:Bool

    static func parse(_ text:String) throws -> Self? {
        guard let parts = TaskGrounding.match(text,#"^(?:please )?(?:(?:show|reveal|find) (?:the file )?(.+?) in finder|(?:show|reveal|find) in finder (.+))$"#),
              let part = parts.first(where:{!$0.isEmpty}) else {return nil}
        let name = TaskGrounding.match(part,#"^["“]([^"”]+)["”]$"#)?.first ?? part
        guard name.utf8.count <= 255, !name.hasPrefix("."), !name.isEmpty,
              !name.contains(where:{$0.isNewline || "/:*?\"“”;".contains($0)}),
              name.rangeOfCharacter(from:.controlCharacters) == nil else {
            throw Problem("Give the filename with its extension, without a path or wildcard.")
        }
        let exact = name != part || !(name as NSString).pathExtension.isEmpty
        return Self(name:name,exact:exact)
    }

    @MainActor func locate() async throws -> URL {
        try Task.checkCancellation()
        if let literal = try await exactMatch() {return literal}
        guard !exact else {throw Problem("Spotlight couldn’t find that filename.")}
        let search = try FinderSearch(name)
        async let interpretation = search.interpret()
        let paths = try await indexedPaths(search.terms)
        let plan = try await interpretation
        return try choose(paths,terms:plan.terms,order:plan.order)
    }

    struct NeedsOrder:LocalizedError {
        var errorDescription:String? {"Multiple Spotlight matches. Show the newest or oldest one?"}
    }

    private var ambiguous:Problem {Problem("Multiple Spotlight matches. Give a more specific filename.")}

    @MainActor private func exactMatch() async throws -> URL? {
        let query = NSMetadataQuery()
        query.searchScopes = [NSMetadataQueryLocalComputerScope]
        query.predicate = NSPredicate(format:"%K ==[c] %@",NSMetadataItemFSNameKey,name)
        guard query.start() else {throw Problem("Spotlight search is unavailable.")}
        defer {query.stop()}
        try await waitForIndex { !query.isGathering }
        query.disableUpdates()
        guard query.resultCount > 0 else {return nil}
        guard query.resultCount == 1 else {throw ambiguous}
        guard let item = query.result(at:0) as? NSMetadataItem,
              let path = item.value(forAttribute:NSMetadataItemPathKey) as? String else {throw Problem("Missing local path.")}
        return try choose([path],terms:[],order:.unique)
    }

    @MainActor private func waitForIndex(_ complete:()->Bool) async throws {
        let deadline = ContinuousClock.now.advanced(by:.seconds(4))
        while !complete() {
            guard ContinuousClock.now < deadline else {throw Problem("Spotlight is still searching. Try again.")}
            try await Task.sleep(for:.milliseconds(40))
        }
        try Task.checkCancellation()
    }

    @MainActor func indexedPaths(_ terms:[String]) async throws -> [String] {
        // Spotlight's word index avoids scanning every filename with a leading wildcard.
        guard !terms.isEmpty, terms.allSatisfy({!$0.isEmpty && $0.allSatisfy { $0.isLetter || $0.isNumber }})
        else {throw Problem("Invalid filename terms.")}
        let filter = terms.map { "kMDItemFSName == '\($0)'cw" }.joined(separator:" && ")
        guard let query = MDQueryCreate(nil,filter as CFString,nil,nil) else {throw Problem("Invalid Spotlight search.")}
        MDQuerySetSearchScope(query,[kMDQueryScopeComputerIndexed] as CFArray,0)
        guard MDQueryExecute(query,0) else {throw Problem("Spotlight search unavailable.")}
        defer {MDQueryStop(query)}
        try await waitForIndex {MDQueryIsGatheringComplete(query)}
        let count = MDQueryGetResultCount(query)
        guard count <= 64 else {throw ambiguous}
        return (0..<count).compactMap { i in
            guard let pointer = MDQueryGetResultAtIndex(query,i) else {return nil}
            let item = Unmanaged<MDItem>.fromOpaque(pointer).takeUnretainedValue()
            return MDItemCopyAttribute(item,kMDItemPath) as? String
        }
    }

    private func choose(_ paths:[String],terms:[String],order:FinderSearch.Order) throws -> URL {
        var matches:[(url:URL,date:Date)] = []
        for path in paths where path.hasPrefix("/") {
            try Task.checkCancellation()
            let url = URL(fileURLWithPath:path)
            if !terms.isEmpty {
                let tokens = Set(FinderSearch.words(url.lastPathComponent))
                guard tokens.isSuperset(of:terms) else {continue}
            } else if url.lastPathComponent.caseInsensitiveCompare(name) != .orderedSame {continue}
            guard let values = try? url.resourceValues(forKeys:[.isRegularFileKey,.isSymbolicLinkKey,.isHiddenKey,.contentModificationDateKey]),
                  values.isRegularFile == true, values.isSymbolicLink == false, values.isHidden == false,
                  let date = values.contentModificationDate else {continue}
            matches.append((url,date))
        }
        guard !matches.isEmpty else {throw Problem("Spotlight couldn’t find a matching local file.")}
        if matches.count == 1 {return matches[0].url}
        guard order != .unique else {throw NeedsOrder()}
        matches.sort {order == .newest ? $0.date > $1.date : $0.date < $1.date}
        guard matches[0].date != matches[1].date else {throw ambiguous}
        return matches[0].url
    }

    @MainActor func run(allowed:()->Bool) async throws -> String {
        let url = try await locate()
        try Task.checkCancellation()
        guard allowed() else {throw Problem("Settings changed. Start again.")}
        guard let identity = try? url.resourceValues(forKeys:[.fileResourceIdentifierKey]).fileResourceIdentifier
        else {throw Problem("The file is no longer available.")}
        NSWorkspace.shared.activateFileViewerSelecting([url])
        let deadline = ContinuousClock.now.advanced(by:.seconds(3))
        while ContinuousClock.now < deadline {
            try await Task.sleep(for:.milliseconds(100))
            guard let app = NSWorkspace.shared.frontmostApplication, app.bundleIdentifier == "com.apple.finder" else {continue}
            let root = AXUIElementCreateApplication(app.processIdentifier)
            AXUIElementSetMessagingTimeout(root,0.15)
            guard let raw = Self.attr(root,kAXFocusedWindowAttribute), CFGetTypeID(raw) == AXUIElementGetTypeID() else {continue}
            let window = raw as! AXUIElement
            if Self.selected(url,in:window,until:deadline), app.isActive,
               let current = Self.attr(root,kAXFocusedWindowAttribute), CFEqual(current,window),
               let fresh = try? url.resourceValues(forKeys:[.fileResourceIdentifierKey]).fileResourceIdentifier,
               identity.isEqual(fresh) {
                try Task.checkCancellation()
                return "Selected “"+url.lastPathComponent+"” in Finder."
            }
        }
        throw Problem("Asked Finder to reveal the file. Couldn’t verify the selection.")
    }

    private static func attr(_ e:AXUIElement,_ key:String) -> CFTypeRef? {
        var value:CFTypeRef?
        guard AXUIElementCopyAttributeValue(e,key as CFString,&value) == .success else {return nil}
        return value
    }
    @MainActor static func selected(_ url:URL,in window:AXUIElement,until deadline:ContinuousClock.Instant) -> Bool {
        // Finder list view puts the URL on the selected filename editor.
        // Prefer the selected rows so a long list cannot crowd out the match.
        var pending = [window]
        var seen = Set<AXUIElement>()
        while let node = pending.popLast(), seen.count < 240, !Task.isCancelled, .now < deadline {
            guard seen.insert(node).inserted else {continue}
            if (attr(node,kAXSelectedAttribute) as? NSNumber)?.boolValue == true {
                let raw = attr(node,kAXURLAttribute)
                let link = raw as? URL ?? (raw as? String).flatMap { URL(string:$0) }
                if let link, link.isFileURL, link.standardizedFileURL == url.standardizedFileURL {return true}
            }
            let role = attr(node,kAXRoleAttribute) as? String
            if role == kAXToolbarRole || role == kAXButtonRole {continue}
            for key in [kAXChildrenAttribute,kAXSelectedChildrenAttribute,kAXSelectedRowsAttribute] {
                if let nodes = attr(node,key) as? [AXUIElement] {
                    pending.append(contentsOf:nodes.prefix(max(0,480-pending.count)).reversed())
                }
            }
        }
        return false
    }
}

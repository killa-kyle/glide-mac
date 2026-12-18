import AppKit

@MainActor final class MacWebBrowser:WebBrowser {
    private let preferred:NSRunningApplication?
    private var app:NSRunningApplication?
    init(preferred:NSRunningApplication?) {self.preferred = preferred}

    func open(_ url:URL) async throws {
        let workspace = NSWorkspace.shared
        let available = workspace.urlsForApplications(toOpen:url)
        let selected = preferred?.bundleURL.flatMap {available.contains($0) ? $0:nil}
        let unavailable = Problem("Choose a default web browser in macOS and try again.")
        guard let browser = selected ?? workspace.urlForApplication(toOpen:url) else {throw unavailable}
        do {app = try await workspace.open([url],withApplicationAt:browser,configuration:.init())}
        catch {throw unavailable}
    }
    func document() -> URL? {
        guard let app,app.isActive,AXIsProcessTrusted() else {return nil}
        return ShareLinkTask.document(app.processIdentifier)
    }

    func matchingLink(_ request:WebRequest) async throws -> (id:String,press:() async throws -> Void)? {
        guard let app, app.isActive, let page = ShareLinkTask.frontPage(app.processIdentifier),
              request.verified(page.url) else {return nil}
        func attr(_ node:AXUIElement,_ key:String) -> CFTypeRef? {
            var raw:CFTypeRef?
            guard AXUIElementCopyAttributeValue(node,key as CFString,&raw) == .success else {return nil}
            return raw
        }
        func video(_ node:AXUIElement) -> String? {
            let raw = attr(node,kAXURLAttribute)
            guard let url = (raw as? URL) ?? (raw as? String).flatMap({URL(string:$0)}) else {return nil}
            return WebRequest.videoID(url)
        }
        func label(_ node:AXUIElement) -> String {
            [kAXTitleAttribute,kAXDescriptionAttribute,kAXValueAttribute].compactMap {attr(node,$0) as? String}.first(where:{!$0.isEmpty}) ?? ""
        }
        var stack = [page.area]
        var winner:(id:String,node:AXUIElement,title:String,score:Int)?
        let deadline = ContinuousClock.now.advanced(by:.seconds(1))
        for index in 0..<1600 {
            guard let node = stack.popLast(), ContinuousClock.now < deadline else {break}
            if index % 20 == 0 {await Task.yield();try Task.checkCancellation()}
            let role = attr(node,kAXRoleAttribute) as? String
            if role == "AXLink" {
                guard let id = video(node) else {continue}
                let title = label(node)
                let score = request.score(title)
                if score > (winner?.score ?? 0) {winner = (id,node,title,score)}
                if score >= 100 {break}
            } else if role != "AXWebArea" || CFEqual(node,page.area) {
                if let kids = attr(node,kAXChildrenAttribute) as? [AXUIElement] {
                    stack.append(contentsOf:kids.prefix(1600-stack.count).reversed())
                }
            }
        }
        guard let match = winner else {return nil}
        return (match.id,{
            @MainActor func stillCurrent() -> Bool {
                guard app.isActive, let fresh = ShareLinkTask.frontPage(app.processIdentifier),
                      CFEqual(fresh.area,page.area), request.verified(fresh.url) else {return false}
                return video(match.node) == match.id && label(match.node) == match.title
            }
            guard stillCurrent() else {
                throw Problem("The results changed. Choose a video in your browser.")
            }
            try Task.checkCancellation()
            if let target = try? DesktopWindow(app),
               let rect = target.bounds(of:match.node), !rect.isEmpty,
               let frame = target.bounds(of:target.window), frame.contains(rect), target.visible(match.node),
               let pointer = try? VirtualInput(InputBatch(steps:[],lines:[]),target:target) {
                // A Chromium AXPress may report success without navigation.
                // Recheck identity and geometry between hover and mouse-down.
                let clicked = try await pointer.clickVerified(at:CGPoint(x:rect.midX,y:rect.midY)) {
                    guard stillCurrent(), target.bounds(of:match.node) == rect, target.visible(match.node) else {
                        throw Problem("The video moved. Choose it in the search results.")
                    }
                }
                if clicked {return}
            }
            // Never click through a covering window. Recheck the same result
            // after hover and strip tracking and redirect parameters.
            try Task.checkCancellation()
            guard stillCurrent(), let browser = app.bundleURL,
                  let url = URL(string:"https://www.youtube.com/watch?v="+match.id) else {
                throw Problem("Choose a video in your browser.")
            }
            _ = try await NSWorkspace.shared.open([url],withApplicationAt:browser,configuration:.init())
        })
    }
}

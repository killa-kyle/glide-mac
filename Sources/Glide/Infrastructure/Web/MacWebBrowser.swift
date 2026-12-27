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
        return GlideWebPage.document(app.processIdentifier)
    }

    func matchingLink(_ request:WebRequest) async throws -> (id:String,press:() async throws -> Void)? {
        guard let app, let route = request.site.route else { return nil }
        guard let match = try await route.matchingLink(in: app, query: request.query,
            exact: request.exactTitle, optional: WebRequest.optionalWords, excluded: WebRequest.excludedWords)
        else { return nil }
        return (match.id, { try await match.press() })
    }
}

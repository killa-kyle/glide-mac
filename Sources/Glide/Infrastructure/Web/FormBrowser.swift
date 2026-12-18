import WebKit

@MainActor final class FormBrowser: NSObject, WKNavigationDelegate, NSWindowDelegate {
    // Keep a draft editable after the command sheet closes.
    private static var drafts = [ObjectIdentifier:FormBrowser]()
    func windowWillClose(_ notification:Notification) {
        Self.drafts.removeValue(forKey:ObjectIdentifier(self))
    }
    static let form = Bundle.main.bundleURL.appendingPathComponent("Contents/Resources/draft.html")
    static let repo = URL(string:ShareLinkTask.example)!
    let window = NSWindow(contentRect:NSRect(x:0,y:0,width:960,height:795),
                          styleMask:[.titled,.closable,.resizable],backing:.buffered,defer:false)
    let web:WKWebView
    private var loaded = false
    private var failed = false
    override init() {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        web = WKWebView(frame:.zero,configuration:config)
        super.init()
        web.navigationDelegate = self
        web.pageZoom = 0.88
        Self.drafts[ObjectIdentifier(self)] = self
        window.delegate = self
        window.contentView = web
        window.isReleasedWhenClosed = false
        window.isRestorable = false
        window.title = "Glide   /   Private WebKit window"
        window.center()
        if let frame = NSScreen.main?.visibleFrame {
            window.setFrameTopLeftPoint(NSPoint(x:frame.maxX-window.frame.width-12,y:frame.maxY-12))
        }
        window.orderFront(nil)
        web.loadHTMLString("<body style='background:#111615;color:#7cedc1;font:26px -apple-system;display:grid;place-content:center'>Waiting for a voice command…</body>",baseURL:nil)
    }
    func webView(_ webView:WKWebView, didFinish navigation:WKNavigation!) {
        window.title = web.url?.absoluteString ?? "Glide"
        loaded = true
    }
    func webView(_ webView:WKWebView, didFail navigation:WKNavigation!, withError error:Error) { failed = true }
    func webView(_ webView:WKWebView, didFailProvisionalNavigation navigation:WKNavigation!, withError error:Error) { failed = true }
    func webView(_ webView:WKWebView, decidePolicyFor action:WKNavigationAction, decisionHandler:@escaping (WKNavigationActionPolicy)->Void) {
        guard let url = action.request.url else {decisionHandler(.cancel);return}
        if url.scheme == "mailto", webView.url == Self.form {
            let alert = NSAlert()
            alert.messageText = "Review in your mail app?"
            alert.informativeText = "Your mail app will receive the form fields and may sync the draft."
            alert.addButton(withTitle:"Cancel")
            alert.addButton(withTitle:"Open draft")
            alert.beginSheetModal(for:window) { response in
                if response == .alertSecondButtonReturn { NSWorkspace.shared.open(url) }
            }
            decisionHandler(.cancel)
            return
        }
        decisionHandler([Self.repo,Self.form].contains(url) || url.absoluteString == "about:blank" ? .allow : .cancel)
    }
    func visit(_ url:URL) async throws -> URL {
        try Task.checkCancellation()
        guard window.isVisible else {throw Problem("Browser closed")}
        failed = false; loaded = false
        if url == Self.form { web.loadFileURL(url, allowingReadAccessTo:url) }
        else { web.load(URLRequest(url:url)) }
        for _ in 0..<180 {
            try await Task.sleep(for:.milliseconds(100))
            if failed || !window.isVisible { break }
            if loaded && !web.isLoading && web.url == url, let current = web.url { return current }
        }
        throw Problem("Couldn’t verify the page address. Stopped.")
    }
    func put(_ value:String, into id:String) async throws {
        try Task.checkCancellation()
        guard window.isVisible, web.url == Self.form, ["subject","message"].contains(id) else { throw Problem("Form changed") }
        let applied = try await web.callAsyncJavaScript("""
        if (location.href !== expected) return false
        const field = document.getElementById(id)
        if (!field || field.value || field.disabled || field.readOnly) return false
        field.focus()
        field.value = value
        field.dispatchEvent(new Event('input', { bubbles:true }))
        return field.value === value
        """,arguments:["id":id,"value":value,"expected":Self.form.absoluteString],in:nil,contentWorld:.defaultClient)
        guard applied as? Bool == true else { throw Problem("Expected an empty "+id+" field.") }
    }
    func verify(_ subject:String,_ message:String) async throws {
        guard web.url == Self.form, window.isVisible else { throw Problem("Form closed") }
        let valid = try await web.callAsyncJavaScript("""
        return location.href === expected && document.querySelector('#subject').value === subject &&
            document.querySelector('#message').value === message && document.querySelector('#recipient').value === ''
        """,arguments:["subject":subject,"message":message,"expected":Self.form.absoluteString],in:nil,contentWorld:.defaultClient)
        guard valid as? Bool == true else {throw Problem("Check the draft. The form changed.")}
    }
}

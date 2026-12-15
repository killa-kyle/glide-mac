import SwiftUI
import ApplicationServices

enum ShareLinkTask {
    static let example = "https://github.com/killa-kyle/glide-mac"
    static func page(_ input:String) -> URL? {
        guard let url = URL(string:input), url.scheme == "https", let host = url.host,
              !host.isEmpty, url.user == nil, url.password == nil, url.port == nil,
              url.query == nil, url.fragment == nil else { return nil }
        return url
    }
    static func compose(_ body:String) -> URL? {
        var url = URLComponents()
        url.scheme = "mailto"
        url.path = ""
        url.queryItems = [URLQueryItem(name:"subject",value:"A link for you"),URLQueryItem(name:"body",value:body)]
        return url.url
    }

    // Inspect the front document only. Don't inspect fields, history or page content.
    static func document(_ pid:pid_t) -> URL? {
        let root = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(root,0.25)
        func get(_ node:AXUIElement,_ name:String) -> CFTypeRef? {
            var value:CFTypeRef?
            guard AXUIElementCopyAttributeValue(node,name as CFString,&value) == .success else { return nil }
            return value
        }
        guard let raw = get(root,kAXFocusedWindowAttribute), CFGetTypeID(raw) == AXUIElementGetTypeID() else {return nil}
        var queue = [raw as! AXUIElement]
        var index = 0
        while index < min(240,queue.count) && !Task.isCancelled {
            let item = queue[index]
            index += 1
            let role = get(item,kAXRoleAttribute) as? String
            if role == "AXWebArea" {
                if let u = get(item,kAXURLAttribute) as? URL { return u }
                if let text = get(item,kAXURLAttribute) as? String { return URL(string:text) }
                return nil
            }
            if ["AXToolbar","AXTextField","AXSecureTextField","AXButton"].contains(role ?? "") { continue }
            if let children = get(item,kAXChildrenAttribute) as? [AXUIElement] {
                queue.append(contentsOf:children.prefix(max(0,240-queue.count)))
            }
        }
        return nil
    }
}

struct SharePanel: View {
    @Environment(\.dismiss) private var dismiss
    @State private var address = ShareLinkTask.example
    @State private var browser = NSWorkspace.shared.urlForApplication(toOpen:URL(string:ShareLinkTask.example)!)
    @State private var status = "Ready to open the page."
    @State private var verified:URL?
    @State private var bodyText = ""
    @State private var simulated = false
    @State private var task:Task<Void,Never>?
    @State private var generation = UUID()
    private let browsers = NSWorkspace.shared.urlsForApplications(toOpen:URL(string:ShareLinkTask.example)!)
    private func clear() {
        generation = UUID()
        task?.cancel()
        task = nil
        verified = nil
        simulated = false
        bodyText = ""
        status = "Ready to open the page."
    }
    private func openPage() {
        clear()
        guard let url = ShareLinkTask.page(address), let browser else { return }
        guard AXIsProcessTrusted() else { status = "Enable Accessibility in System Settings first."; return }
        let token = generation
        let window = NSApp.keyWindow?.sheetParent ?? NSApp.keyWindow
        status = "Opening the page and checking its address…"
        task = Task { @MainActor in
            defer {
                if token == generation {
                    task = nil
                    window?.makeKeyAndOrderFront(nil)
                    NSApp.activate(ignoringOtherApps:true)
                }
            }
            do {
                let app = try await NSWorkspace.shared.open([url],withApplicationAt:browser,configuration:.init())
                for _ in 0..<30 {
                    try await Task.sleep(for:.milliseconds(350))
                    guard token == generation, !app.isTerminated else { return }
                    let pid = app.processIdentifier
                    let found = await Task.detached { ShareLinkTask.document(pid) }.value
                    guard token == generation else { return }
                    if let found, found.absoluteString == url.absoluteString {
                        verified = found
                        status = "Verified the browser address via Accessibility. Ready to copy."
                        return
                    }
                }
                status = "Couldn’t match the active page. Try another browser or check the URL. Nothing copied."
            } catch {
                if token == generation { status = "Couldn’t open the browser. Nothing copied." }
            }
        }
    }
    var body:some View {
        VStack(alignment:.leading,spacing:14) {
            Text("Share a link").font(.title.bold())
            Text("1   Open a public page").font(.headline)
            TextField("HTTPS link without query or fragment",text:$address)
                .onChange(of:address) { _,_ in clear() }
            HStack {
                Picker("Browser",selection:$browser) {
                    ForEach(browsers,id:\.self) { url in
                        Text(url.deletingPathExtension().lastPathComponent).tag(Optional(url))
                    }
                }.onChange(of:browser) { _,_ in clear() }
                if task == nil {
                    Button("Open and verify"){ openPage() }
                        .disabled(ShareLinkTask.page(address) == nil || browser == nil)
                } else { Button("Stop checking"){ clear() } }
            }
            Text("Your browser visits this site. Glide checks the page URL locally. Copy replaces your clipboard and may sync across devices.").foregroundStyle(.secondary)
            Text(status).foregroundStyle(.mint).textSelection(.enabled)
            Divider()
            HStack {
                Text("2   Prepare an email").font(.headline)
                Spacer()
                Button("Copy link and draft") {
                    guard let verified else { return }
                    NSPasteboard.general.clearContents()
                    guard NSPasteboard.general.setString(verified.absoluteString,forType:.string) else {
                        status = "Copy failed."; return
                    }
                    bodyText = "Thought you might like this.\n\n" + verified.absoluteString
                    status = "Copied the verified link. Review the sample email below."
                    simulated = false
                }.disabled(verified == nil)
            }
            if !bodyText.isEmpty {
                Text("To   teammate@example.invalid     ·     Practice only").font(.callout)
                Text(bodyText).textSelection(.enabled).frame(maxWidth:.infinity,alignment:.leading).padding(12).background(.quaternary)
                if simulated { SwiftUI.Label("Simulated send complete. No email left Glide.",systemImage:"checkmark.circle.fill").foregroundStyle(.mint) }
                Text("Open real draft passes the message to your mail app with no recipient. The app may sync drafts. You decide whether to send.").font(.callout).foregroundStyle(.secondary)
            }
            HStack {
                Button("Close"){ clear(); dismiss() }
                Spacer()
                Button("Open real draft…") {
                    if let url = ShareLinkTask.compose(bodyText), !NSWorkspace.shared.open(url) { status = "No mail handler available." }
                }.disabled(bodyText.isEmpty)
                Button("Simulate send"){ simulated = true }.disabled(bodyText.isEmpty || simulated).buttonStyle(.borderedProminent)
            }
        }.padding(24).frame(width:555).textFieldStyle(.roundedBorder).onDisappear {clear()}
    }
}

import AppKit
import ApplicationServices

enum ShareLinkTask {
    static let example = "https://github.com/swiftlang/swift"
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
    static func document(_ pid:pid_t) -> URL? {frontPage(pid)?.url}
    static func frontPage(_ pid:pid_t) -> (area:AXUIElement,url:URL)? {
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
                if let u = get(item,kAXURLAttribute) as? URL {return (item,u)}
                if let text = get(item,kAXURLAttribute) as? String, let u = URL(string:text) {return (item,u)}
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

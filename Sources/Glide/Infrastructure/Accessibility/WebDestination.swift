import AppKit

extension DesktopWindow {
    func linkDestination(at point:CGPoint) -> URL? {
        var hit:AXUIElement?
        guard AXUIElementCopyElementAtPosition(root,Float(point.x),Float(point.y),&hit) == .success else {return nil}
        for _ in 0..<6 {
            guard let node = hit, !CFEqual(node,window) else {return nil}
            if attr(node,kAXRoleAttribute) as? String == "AXLink",
               let owner = attr(node,kAXWindowAttribute), CFEqual(owner,window) {
                return attr(node,kAXURLAttribute) as? URL
            }
            guard let parent = attr(node,kAXParentAttribute), CFGetTypeID(parent) == AXUIElementGetTypeID() else {return nil}
            hit = (parent as! AXUIElement)
        }
        return nil
    }

    // Read only the top-level page. Never descend into an iframe to find a match.
    func currentPage() -> URL? {
        var nodes = [window]
        var index = 0
        while index < nodes.count && index < 128 {
            let node = nodes[index]
            index += 1
            if attr(node,kAXRoleAttribute) as? String == "AXWebArea" {
                return attr(node,kAXURLAttribute) as? URL
            }
            if let children = attr(node,kAXChildrenAttribute) as? [AXUIElement] {
                nodes.append(contentsOf:children.prefix(128-nodes.count))
            }
        }
        return nil
    }
}

import AppKit

@MainActor final class DesktopMarker {
    private var panel:NSPanel?
    private var dismissal:Task<Void,Never>?
    func hide() {
        dismissal?.cancel()
        dismissal = nil
        panel?.orderOut(nil)
        panel = nil
    }
    func show(_ control:TaskScreen.Control, duration:Duration = .seconds(3)) {
        guard let rect = control.owner.bounds(of:control.node) else {hide();return}
        show(rect,duration:duration)
    }
    func show(_ rect:CGRect,duration:Duration) {
        hide()
        guard let top = NSScreen.screens.first?.frame.maxY, rect.width > 0, rect.height > 0 else {return}
        let frame = NSRect(x:rect.minX,y:top-rect.maxY,width:rect.width,height:rect.height).insetBy(dx:-5,dy:-5)
        let p = NSPanel(contentRect:frame,styleMask:[.borderless,.nonactivatingPanel],backing:.buffered,defer:false)
        p.backgroundColor = .clear
        p.hasShadow = false
        p.ignoresMouseEvents = true
        p.isOpaque = false
        p.level = .floating
        p.hidesOnDeactivate = false
        p.isReleasedWhenClosed = false
        p.collectionBehavior = [.canJoinAllSpaces,.fullScreenAuxiliary,.ignoresCycle]
        let view = NSView(frame:NSRect(origin:.zero,size:frame.size))
        view.wantsLayer = true
        view.layer?.cornerRadius = min(12,frame.height/2)
        view.layer?.borderColor = NSColor.systemTeal.cgColor
        view.layer?.borderWidth = 3
        view.layer?.backgroundColor = NSColor.systemTeal.withAlphaComponent(0.09).cgColor
        p.contentView = view
        p.orderFrontRegardless()
        panel = p
        dismissal = Task { [weak self] in
            do {try await Task.sleep(for:duration); self?.hide()} catch {}
        }
    }
}

extension DesktopWindow {
    func bounds(of node:AXUIElement) -> CGRect? {
        GlideAccessibility.bounds(of:node)
    }
    func visible(_ node:AXUIElement) -> Bool {
        guard let rect = bounds(of:node) else {return false}
        var hit:AXUIElement?
        guard AXUIElementCopyElementAtPosition(AXUIElementCreateSystemWide(),Float(rect.midX),Float(rect.midY),&hit) == .success else {return false}
        for _ in 0..<8 {
            guard let element = hit else {break}
            if CFEqual(element,node) {return true}
            guard let parent = attr(element,kAXParentAttribute), CFGetTypeID(parent) == AXUIElementGetTypeID() else {break}
            hit = (parent as! AXUIElement)
        }
        return false
    }
}

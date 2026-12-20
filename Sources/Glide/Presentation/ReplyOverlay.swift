import AppKit

/// Text feedback has its own window so replacing a reply never reflows the
/// editor or intercepts a click meant for the underlying application.
@MainActor final class ReplyOverlay {
    private final class Panel:NSPanel {
        override var canBecomeKey:Bool {false}
        override var canBecomeMain:Bool {false}
    }
    private var panel:Panel?
    // A separate hit target keeps the reply itself click-through.
    private lazy var dismissPanel:Panel = {
        let p = Panel(contentRect:NSRect(x:0,y:0,width:26,height:26),
                      styleMask:[.borderless,.nonactivatingPanel],backing:.buffered,defer:false)
        p.title = "Dismiss Glide reply"
        p.level = .floating
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hidesOnDeactivate = false
        p.collectionBehavior = [.canJoinAllSpaces,.fullScreenAuxiliary,.ignoresCycle]
        let button = NSButton(image:NSImage(systemSymbolName:"xmark",accessibilityDescription:"Dismiss reply")!,
                              target:self,action:#selector(dismissReply))
        button.isBordered = false
        button.contentTintColor = .white
        button.toolTip = "Dismiss reply"
        button.setAccessibilityLabel("Dismiss reply")
        button.wantsLayer = true
        button.layer?.cornerRadius = 13
        button.layer?.backgroundColor = NSColor(white:0.13,alpha:1).cgColor
        button.layer?.borderWidth = 1
        button.layer?.borderColor = NSColor.white.withAlphaComponent(0.24).cgColor
        p.contentView = button
        return p
    }()
    static func copy(_ text:String) {
        let board = NSPasteboard.general
        board.clearContents()
        board.setString(text,forType:.string)
    }

    static func readingTime(_ text:String) -> Duration {
        .seconds(min(20,max(6,Double(text.count)/12)))
    }

    @objc private func dismissReply() {hide()}
    private var expiry:Task<Void,Never>?
    private var owner:UUID?
    private var target:CGRect?
    private weak var source:NSWindow?
    private var observers:[NSObjectProtocol] = []
    var visibleFrame:NSRect? { panel?.isVisible == true ? panel?.frame : nil }

    static func place(size:CGSize, beside anchor:CGRect, inside area:CGRect, pointing:Bool,
                      avoiding editor:CGRect? = nil) -> CGRect {
        let size = CGSize(width:min(size.width,area.width),height:min(size.height,area.height))
        let x = anchor.midX - size.width/2
        let y = anchor.midY - size.height/2
        let below = CGPoint(x:x,y:anchor.minY - size.height - 8)
        let above = CGPoint(x:x,y:anchor.maxY + 8)
        let right = CGPoint(x:anchor.maxX + 10,y:y)
        let left = CGPoint(x:anchor.minX - size.width - 10,y:y)
        let candidates = pointing ? [right,left,below,above] : [below,above,right,left]
        var best:CGRect?
        for point in candidates {
            let rect = CGRect(x:max(area.minX,min(point.x.rounded(),area.maxX-size.width)),
                              y:max(area.minY,min(point.y.rounded(),area.maxY-size.height)),width:size.width,height:size.height)
            if let editor, rect.intersects(editor.insetBy(dx:-4,dy:-4)) {continue}
            if !rect.intersects(anchor.insetBy(dx:-5,dy:-5)) {return rect}
            if best == nil {best = rect}
        }
        if let editor {return place(size:size,beside:editor,inside:area,pointing:false)}
        return best ?? .zero
    }

    private func layout() {
        guard let source, source.isVisible, let panel else {hide();return}
        let rect = target ?? source.frame
        let screen = NSScreen.screens.first { $0.frame.contains(CGPoint(x:rect.midX,y:rect.midY)) }
        guard let display = screen ?? source.screen else {hide();return}
        let area = display.visibleFrame.insetBy(dx:8,dy:8)
        let frame = Self.place(size:panel.frame.size,beside:rect,inside:area,pointing:target != nil,
                               avoiding:target == nil ? nil : source.frame)
        if panel.frame != frame {panel.setFrame(frame,display:true)}
    }

    func show(_ text:String, from window:NSWindow, pointingAt bounds:CGRect? = nil, duration:Duration? = nil) {
        hide()
        guard window.isVisible, !text.isEmpty else {return}
        let id = UUID()
        owner = id
        source = window
        if let bounds, let top = NSScreen.screens.first?.frame.maxY {
            target = CGRect(x:bounds.minX,y:top-bounds.maxY,width:bounds.width,height:bounds.height)
        }
        let label = panel?.contentView?.subviews.first as? NSTextField ?? NSTextField(wrappingLabelWithString:"")
        label.stringValue = text
        label.font = .systemFont(ofSize:20)
        label.textColor = .white
        label.isSelectable = false
        label.maximumNumberOfLines = 0
        label.lineBreakMode = .byWordWrapping
        let display = NSScreen.screens.first {screen in
            guard let target else {return false}
            return screen.frame.contains(CGPoint(x:target.midX,y:target.midY))
        } ?? window.screen
        label.preferredMaxLayoutWidth = max(1,min(552,(display?.visibleFrame.width ?? 376)-44))
        let fit = label.intrinsicContentSize
        // NSTextField's intrinsic width can omit the cell's drawing insets.
        // Measure height again at the exact width used to render the label.
        let width = min(label.preferredMaxLayoutWidth,ceil(fit.width)+6)
        let bounds = CGRect(x:0,y:0,width:width,height:10000)
        let height = label.cell?.cellSize(forBounds:bounds).height ?? fit.height
        let size = NSSize(width:width+28,height:ceil(max(height,fit.height))+18)
        let p = panel ?? Panel(contentRect:NSRect(origin:.zero,size:size),styleMask:[.borderless,.nonactivatingPanel],
                      backing:.buffered,defer:false)
        p.title = "Glide reply"
        p.backgroundColor = .clear
        p.isOpaque = false
        p.hasShadow = true
        p.hidesOnDeactivate = false
        p.isReleasedWhenClosed = false
        p.ignoresMouseEvents = true
        p.level = .floating
        p.collectionBehavior = [.canJoinAllSpaces,.fullScreenAuxiliary,.ignoresCycle]
        p.setContentSize(size)
        let surface = p.contentView ?? NSView(frame:NSRect(origin:.zero,size:size))
        surface.wantsLayer = true
        surface.layer?.backgroundColor = NSColor.black.cgColor
        surface.layer?.cornerRadius = min(21,size.height/2)
        label.autoresizingMask = [.width,.height]
        label.frame = surface.bounds.insetBy(dx:14,dy:9)
        if label.superview !== surface {surface.addSubview(label)}
        if p.contentView == nil {p.contentView = surface}
        p.invalidateShadow()
        panel = p
        layout()
        guard owner == id else {return}
        p.orderFrontRegardless()
        for event in [NSWindow.didMoveNotification,NSWindow.didResizeNotification,NSWindow.didChangeScreenNotification] {
            observers.append(NotificationCenter.default.addObserver(forName:event,object:window,queue:.main) { [weak self] _ in
                MainActor.assumeIsolated {self?.layout()}
            })
        }
        expiry = Task { [weak self] in
            var deadline = ContinuousClock.now.advanced(by:duration ?? Self.readingTime(text))
            var hideControlAt = ContinuousClock.now
            while !Task.isCancelled {
                guard let self, self.owner == id, let frame = self.visibleFrame else {return}
                let point = NSEvent.mouseLocation
                let close = self.dismissPanel
                // Overlap the top-left corner so the pointer never needs
                // to cross an inactive gap between the text and the button.
                let now = ContinuousClock.now
                if frame.insetBy(dx:-4,dy:-4).contains(point) ||
                    (close.isVisible && close.frame.insetBy(dx:-5,dy:-5).contains(point)) {
                    hideControlAt = now.advanced(by:.milliseconds(250))
                    deadline = max(deadline,now.advanced(by:.seconds(2)))
                    let area = self.panel?.screen?.visibleFrame ?? frame
                    let origin = CGPoint(x:max(area.minX,frame.minX-8),
                                         y:min(area.maxY-26,frame.maxY-18))
                    if close.frame.origin != origin {close.setFrameOrigin(origin)}
                    if !close.isVisible {close.orderFrontRegardless()}
                } else {
                    if close.isVisible && now >= hideControlAt {close.orderOut(nil)}
                    if now >= deadline {self.hide();return}
                }
                do {try await Task.sleep(for:.milliseconds(40))} catch {return}
            }
        }
    }

    func hide() {
        expiry?.cancel()
        expiry = nil
        observers.forEach {NotificationCenter.default.removeObserver($0)}
        observers.removeAll()
        dismissPanel.orderOut(nil)
        panel?.orderOut(nil)
        (panel?.contentView?.subviews.first as? NSTextField)?.stringValue = ""
        owner = nil
        target = nil
        source = nil
    }

    deinit {
        expiry?.cancel()
        observers.forEach {NotificationCenter.default.removeObserver($0)}
    }
}

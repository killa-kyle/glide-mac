import AppKit

/// A window-local pointer. The panel is transparent to hit testing and never warps the user's cursor.
@MainActor private final class VirtualPointer {
    let panel = NSPanel(contentRect:NSRect(x:0,y:0,width:26,height:30),
                        styleMask:[.borderless,.nonactivatingPanel],backing:.buffered,defer:false)
    init() {
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.ignoresMouseEvents = true
        panel.hidesOnDeactivate = false
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces,.fullScreenAuxiliary,.ignoresCycle]
        let image = NSImageView(frame:panel.contentView!.bounds)
        image.image = NSImage(systemSymbolName:"cursorarrow",accessibilityDescription:"Glide pointer")
        image.imageScaling = .scaleProportionallyUpOrDown
        image.contentTintColor = .systemMint
        let host = NSView(frame:image.frame)
        host.addSubview(image)
        panel.contentView = host
    }
    func rotate(_ degrees:Double) {
        panel.contentView?.subviews.first?.frameCenterRotation = degrees
    }
    func show(_ p:CGPoint) {
        guard let top = NSScreen.screens.first?.frame.maxY else {return}
        panel.setFrameTopLeftPoint(NSPoint(x:p.x-3,y:top-p.y+2))
        if !panel.isVisible {panel.orderFrontRegardless()}
    }
}

@MainActor final class VirtualInput {
    #if GLIDE_LIVE_BENCHMARK
    static var afterLiteral:((AXUIElement,String) -> Void)?
    #endif
    private let pointer = VirtualPointer()
    private final class Marks:NSView {
        let canvas = GlideAnnotationCanvas()
        override var isFlipped:Bool {true}
        override func draw(_ dirtyRect:NSRect) {canvas.draw()}
    }
    private var marks:Marks?
    private func annotate(_ mark:GlideAnnotationCanvas.Mark) throws {
        guard let top = NSScreen.screens.first?.frame.maxY else {throw invalid}
        let view = marks ?? Marks(frame:CGRect(origin:.zero,size:frame.size))
        marks = view
        view.canvas.apply(mark)
        if view.canvas.marks.isEmpty {pointer.panel.orderOut(nil);return}
        pointer.panel.setFrame(CGRect(x:frame.minX,y:top-frame.maxY,width:frame.width,height:frame.height),display:false)
        if pointer.panel.contentView !== view {pointer.panel.contentView = view}
        view.needsDisplay = true
        pointer.panel.orderFrontRegardless()
    }
    private let cursorSpeed = CursorSpeed.selected
    private let target:DesktopWindow
    private let frame:CGRect
    let title:String
    private let batch:InputBatch
    private var linkDestination:URL?
    var deliveredDestination:URL? {
        guard completed == count, sent > 0 else {return nil}
        if count == 1 {return linkDestination}
        guard count == 3, case .key(let address,_) = batch.steps[0],
              address.code == KeyStroke("command+l")?.code, address.flags == .maskCommand,
              case .text(let text) = batch.steps[1],
              case .key(let enter,_) = batch.steps[2], enter.code == 36, enter.flags.isEmpty
        else {return nil}
        return URL(string:text)
    }
    private var windowID:CGWindowID?
    // Only our registered, inactive diagnostic overlay can step aside.
    // The ordinary WindowServer receiver check still runs for every event.
    static weak var diagnosticWindow:NSWindow?
    private var restoreOverlay:(() -> Void)?
    private var position:CGPoint?
    private var releases:[CGEvent] = []
    private var heldFlags:CGEventFlags = []
    private var heldMouse:CGEvent?
    private var button:CGMouseButton = .left
    private var started = false
    let commands:GlideCommandBatch
    var completed:Int {commands.completed}
    private(set) var sent = 0
    private(set) var selectionAfterDrag:GlideEditorSnapshot?
    var verifySelectionDrag = false
    var holding:Bool {!releases.isEmpty || heldMouse != nil}
    var count:Int {batch.steps.count}
    static let tag = Int64.random(in:1...Int64.max)
    private let invalid = Problem("The target window changed. Check the app before continuing.")
    init(_ batch:InputBatch,target:DesktopWindow) throws {
        commands = GlideCommandBatch(commands:batch.steps)
        self.batch = batch
        self.target = target
        title = try target.title()
        guard let bounds = target.bounds(of:target.window), !bounds.isEmpty else {throw Problem("Can’t locate the window.")}
        frame = bounds
        let drawing = batch.steps.contains { if case .pointer(.mark) = $0 {return true}; return false }
        for step in batch.steps {
            if drawing {
                switch step {
                case .pointer(.mark(let mark)):
                    let area = CGRect(origin:.zero,size:bounds.size)
                    guard mark.points.allSatisfy({area.contains($0)}) else {throw invalid}
                case .pointer(.pause),.wait: break
                default: throw Problem("Keep annotations separate from input actions.")
                }
                continue
            }
            let labels:[String]
            switch step {
            case .pointer(.move(let point,_)):
                guard CGRect(origin:.zero,size:bounds.size).insetBy(dx:1,dy:1).contains(point) else {
                    throw Problem("Choose a point inside the target window.")
                }
                continue
            case .drag(let a,let b): labels = [a,b]
            case .click(let a,_),.move(let a),.scroll(_,_,let a): labels = [a]
            default: continue
            }
            for label in labels where label.hasPrefix("(") || TaskGrounding.match(label,#"^\d+,"#) != nil {
                guard bounds.insetBy(dx:1,dy:1).contains(try point(label)) else {
                    throw Problem("Choose a point inside the target window.")
                }
            }
        }
    }

    func checkWindow() throws {
        guard try target.title() == title, target.bounds(of:target.window) == frame else {throw invalid}
    }

    var ticket:GlideInterruption.Ticket?
    private func validate() throws {
        try ticket?.check()
        try Task.checkCancellation()
        guard try target.title() == title, target.bounds(of:target.window) == frame,
              target.owner.isActive,
              target.attr(target.root,kAXFocusedWindowAttribute).map({CFEqual($0,target.window)}) == true ||
              target.menuSheet != nil || target.inlineEditor != nil
        else {throw invalid}
        try target.verifyMenuSheet()
    }

    // WindowServer lists transparent display overlays, including our own
    // reply panels. Only accept a covered point when AppKit resolves the
    // actual mouse receiver to this exact window. Never skip by app name.
    func route(_ p:CGPoint) throws -> CGWindowID {
        if started, restoreOverlay == nil, let overlay = Self.diagnosticWindow,
           overlay.isVisible, !overlay.isKeyWindow, !overlay.ignoresMouseEvents,
           overlay.level == .floating, let top = NSScreen.screens.first?.frame.maxY,
           overlay.frame.contains(NSPoint(x:p.x,y:top-p.y)) {
            let opacity = overlay.alphaValue
            overlay.ignoresMouseEvents = true
            overlay.alphaValue = 0
            restoreOverlay = { [weak overlay] in
                overlay?.alphaValue = opacity
                overlay?.ignoresMouseEvents = false
            }
        }
        let id = try Self.receiver(at:p,frame:frame,pid:target.owner.processIdentifier,
                                   windowID:windowID,ignoring:pointer.panel.windowNumber)
        windowID = id
        return id
    }

    static func receiver(at p:CGPoint,frame:CGRect,pid:pid_t,windowID:CGWindowID?,ignoring panel:Int? = nil) throws -> CGWindowID {
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly,.excludeDesktopElements],0) as? [[String:Any]] else {
            throw Problem("Cannot verify the target window.")
        }
        return try receiver(at:p,frame:frame,pid:pid,windowID:windowID,ignoring:panel,list:list)
    }

    // Advisory only. Dispatch always uses a new window list and the live hit test.
    static func unavailable(_ map:GlideControlMap, in window:DesktopWindow) -> Set<Int> {
        guard window.owner.isActive, let frame = window.bounds(of:window.window),
              let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly,.excludeDesktopElements],0) as? [[String:Any]] else {return []}
        var blocked = Set<Int>()
        for item in map.controls where item.action != "fill" {
            let point = CGPoint(x:frame.minX+item.bounds.midX,y:frame.minY+item.bounds.midY)
            if (try? receiver(at:point,frame:frame,pid:window.owner.processIdentifier,windowID:nil,ignoring:nil,list:list)) == nil {
                blocked.insert(item.number)
            }
        }
        return blocked
    }

    private static func receiver(at p:CGPoint,frame:CGRect,pid:pid_t,windowID:CGWindowID?,ignoring panel:Int?,list:[[String:Any]]) throws -> CGWindowID {
        let invalid = Problem("The target window changed. Check the app before continuing.")
        guard frame.insetBy(dx:1,dy:1).contains(p) else {throw invalid}
        var receiver:Int?
        for item in list {
            guard let id = item[kCGWindowNumber as String] as? CGWindowID,
                  Int(id) != panel,
                  (item[kCGWindowAlpha as String] as? CGFloat ?? 0) > 0,
                  let bounds = item[kCGWindowBounds as String] as? NSDictionary,
                  let r = CGRect(dictionaryRepresentation:bounds), r.contains(p) else {continue}
            let matches = item[kCGWindowOwnerPID as String] as? pid_t == pid &&
                r == frame && (windowID == nil || windowID == id)
            if !matches && receiver == nil, let top = NSScreen.screens.first?.frame.maxY {
                receiver = NSWindow.windowNumber(at:NSPoint(x:p.x,y:top-p.y),belowWindowWithWindowNumber:0)
            }
            if let receiver, receiver != Int(id) {
                guard !matches, (item[kCGWindowLayer as String] as? Int ?? 0) > 0 else {
                    throw Problem("Something covers the target. Uncover it and try again.")
                }
                continue
            }
            guard matches else {throw Problem("Something covers the target. Uncover it and try again.")}
            return id
        }
        throw invalid
    }

    private func point(_ label:String) throws -> CGPoint {
        try locate(label,typingNext:false).point
    }

    private static let pointerRoles = ["AXButton","AXCheckBox","AXLink","AXTab","AXRadioButton","AXTextArea","AXTextField",
                     "AXGroup","AXImage","AXSlider","AXScrollArea","AXRow","AXStaticText","AXCell"]

    private static func matches(_ name:String,in target:DesktopWindow,nodes:[AXUIElement]) -> [AXUIElement] {
        nodes.filter {GlideAccessibility.matchesPointerLabel(name,element:$0,window:target.window)}
    }

    // Like an exact menu path, a named toolbar button can survive a
    // repaint elsewhere. Coordinate gestures still need pixel validation.
    static func verifiedToolbarClick(_ action:String,in target:DesktopWindow,state:TaskScreen,
                                     binding:BoundObservation) -> Bool {
        guard let rect = buttonTargets([action],in:target,state:state,binding:binding,toolbarOnly:true)?.first,
              binding.bounds.contains(rect), let id = GlideAccessibility.windowID(for:target.window) else {return false}
        let center = CGPoint(x:rect.midX,y:rect.midY)
        return (try? receiver(at:center,frame:binding.bounds,pid:target.owner.processIdentifier,windowID:id)) == id
    }

    // Only compare named single-click buttons from the reviewed map. Use
    // the executor's full lookup so duplicate or coordinate targets fail.
    static func buttonTargets(_ actions:[String],in target:DesktopWindow,state:TaskScreen,
                              binding:BoundObservation,toolbarOnly:Bool = false) -> [CGRect]? {
        guard !state.partial, !actions.isEmpty, target.owner.isActive,
              let batch = try? InputBatch.parse(actions.joined(separator:"\n"),explicitActions:true),
              batch.steps.count == actions.count, binding.matches(target),
              let nodes = try? target.find(pointerRoles) else {return nil}
        var result = [CGRect]()
        for step in batch.steps {
            guard case .click(let label,1) = step else {return nil}
            let name = label.trimmingCharacters(in:CharacterSet(charactersIn:"\"“”"))
            guard name.lowercased() != "center", !name.contains(",") else {return nil}
            let candidates = matches(name,in:target,nodes:nodes)
            guard candidates.count == 1, let node = candidates.first,
                  target.attr(node,kAXRoleAttribute) as? String == "AXButton",
                  target.attr(node,kAXEnabledAttribute) as? Bool == true,
                  let index = state.controls.firstIndex(where:{CFEqual($0.node,node)}),
                  let control = binding.controlMap.controls.first(where:{$0.number == index+1}),
                  let rect = target.bounds(of:node),
                  rect == control.bounds.offsetBy(dx:binding.bounds.minX,dy:binding.bounds.minY) else {return nil}
            if toolbarOnly {
                guard [kAXTitleAttribute,kAXDescriptionAttribute].contains(where:{target.attr(node,$0) as? String == name}),
                      let owner = target.attr(node,kAXWindowAttribute), CFEqual(owner,target.window),
                      let parent = target.attr(node,kAXParentAttribute), CFGetTypeID(parent) == AXUIElementGetTypeID(),
                      target.attr(parent as! AXUIElement,kAXRoleAttribute) as? String == kAXToolbarRole else {return nil}
            }
            result.append(rect)
        }
        return result
    }

    static func localPoint(_ name:String) -> CGPoint? {
        guard let pair = TaskGrounding.match(name,#"^\(?(\d{1,5})\s*,\s*(\d{1,5})\)?$"#),
              let x = Double(pair[0]), let y = Double(pair[1]) else {return nil}
        return CGPoint(x:x,y:y)
    }

    private func locate(_ label:String,typingNext:Bool) throws -> (point:CGPoint,field:AXUIElement?,button:AXUIElement?) {
        let name = label.trimmingCharacters(in:CharacterSet(charactersIn:"\"“”"))
        if name.lowercased() == "center" {return (CGPoint(x:frame.midX,y:frame.midY),nil,nil)}
        if let point = Self.localPoint(name) {
            return (CGPoint(x:frame.minX+point.x,y:frame.minY+point.y),nil,nil)
        }
        let nodes = try Self.matches(name,in:target,nodes:target.find(Self.pointerRoles))
        // A form label and its text field often share the same AX name.
        // Only disambiguate when typing immediately follows and every other
        // match is a static label. Two fields or a second control still fail.
        let candidates = typingNext ? nodes.filter {target.attr($0,kAXRoleAttribute) as? String != "AXStaticText"} : nodes
        guard candidates.count == 1, let node = candidates.first, let rect = target.bounds(of:node), !rect.isEmpty else {
            throw Problem("I need one visible target named “"+name+"”.")
        }
        let field = typingNext && ["AXTextField","AXTextArea"].contains(target.attr(node,kAXRoleAttribute) as? String ?? "")
        guard nodes.count == 1 || field else {throw invalid}
        let button = target.attr(node,kAXRoleAttribute) as? String == "AXButton" ? node : nil
        return (CGPoint(x:rect.midX,y:rect.midY),field ? node:nil,button)
    }
    private func dispatch(_ event:CGEvent) throws {
        try Task.checkCancellation()
        try ticket?.check()
        // Check drag samples with the same batched AX snapshot as movement.
        // A missed match still requires full validation before any post.
        let focusedEvent = event.type == .keyDown || event.type == .mouseMoved ||
            event.type == .leftMouseDown || event.type == .leftMouseDragged
        if !focusedEvent || !target.owner.isActive || target.owner.isTerminated ||
            !GlideAccessibility.matchesFocusedTarget(app:target.root,window:target.window,title:title,bounds:frame) {
            try validate()
        }
        try target.checkOverlay()
        if let ticket {try ticket.post {post(event)}} else {post(event)}
    }
    private func post(_ event:CGEvent) {
        guard !target.owner.isTerminated else {return}
        event.setIntegerValueField(.eventSourceUserData,value:Self.tag)
        EventDestination.process(target.owner.processIdentifier).send(event)
        sent += 1
    }
    private func liftMouse() {
        guard let up = heldMouse else {return}
        heldMouse = nil
        button = .left
        up.timestamp = DispatchTime.now().uptimeNanoseconds
        post(up)
    }
    private func liftKeys(to depth:Int) {
        while releases.count > depth {
            let up = releases.removeLast()
            up.timestamp = DispatchTime.now().uptimeNanoseconds
            post(up)
        }
    }
    func release() {
        liftMouse()
        liftKeys(to:0)
        heldFlags = []
    }
    // Process-directed AppKit gestures need a window number and top-left
    // window coordinates. Checked against an NSEvent round trip on macOS 26.7.1.
    // The private setter is optional. Never switch to the global HID stream.
    private static let setWindowLocation = dlsym(UnsafeMutableRawPointer(bitPattern:-2),"CGEventSetWindowLocation").map {
        unsafeBitCast($0,to:(@convention(c) (CGEvent,CGPoint)->Void).self)
    }
    private func pointerEvent(_ event:CGEvent,at p:CGPoint,id:CGWindowID) throws {
        guard let set = Self.setWindowLocation, let number = CGEventField(rawValue:51) else {
            throw Problem("Window-directed pointer input isn’t supported on this Mac.")
        }
        if event.type == .scrollWheel {event.location = p}
        else {NativeEvents.relocate(event,to:p)}
        event.flags = heldFlags
        event.setIntegerValueField(number,value:Int64(id))
        set(event,CGPoint(x:p.x-frame.minX,y:p.y-frame.minY))
        event.setIntegerValueField(.mouseEventWindowUnderMousePointer,value:Int64(id))
        event.setIntegerValueField(.mouseEventWindowUnderMousePointerThatCanHandleThisEvent,value:Int64(id))
    }
    private struct PointerContextChanged: LocalizedError {
        let error: Error
        var errorDescription: String? {error.localizedDescription}
    }
    private func mouse(_ type:CGEventType,_ p:CGPoint,count:Int = 1) throws {
        let id: CGWindowID
        do {id = try route(p)}
        catch {
            guard type == .leftMouseDragged else {throw error}
            throw PointerContextChanged(error:error)
        }
        var kind = type
        if button != .left && type == .leftMouseDown {kind = button == .right ? .rightMouseDown:.otherMouseDown}
        if button != .left && type == .leftMouseDragged {kind = button == .right ? .rightMouseDragged:.otherMouseDragged}
        guard let event = CGEvent(mouseEventSource:nil,mouseType:kind,mouseCursorPosition:p,mouseButton:button) else {throw invalid}
        let last = position ?? p
        NativeEvents.mouse(event,clicks:count,dx:Int64((p.x-last.x).rounded()),dy:Int64((p.y-last.y).rounded()))
        try pointerEvent(event,at:p,id:id)
        if type == .leftMouseDown || type == .leftMouseDragged {
            guard let up = event.copy() else {throw invalid}
            up.type = button == .left ? .leftMouseUp : button == .right ? .rightMouseUp:.otherMouseUp
            do {try dispatch(event)}
            catch {
                guard type == .leftMouseDragged, error is Problem || error is OverlayBlock else {throw error}
                throw PointerContextChanged(error:error)
            }
            heldMouse = up
        } else {try dispatch(event)}
        pointer.show(p)
        position = p
    }
    private func travel(to end:CGPoint,drag:Bool = false,speed:Double? = nil) async throws {
        let start = position ?? end
        let distance = hypot(end.x-start.x,end.y-start.y)
        let motion = try CursorMotion(distance:distance,dragging:drag,speed:speed,preset:cursorSpeed)
        let began = ContinuousClock.now
        let deadline = began.advanced(by:motion.duration)
        while true {
            // mouse resolves the live receiver and dispatch checks window,
            // focus and overlays before every post, including drag events.
            try Task.checkCancellation()
            try ticket?.check()
            let now = ContinuousClock.now
            let done = now >= deadline
            let f = motion.progress(at:began.duration(to:now))
            let p = done ? end : CGPoint(x:start.x+(end.x-start.x)*f,y:start.y+(end.y-start.y)*f)
            do {
                try mouse(drag ? .leftMouseDragged : .mouseMoved,p,count:drag ? 1:0)
            } catch {
                // Only a live, held drag with a changed receiver or overlay
                // can request fresh planning. Cancellation still wins.
                try Task.checkCancellation()
                try ticket?.check()
                guard drag, heldMouse != nil, error is PointerContextChanged else {throw error}
                release()
                throw GlideCommandBatch.DragContextChanged()
            }
            if done {return}
            try await Task.sleep(until:min(deadline,now.advanced(by:CursorMotion.tick)),clock:.continuous)
        }
    }
    func clickVerified(at point:CGPoint,recheck:() throws -> Void) async throws -> Bool {
        guard !started else {throw Problem("Already ran this request.")}
        started = true
        defer {release();pointer.panel.orderOut(nil);commands.skipRemaining();restoreOverlay?();restoreOverlay = nil}
        // Only offer an alternate route before a mouse-down was attempted.
        do {
            try validate()
            try await travel(to:point)
            try await Task.sleep(for:.milliseconds(100))
            try validate()
        } catch {
            try Task.checkCancellation()
            return false
        }
        try recheck()
        try Task.checkCancellation()
        try mouse(.leftMouseDown,point)
        try await Task.sleep(for:.milliseconds(45))
        liftMouse()
        return true
    }

    static func editableFocus(in target:DesktopWindow) -> Bool? {
        guard target.owner.isActive, let focus = target.attr(target.root,kAXFocusedUIElementAttribute),
              CFGetTypeID(focus) == AXUIElementGetTypeID() else {return nil}
        let node = focus as! AXUIElement
        guard let owner = target.attr(node,kAXWindowAttribute),
              CFEqual(owner,target.window) || target.menuSheet.map({CFEqual(node,$0.field)}) == true,
              target.attr(node,kAXSubroleAttribute) as? String != "AXSecureTextField",
              let role = target.attr(node,kAXRoleAttribute) as? String else {return nil}
        return editable(node,role:role,in:target)
    }

    private static func editable(_ node:AXUIElement,role:String,in target:DesktopWindow) -> Bool {
        ["AXTextArea","AXTextField","AXComboBox","AXSearchField"].contains(role) ||
            target.attr(node,"AXEditable") as? Bool == true
    }

    private func keyboardFocus(validatingWindow:Bool = true) throws -> AXUIElement {
        if validatingWindow {try validate()}
        guard let focus = target.attr(target.root,kAXFocusedUIElementAttribute),
              CFGetTypeID(focus) == AXUIElementGetTypeID() else {throw Problem("Choose a keyboard target first.")}
        let node = focus as! AXUIElement
        let info = GlideAccessibility.attributes(node,[kAXWindowAttribute,kAXSubroleAttribute])
        let owner = info?[0] ?? target.attr(node,kAXWindowAttribute)
        let subrole = info?[1] ?? target.attr(node,kAXSubroleAttribute)
        guard CFEqual(node,target.window) || owner.map({CFEqual($0,target.window)}) == true ||
              target.menuSheet.map({CFEqual($0.field,node)}) == true ||
              target.inlineEditor.map({CFEqual($0,node)}) == true,
              subrole as? String != "AXSecureTextField" else {
            if CommandLine.arguments.contains("--test") {
                print("Keyboard target role",target.attr(node,kAXRoleAttribute) as? String ?? "unknown",owner != nil)
            }
            throw Problem("Keyboard input unavailable here.")
        }
        return node
    }

    // Record a matching lift before posting each press. Temporary chords
    // unwind only their own events, leaving earlier holds in force.
    private func pressModifier(_ key:NativeModifier,active:CGEventFlags) throws -> CGEventFlags {
        guard let press = CGEvent(keyboardEventSource:nil,virtualKey:key.rawValue,keyDown:true),
              let lift = CGEvent(keyboardEventSource:nil,virtualKey:key.rawValue,keyDown:false) else {throw invalid}
        press.type = .flagsChanged
        lift.type = .flagsChanged
        lift.flags = active
        let next = active.union(key.flags)
        press.flags = next
        try ticket?.check()
        try dispatch(press)
        releases.append(lift)
        return next
    }
    @discardableResult
    private func press(_ code:CGKeyCode,flags:CGEventFlags,text:String? = nil) throws -> CGEventFlags {
        var active = heldFlags
        for modifier in NativeModifier.additions(for:flags,active:active) {
            active = try pressModifier(modifier,active:active)
        }
        guard let down = CGEvent(keyboardEventSource:nil,virtualKey:code,keyDown:true),
              let up = CGEvent(keyboardEventSource:nil,virtualKey:code,keyDown:false) else {throw Problem("Keyboard input unavailable here.")}
        for event in [down,up] {
            event.flags = active
            if let text {
                let units = Array(text.utf16)
                event.keyboardSetUnicodeString(stringLength:units.count,unicodeString:units)
            }
        }
        try ticket?.check()
        try dispatch(down)
        releases.append(up)
        return active
    }
    private func keyboard(_ code:CGKeyCode,flags:CGEventFlags,hold:Int = 25,text:String? = nil,field:AXUIElement? = nil) async throws {
        // Every key and modifier down goes through dispatch, which validates
        // the window and overlays synchronously before posting.
        let started = ContinuousClock.now
        let focus = try keyboardFocus(validatingWindow:false)
        if let field, !CFEqual(field,focus) {throw Problem("The typing target changed. Check the field.")}
        let depth = releases.count
        try press(code,flags:flags,text:text)
        if CommandLine.arguments.contains("--desktop-engine") && CommandLine.arguments.contains("--test") {
            print("Keyboard focus through dispatch",started.duration(to:.now))
        }
        if text != nil {
            try await Task.sleep(for:.microseconds(250))
            liftKeys(to:depth)
            try await Task.sleep(for:.microseconds(250))
            return
        }
        let deadline = ContinuousClock.now.advanced(by:.milliseconds(hold))
        repeat {
            try await Task.sleep(until:min(deadline,ContinuousClock.now.advanced(by:.milliseconds(75))),clock:.continuous)
            if hold > 75 {try validate()}
        } while ContinuousClock.now < deadline
        liftKeys(to:depth)
    }
    private func wheel(at point:CGPoint,dy:Int32,dx:Int32) throws {
        let id = try route(point)
        guard let event = NativeEvents.wheel(vertical:dy,horizontal:dx) else {throw invalid}
        try pointerEvent(event,at:point,id:id)
        try ticket?.check()
        try dispatch(event)
    }
    private var expectedField:AXUIElement?
    var checkDependency:(() throws -> Void)?
    private var replacement:GlideEditorSnapshot?
    private var pacedButton = false
    private func execute(_ command:InputCommand,typingNext:Bool,buttonRun:Bool) async throws {
        switch command {
        case .pointer(let action):
            switch action {
            case .move(let local,let speed):
                let end = CGPoint(x:frame.minX+local.x,y:frame.minY+local.y)
                _ = try route(end)
                try await travel(to:end,drag:heldMouse != nil,speed:speed)
            case .mark(let mark): try annotate(mark)
            case .angle(let degrees):
                pointer.rotate(degrees)
            case .down(let which):
                guard let position, heldMouse == nil else {throw invalid}
                button = which
                try mouse(.leftMouseDown,position)
            case .release:
                guard holding else {throw invalid}
                release()
            case .wheel(let dy,let dx):
                if position == nil {try await travel(to:CGPoint(x:frame.midX,y:frame.midY))}
                guard let position else {throw invalid}
                try wheel(at:position,dy:dy,dx:dx)
            case .pause(let ms): try await Task.sleep(for:.milliseconds(ms))
            }
        case .menu(let path):
            let item = try target.menuItem(path)
            try validate()
            try ticket?.check()
            sent += 1
            guard AXUIElementPerformAction(item,kAXPressAction as CFString) == .success else {
                throw Problem("Couldn’t confirm menu delivery.")
            }
        case .move(let label):
            try await travel(to:point(label))
            if batch.steps.count == 1 {try await Task.sleep(for:.milliseconds(500))}
        case .click(let label,let clicks):
            // Panels can live outside the document frame. Dispatch an exact
            // accessible button on the verified panel, never a guessed point.
            if clicks == 1, target.menuSheet != nil, Self.localPoint(label) == nil,
               let ticket, releases.isEmpty, heldFlags.isEmpty {
                let name = label.trimmingCharacters(in:CharacterSet(charactersIn:"\"“”"))
                let buttons = try target.find(["AXButton"]).filter { target.strings($0).contains(name) }
                if !buttons.isEmpty {
                    guard buttons.count == 1, let button = buttons.first,
                          target.attr(button,kAXEnabledAttribute) as? Bool == true,
                          let rect = target.bounds(of:button), !rect.isEmpty else {throw invalid}
                    try validate()
                    try target.checkOverlay()
                    var result = AXError.failure
                    try ticket.post {
                        sent += 1
                        result = AXUIElementPerformAction(button,kAXPressAction as CFString)
                    }
                    guard result == .success else {throw Problem("Panel action unconfirmed. Check its effect.")}
                    return
                }
            }
            let start = ContinuousClock.now
            let (p,field,buttonNode) = try locate(label,typingNext:typingNext)
            let located = ContinuousClock.now
            try await travel(to:p)
            let moved = ContinuousClock.now
            for i in 1...clicks {
                try validate()
                let current = try locate(label,typingNext:typingNext)
                guard current.point == p, current.field == field else {throw invalid}
                if let buttonNode {
                    guard let fresh = current.button, CFEqual(buttonNode,fresh) else {throw invalid}
                    if buttonRun {
                        guard target.attr(fresh,kAXEnabledAttribute) as? Bool == true else {throw invalid}
                        pacedButton = true
                    }
                }
                expectedField = field
                if count == 1 && clicks == 1 && field == nil {
                    linkDestination = target.linkDestination(at:p)
                }
                try mouse(.leftMouseDown,p,count:i)
                try await Task.sleep(for:.milliseconds(pacedButton ? 20 : 45))
                liftMouse()
                try await Task.sleep(for:.milliseconds(pacedButton ? 20 : 45))
            }
            if CommandLine.arguments.contains("--test") && CommandLine.arguments.contains("--desktop-engine") {
                print("Desktop click",pacedButton ? "button" : "standard","lookup",start.duration(to:located),"move",located.duration(to:moved),
                      "recheck and post",moved.duration(to:.now))
            }
        case .drag(let from,let to):
            let start = try point(from), end = try point(to)
            _ = try route(end)
            try await travel(to:start)
            try validate()
            guard try point(from) == start, try point(to) == end else {throw invalid}
            // Dragging highlighted text can move it. Collapse a partial
            // range with the mouse before starting a fresh selection.
            let editor = verifySelectionDrag ? GlideEditorSnapshot.read(target) : nil
            if verifySelectionDrag {
                guard let editor, !editor.fullySelected, start != end,
                      let area = target.bounds(of:editor.field),
                      [start,end].allSatisfy({ point in
                          var hit:AXUIElement?
                          return area.contains(point) &&
                              AXUIElementCopyElementAtPosition(target.root,Float(point.x),Float(point.y),&hit) == .success &&
                              hit.map {CFEqual($0,editor.field)} == true
                      }) else {throw invalid}
                if editor.selection.length > 0 {
                    try mouse(.leftMouseDown,start)
                    liftMouse()
                    try await Task.sleep(for:.milliseconds(80))
                    try validate()
                    guard let caret = GlideEditorSnapshot.read(target),
                          caret.sameContent(as:editor), caret.selection.length == 0,
                          try point(from) == start, try point(to) == end else {throw invalid}
                }
            }
            try mouse(.leftMouseDown,start)
            try await Task.sleep(for:.milliseconds(85))
            let anchor = verifySelectionDrag ? GlideEditorSnapshot.read(target) : nil
            if let editor {
                guard let anchor, anchor.sameContent(as:editor), anchor.selection.length == 0
                else {liftMouse(); throw invalid}
            }
            try await travel(to:end,drag:true)
            liftMouse()
            if let anchor, !anchor.fullySelected, start != end,
               let area = target.bounds(of:anchor.field), area.contains(start), area.contains(end) {
                // AX may publish the final range just after mouse-up.
                let deadline = ContinuousClock.now.advanced(by:.milliseconds(100))
                while let released = GlideEditorSnapshot.read(target), released.sameContent(as:anchor) {
                    if released.fullySelected {
                        selectionAfterDrag = released
                        break
                    }
                    guard ContinuousClock.now < deadline else {break}
                    try await Task.sleep(for:.milliseconds(10))
                }
            }
        case .scroll(let dy,let dx,let label):
            let p = try point(label)
            try await travel(to:p)
            // The native scroll closure carries both Int32 deltas intact
            // through the async hop into one two-axis pixel event.
            try validate()
            try wheel(at:p,dy:dy,dx:dx)
        case .tapModifier(let modifier):
            _ = try keyboardFocus()
            let depth = releases.count
            _ = try pressModifier(modifier,active:heldFlags)
            try await Task.sleep(for:.milliseconds(25))
            liftKeys(to:depth)
        case .modifier(let modifier):
            _ = try keyboardFocus()
            heldFlags = try pressModifier(modifier,active:heldFlags)
        case .hold(let key):
            _ = try keyboardFocus()
            heldFlags = try press(key.code,flags:key.flags)
        case .key(let stroke,let ms):
            // Process-directed Escape can leave an attached popover open.
            // Honor the requested dismissal on the exact observed surface.
            if stroke.code == 53, stroke.flags.isEmpty, batch.steps.count == 1,
               target.hasMenuPopover, let popover = target.menuSheet?.sheet {
                var actions:CFArray?
                if AXUIElementCopyActionNames(popover,&actions) == .success,
                   (actions as? [String])?.contains(kAXCancelAction) == true {
                    try validate()
                    try target.checkOverlay()
                    try ticket?.check()
                    sent += 1
                    guard AXUIElementPerformAction(popover,kAXCancelAction as CFString) == .success else {
                        throw Problem("I couldn’t confirm that the popover closed.")
                    }
                    return
                }
            }
            if let panel = target.menuSheet,
               target.attr(panel.sheet,kAXRoleAttribute) as? String == "AXSheet",
               (stroke.code == 5 && stroke.flags == [.maskCommand,.maskShift] ||
                !panel.ancestors.isEmpty && stroke.code == 36 && stroke.flags.isEmpty) {
                guard let ticket, releases.isEmpty, heldFlags.isEmpty else {throw invalid}
                try validate()
                try target.checkOverlay()
                try PanelKeyboard.send(stroke.code,flags:stroke.flags,field:panel.field,
                    sheet:panel.sheet,app:target.owner,root:target.root,document:target.window,ticket:ticket)
                sent += 1
                return
            }
            if typingNext, stroke.flags == .maskCommand, stroke.code == KeyStroke("command+a")?.code {
                guard let source = GlideEditorSnapshot.focused(in:target.root,window:target.editorWindow,includeTextFields:true)
                else {throw GlideEditorSnapshot.SelectionChanged()}
                if target.menuSheet != nil, let value = target.attr(source.field,kAXValueAttribute) as? String {
                    try validate()
                    try target.checkOverlay()
                    var range = CFRange(location:0,length:value.utf16.count)
                    guard let selection = AXValueCreate(.cfRange,&range) else {throw invalid}
                    try ticket?.check()
                    sent += 1
                    guard AXUIElementSetAttributeValue(source.field,kAXSelectedTextRangeAttribute as CFString,selection) == .success
                        else {throw GlideEditorSnapshot.SelectionChanged()}
                    replacement = source
                    return
                }
                replacement = source
                try await keyboard(stroke.code,flags:stroke.flags,hold:ms,field:source.field)
            } else {try await keyboard(stroke.code,flags:stroke.flags,hold:ms)}
        case .text(let text):
            if let replacement {
                try replacement.checkReplacement(in:target.root)
                expectedField = replacement.field
                self.replacement = nil
            }
            let field = try keyboardFocus()
            if let expectedField, !CFEqual(field,expectedField) {throw invalid}
            expectedField = nil
            guard let role = target.attr(field,kAXRoleAttribute) as? String,
                  Self.editable(field,role:role,in:target) else {throw Problem("Select an editable field before typing.")}
            let panelField = target.menuSheet != nil && role == "AXTextField" && !text.contains(where:{$0.isNewline})
            if panelField || text.contains("\n") {
                // Replace only the selection. Never turn a literal LF into a submit key.
                let attribute = kAXSelectedTextAttribute as CFString
                var writable = DarwinBoolean(false)
                guard panelField || role == "AXTextArea", releases.isEmpty, heldFlags.isEmpty,
                      AXUIElementIsAttributeSettable(field,attribute,&writable) == .success, writable.boolValue
                else {throw Problem("Select a document editor that accepts multiline text.")}
                try validate()
                try target.checkOverlay()
                guard CFEqual(try keyboardFocus(),field) else {throw invalid}
                if panelField, let panel = target.menuSheet, !panel.ancestors.isEmpty,
                   let ticket, text.hasPrefix("/"), text.count > 1,
                   (try? URL(fileURLWithPath:text).resourceValues(forKeys:[.isDirectoryKey]).isDirectory) == true {
                    sent += 1
                    try await PanelKeyboard.enterDirectory(text,field:field,sheet:panel.sheet,app:target.owner,
                        root:target.root,document:target.window,ticket:ticket)
                    return
                }
                let baseline = panelField ? GlideEditorSnapshot.focused(in:target.root,window:target.editorWindow,includeTextFields:true) : nil
                if panelField && baseline == nil {throw GlideEditorSnapshot.SelectionChanged()}
                let expected = try baseline?.expecting(text,in:target.root)
                try ticket?.check()
                sent += 1
                guard AXUIElementSetAttributeValue(field,attribute,text as CFString) == .success else {
                    throw Problem("Couldn’t confirm the edit. Check the document before retrying.")
                }
                if let expected, let baseline {try await expected.confirm(after:baseline,in:target.root)}
                return
            }
            // Deliver a short literal run per event. Focus, cancellation, overlay
            // and release checks still run for every event. Never split a grapheme.
            var group = ""
            var groups = 0
            var editor:GlideEditorSnapshot?
            func deliver(_ literal:String,more:Bool) async throws {
                if groups == 0 && more {
                    editor = GlideEditorSnapshot.focused(in:target.root,window:target.editorWindow,includeTextFields:true)
                    if let editor, !CFEqual(editor.field,field) {throw GlideEditorSnapshot.SelectionChanged()}
                }
                let next = try editor?.expecting(literal,in:target.root)
                try await keyboard(0,flags:[],text:literal,field:field)
                groups += 1
                if let next, let previous = editor {
                    try await next.confirm(after:previous,in:target.root)
                    editor = next
                    #if GLIDE_LIVE_BENCHMARK
                    if more {Self.afterLiteral?(field,literal)}
                    #endif
                }
            }
            for character in text {
                let literal = String(character)
                let boundary = character.isNewline || character == "\t"
                if !group.isEmpty && (boundary || group.utf16.count + literal.utf16.count > 16) {
                    try await deliver(group,more:true)
                    group = ""
                }
                if boundary {
                    try await deliver(literal,more:true)
                } else {group += literal}
            }
            if !group.isEmpty {
                try await deliver(group,more:false)
            }
            if CommandLine.arguments.contains("--test") {print("Literal input events",groups)}
        case .wait(let ms): try await Task.sleep(for:.milliseconds(ms))
        }
    }
    func run(settlesAfterInput:Bool = false,activate:(() async throws -> Void)? = nil,beforeFirstInput:(() async throws -> Void)? = nil,progress:(Int,String)->Void) async throws {
        guard !started else {throw Problem("Already ran this request.")}
        started = true
        defer {release();pointer.panel.orderOut(nil);commands.skipRemaining();restoreOverlay?();restoreOverlay = nil}
        try checkWindow()
        // Only ordinary press runs use the fast path. Explicit holds, shortcuts,
        // navigation and mixed input keep their original timing.
        let burst = settlesAfterInput && batch.steps.count > 1 && batch.steps.indices.allSatisfy { i in
            guard batch.lines[i].lowercased().hasPrefix("press "),
                  case .key(let key,25) = batch.steps[i],
                  key.flags.subtracting(.maskShift).isEmpty else {return false}
            return (key.code < 48 && key.code != 36) ||
                (i == 0 && key.code == 53 && key.flags.isEmpty) ||
                (i == batch.steps.count-1 && key.code == 36 && key.flags.isEmpty)
        }
        // Only single-click sequences with post-input inspection can use
        // shorter pacing. Each button is uniquely resolved before and after
        // movement. Coordinates and double clicks retain normal settling.
        let buttonRun = settlesAfterInput && batch.steps.count > 1 && batch.steps.allSatisfy {
            if case .click(_,1) = $0 {return true}
            return false
        }
        var check = beforeFirstInput
        try await commands.perform(batch.steps,ticket:ticket,validate:{ [self] index in
            if index > 0 {try checkDependency?()}
        },dispatch:{ [self] step,attempt in
            let i = attempt.index, initial = sent
            defer {if sent > initial {attempt.markIssued()}}
            // Even a failed activation belongs to the first attempt. Its
            // receipt must show that no input reached this window.
            if i == 0 {
                if let activate {try await activate()} else {try await target.reveal()}
            }
            switch step {
            case .wait, .pointer(.pause): break
            default:
                if let verify = check {
                    try await verify()
                    check = nil
                }
            }
            if case .key = step {
                // No suspension between keyboard focus verification and dispatch.
                try Task.checkCancellation()
            } else {
                try validate()
                try target.checkOverlay()
            }
            try ticket?.check()
            progress(i,batch.lines[i])
            attempt.beginDispatch()
            let typingNext:Bool
            if i+1 < batch.steps.count, case .text = batch.steps[i+1] {typingNext = true}
            else {typingNext = false}
            pacedButton = false
            if burst, case .key(let key,_) = step, key.code < 48, key.code != 36 {
                try await keyboard(key.code,flags:key.flags,hold:2)
            } else {
                try await execute(step,typingNext:typingNext,buttonRun:buttonRun)
            }
        },settle:{ [self] i,step in
            // Settling belongs to the batch. Interrupting it cannot undo
            // delivery of the command that has already returned.
            // A key press already waited through key-up. Avoid adding another
            // fixed pause between printable keys. Preserve navigation settling.
            // Explicit pauses already waited. A standalone hover already
            // dwelled, and the next window independently rechecks focus.
            switch step {
            case .wait, .pointer(.pause): await Task.yield(); return
            case .move where batch.steps.count == 1: await Task.yield(); return
            default: break
            }
            if i+1 < batch.steps.count {
                switch batch.steps[i+1] {
                case .wait, .pointer(.pause): await Task.yield(); return
                default: break
                }
            }
            if pacedButton || (burst && i+1 == batch.steps.count) {
                // A named button already settled after mouse-up. The engine
                // fences and observes the window after the final action.
                await Task.yield()
            } else if i+1 < batch.steps.count, case .key(let key,_) = step,
               key.flags.subtracting(.maskShift).isEmpty,
               key.code < 48, key.code != 36, case .key = batch.steps[i+1] {
                // Key up already paced this press. The next key rechecks
                // focus, interruption and overlays before dispatch.
                await Task.yield()
            } else if case .pointer = step, i+1 < batch.steps.count {
                await Task.yield()
            } else {try await Task.sleep(for:.milliseconds(90))}
            try Task.checkCancellation()
            try ticket?.check()
        })
    }
}

extension GlideEditorSnapshot {
    @MainActor static func read(_ window:DesktopWindow) -> Self? {
        guard window.owner.isActive else {return nil}
        return focused(in:window.root,window:window.window)
    }
    @MainActor func changed(in window:DesktopWindow) -> Bool {
        guard let current = Self.read(window), CFEqual(field,current.field) else {return false}
        return !sameContent(as:current)
    }
}

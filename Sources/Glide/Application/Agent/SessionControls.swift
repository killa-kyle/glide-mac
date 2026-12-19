import AppKit

/// Host events are kept outside model-generated keyboard and pointer batches.
@MainActor final class SessionControls {
    private final class Drawing:NSView {
        let canvas = GlideAnnotationCanvas()
        override var isFlipped:Bool {true}
        override func draw(_ rect:NSRect) {canvas.draw()}
    }
    private var panels:[String:NSPanel] = [:]
    private var selected:Int?
    private var finished = Set<Int>()
    private let review = GlidePendingReview()
    private var prompt:NSPanel?

    func reset() {
        cancel()
        panels.values.forEach {$0.close()}
        panels.removeAll()
        selected = nil
        finished.removeAll()
    }

    func cancel() {
        if let id = review.id {review.resolve(id,.cancelled)}
    }

    @objc private func acknowledge(_ sender:NSButton) {
        guard sender.window === prompt,let id = review.id else {return}
        review.resolve(id,.acknowledged)
    }

    private func request(_ ms:Int,_ point:CGPoint,report:@escaping (String)->Void) throws {
        guard let origin = NSScreen.screens.first,
              let screen = NSScreen.screens.first(where:{$0.frame.contains(CGPoint(x:point.x,y:origin.frame.maxY-point.y))})
        else {throw Problem("Choose a point on a connected display.")}
        let area = screen.visibleFrame
        let box = NSRect(x:min(max(point.x-75,area.minX),area.maxX-150),
                         y:min(max(origin.frame.maxY-point.y-20,area.minY),area.maxY-40),width:150,height:40)
        let panel = NSPanel(contentRect:box,styleMask:[.borderless,.nonactivatingPanel],backing:.buffered,defer:false)
        panel.isReleasedWhenClosed = false
        panel.level = .floating
        let button = NSButton(title:"Acknowledge",target:self,action:#selector(acknowledge(_:)))
        panel.contentView = button
        try review.begin(milliseconds:ms) { [weak self,weak panel] result in
            panel?.close()
            guard let self,self.prompt === panel else {return}
            self.prompt = nil
            switch result {
            case .acknowledged:report("Acknowledged.")
            case .expired:report("Review expired.")
            case .cancelled:report("Review cancelled.")
            case .replaced:break
            }
        }
        prompt = panel
        panel.orderFrontRegardless()
    }

    func receive(_ command:GlideSessionCommand,session:TaskSession) throws -> String {
        switch command {
        case .hangup:
            session.stop("Session ended.")
            return "Session ended."
        case .confirm(let ms,let point):
            try request(ms,point) { [weak session] message in session?.status = message }
            return "Waiting for acknowledgement."
        case .cancelConfirmation:
            guard review.id != nil else {return "No pending review."}
            cancel()
            return "Review cancelled."
        case .listCanvases:
            return panels.isEmpty ? "No canvases." : panels.keys.sorted().map {
                $0 + (panels[$0]?.isVisible == true ? " · open" : " · closed")
            }.joined(separator:"\n")
        case .canvas(let id,let drawing):
            let mark:GlideAnnotationCanvas.Mark?
            if let drawing {
                guard case .mark(let value)? = try PointerCommand.visual(drawing)
                else {throw Problem("Use an annotation or annotations.clear.")}
                mark = value
            } else {mark = nil}
            if panels[id] == nil {
                guard panels.count < 32 else {throw Problem("Clear the conversation to start a new set of canvases.")}
                let panel = NSPanel(contentRect:NSRect(x:0,y:0,width:540,height:360),
                                    styleMask:[.titled,.closable,.resizable,.nonactivatingPanel],backing:.buffered,defer:false)
                panel.title = "Glide · " + id
                panel.isReleasedWhenClosed = false
                panel.contentView = Drawing(frame:panel.contentRect(forFrameRect:panel.frame))
                panel.center()
                panels[id] = panel
            }
            guard let panel = panels[id],let view = panel.contentView as? Drawing else {throw Problem("Canvas unavailable.")}
            if let mark {view.canvas.apply(mark);view.needsDisplay = true}
            panel.orderFrontRegardless()
            return "Showing " + id
        case .activate(let id),.dismiss(let id),.finish(let id):
            guard !finished.contains(id),let entry = session.conversation.history.entries.first(where:{$0.id == id})
            else {throw Problem("That task is unavailable.")}
            switch command {
            case .activate:
                selected = id
                return entry.value.response
            case .dismiss:
                guard selected == id else {throw Problem("That task is not visible.")}
                selected = nil
                return "Task dismissed."
            default:
                finished.insert(id)
                if selected == id {selected = nil}
                return "Task finished."
            }
        }
    }
}

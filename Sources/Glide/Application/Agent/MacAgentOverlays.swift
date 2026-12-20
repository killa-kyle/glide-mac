import AppKit

// MARK: - Lightweight Visual Overlays

@MainActor final class AgentPointerOverlay {
    let panel = NSPanel(
        contentRect: NSRect(x: 0, y: 0, width: 26, height: 30),
        styleMask: [.borderless, .nonactivatingPanel],
        backing: .buffered,
        defer: false
    )
    init() {
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.ignoresMouseEvents = true
        panel.hidesOnDeactivate = false
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        let image = NSImageView(frame: panel.contentView!.bounds)
        image.image = NSImage(systemSymbolName: "cursorarrow", accessibilityDescription: "Glide pointer")
        image.imageScaling = .scaleProportionallyUpOrDown
        image.contentTintColor = .systemMint
        panel.contentView = image
    }
    func rotate(_ degrees: Double) {
        panel.contentView?.frameCenterRotation = degrees
    }
    func show(_ p: CGPoint) {
        guard let top = NSScreen.screens.first?.frame.maxY else { return }
        panel.setFrameTopLeftPoint(NSPoint(x: p.x - 3, y: top - p.y + 2))
        if !panel.isVisible { panel.orderFrontRegardless() }
    }
    func hide() {
        panel.orderOut(nil)
    }
}

@MainActor final class AgentAnnotationOverlay {
    private final class View: NSView {
        let canvas = GlideAnnotationCanvas()
        override var isFlipped: Bool { true }
        override func draw(_ dirtyRect: NSRect) { canvas.draw() }
    }
    let panel = NSPanel(
        contentRect: .zero,
        styleMask: [.borderless, .nonactivatingPanel],
        backing: .buffered,
        defer: false
    )
    private let view = View(frame: .zero)
    init() {
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.ignoresMouseEvents = true
        panel.hidesOnDeactivate = false
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        panel.contentView = view
    }
    func show(marks: [GlideAnnotationCanvas.Mark], in bounds: CGRect) {
        guard let top = NSScreen.screens.first?.frame.maxY else { return }
        if let clear = try? GlideAnnotationCanvas.Mark(.clearAnnotations) {
            view.canvas.apply(clear)
        }
        for mark in marks { view.canvas.apply(mark) }
        if view.canvas.marks.isEmpty { panel.orderOut(nil); return }
        view.frame = CGRect(origin: .zero, size: bounds.size)
        panel.setFrame(CGRect(x: bounds.minX, y: top - bounds.maxY, width: bounds.width, height: bounds.height), display: false)
        view.needsDisplay = true
        panel.orderFrontRegardless()
    }
    func clear() {
        if let clear = try? GlideAnnotationCanvas.Mark(.clearAnnotations) {
            view.canvas.apply(clear)
        }
        panel.orderOut(nil)
    }
}

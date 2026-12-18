import AppKit
import CryptoKit

struct OverlayBlock: LocalizedError {
    let kind: GlideOverlay
    var errorDescription: String? {
        "A "+kind.rawValue+" is covering the target. Resolve it and inspect again."
    }
}

extension DesktopWindow {
    /// Only inspect roles, never text from an unreviewed surface.
    func checkOverlay() throws {
        try verifyMenuSheet()
        func inspect(_ node:AXUIElement) throws {
            if let menuSheet, CFEqual(menuSheet.sheet,node) {return}
            switch attr(node,kAXRoleAttribute) as? String {
            case "AXSheet": throw OverlayBlock(kind:.sheet)
            case "AXPopover": throw OverlayBlock(kind:.popover)
            case "AXMenu", "AXMenuItem": throw OverlayBlock(kind:.menu)
            case "AXWindow":
                if attr(node,kAXModalAttribute) as? Bool == true {throw OverlayBlock(kind:.dialog)}
            default: break
            }
        }
        for child in attr(window,kAXChildrenAttribute) as? [AXUIElement] ?? [] {
            try inspect(child)
        }
        guard owner.isActive else {return}
        var item = attr(root,kAXFocusedUIElementAttribute)
        for _ in 0..<8 {
            guard let value = item, CFGetTypeID(value) == AXUIElementGetTypeID() else {break}
            let node = value as! AXUIElement
            if CFEqual(node,window) || CFEqual(node,root) {break}
            if let pair = GlideAccessibility.attributes(node,[kAXRoleAttribute,kAXParentAttribute]),
               let role = pair[0] as? String, !["AXSheet","AXPopover","AXMenu","AXMenuItem","AXWindow"].contains(role) {
                item = pair[1]
            } else {
                try inspect(node)
                item = attr(node,kAXParentAttribute)
            }
        }
        if let menu = attr(root,kAXMenuBarAttribute), CFGetTypeID(menu) == AXUIElementGetTypeID(),
           let selected = attr(menu as! AXUIElement,kAXSelectedChildrenAttribute) as? [AXUIElement],
           !selected.isEmpty {throw OverlayBlock(kind:.menu)}
    }
}

/// Keep native identities local. Receipts carry only opaque session/target IDs.
@MainActor struct BoundObservation {
    let controlMap:GlideControlMap
    let target:DesktopWindow
    private let content:SHA256.Digest
    private let nodes:[AXUIElement]
    private let partial:Bool
    private let layout:[CGRect]
    let bounds:CGRect
    let stamp:GlideObservation
    let captured:ContinuousClock.Instant
    func matches(_ window:DesktopWindow) -> Bool {
        target.owner.processIdentifier == window.owner.processIdentifier && CFEqual(target.window,window.window)
    }
    init(_ window:DesktopWindow, _ state:TaskScreen, clock:inout GlideObservationClock, previous:Self?) throws {
        try window.checkOverlay()
        guard let rect = window.bounds(of:window.window), let controls = state.controlMap(in:window) else {
            throw Problem("Cannot verify the window layout. Inspect again.")
        }
        controlMap = controls
        target = window
        content = SHA256.hash(data:Data(state.current.utf8))
        nodes = state.controls.map(\.node)
        partial = state.partial
        bounds = rect
        layout = controls.controls.map(\.bounds)
        let id = previous.flatMap {$0.matches(window) ? $0.stamp.target : nil} ?? UUID()
        stamp = clock.observe(target:id)
        captured = .now
    }
    func change(to current:Self, samePixels:Bool = true) -> GlideObservation.Change {
        stamp.compare(to:current.stamp,sameContent:content == current.content && partial == current.partial && nodes.elementsEqual(current.nodes,by:{CFEqual($0,$1)}),
                      sameLayout:bounds == current.bounds && layout == current.layout,samePixels:samePixels)
    }
    func check(_ window:DesktopWindow, clock:inout GlideObservationClock, fields:Bool) throws -> Bool {
        try checkedState(window,clock:&clock,fields:fields) != nil
    }

    /// Reuse only in the same synchronous preflight, never across input or await.
    func checkedState(_ window:DesktopWindow, clock:inout GlideObservationClock, fields:Bool) throws -> TaskScreen? {
        guard matches(window) else {return nil}
        let state = try TaskScreen([window],deadline:.now.advanced(by:.seconds(2)),includeFieldText:fields)
        let current = try Self(window,state,clock:&clock,previous:self)
        return change(to:current) == .unchanged ? state : nil
    }
}

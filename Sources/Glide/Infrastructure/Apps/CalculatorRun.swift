import AppKit
import ApplicationServices

@MainActor enum CalculatorRun {
    static func attr(_ e:AXUIElement,_ key:String)->CFTypeRef? {
        var value:CFTypeRef?
        guard AXUIElementCopyAttributeValue(e,key as CFString,&value) == .success else {return nil}
        return value
    }
    static func run(_ sum:Sum) async throws -> String {
        let start=CACurrentMediaTime()
        let apps=NSRunningApplication.runningApplications(withBundleIdentifier:"com.apple.calculator")
        guard apps.count==1,let app=apps.first else {throw Problem("Open Calculator in Basic mode first.")}
        guard AXIsProcessTrusted() else {throw Problem("Enable Accessibility for Glide. No buttons pressed.")}
        let root=AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(root,0.2)
        let w = try standardWindow(root)
        func nodes(_ element:AXUIElement,depth:Int=0)->[AXUIElement] {
            guard depth<6 else {return []}
            let children=attr(element,kAXChildrenAttribute) as? [AXUIElement] ?? []
            return [element] + children.prefix(60).flatMap{ nodes($0,depth:depth+1) }
        }
        let tree=nodes(w)
        let buttons=tree.filter{attr($0,kAXRoleAttribute) as? String==kAXButtonRole}
        func matches(_ e:AXUIElement,_ key:String)->Bool {
            if attr(e,kAXIdentifierAttribute) as? String==key {return true}
            return ["Add","Subtract","Equals"].contains(key) &&
                [kAXTitleAttribute,kAXDescriptionAttribute].contains{attr(e,$0) as? String==key}
        }
        let sequence=try sum.keys.map { key -> AXUIElement in
            let found=buttons.filter{matches($0,key)}
            guard found.count==1,let button=found.first else {throw Problem("Cannot uniquely identify "+key+". Check Basic mode.")}
            return button
        }
        let outputs=tree.filter{attr($0,kAXIdentifierAttribute) as? String=="StandardInputView"}
        guard outputs.count==1,let output=outputs.first else {throw Problem("Cannot identify Calculator display.")}
        var interrupted=false
        let monitor=NSEvent.addGlobalMonitorForEvents(matching:[.leftMouseDown,.rightMouseDown,.keyDown,.scrollWheel]) { _ in interrupted=true }
        defer {if let monitor {NSEvent.removeMonitor(monitor)}}
        for (index,button) in sequence.enumerated() {
            try Task.checkCancellation()
            guard !interrupted,!app.isTerminated,let current=try? standardWindow(root),CFEqual(w,current),
                  attr(button,kAXEnabledAttribute) as? Bool == true,
                  matches(button,sum.keys[index]), AXUIElementPerformAction(button,kAXPressAction as CFString) == .success
                else {throw Problem("Stopped at button \(index+1). Inspect Calculator.")}
            try await Task.sleep(for:.milliseconds(40))
        }
        for _ in 0..<12 {
            try Task.checkCancellation()
            guard !interrupted,let current=try? standardWindow(root),CFEqual(w,current) else {break}
            let visible=nodes(output).compactMap{attr($0,kAXValueAttribute) as? String}
            if visible.contains(where:{text in
                let normalized=text.replacingOccurrences(of:"\u{200e}",with:"").replacingOccurrences(of:"−",with:"-").replacingOccurrences(of:",",with:"")
                return normalized==String(sum.result)
            }) {
                return "Calculator verified \(sum.result) · \(Int((CACurrentMediaTime()-start)*1000)) ms"
            }
            try await Task.sleep(for:.milliseconds(70))
        }
        throw Problem("Result unconfirmed. Inspect Calculator.")
    }
}

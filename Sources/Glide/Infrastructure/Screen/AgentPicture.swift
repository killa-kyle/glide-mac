import AppKit
import ScreenCaptureKit

/// A single reviewed observation. Kept in RAM only for the current decision.
@MainActor struct AgentPicture {
    let caret:GlideCaret?
    let outsideCaret:Data?
    let readbackPixels:GlideReadbackPixels?
    let windowContent:GlideWindowContent?
    let source:SCWindow
    let id:CGWindowID
    let bounds:CGRect
    let jpeg:Data
    let preview:NSImage
    let title:String
    let route:TaskRoute?
    let captured:ContinuousClock.Instant
    var deadline:ContinuousClock.Instant {captured.advanced(by:.seconds(60))}

    static func capture(_ target:DesktopWindow,route:TaskRoute?,warmup:FocusCapture? = nil,inventory:SCShareableContent? = nil,boundSource:SCWindow? = nil,
                        discovery:GlideWindowDiscovery? = nil) async throws -> Self {
        guard route.map({!$0.apple && $0.pictures}) ?? true, CGPreflightScreenCaptureAccess() else {
            throw Problem("Enable Screen Recording for Glide or turn off window images.")
        }
        let title = try target.title()
        guard let bounds = target.bounds(of:target.window),bounds.width > 1,bounds.height > 1 else {
            throw Problem("The selected window has no visible area.")
        }
        let exact = GlideAccessibility.windowID(for:target.window)
        // Accessibility and ScreenCaptureKit can label the same window
        // differently. Keep the AX title pinned across the entire capture.
        func identifies(_ source:SCWindow) -> Bool {
            if let exact {return source.windowID == exact}
            return source.title == title
        }
        let siblings = try documentWindows(target.root)
        guard exact != nil || siblings.allSatisfy({ node in
            if CFEqual(node,target.window) {return true}
            guard let other = target.bounds(of:node) else {return false}
            return other != bounds
        }) else {throw Problem("Move overlapping windows apart before sharing a picture.")}
        // Match the speculative metadata against the same live AX facts
        // used below. A miss takes the ordinary fresh discovery path.
        let candidate = discovery?.take(for:target.owner,title:title,bounds:bounds)
        if discovery != nil, CommandLine.arguments.contains("--desktop-engine") {
            print("Desktop select prefetched",candidate != nil)
        }
        let prepared = warmup?.take(target)
        defer {prepared?.1.stop()}
        let window:SCWindow
        if let boundSource {
            // Reuse only the capture handle. GlideWindowCapture checks the unique
            // live window ID, owner and bounds both before and after new pixels.
            guard boundSource.owningApplication?.processID == target.owner.processIdentifier,
                  boundSource.frame == bounds, identifies(boundSource) else {throw ContentChanged()}
            window = boundSource
        } else if let candidate, identifies(candidate) {
            window = candidate
        } else if let prepared, identifies(prepared.0) {
            window = prepared.0
        } else {
            let content:SCShareableContent
            if let inventory {content = inventory}
            else {content = try await SCShareableContent.excludingDesktopWindows(true,onScreenWindowsOnly:false)}
            try Task.checkCancellation()
            func candidates(_ list:SCShareableContent) -> [SCWindow] {
                list.windows.filter {
                    $0.owningApplication?.processID == target.owner.processIdentifier &&
                    $0.isOnScreen && $0.windowLayer == 0 && $0.frame == bounds && (exact == nil || $0.windowID == exact)
                }
            }
            var matches = candidates(content)
            // A shared inventory can predate the first visible frame of a
            // newly opened window. Never retry ambiguity or a changed target.
            if inventory != nil, matches.count <= 1,
               matches.first?.isOnScreen != true || matches.first?.title == nil {
                let refreshed = try await SCShareableContent.excludingDesktopWindows(true,onScreenWindowsOnly:false)
                try Task.checkCancellation()
                guard try target.title() == title, target.bounds(of:target.window) == bounds else {
                    throw Problem("The window changed while preparing its image.")
                }
                matches = candidates(refreshed)
            }
            guard matches.count == 1, let match = matches.first,match.isOnScreen, identifies(match) else {
                if CommandLine.arguments.contains("--desktop-engine") {
                    print("Desktop capture candidates",matches.count,"title match",matches.first?.title == title)
                }
                throw Problem("Bring one matching window into view to share an image.")
            }
            window = match
        }
        if window.title != title, CommandLine.arguments.contains("--desktop-engine") {
            print("Desktop capture verified by exact window ID across title difference")
        }
        let frame:GlideWindowCapture
        let caret = (route == nil || route?.desktopEngine == true) && target.owner.isActive
            ? GlideCaret.focused(in:target.root,window:target.window) : nil
        do {frame = try await GlideWindowCapture.capture(window,caret:caret,target:target.window,
                detail:route?.desktopEngine == true && target.menuSheet == nil ? .readable : .preview)}
        catch GlideWindowCapture.Failure.changedWindow where boundSource != nil {throw ContentChanged()}
        catch is GlideWindowCapture.Failure {throw Problem("Couldn’t capture a stable window. Check the window and Screen Recording permission.")}
        guard exact == GlideAccessibility.windowID(for:target.window),
              try target.title() == title, target.bounds(of:target.window) == bounds,
              frame.bounds == bounds, let preview = NSImage(data:frame.jpeg), preview.isValid else {
            throw Problem("Couldn’t prepare a stable window image.")
        }
        let stable = caret != nil && caret == GlideCaret.focused(in:target.root,window:target.window)
        return Self(caret:stable ? caret:nil,outsideCaret:stable ? frame.outsideCaretDigest:nil,readbackPixels:stable ? frame.readbackPixels:nil,windowContent:frame.windowContent,source:window,id:frame.windowID,bounds:bounds,jpeg:frame.jpeg,preview:preview,title:title,route:route,captured:frame.captured)
    }

    // Only a change in the contents of the same bound window can be reconsidered.
    struct ContentChanged:Error {}

}

/// One review and approval covers the ordered window selection. Never drop
/// individual frames when a window closes or the provider budget is exceeded.
@MainActor struct PictureReview {
    let frames:[AgentPicture]
    let route:TaskRoute
    let deadline:ContinuousClock.Instant

    private init(frames:[AgentPicture],route:TaskRoute) {
        // Completion order is independent of the order in the sharing review.
        deadline = frames.dropFirst().reduce(frames[0].deadline) {min($0,$1.deadline)}
        self.frames = frames
        self.route = route
    }

    // Only discovery can overlap settling. Capture and revalidate the current
    // target after the input boundary, never pass prefetched pixels to the model.
    static func discover(_ route:TaskRoute) async throws -> SCShareableContent? {
        guard route.pictures else {return nil}
        guard !route.apple, CGPreflightScreenCaptureAccess() else {
            throw Problem("Enable Screen Recording or turn off window images.")
        }
        return try await SCShareableContent.excludingDesktopWindows(true,onScreenWindowsOnly:false)
    }

    static func capture(_ window:DesktopWindow,route:TaskRoute,prepared:SCShareableContent?,
                        source:SCWindow? = nil, discovery:GlideWindowDiscovery? = nil) async throws -> Self {
        let frame = try await AgentPicture.capture(window,route:route,inventory:prepared,boundSource:source,discovery:discovery)
        return Self(frames:[frame],route:route)
    }

    static func capture(_ windows:[DesktopWindow],route:TaskRoute,warmup:FocusCapture? = nil,
                        stabilizeEditor:Bool = false) async throws -> Self {
        try await InspectionDeadline.run {
            try Task.checkCancellation()
            let inventory = try await inventory(for:windows,route:route)
            let frames = try await reviewFrames(windows,route:route,warmup:warmup,inventory:inventory,
                                                stabilize:stabilizeEditor && inventory != nil && windows.contains(where:hasFocusedEditor))
            return Self(frames:frames,route:route)
        }
    }

    private static func reviewFrames(_ windows:[DesktopWindow],route:TaskRoute?,warmup:FocusCapture?,
                                     inventory:SCShareableContent?,stabilize:Bool) async throws -> [AgentPicture] {
        var current = try await captureFrames(windows,route:route,warmup:warmup,inventory:inventory)
        // Avoid presenting a transient caret animation that can never pass an
        // exact recheck. Only the newest full observation may become a review.
        guard stabilize else {return current}
        let until = ContinuousClock.now.advanced(by:.milliseconds(650))
        var seen = Set([current.map(\.jpeg)])
        for _ in 0..<3 {
            guard ContinuousClock.now < until else {break}
            let next = try await captureFrames(windows,route:route,warmup:nil,inventory:inventory)
            guard sameWindows(current,next) else {throw Problem("A selected window changed during capture.")}
            current = next
            if !seen.insert(current.map(\.jpeg)).inserted {
                if CommandLine.arguments.contains("--test") {print("Recurring editor image",seen.count)}
                break
            }
        }
        return current
    }

    private static func hasFocusedEditor(_ target:DesktopWindow) -> Bool {
        guard target.owner.isActive,
              let focus = target.attr(target.root,kAXFocusedUIElementAttribute),
              CFGetTypeID(focus) == AXUIElementGetTypeID() else {return false}
        let node = focus as! AXUIElement
        guard let parent = target.attr(node,kAXWindowAttribute), CFEqual(parent,target.window),
              let role = target.attr(node,kAXRoleAttribute) as? String else {return false}
        return role == kAXTextAreaRole || role == kAXTextFieldRole
    }

    private static func inventory(for windows:[DesktopWindow],route:TaskRoute?) async throws -> SCShareableContent? {
        guard (1...8).contains(windows.count) else {throw Problem("Select one to eight windows.")}
        guard windows.count > 1 else {return nil}
        guard route.map({!$0.apple && $0.pictures}) ?? true, CGPreflightScreenCaptureAccess() else {
            throw Problem("Enable Screen Recording or turn off window images.")
        }
        return try await SCShareableContent.excludingDesktopWindows(true,onScreenWindowsOnly:false)
    }

    private static func capture(_ windows:[DesktopWindow],route:TaskRoute,warmup:FocusCapture?,
                                inventory:SCShareableContent?) async throws -> Self {
        let frames = try await captureFrames(windows,route:route,warmup:warmup,inventory:inventory)
        return Self(frames:frames,route:route)
    }

    static func captureForHost(_ windows:[DesktopWindow],review:Bool = false,afterActivation:Bool = false,
                               until deadline:ContinuousClock.Instant = .now.advanced(by:InspectionTimeout.budget)) async throws -> [AgentPicture] {
        try await InspectionDeadline.run(until:deadline) {
            try Task.checkCancellation()
            let inventory = try await inventory(for:windows,route:nil)
            return try await reviewFrames(windows,route:nil,warmup:nil,inventory:inventory,
                                          stabilize:afterActivation || (review && windows.contains(where:hasFocusedEditor)))
        }
    }

    private static func captureFrames(_ windows:[DesktopWindow],route:TaskRoute?,warmup:FocusCapture?,
                                      inventory:SCShareableContent?) async throws -> [AgentPicture] {
        // Overlap screenshot requests without issuing eight full-size reads
        // at once. Await each pair in selection order and discard partial sets.
        var frames:[AgentPicture] = []
        for i in stride(from:0,to:windows.count,by:2) {
            try Task.checkCancellation()
            if i+1 < windows.count {
                async let first = AgentPicture.capture(windows[i],route:route,inventory:inventory)
                async let second = AgentPicture.capture(windows[i+1],route:route,inventory:inventory)
                let pair = try await (first,second)
                frames.append(pair.0)
                frames.append(pair.1)
            } else {
                let frame = try await AgentPicture.capture(windows[i],route:route,
                    warmup:windows.count == 1 ? warmup : nil,inventory:inventory)
                frames.append(frame)
            }
        }
        try Task.checkCancellation()
        guard Set(frames.map(\.id)).count == frames.count else {throw Problem("Choose distinct windows.")}
        // ScreenCaptureKit enumeration predates the awaited screenshots. Resolve
        // every ID again against the live window list before publishing this set.
        if frames.count > 1 {
            guard let rows = CGWindowListCopyWindowInfo([.optionOnScreenOnly,.excludeDesktopElements],0) as? [[String:Any]]
            else {throw Problem("Cannot confirm the selected windows.")}
            for (frame,target) in zip(frames,windows) {
                let candidates = rows.filter { row in
                    guard row[kCGWindowOwnerPID as String] as? pid_t == target.owner.processIdentifier,
                          row[kCGWindowLayer as String] as? Int == 0,
                          let bounds = row[kCGWindowBounds as String] as? NSDictionary else {return false}
                    return CGRect(dictionaryRepresentation:bounds) == frame.bounds
                }
                guard candidates.count == 1, candidates[0][kCGWindowNumber as String] as? CGWindowID == frame.id,
                      try target.title() == frame.title, target.bounds(of:target.window) == frame.bounds else {
                    throw Problem("A selected window changed during capture. Review the windows again.")
                }
            }
        }
        return frames
    }

    // After a reviewed edit the form itself must change. Retain the original
    // image checks for every other window, including image-only sources.
    func sources(_ windows:[DesktopWindow],excluding form:DesktopWindow) throws -> (Self,[DesktopWindow]) {
        let pairs = zip(frames,windows).filter {$0.1 !== form}
        guard frames.count == windows.count, !pairs.isEmpty, pairs.count == frames.count-1 else {
            throw Problem("The selected windows changed.")
        }
        return (Self(frames:pairs.map {$0.0},route:route),pairs.map {$0.1})
    }

    func matches(_ other:Self) -> Bool {
        Self.sameWindows(frames,other.frames)
    }

    private static func sameWindows(_ lhs:[AgentPicture],_ rhs:[AgentPicture]) -> Bool {
        lhs.elementsEqual(rhs) { $0.id == $1.id && $0.title == $1.title && $0.bounds == $1.bounds }
    }

    // A candidate handle is only for new capture. AgentPicture.capture checks
    // the WindowServer identity before and after acquiring fresh pixels.
    func candidateSource(_ target:DesktopWindow,using selected:TaskRoute) -> SCWindow? {
        guard selected.desktopEngine, route == selected, ContinuousClock.now < deadline,
              frames.count == 1, let frame = frames.first,
              !target.owner.isTerminated, frame.source.owningApplication?.processID == target.owner.processIdentifier,
              (try? target.title()) == frame.title, target.bounds(of:target.window) == frame.bounds else {return nil}
        return frame.source
    }

    // Identity only, for nonvisual input, planning and terminal native readback.
    func hasLiveSource(_ target:DesktopWindow, using selected:TaskRoute,requireFocus:Bool = true) -> Bool {
        guard let source = candidateSource(target,using:selected), let frame = frames.first,
              CGPreflightScreenCaptureAccess() else {return false}
        if requireFocus {
            guard target.owner.isActive, let focused = target.attr(target.root,kAXFocusedWindowAttribute),
                  CFEqual(focused,target.window) || target.menuSheet.map({CFEqual(focused,$0.sheet)}) == true,
                  (try? target.verifyMenuSheet()) != nil else {return false}
        }
        return GlideWindowCapture.matchesLiveTarget(source,pid:target.owner.processIdentifier,
                                                     windowID:frame.id,bounds:frame.bounds,title:frame.title,target:target.window)
    }

    // Automatic planning can use current pixels under the same window grant.
    // A destination opened with initial input still goes through dispatch validation.
    func planningFrame(_ window:DesktopWindow, state:TaskScreen, using selected:TaskRoute, bindingChecked:Bool = false) async throws -> Self {
        try await InspectionDeadline.run {
            try await self.checkFreshFrames([window],against:state,using:selected,allowCaret:false,planning:true,bindingChecked:bindingChecked)
        }
    }

    // JPEG blocks can straddle the edges of the native titlebar buttons.
    // Derive their footprint from AX, never from a fixed screen position.
    private func onlyButtonsChanged(_ window:DesktopWindow, _ fresh:Self, replyOnly:Bool) -> Bool {
        guard frames.count == 1, let frame = frames.first, let other = fresh.frames.first,
              frame.bounds == other.bounds else {return false}
        return onlyButtonsChanged(window, jpeg:other.jpeg, replyOnly:replyOnly)
    }

    func onlyButtonsChanged(_ window:DesktopWindow, jpeg:Data, replyOnly:Bool) -> Bool {
        guard frames.count == 1, let frame = frames.first,
              frame.bounds.width > 0, frame.bounds.height > 0 else {return false}
        #if GLIDE_LIVE_BENCHMARK
        let comparisonStart = ContinuousClock.now
        defer {print("Frame control comparison",comparisonStart.duration(to:.now))}
        #endif
        var buttons = CGRect.null
        for key in [kAXCloseButtonAttribute,kAXMinimizeButtonAttribute,kAXZoomButtonAttribute] {
            guard let value = window.attr(window.window,key), CFGetTypeID(value) == AXUIElementGetTypeID(),
                  let rect = window.bounds(of:value as! AXUIElement), !rect.isEmpty,
                  frame.bounds.contains(rect) else {return false}
            buttons = buttons.union(rect)
        }
        guard buttons.width <= 96, buttons.height <= 32,
              buttons.maxY-frame.bounds.minY <= 64,
              let box = difference(frame.jpeg,jpeg,threshold:replyOnly ? 12 : 0) else {return false}
        // JPEG encoding noise can affect the whole frame. This tolerance
        // applies only when returning an answer, never when posting input.
        if box.count == 0 {return true}
        let region = buttons.offsetBy(dx:-frame.bounds.minX,dy:-frame.bounds.minY)
            .applying(.init(scaleX:CGFloat(box.w)/frame.bounds.width,y:CGFloat(box.h)/frame.bounds.height))
        return region.insetBy(dx:-16,dy:-16).contains(box.rect)
    }

    // The focused image may be stable while the app animates its toolbar.
    // Compare the entire canvas with zero tolerance, including the drag path.
    // The caller already verified window identity, AX state and overlays.
    func onlyCaretChanged(_ caret:GlideCaret,jpeg:Data) -> Bool {
        guard frames.count == 1, let old = frames.first, old.caret == caret,
              let delta = difference(old.jpeg,jpeg,threshold:0) else {return false}
        let scale = CGAffineTransform(scaleX:old.bounds.width/CGFloat(delta.w),y:old.bounds.height/CGFloat(delta.h))
        return delta.count == 0 || caret.isBlinkRegion(
            delta.rect.applying(scale).offsetBy(dx:old.bounds.minX,dy:old.bounds.minY),
            in:old.bounds,jpegSize:CGSize(width:delta.w,height:delta.h))
    }

    // The focused image may be stable while the app animates its toolbar.
    // The caller already verified window identity, AX state and overlays.
    private func stableCanvas(_ actions:[String],in window:DesktopWindow,fresh:Self) -> Bool {
        guard actions.count == 1, let frame = frames.first, let next = fresh.frames.first,
              frame.id == next.id, frame.bounds == next.bounds,
              let batch = try? InputBatch.parse(actions[0],explicitActions:true), batch.steps.count == 1,
              let focus = window.attr(window.root,kAXFocusedUIElementAttribute),
              CFGetTypeID(focus) == AXUIElementGetTypeID() else {return false}
        let node = focus as! AXUIElement
        guard window.attr(node,kAXRoleAttribute) as? String == "AXImage",
              let owner = window.attr(node,kAXWindowAttribute), CFEqual(owner,window.window),
              let bounds = window.bounds(of:node) else {return false}
        let area = bounds.intersection(frame.bounds).offsetBy(dx:-frame.bounds.minX,dy:-frame.bounds.minY)
        let labels:[String]
        switch batch.steps[0] {
        case .click(let point,_):labels = [point]
        case .drag(let from,let to):labels = [from,to]
        default:return false
        }
        guard area.width > 16, area.height > 16,
              labels.allSatisfy({label in
                  guard let point = VirtualInput.localPoint(label) else {return false}
                  return area.insetBy(dx:8,dy:8).contains(point)
              }), let delta = difference(frame.jpeg,next.jpeg,threshold:0) else {return false}
        let pixels = area.applying(.init(scaleX:CGFloat(delta.w)/frame.bounds.width,
                                         y:CGFloat(delta.h)/frame.bounds.height))
        return delta.count == 0 || !pixels.integral.intersects(delta.rect)
    }

    // Only grant a second path for one known gesture on the same AX tree.
    // The full swept rectangle must be outside every changing region. A
    // text editor may blink after a write, even with no AX caret range.
    private func stableGesture(_ actions:[String], window:DesktopWindow, state:TaskScreen,
                               binding:BoundObservation, fresh:Self) -> Bool {
        guard actions.count == 1, !state.partial, binding.matches(window),
              window.owner.isActive, window.menuSheet == nil,
              let old = frames.first, let new = fresh.frames.first,
              old.id == new.id, old.bounds == new.bounds, old.bounds == binding.bounds,
              let batch = try? InputBatch.parse(actions[0],explicitActions:true),
              batch.steps.count == 1 else {return false}
        let bounds = binding.bounds
        var path = CGRect.null
        let labels:[String]
        switch batch.steps[0] {
        case .click(let label,_):
            if let rect = VirtualInput.buttonTargets(actions,in:window,state:state,binding:binding)?.first {
                path = rect.offsetBy(dx:-bounds.minX,dy:-bounds.minY)
                labels = []
            } else {labels = [label]}
        case .drag(let a,let b):labels = [a,b]
        case .scroll(_,_,let label):labels = [label]
        default:return false
        }
        for label in labels {
            let center = CGPoint(x:bounds.width/2,y:bounds.height/2)
            guard let point = label.lowercased() == "center" ? center : VirtualInput.localPoint(label)
            else {return false}
            path = path.union(CGRect(origin:point,size:CGSize(width:1,height:1)))
        }
        guard !path.isEmpty, CGRect(origin:.zero,size:bounds.size).contains(path),
              let focusedWindow = window.attr(window.root,kAXFocusedWindowAttribute), CFEqual(focusedWindow,window.window),
              let delta = difference(old.jpeg,new.jpeg,threshold:0) else {return false}
        if delta.count == 0 {return true}
        let scale = CGAffineTransform(scaleX:bounds.width/CGFloat(delta.w),y:bounds.height/CGFloat(delta.h))
        let changed = delta.rect.applying(scale)
        guard !path.insetBy(dx:-24,dy:-24).intersects(changed) else {return false}
        if onlyButtonsChanged(window,fresh,replyOnly:false) {return true}
        // No tolerance for drift in the source or destination of a drag.
        guard case .click(_,1) = batch.steps[0],
              let focus = window.attr(window.root,kAXFocusedUIElementAttribute),
              CFGetTypeID(focus) == AXUIElementGetTypeID(),
              let owner = window.attr(focus as! AXUIElement,kAXWindowAttribute), CFEqual(owner,window.window),
              window.attr(focus as! AXUIElement,kAXRoleAttribute) as? String == "AXTextArea",
              let field = window.bounds(of:focus as! AXUIElement), bounds.contains(field),
              !path.insetBy(dx:-24,dy:-24).intersects(field.offsetBy(dx:-bounds.minX,dy:-bounds.minY)),
              let caret = old.caret, caret == new.caret else {return false}
        return caret.isBlinkRegion(changed.offsetBy(dx:bounds.minX,dy:bounds.minY),in:bounds,
                                   jpegSize:CGSize(width:delta.w,height:delta.h))
    }

    private func difference(_ lhs:Data,_ rhs:Data,threshold:Int) -> (w:Int,h:Int,count:Int,rect:CGRect)? {
        func pixels(_ data:Data) -> (Int,Int,[UInt8])? {
            guard let image = NSBitmapImageRep(data:data)?.cgImage else {return nil}
            let w = image.width, h = image.height
            var bytes = [UInt8](repeating:0,count:w*h*4)
            let success = bytes.withUnsafeMutableBytes { buffer in
                guard let ctx = CGContext(data:buffer.baseAddress,width:w,height:h,bitsPerComponent:8,
                    bytesPerRow:w*4,space:CGColorSpaceCreateDeviceRGB(),bitmapInfo:CGImageAlphaInfo.noneSkipLast.rawValue)
                else {return false}
                ctx.draw(image,in:CGRect(x:0,y:0,width:w,height:h))
                return true
            }
            return success ? (w,h,bytes) : nil
        }
        guard let (w,h,a) = pixels(lhs), let (width,height,b) = pixels(rhs), w == width, h == height else {return nil}
        var box = CGRect.null
        var count = 0
        for i in stride(from:0,to:a.count,by:4) {
            if abs(Int(a[i])-Int(b[i])) > threshold || abs(Int(a[i+1])-Int(b[i+1])) > threshold || abs(Int(a[i+2])-Int(b[i+2])) > threshold {
                count += 1
                box = box.union(CGRect(x:i/4%w,y:i/4/w,width:1,height:1))
            }
        }
        return (w,h,count,box)
    }

    #if GLIDE_LIVE_BENCHMARK
    private func traceDifference(_ lhs:Data,_ rhs:Data) {
        guard CommandLine.arguments.contains("--trace-frame-differences"),
              CommandLine.arguments.contains("--test"), let box = difference(lhs,rhs,threshold:0) else {return}
        print("Frame difference",box.w,box.h,box.count,box.rect)
    }
    #endif

    private func traceFrame(_ frame:AgentPicture, _ reason:String) {
        guard CommandLine.arguments.contains("--desktop-engine"), CommandLine.arguments.contains("--test") else {return}
        let screens = NSScreen.screens.compactMap { screen -> String? in
            guard let id = screen.deviceDescription[.init("NSScreenNumber")] as? UInt32,
                  CGDisplayBounds(id).intersects(frame.bounds) else {return nil}
            return String(id)+"@"+String(Double(screen.backingScaleFactor))
        }
        print("Frame",reason,"displays",screens,"bounds",frame.bounds,
              "pixels",frame.preview.representations.first?.pixelsWide ?? 0,
              "age",frame.captured.duration(to:.now))
    }

    func check(_ windows:[DesktopWindow],against state:TaskScreen?,using selected:TaskRoute,allowCaret:Bool = false,bindingChecked:Bool = false,allowWindowButtons:Bool = false,clicks:([String],BoundObservation)? = nil,replyOnly:Bool = false) async throws {
        try await InspectionDeadline.run {
            _ = try await self.checkFreshFrames(windows,against:state,using:selected,allowCaret:allowCaret,bindingChecked:bindingChecked,allowWindowButtons:allowWindowButtons,clicks:clicks,replyOnly:replyOnly)
        }
    }

    /// Observation and readback only. Pin identity before capture and check
    /// the live binding on the post-capture AX pass. Never authorizes input.
    @discardableResult
    func checkedObservation(_ window:DesktopWindow,state:TaskScreen,using selected:TaskRoute,planning:Bool,
                            validate:@escaping @MainActor (TaskScreen) throws -> Bool) async throws -> Self {
        guard hasLiveSource(window,using:selected,requireFocus:false) else {throw AgentPicture.ContentChanged()}
        try window.checkOverlay()
        return try await InspectionDeadline.run {
            try await self.checkFreshFrames([window],against:state,using:selected,allowCaret:!planning,
                planning:planning,replyOnly:!planning,postCaptureValidation:validate)
        }
    }

    private func checkFreshFrames(_ windows:[DesktopWindow],against state:TaskScreen?,using selected:TaskRoute,allowCaret:Bool = false,planning:Bool = false,bindingChecked:Bool = false,allowWindowButtons:Bool = false,clicks:([String],BoundObservation)? = nil,replyOnly:Bool = false,postCaptureValidation:(@MainActor (TaskScreen) throws -> Bool)? = nil) async throws -> Self {
        let stale = Problem("The image, window or model changed. Start again for a fresh view.")
        guard selected == route, ContinuousClock.now < deadline, windows.count == frames.count,
              let state else {throw stale}
        // The caller restricts blink tolerance to readback or one write to the focused empty editor.
        let inventory = try await Self.inventory(for:windows,route:selected)
        var retryUntil:ContinuousClock.Instant?
        for attempt in 0...5 {
            let started = ContinuousClock.now
            #if GLIDE_LIVE_BENCHMARK
            defer {print("Frame verification",frames.first?.id ?? 0,"attempt",attempt,started.duration(to:.now))}
            #endif
            try Task.checkCancellation()
            guard ContinuousClock.now < deadline else {throw stale}
            // A full binding check immediately before or on the post-capture
            // pass covers the initial scan. Keep both reads on retries.
            if attempt > 0 || !((bindingChecked || postCaptureValidation != nil) && windows.count == 1 && selected.desktopEngine) {
                guard try state.sameView(as:TaskScreen(windows)) else {throw AgentPicture.ContentChanged()}
            }
            let fresh:Self
            if selected.desktopEngine, windows.count == 1, let source = frames.first?.source {
                let frame = try await AgentPicture.capture(windows[0],route:selected,boundSource:source)
                fresh = Self(frames:[frame],route:selected)
            } else {
                fresh = try await Self.capture(windows,route:selected,warmup:nil,inventory:inventory)
            }
            try Task.checkCancellation()
            guard matches(fresh), ContinuousClock.now < deadline else {throw stale}
            let readDeadline:ContinuousClock.Instant? = postCaptureValidation == nil ? nil : .now.advanced(by:.seconds(2))
            let live:TaskScreen
            do {live = try TaskScreen(windows,deadline:readDeadline)}
            catch is CancellationError {
                try Task.checkCancellation()
                guard let readDeadline, ContinuousClock.now >= readDeadline else {throw CancellationError()}
                throw InspectionTimeout()
            }
            guard state.sameView(as:live), try postCaptureValidation?(live) ?? true else {
                traceFrame(frames[0],"rejected AX change")
                throw AgentPicture.ContentChanged()
            }
            if planning {
                try windows[0].checkOverlay()
                traceFrame(fresh.frames[0],frames[0].jpeg == fresh.frames[0].jpeg ? "stable" : "resampled")
                return fresh
            }
            let changed = frames.indices.filter { frames[$0].jpeg != fresh.frames[$0].jpeg }
            #if GLIDE_LIVE_BENCHMARK
            if attempt == 0, let i = changed.first {traceDifference(frames[i].jpeg,fresh.frames[i].jpeg)}
            #endif
            if let (actions,binding) = clicks, windows.count == 1, changed.count == 1,
               stableGesture(actions,window:windows[0],state:state,binding:binding,fresh:fresh) {
                try windows[0].checkOverlay()
                return fresh
            }
            if let (actions,_) = clicks, windows.count == 1, changed.count == 1,
               stableCanvas(actions,in:windows[0],fresh:fresh) {
                try windows[0].checkOverlay()
                return fresh
            }
            // The title bar can repaint after the user moves the window.
            // Compare every raw pixel outside its native buttons and require
            // the entire gesture rectangle to avoid those buttons.
            if let (actions,_) = clicks, actions.count == 1, windows.count == 1, changed.count == 1,
               frames[0].id == fresh.frames[0].id, frames[0].bounds == fresh.frames[0].bounds,
               let old = frames[0].windowContent, let new = fresh.frames[0].windowContent,
               let batch = try? InputBatch.parse(actions[0],explicitActions:true), batch.steps.count == 1,
               case .drag(let from,let to) = batch.steps[0],
               let start = VirtualInput.localPoint(from), let end = VirtualInput.localPoint(to) {
                let path = CGRect(origin:start,size:.init(width:1,height:1))
                    .union(CGRect(origin:end,size:.init(width:1,height:1)))
                    .offsetBy(dx:frames[0].bounds.minX,dy:frames[0].bounds.minY)
                if old.matches(new,targets:[path]) {
                    try windows[0].checkOverlay()
                    return fresh
                }
            }
            if let (actions,binding) = clicks, windows.count == 1, changed.count == 1,
               let original = frames[0].windowContent, let current = fresh.frames[0].windowContent,
               let targets = VirtualInput.buttonTargets(actions,in:windows[0],state:state,binding:binding),
               original.matches(current,targets:targets) {
                try windows[0].checkOverlay()
                if CommandLine.arguments.contains("--test") {print("Verified unchanged content and bound button targets")}
                return fresh
            }
            // A keyboard-only edit can see the caret and native controls
            // animate together. Require the same field and selection plus
            // an exact raw match outside both independently bounded regions.
            if replyOnly || allowWindowButtons, allowCaret, changed.count == 1, let i = changed.first,
               let caret = frames[i].caret, caret == fresh.frames[i].caret,
               let pixels = frames[i].readbackPixels, pixels == fresh.frames[i].readbackPixels {
                try windows[i].checkOverlay()
                if CommandLine.arguments.contains("--test") {print("Verified raw readback outside caret and controls")}
                return fresh
            }
            if allowWindowButtons || replyOnly, changed.count == 1, onlyButtonsChanged(windows[0],fresh,replyOnly:replyOnly) {
                try windows[0].checkOverlay()
                if CommandLine.arguments.contains("--test") {print("Verified titlebar or encoding-only repaint")}
                return fresh
            }
            if allowCaret, changed.count == 1, let i = changed.first,
               let digest = frames[i].outsideCaret, digest == fresh.frames[i].outsideCaret,
               frames[i].caret == fresh.frames[i].caret {
                try windows[i].checkOverlay()
                if CommandLine.arguments.contains("--test") {print("Verified caret-only repaint")}
                return fresh
            }
            if changed.isEmpty {
                for window in windows {try window.checkOverlay()}
                if attempt > 0, CommandLine.arguments.contains("--test") {
                    print("Exact picture set recovered on local recapture",attempt)
                }
                return fresh
            }
            guard changed.count == 1, let index = changed.first,
                  windows[index].owner.isActive, attempt < 5 else {break}
            if retryUntil == nil {retryUntil = .now.advanced(by:.milliseconds(1200))}
            let next = started.advanced(by:.milliseconds(175))
            guard let retryUntil, max(next,.now) < min(retryUntil,deadline) else {break}
            if next > .now {try await Task.sleep(until:next,clock:.continuous)}
        }
        traceFrame(frames[0],"rejected pixel mismatch")
        throw AgentPicture.ContentChanged()
    }
}

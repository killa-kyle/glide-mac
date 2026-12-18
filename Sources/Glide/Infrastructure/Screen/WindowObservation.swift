import AppKit
import ScreenCaptureKit

/// Invalidate a displayed observation on native window events. AX notifications are
/// optional per app, so execution still checks the window and reads its controls.
@MainActor final class WindowObservation {
    private var observers:[AXObserver] = []
    private var change:(()->Void)?
    private(set) var revision:UInt64 = 0
    func start(_ windows:[DesktopWindow],content:Bool = false,change:@escaping ()->Void) {
        stop()
        self.change = change
        for group in Dictionary(grouping:windows,by:{$0.owner.processIdentifier}).values {
            guard let first = group.first else {continue}
            var raw:AXObserver?
            let result = AXObserverCreate(first.owner.processIdentifier,{ _,_,_,context in
                guard let context else {return}
                let tracker = Unmanaged<WindowObservation>.fromOpaque(context).takeUnretainedValue()
                MainActor.assumeIsolated {
                    tracker.revision &+= 1
                    tracker.change?()
                }
            },&raw)
            guard result == .success, let observer = raw else {continue}
            let token = Unmanaged.passUnretained(self).toOpaque()
            for notification in [kAXFocusedWindowChangedNotification,kAXMainWindowChangedNotification,kAXWindowCreatedNotification] {
                AXObserverAddNotification(observer,first.root,notification as CFString,token)
            }
            if content {
                for key in [kAXValueChangedNotification,kAXFocusedUIElementChangedNotification,kAXSelectedTextChangedNotification] {
                    AXObserverAddNotification(observer,first.root,key as CFString,token)
                }
            }
            for target in group {
                for notification in [kAXUIElementDestroyedNotification,kAXTitleChangedNotification,kAXMovedNotification,kAXResizedNotification] {
                    AXObserverAddNotification(observer,target.window,notification as CFString,token)
                }
            }
            CFRunLoopAddSource(CFRunLoopGetMain(),AXObserverGetRunLoopSource(observer),.commonModes)
            observers.append(observer)
        }
    }
    func stop() {
        change = nil
        for observer in observers {
            CFRunLoopRemoveSource(CFRunLoopGetMain(),AXObserverGetRunLoopSource(observer),.commonModes)
        }
        observers.removeAll()
    }
    deinit {
        for observer in observers {
            CFRunLoopRemoveSource(CFRunLoopGetMain(),AXObserverGetRunLoopSource(observer),.commonModes)
        }
    }
}

/// Local visual fallback for pointing at text that the Accessibility tree omits.
/// Keep only the latest frame. Never use a pixel match to authorize a click.
@MainActor final class LocalPicture {
    private var latest:CGImage?
    private var revision = 0
    func locate(_ label:String,in target:DesktopWindow,warmup:FocusCapture? = nil) async throws -> CGRect {
        guard CGPreflightScreenCaptureAccess() else {throw Problem("Enable Screen Recording for Glide to find text visually.")}
        let prepared = warmup?.take(target)
        let feed = prepared?.1 ?? Feed()
        defer {feed.stop();latest = nil}
        try await target.reveal()
        guard let frame = target.bounds(of:target.window) else {throw Problem("Can't locate this window.")}
        let window:SCWindow
        if let prepared {
            guard FocusCapture.matches(target,prepared.0) else {throw Problem("The window moved. Try again.")}
            window = prepared.0
        } else {
            let content = try await SCShareableContent.excludingDesktopWindows(true,onScreenWindowsOnly:true)
            let matches = content.windows.filter {
                $0.owningApplication?.processID == target.owner.processIdentifier &&
                $0.windowLayer == 0 && $0.frame.equalTo(frame)
            }
            guard matches.count == 1, let match = matches.first else {throw Problem("I can’t separate overlapping windows.")}
            try Task.checkCancellation()
            window = match
        }
        feed.deliver = { [weak self] image,_ in
            self?.latest = image
            self?.revision += 1
        }
        if prepared != nil {
            // Unchanged windows may not emit another stream frame. Take a
            // fresh baseline, then use the running stream to detect changes.
            let filter = SCContentFilter(desktopIndependentWindow:window)
            let config = Feed.configuration(window,filter:filter)
            latest = try await SCScreenshotManager.captureImage(contentFilter:filter,configuration:config)
            feed.resumeImages()
        } else {
            try await feed.start(window)
            for _ in 0..<40 where latest == nil {try await Task.sleep(for:.milliseconds(50))}
        }
        var prior:Label?
        for _ in 0..<4 {
            try Task.checkCancellation()
            guard let image = latest else {break}
            let captured = revision
            let labels = try await Task.detached(priority:.userInitiated) {try recognize(image)}.value
            try target.validate()
            // Animations elsewhere in the window can produce a new frame while
            // Vision runs. Accept a stable label across two distinct observations.
            let next = try Label.locate(label,in:labels)
            if captured != revision && (try? prior?.check(labels)) == nil {
                prior = next
                continue
            }
            let rect = next.rect
            let area = CGRect(x:frame.minX+rect.minX*frame.width,y:frame.minY+rect.minY*frame.height,
                              width:rect.width*frame.width,height:rect.height*frame.height)
            guard target.bounds(of:target.window) == frame, target.owner.isActive,
                  let top = NSScreen.screens.first?.frame.maxY,
                  NSWindow.windowNumber(at:NSPoint(x:area.midX,y:top-area.midY),belowWindowWithWindowNumber:0) == Int(window.windowID) else {
                throw Problem("That part of the window moved or is covered.")
            }
            return area
        }
        throw Problem("The picture is changing. Try again when the window settles.")
    }
}

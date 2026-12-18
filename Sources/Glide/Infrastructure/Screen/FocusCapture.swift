import AppKit
import ScreenCaptureKit

/// One speculative stream per focused composer. This object never receives a
/// provider, command or approval. No image from the editing interval is reused.
@MainActor final class FocusCapture {
    private var preparation:Task<Void,Never>?
    private var expiry:Task<Void,Never>?
    private var generation = UUID()
    private var deadline:ContinuousClock.Instant?
    private var feed:Feed?
    private var target:DesktopWindow?
    private var selected:SCWindow?
    private(set) var hits = 0
    var ready:Bool {selected != nil}
    var running:Bool {preparation != nil || feed != nil}

    deinit {
        preparation?.cancel()
        expiry?.cancel()
        if let feed {Task { @MainActor in feed.stop() }}
    }

    func cancel() {
        generation = UUID()
        deadline = nil
        preparation?.cancel()
        preparation = nil
        expiry?.cancel()
        expiry = nil
        feed?.stop()
        feed = nil
        target = nil
        selected = nil
    }

    func prepare(_ app:NSRunningApplication) {
        cancel()
        guard CGPreflightScreenCaptureAccess(), AXIsProcessTrusted() else {return}
        let id = generation
        let expires = ContinuousClock.now.advanced(by:.seconds(5))
        deadline = expires
        expiry = Task { [weak self] in
            do {try await Task.sleep(until:expires,tolerance:.milliseconds(5),clock:.continuous)} catch {return}
            if self?.generation == id {self?.cancel()}
        }
        preparation = Task { [weak self] in
            do {
                // Perform window enumeration off the editor's focus callback.
                let list = try await SCShareableContent.excludingDesktopWindows(true,onScreenWindowsOnly:true)
                try Task.checkCancellation()
                guard let self, self.generation == id else {return}
                guard ContinuousClock.now < expires else {self.cancel();return}
                let target = try DesktopWindow(app)
                guard let rect = target.bounds(of:target.window), rect.width > 1, rect.height > 1 else {
                    self.cancel()
                    return
                }
                let windows = list.windows.filter {
                    $0.owningApplication?.processID == app.processIdentifier && $0.isOnScreen &&
                    $0.windowLayer == 0 && $0.frame == rect
                }
                guard windows.count == 1, let window = windows.first,
                      window.title == (try target.title()) else {self.cancel();return}
                let feed = Feed()
                self.feed = feed
                feed.failed = { [weak self] _ in
                    if self?.generation == id {self?.cancel()}
                }
                try await feed.start(window,warming:true)
                guard self.generation == id else {feed.stop();return}
                guard ContinuousClock.now < expires else {self.cancel();return}
                self.target = target
                self.selected = window
                self.preparation = nil
            } catch {
                if self?.generation == id {self?.cancel()}
            }
        }
    }

    /// Never wait for speculative work. A miss follows normal cold discovery.
    func take(_ current:DesktopWindow) -> (SCWindow,Feed)? {
        defer {cancel()}
        guard let deadline, ContinuousClock.now < deadline,
              let selected, let target, let feed,
              target.owner.processIdentifier == current.owner.processIdentifier,
              CFEqual(target.window,current.window), Self.matches(current,selected),
              ContinuousClock.now < deadline else {return nil}
        self.feed = nil
        hits += 1
        return (selected,feed)
    }

    static func matches(_ current:DesktopWindow,_ selected:SCWindow) -> Bool {
        guard selected.owningApplication?.processID == current.owner.processIdentifier,
              current.bounds(of:current.window) == selected.frame,
              let title = try? current.title(), title == selected.title,
              GlideWindowCapture.isCurrent(selected) else {return false}
        return true
    }
}

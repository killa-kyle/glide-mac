import AppKit
import ScreenCaptureKit

extension TaskScreen {
    func controlMap(in target:DesktopWindow) -> GlideControlMap? {
        guard let bounds = target.bounds(of:target.window), !bounds.isEmpty else {return nil}
        let items = controls.enumerated().compactMap { index, control -> GlideControlMap.Control? in
            guard CFEqual(control.owner.window,target.window),
                  let box = target.bounds(of:control.node) else {return nil}
            return .init(number:index+1,action:control.verb,label:control.label,screenBounds:box,window:bounds)
        }
        return GlideControlMap(size:bounds.size,controls:items)
    }
}

/// A local, scoped preview. A fresh read still guards every consequential dispatch.
/// A changed AX target retires the channel rather than following focus to another app.
@MainActor final class LiveDesktop {
    var executionSample:((CGImage,CMTime,CMTime)->Void)?
    private var previewBoundary:CMTime?
    private var previewTime:CMTime?
    var inferenceImage:((DesktopWindow,CGImage)->Void)?
    var inferenceSample:((DesktopWindow,TaskScreen)->Void)?
    private var target:DesktopWindow?
    private let observer = WindowObservation()
    private var channel = GlideSceneStream()
    private let transport:(any GlideSceneTransport)?
    private var watchdog:Task<Void,Never>?

    init(transport:(any GlideSceneTransport)? = nil) {self.transport = transport}
    private var feed:GlideWindowStream?
    private var source:SCWindow?
    private var startup:Task<Void,Never>?
    private var refresh:Task<Void,Never>?
    private var allowed:(()->Bool)?
    private var pacing = GlideReadPacing()
    private var lastRead:ContinuousClock.Instant?
    private var title = ""
    private var bounds = CGRect.zero
    private(set) var frames = 0
    private(set) var samples = 0
    private(set) var settled = 0
    private(set) var latestScreen:TaskScreen?
    var latest:GlideScene? {channel.latest}

    private func traceCapture(_ phase:String) {
        if CommandLine.arguments.contains("--desktop-capture") {
            print("Capture",phase,"frames",frames,"samples",samples,"revision",observer.revision,"cancelled",Task.isCancelled)
        }
    }

    private func valid() -> Bool {
        guard let target, allowed?() == true, (try? target.title()) == title,
              target.bounds(of:target.window) == bounds else {return false}
        return true
    }

    func follow(_ window:DesktopWindow, source:SCWindow?, allowed:@escaping ()->Bool) {
        guard allowed(), let name = try? window.title(), let rect = window.bounds(of:window.window),
              !rect.isEmpty else {stop();return}
        if let target, CFEqual(target.window,window.window), name == title, bounds == rect,
           self.source?.windowID == source?.windowID {
            self.allowed = allowed
            return
        }
        stop()
        channel = GlideSceneStream(transport:transport)
        target = window
        self.allowed = allowed
        title = name
        bounds = rect
        observer.start([window],content:true) { [weak self] in self?.changed() }
        scheduleRead()
        watchdog = Task { [weak self] in
            while !Task.isCancelled {
                do {try await Task.sleep(for:.seconds(1))} catch {return}
                guard !Task.isCancelled, let self else {return}
                guard self.valid() else {self.stop();return}
                if self.lastRead.map({$0.duration(to:.now) >= .seconds(1)}) ?? true {self.scheduleRead()}
            }
        }
        guard let source, source.frame == rect,
              source.title == name || GlideAccessibility.windowID(for:window.window) == source.windowID,
              source.owningApplication?.processID == window.owner.processIdentifier else {return}
        self.source = source
        let stream = GlideWindowStream()
        feed = stream
        stream.deliver = { [weak self, weak stream] image,time in
            guard let self, let stream, self.feed === stream else {return}
            if self.inputDepth > 0 {
                // Never traverse the AX tree or replace the verified scene mid-command.
                guard let emit = self.executionSample, let boundary = self.previewBoundary,
                      time > boundary, self.previewTime.map({CMTimeSubtract(time,$0).seconds >= 0.12}) ?? true,
                      !CaptureFocus.shared.editing, self.valid() else {return}
                self.previewTime = time
                emit(image,time,boundary)
                return
            }
            if let target = self.target, !CaptureFocus.shared.editing {self.inferenceImage?(target,image)}
            // Cursor animation and video must not cause an AX traversal per frame.
            self.read(image:image,time:time)
        }
        stream.failed = { [weak self, weak stream] _ in
            if let self, self.feed === stream {self.stop()}
        }
        startup = Task { [weak self] in
            do {
                try await stream.start(source)
                if let self, self.feed === stream, self.latest?.image == nil {self.fence()}
            }
            catch {if let self, self.feed === stream {self.stop()}}
        }
    }

    private func changed() {
        channel.invalidate()
        latestScreen = nil
        scheduleRead()
    }

    // In-flight video is independent of the paired AX and image inspection.
    func runtime(interruption:GlideInterruption) -> GlideExecutionRuntime {
        GlideExecutionRuntime(interruption:interruption) { [weak self] active in
            if active {self?.beginInput()} else {self?.endInput()}
        }
    }
    private var inputDepth = 0
    private var inputBoundary:CMTime?
    private var confirming = false
    func beginInput() {
        if inputDepth == 0 {
            let boundary = CMClockGetTime(CMClockGetHostTimeClock())
            previewBoundary = boundary
            previewTime = nil
            if let source, executionSample != nil, valid() {
                feed?.requireCapture(after:boundary,window:source,delay:.milliseconds(80))
            }
        }
        inputDepth += 1
        channel.invalidate()
        latestScreen = nil
    }
    func endInput() {
        inputDepth -= 1
        if inputDepth == 0 {previewBoundary = nil; previewTime = nil}
        if inputDepth == 0, target != nil {
            inputBoundary = CMClockGetTime(CMClockGetHostTimeClock())
            fence()
        }
    }

    private func scheduleRead() {
        guard inputDepth == 0 else {return}
        guard refresh == nil else {return}
        refresh = Task { [weak self] in
            do {try await Task.sleep(for:.milliseconds(45))} catch {return}
            // A video callback may have cancelled this task after sleep
            // completed but before the main actor resumed it. Do not clear
            // a newer refresh or misread cancellation as target loss.
            guard !Task.isCancelled, let self else {return}
            self.refresh = nil
            self.read(image:nil,time:CMClockGetTime(CMClockGetHostTimeClock()))
        }
    }

    private func read(image:CGImage?,time:CMTime) {
        guard !Task.isCancelled, !confirming, inputDepth == 0, pacing.ready() else {return}
        guard valid(), let target else {traceCapture("invalid");stop();return}
        guard !CaptureFocus.shared.editing else {return}
        let revision = channel.revision
        // Pace from the end of synchronous AX work. Starting the interval
        // before traversal made a slow window immediately eligible again.
        var published = false
        defer {
            if self.target === target {
                lastRead = .now
                pacing.finish(published:published)
            }
        }
        guard let screen = try? TaskScreen([target],deadline:.now.advanced(by:.milliseconds(180))),
              let map = screen.controlMap(in:target), valid() else {return}
        guard channel.publish(revision:revision,captured:time,text:screen.current,map:map,image:image) else {return}
        if image != nil {
            refresh?.cancel()
            refresh = nil
        }
        published = true
        latestScreen = screen
        inferenceSample?(target,screen)
        samples += 1
        if image != nil {frames += 1;traceCapture("published")}
    }

    func fence() {
        traceCapture("fence")
        let cutoff = CMClockGetTime(CMClockGetHostTimeClock())
        channel.invalidate(after:cutoff)
        latestScreen = nil
        pacing.reset()
        lastRead = nil
        if let source {feed?.requireCapture(after:cutoff,window:source)}
        if target != nil {scheduleRead()}
    }

    /// A post-input event wakes the inspector. Stream and screenshot color
    /// conversion can differ, so only the new still enters pixel validation.
    func inspectChange(_ window:DesktopWindow,baseline:TaskScreen,source expected:SCWindow,
                       route:TaskRoute) async throws -> (TaskScreen,PictureReview)? {
        guard let target, let boundary = inputBoundary, inputDepth == 0,
              CFEqual(target.window,window.window), source?.windowID == expected.windowID else {
            try await settle(window,baseline:baseline,alreadyFenced:true)
            return nil
        }
        let deadline = ContinuousClock.now.advanced(by:.milliseconds(180))
        repeat {
            if let sample = latestScreen, !sample.partial, !sample.sameView(as:baseline),
               let scene = channel.latest, scene.text == sample.current, valid() {
                // Text alone is a wake-up signal too. Only pair an image
                // with its own AX revision and a strict post-input timestamp.
                if scene.image != nil, channel.takeInspection(revision:scene.revision,after:boundary) == nil {
                    return nil
                }
                let revision = scene.revision
                confirming = true
                defer {confirming = false}
                async let still = PictureReview.capture(window,route:route,prepared:nil,source:expected)
                await Task.yield()
                try Task.checkCancellation()
                // The next planning or dispatch validation checks the bound
                // state again. A third AX traversal here duplicates that work.
                guard let current = try? TaskScreen([window],deadline:.now.advanced(by:.milliseconds(180))),
                      sample.sameView(as:current), let picture = try? await still,
                      channel.revision == revision, inputDepth == 0, valid() else {return nil}
                try window.checkOverlay()
                if CommandLine.arguments.contains("--test") && CommandLine.arguments.contains("--desktop-engine") {
                    print("Verified concurrent inspection",scene.image == nil ? "AX" : "video")
                }
                return (current,picture)
            }
            guard ContinuousClock.now < deadline else {break}
            try await Task.sleep(for:.milliseconds(15))
        } while true
        return nil
    }

    /// The event stream may wake early. Accept only a changed, stable AX view.
    /// A static or inaccessible UI falls back to the ordinary verification path.
    func settle(_ window:DesktopWindow, baseline:TaskScreen?, alreadyFenced:Bool = false) async throws {
        // endInput already retired pre-dispatch frames. Advancing the cutoff
        // again would discard the first valid frame and restart still recovery.
        if !alreadyFenced {fence()}
        let deadline = ContinuousClock.now.advanced(by:.milliseconds(180))
        if let target, CFEqual(target.window,window.window), let baseline {
            while ContinuousClock.now < deadline {
                try await Task.sleep(for:.milliseconds(30))
                if let sample = latestScreen, !sample.sameView(as:baseline) {
                    try await Task.sleep(for:.milliseconds(30))
                    if valid(), let check = try? TaskScreen([window],deadline:deadline), sample.sameView(as:check) {
                        settled += 1
                        return
                    }
                }
            }
        } else {try await Task.sleep(until:deadline,clock:.continuous)}
    }

    func stop() {
        traceCapture("stop")
        executionSample = nil
        previewBoundary = nil
        previewTime = nil
        inferenceImage = nil
        inferenceSample = nil
        watchdog?.cancel()
        watchdog = nil
        observer.stop()
        startup?.cancel()
        startup = nil
        refresh?.cancel()
        refresh = nil
        feed?.stop()
        feed = nil
        source = nil
        inputBoundary = nil
        target = nil
        latestScreen = nil
        pacing.reset()
        lastRead = nil
        allowed = nil
        channel.close()
    }

    deinit {
        watchdog?.cancel()
        startup?.cancel()
        refresh?.cancel()
        if let feed {Task { @MainActor in feed.stop() }}
    }
}

import AppKit
import CryptoKit

/// Retain only the selected window reference, metadata and a hash between calls.
/// The approved JPEG itself is returned once, in the MCP image block.
@MainActor struct HarnessPicture {
    let id = UUID()
    let captured:ContinuousClock.Instant
    let target:DesktopWindow
    private let number:CGWindowID
    private let bounds:CGRect
    private let title:String
    private var caret: GlideCaret?
    private var outsideCaret: Data?
    private var digest:SHA256.Digest
    private let deadline:ContinuousClock.Instant

    init(_ shot:AgentPicture,target:DesktopWindow) {
        captured = shot.captured
        self.target = target
        number = shot.id
        bounds = shot.bounds
        title = shot.title
        caret = shot.caret
        outsideCaret = shot.outsideCaret
        digest = SHA256.hash(data:shot.jpeg)
        deadline = shot.deadline
    }
    func matches(_ target:DesktopWindow) -> Bool {
        target.owner.processIdentifier == self.target.owner.processIdentifier && CFEqual(target.window,self.target.window) &&
            ContinuousClock.now < deadline
    }
    func validate() throws {
        let prefs = TaskPreferences()
        guard prefs.autoTarget || prefs.trusted.contains(target.owner.bundleIdentifier ?? "") else {
            throw CancellationError()
        }
        guard matches(target), try target.title() == title, target.bounds(of:target.window) == bounds else {
            throw Problem("The reviewed window changed.")
        }
    }

    // A focus change can redraw both windows. Only an explicit local review
    // can accept a new digest. Never extend the lifetime or replace identity.
    static func activate(_ target:DesktopWindow,pictures:[Self],
                         review:(AgentPicture) async throws -> Void) async throws -> [Self] {
        if target.owner.isActive, let front = target.attr(target.root,kAXFocusedWindowAttribute),
           CFEqual(front,target.window) {
            try await target.reveal()
            return pictures
        }
        try await verify(pictures)
        try await target.reveal()
        let frames = try await PictureReview.captureForHost(pictures.map(\.target),afterActivation:true)
        guard frames.count == pictures.count else {throw Problem("Window count changed.")}
        var revised = pictures
        for (i,frame) in frames.enumerated() {
            let picture = pictures[i]
            try picture.validate()
            guard frame.id == picture.number, frame.bounds == picture.bounds, frame.title == picture.title else {
                throw Problem("A reviewed window changed.")
            }
            revised[i].caret = frame.caret
            revised[i].outsideCaret = frame.outsideCaret
            let digest = SHA256.hash(data:frame.jpeg)
            if digest != picture.digest {
                try await review(frame)
                revised[i].digest = digest
            }
        }
        return revised
    }

    // Recheck the whole observation, including source windows which will
    // receive no input. Never combine matches from different attempts.
    static func verify(_ pictures:[Self]) async throws {
        let stale = Problem("A window changed. Inspect the windows again before acting.")
        guard let deadline = pictures.map(\.deadline).min() else {throw stale}
        let until = min(deadline,ContinuousClock.now.advanced(by:InspectionTimeout.budget))
        // Fast captures can exhaust a fixed attempt count during a single
        // caret blink. Use the existing time budget, keeping exact equality.
        var first = true
        while ContinuousClock.now < until {
            if !first {try await Task.sleep(until:min(until,ContinuousClock.now.advanced(by:.milliseconds(100))),clock:.continuous)}
            first = false
            guard ContinuousClock.now < until else {break}
            for picture in pictures {try picture.validate()}
            let frames:[AgentPicture]
            do {frames = try await PictureReview.captureForHost(pictures.map(\.target),until:until)}
            catch is InspectionTimeout {try Task.checkCancellation();throw stale}
            try Task.checkCancellation()
            guard frames.count == pictures.count else {throw stale}
            var exact = true
            for (picture,frame) in zip(pictures,frames) {
                try picture.validate()
                guard frame.id == picture.number, frame.bounds == picture.bounds,
                      frame.title == picture.title else {throw stale}
                if SHA256.hash(data:frame.jpeg) != picture.digest {
                    // Accept a blink only with identical AX caret geometry
                    // and a matching raw fingerprint everywhere else.
                    if let caret = picture.caret, frame.caret == caret,
                       let outside = picture.outsideCaret, frame.outsideCaret == outside {
                        try picture.target.checkOverlay()
                        if CommandLine.arguments.contains("--test") { print("Verified MCP caret-only repaint") }
                    } else {
                        exact = false
                        if CommandLine.arguments.contains("--test") { print("MCP changed frame", frame.id, frame.jpeg.count, frame.caret != nil) }
                    }
                }
            }
            if exact && ContinuousClock.now < deadline {return}
        }
        throw stale
    }
}

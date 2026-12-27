import Foundation

/// What the composer says between sending a request and the result.
/// The acknowledgement is local and immediate. It only repeats the request,
/// so it never claims that anything was found, done or possible.
struct TaskFeedback {
    enum Stage:Equatable {case idle,acknowledged,working}
    /// Long enough to read. Real progress that arrives sooner waits this long at most.
    static let hold = Duration.milliseconds(400)

    private(set) var stage = Stage.idle
    /// The latest real progress, even while the acknowledgement is still showing.
    private(set) var latest = ""
    private var heldUntil:ContinuousClock.Instant?

    /// Returns the caption to show at once.
    mutating func begin(_ request:String,steering:Bool,at now:ContinuousClock.Instant = .now) -> String {
        stage = .acknowledged
        latest = ""
        heldUntil = now.advanced(by:Self.hold)
        return steering ? "Updating task" : Self.acknowledgement(for:request)
    }

    /// Returns nil when the caption can change now, or the time to call `release`.
    mutating func progress(_ title:String,at now:ContinuousClock.Instant = .now) -> ContinuousClock.Instant? {
        guard stage != .idle else {return nil}
        latest = title
        if stage == .acknowledged, let heldUntil, now < heldUntil {return heldUntil}
        stage = .working
        return nil
    }

    /// The caption that waited for the acknowledgement, unless the task ended first.
    mutating func release(at now:ContinuousClock.Instant = .now) -> String? {
        guard stage == .acknowledged, !latest.isEmpty, heldUntil.map({now >= $0}) == true else {return nil}
        stage = .working
        return latest
    }

    mutating func end() {self = TaskFeedback()}

    // MARK: - Wording

    static let neutral = "On it"
    private static let limit = 26

    /// Repeats a short request in the person's own words. Anything that may hold
    /// a secret, an address or quoted text gets the neutral form instead.
    static func acknowledgement(for request:String) -> String {
        let options:String.CompareOptions = [.regularExpression,.caseInsensitive]
        var text = request.trimmingCharacters(in:.whitespacesAndNewlines)
        let opening = #"^(?:(?:please|hey glide|glide|can you|could you|would you|will you)\b[,\s]*)+"#
        if let range = text.range(of:opening,options:options) {text.removeSubrange(range)}
        text = text.trimmingCharacters(in:CharacterSet(charactersIn:" .!?"))
        let risky = #"["“”„«»@\\/]|\d[\d\s-]{2,}\d|\b(?:pass\w*|pin|pins|code|codes|secret|secrets|token|tokens|key|keys|card|cvv|ssn)\b"#
        guard text.contains(where:\.isLetter), !text.contains(where:\.isNewline), text.range(of:risky,options:options) == nil else {return neutral}
        if text.count > limit {
            var short = ""
            for word in text.split(separator:" ") {
                let next = short.isEmpty ? String(word) : short + " " + word
                guard next.count < limit else {break}
                short = next
            }
            guard !short.isEmpty else {return neutral}
            text = short + "…"
        }
        return neutral + " · " + text
    }
}

/// Opens the model connection when someone is about to ask, once per idle period.
/// It only signs in and connects. It never captures or sends anything.
struct ConnectionWarmUp {
    private var warmed = false

    /// Signed out, on-device and custom endpoints have no connection to prepare.
    static func available(assistant:Bool,session:String?,openAI:Bool,key:String,model:String) -> Bool {
        guard assistant else {return false}
        if let session {return UUID(uuidString:session) != nil}
        return openAI && !key.isEmpty && !model.isEmpty
    }

    mutating func claim(available:Bool,idle:Bool) -> Bool {
        guard available, idle, !warmed else {return false}
        warmed = true
        return true
    }
    /// A new idle period: a task was sent, Glide was stopped or the connection changed.
    mutating func rearm() {warmed = false}
}

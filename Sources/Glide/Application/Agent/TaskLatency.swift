import Foundation

/// Opt-in timings from the same switch as GlideTraceOutput. Categories and
/// milliseconds only, never a request, an app name or window text.
struct TaskLatency {
    enum Mark:String {
        /// Last recognized word to submission. Measured before `begin`.
        case endOfSpeechToSubmit
        case submitToFirstFeedback,submitToFirstSound,submitToFirstProgress
        case submitToFirstModelByte,submitToFirstAction
    }

    private let write:((String)->Void)?
    private var start:ContinuousClock.Instant?
    private var lastWord:ContinuousClock.Instant?
    private var input = "typed"
    private var seen:Set<String> = []

    init(write:((String)->Void)? = Self.output) {self.write = write}

    mutating func heardWord(at now:ContinuousClock.Instant = .now) {
        if write != nil {lastWord = now}
    }
    mutating func begin(spoken:Bool,at now:ContinuousClock.Instant = .now) {
        guard write != nil else {return}
        input = spoken ? "spoken" : "typed"
        seen = []
        if spoken, let lastWord {emit(.endOfSpeechToSubmit,from:lastWord,to:now)}
        lastWord = nil
        start = now
    }
    /// Only the first of each kind counts.
    mutating func mark(_ mark:Mark,at now:ContinuousClock.Instant = .now) {
        guard let start, seen.insert(mark.rawValue).inserted else {return}
        emit(mark,from:start,to:now)
    }
    mutating func end() {start = nil}

    private func emit(_ mark:Mark,from start:ContinuousClock.Instant,to now:ContinuousClock.Instant) {
        let parts = start.duration(to:now).components
        let ms = Double(parts.seconds) * 1000 + Double(parts.attoseconds) / 1e15
        write?("GLIDE_LATENCY {\"stage\":\"\(mark.rawValue)\",\"input\":\"\(input)\",\"ms\":" + String(format:"%.1f",ms) + "}")
    }

    static let output:((String)->Void)? = {
        let arguments = CommandLine.arguments
        guard arguments.contains("--glide-runtime-trace") || arguments.contains("--glide-benchmark-usage") else {return nil}
        return { line in try? FileHandle.standardError.write(contentsOf:Data((line + "\n").utf8)) }
    }()
}

import AVFoundation
import Combine

// Observe the meter separately so audio frames never invalidate the task or composer.
@MainActor final class VoiceMeter:ObservableObject {
    @Published private(set) var value = 0.0
    func set(_ reading:Double) {
        let next = (reading * 32).rounded() / 32
        if next != value { value = next }
    }
}

/// Voice has its own lifetime. Ending a task doesn't end the conversation.
@MainActor final class AgentVoice:NSObject,ObservableObject,AVSpeechSynthesizerDelegate {
    @Published private(set) var enabled = false
    @Published private(set) var phase = ""
    @Published private(set) var caption = ""
    private var realtime:RealtimeInput?
    var speakingText:String? { playback?.speechString }
    var speaking:Bool { playback != nil }
    let meter = VoiceMeter()
    var vocabulary:(()->[String])?
    private let input = VoiceInput()
    var interruption:GlideInterruption {input.interruption}
    private let speaker = AVSpeechSynthesizer()
    private var playback:AVSpeechUtterance?
    private var listener:Task<Void,Never>?
    private var epoch = UUID()
    var audioSource: ((Bool) async throws -> URL)?
    private(set) var spokenInterruptions = 0
    private var replay:[URL]?
    private(set) var replies = 0
    var hypothesis:((String)->Void)?
    var speechStarted:(()->Void)?
    var speechEnded:(()->Void)?
    private var detecting = false
    private var speakerDrain:ContinuousClock.Instant?

    private func onset() {
        guard !detecting else {return}
        detecting = true
        if input.interruption.lastInterruption.map({$0.duration(to:.now) < .milliseconds(250)}) != true {interruption.interrupt()}
        speechStarted?()
    }

    private func clearSpeech() {
        detecting = false
        caption = ""
        speechEnded?()
    }

    var clarification:((String)->Void)?
    // Apple Speech can split "uncheck" into "on check". Never infer the
    // direction from the previous command or silently repair a transcript.
    static func uncertainCheckbox(_ words:String) -> Bool {
        let command = #"(?<!click )(?<!tap )\b(?:on|un)\s+check(?:ed)?\s+(?:[\p{L}\d]+\s+){0,5}(?:checkbox|box)\b"#
        let state = #"\b(?:checkbox|check\s+box)\s+(?:on|un)\s+checked\b"#
        return words.range(of:command+"|"+state,options:[.regularExpression,.caseInsensitive]) != nil
    }

    var receive:((String)->Void)?
    var failed:((String)->Void)?

    override init() {
        super.init()
        speaker.delegate = self
    }

    func start(files:[URL]? = nil) {
        guard !enabled else {return}
        replay = files
        replies = 0
        spokenInterruptions = 0
        enabled = true
        listen()
    }

    func startOpenAI(key:String) {
        guard !enabled else {return}
        let client = RealtimeInput()
        realtime = client
        enabled = true
        phase = "Connecting to OpenAI…"
        client.connected = { [weak self] in self?.phase = "Listening · OpenAI" }
        client.failure = { [weak self] message in
            self?.stop()
            self?.failed?(message)
        }
        client.output = { [weak self] value in
            guard let self, self.enabled else {return}
            switch value {
            case .started:
                self.clearSpeech()
                self.onset()
            case .empty: self.clearSpeech()
            case .caption(let words): self.caption = words; self.hypothesis?(words)
            case .interrupt: self.interrupt()
            case .request(let words):
                self.detecting = false
                self.caption = ""
                self.receive?(words)
            }
        }
        client.start(key:key)
    }

    func interrupt() {
        guard speaking else {return}
        restart()
    }

    private func pause() {
        epoch = UUID()
        listener?.cancel()
        listener = nil
        input.stop()
        meter.set(0)
        if playback != nil {speakerDrain = .now.advanced(by:.milliseconds(200))}
        playback = nil
        speaker.stopSpeaking(at:.immediate)
        clearSpeech()
    }

    func stop() {
        enabled = false
        realtime?.stop()
        realtime = nil
        pause()
        replay = nil
        phase = ""
    }

    func restart() {
        guard enabled else { return }
        pause()
        listen()
    }

    private func listen() {
        guard enabled else {return}
        let id = UUID()
        epoch = id
        if let realtime {
            realtime.playback(false)
            guard realtime.ready else {return}
            phase = "Resuming · OpenAI"
            listener = Task { [weak self] in
                // Wait for the echo guard and the VAD prefix padding to clear.
                try? await Task.sleep(for:.milliseconds(1000))
                guard let self, self.epoch == id, !Task.isCancelled else {return}
                self.phase = "Listening · OpenAI"
            }
            return
        }
        phase = "Starting voice…"
        listener = Task { [weak self] in
            guard let self, self.epoch == id else {return}
            do {
                // Leave time for the speaker to drain before reopening the microphone.
                if let until = self.speakerDrain {
                    try await Task.sleep(until:until,clock:.continuous)
                    self.speakerDrain = nil
                }
                try Task.checkCancellation()
                if self.replay?.isEmpty == true {
                    self.stop()
                    self.failed?("Voice replay ended without a stop command.")
                    return
                }
                let file = try await self.audioSource?(false) ?? self.replay?.first
                try Task.checkCancellation()
                guard self.epoch == id else {return}
                guard let words = try await RealtimeReceiveOwnership.receive(read: {
                    try await self.input.hear(file:file, continuous:true, vocabulary:["Stop listening","New conversation","What was that again","checkbox","checked","unchecked","check the","uncheck the"] + (self.vocabulary?() ?? []), meter:{ [weak self] level in
                        if self?.epoch == id {self?.meter.set(level)}
                    }, onset:{
                        if self.epoch == id {self.onset()}
                    }, ready:{
                        if self.epoch == id {self.phase = "Listening"}
                    }) { words in
                        if self.epoch == id {self.onset();self.caption = words;self.hypothesis?(words)}
                    }
                }, stillCurrent: {self.enabled && self.epoch == id}) else {return}
                self.listener = nil
                self.meter.set(0)
                self.caption = ""
                if file != nil { self.replay?.removeFirst() }
                guard !words.isEmpty else {self.clearSpeech();self.listen();return}
                self.detecting = false
                if Self.uncertainCheckbox(words) {
                    let prompt = "Checked or unchecked? Please repeat the full request."
                    self.clarification?(prompt)
                    self.say(prompt)
                    return
                }
                self.receive?(words)
                if self.enabled && self.epoch == id {self.listen()}
            } catch {
                guard self.epoch == id, !Task.isCancelled else {return}
                self.stop()
                self.failed?((error as? GlideSpeechError)?.errorDescription ?? (error as? Problem)?.errorDescription ?? "Voice stopped. Check the microphone and try again.")
            }
        }
    }

    func say(_ text:String) {
        guard UserDefaults.standard.bool(forKey:"ReadReplies") else {return}
        guard enabled, !text.isEmpty else {return}
        pause()
        realtime?.playback(true)
        phase = realtime == nil ? "Speaking" : "Speaking · Say “Hey Glide”"
        let utterance = AVSpeechUtterance(string:String(text.prefix(320)))
        utterance.voice = AVSpeechSynthesisVoice(language:"en-US")
        if replay != nil || audioSource != nil {utterance.volume = 0}
        playback = utterance
        speaker.speak(utterance)
        guard realtime == nil, replay == nil, !GlideWakePhrase().matches(utterance.speechString) else {return}
        let id = epoch
        listener = Task { [weak self] in
            guard let self, self.epoch == id else {return}
            do {
                let file = try await self.audioSource?(true)
                guard self.epoch == id, self.playback === utterance else {return}
                try await self.input.listenForInterruption(file:file) { [weak self] in
                    guard let self, self.epoch == id, self.playback === utterance else {return}
                    self.spokenInterruptions += 1
                    self.interrupt()
                }
            } catch {
                if self.epoch == id {self.phase = "Speaking · Tap Interrupt"}
            }
        }
    }

    nonisolated func speechSynthesizer(_ synthesizer:AVSpeechSynthesizer,didFinish utterance:AVSpeechUtterance) {
        Task { @MainActor in
            guard self.enabled, self.playback === utterance else {return}
            self.listener?.cancel()
            self.input.stop()
            self.speakerDrain = .now.advanced(by:.milliseconds(200))
            self.playback = nil
            self.replies += 1
            self.listen()
        }
    }

    nonisolated func speechSynthesizer(_ synthesizer:AVSpeechSynthesizer,didCancel utterance:AVSpeechUtterance) {
        Task { @MainActor in
            guard self.enabled, self.playback === utterance else {return}
            self.listener?.cancel()
            self.input.stop()
            self.speakerDrain = .now.advanced(by:.milliseconds(200))
            self.playback = nil
            self.listen()
        }
    }
}

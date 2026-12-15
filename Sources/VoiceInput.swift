import AVFoundation
import Speech

@MainActor final class VoiceInput {
    private let engine = AVAudioEngine()
    private var recognition: SFSpeechRecognitionTask?
    private var tapped = false
    private var stream:SFSpeechAudioBufferRecognitionRequest?
    private var transcript = ""
    private var failure = ""
    private var finished = false
    private var lastChange = Date.distantPast
    private var token = UUID()

    static func accepts(_ words:String) -> Bool {
        let phrase = words.lowercased().components(separatedBy:CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty }.joined(separator:" ").replacingOccurrences(of:"git hub",with:"github")
        return ["open github copy the link and draft an email","open github copy the link draft an email",
                "open github copy the link and draft an e mail"].contains(phrase)
    }
    func stop() {
        token = UUID()
        if tapped { engine.stop(); engine.inputNode.removeTap(onBus:0); tapped = false }
        stream?.endAudio()
        stream = nil
        recognition?.cancel()
        recognition = nil
    }
    func hear(file:URL?, update:@escaping (String)->Void) async throws -> String {
        stop()
        let id = token
        guard let recognizer = SFSpeechRecognizer(locale:Locale(identifier:"en-US")),
              recognizer.supportsOnDeviceRecognition, recognizer.isAvailable else {
            throw Problem("Install on-device US English dictation to use voice.")
        }
        if file == nil {
            guard await AVCaptureDevice.requestAccess(for:.audio) else {throw Problem("Microphone permission needed.")}
            let ok = await withCheckedContinuation { c in
                SFSpeechRecognizer.requestAuthorization { c.resume(returning:$0 == .authorized) }
            }
            guard ok else {throw Problem("Speech Recognition permission needed.")}
        }
        try Task.checkCancellation()
        transcript = ""; failure = ""; finished = false
        let request = SFSpeechAudioBufferRecognitionRequest()
        request.requiresOnDeviceRecognition = true
        request.shouldReportPartialResults = true
        request.contextualStrings = ["GitHub"]
        stream = request
        defer { stop() }
        recognition = recognizer.recognitionTask(with:request) { [weak self] result,error in
            let text = result?.bestTranscription.formattedString
            let final = result?.isFinal == true
            let issue = error?.localizedDescription
            Task { @MainActor in
                guard let self, self.token == id else {return}
                if let text, !text.isEmpty, text != self.transcript {
                    self.transcript = text
                    self.lastChange = Date()
                    update(text)
                }
                if final { self.finished = true }
                if let issue { self.failure = issue }
            }
        }
        if let file {
            let audio = try AVAudioFile(forReading:file)
            let format = audio.processingFormat
            let start = CACurrentMediaTime()
            while audio.framePosition < audio.length {
                try Task.checkCancellation()
                guard let buffer = AVAudioPCMBuffer(pcmFormat:format,frameCapacity:2048) else {throw Problem("Audio error")}
                try audio.read(into:buffer)
                guard buffer.frameLength > 0 else { break }
                request.append(buffer)
                let wait = Double(audio.framePosition)/format.sampleRate-(CACurrentMediaTime()-start)
                if wait > 0 {try await Task.sleep(for:.seconds(wait))}
            }
            request.endAudio()
            stream = nil
        } else {
            let node = engine.inputNode
            let format = node.outputFormat(forBus:0)
            guard format.channelCount > 0, format.sampleRate > 0 else { throw Problem("No microphone input") }
            node.installTap(onBus:0,bufferSize:1024,format:format) { buffer,_ in request.append(buffer) }
            tapped = true
            try engine.start()
        }
        for _ in 0..<140 {
            try await Task.sleep(for:.milliseconds(100))
            if finished { return transcript }
            if !failure.isEmpty { throw Problem(failure) }
            if file == nil && stream != nil && !transcript.isEmpty && Date().timeIntervalSince(lastChange)>1.3 {
                engine.stop(); nodeOff(); request.endAudio(); stream = nil
            }
        }
        throw Problem("No final transcript. Try again.")
    }
    private func nodeOff() { engine.inputNode.removeTap(onBus:0); tapped = false }
}

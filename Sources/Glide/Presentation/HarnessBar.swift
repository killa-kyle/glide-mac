import SwiftUI

private final class HarnessPanel:NSPanel {
    override var canBecomeKey:Bool {true}
}

@MainActor final class HarnessBar:ObservableObject {
    let voice = AgentVoice()
    let turnSignal = TurnSignal()
    @Published var draft = "" {
        didSet {
            if oldValue.isEmpty && !draft.isEmpty {steer(); interrupt?()}
        }
    }
    var onSteer:(()->Void)?
    private(set) var revision = UUID()
    private func steer() {
        revision = UUID()
        onSteer?()
    }
    @Published var message = ""
    @Published private(set) var preview:NSImage?
    @Published var proposal = ""
    @Published var action = ""
    @Published private(set) var sessionOffer = ""
    @Published var sessionActive = false
    var onUserClose:(()->Void)?
    var hostOffer:(()->String?)?
    private(set) var trustedHost:String?
    private(set) var allowSession = false
    @Published var hearing = false
    @Published var running = false
    private(set) var approved = false
    private(set) var closed = false
    @Published private(set) var reply:String?
    @Published private(set) var reviewID = UUID()
    private(set) var relayed = false
    var onIdleClose:(()->Void)?
    func beginCall() {
        expiry?.cancel()
        onIdleClose = nil
        relayed = false
        closed = false
    }
    var interrupt:(()->Void)?
    private var panel:NSPanel?
    private let overlay = ReplyOverlay()

    func displayResponse(_ text:String) {
        guard TaskSession.Reply.fits(text) else {display(text, formatted: true);return}
        display("")
        if let panel {overlay.show(text,from:panel)}
    }
    var visible:Bool {
        guard let panel else {return false}
        return panel.isVisible && panel.frame.width >= 420 && panel.frame.height >= 70
    }
    private var expiry:Task<Void,Never>?

    init() {
        voice.speechStarted = { [weak self] in self?.onset() }
        voice.speechEnded = { [weak self] in self?.hearing = false }
        voice.clarification = { [weak self] in self?.message = $0 }
        voice.receive = { [weak self] in self?.heard($0) }
        voice.failed = { [weak self] in self?.message = $0; self?.hearing = false }
    }
    func onset() {
        steer()
        hearing = true
        reviewID = UUID()
        approved = false
        interrupt?()
    }
    func heard(_ words:String) {
        hearing = false
        switch Conversation.phrase(words) {
        case "stop","cancel","stop glide","stop listening","stop voice": close()
        case "approve","yes","go ahead","run","apply":
            if action.isEmpty {submit(words)} else {message = "Click to confirm this action."}
        default: submit(words)
        }
    }
    func submit(_ text:String) {
        let value = text.trimmingCharacters(in:.whitespacesAndNewlines)
        guard !closed,!value.isEmpty else {return}
        steer()
        overlay.hide()
        interrupt?()
        approved = false
        reviewID = UUID()
        let combined = reply.map { $0+"\n"+value } ?? value
        guard SubmissionFence.fits(combined) else {
            draft = value
            message = "Shorten the request to 8,192 UTF-8 bytes or fewer."
            return
        }
        if onIdleClose != nil {scheduleExpiry()}
        reply = combined
        turnSignal.signal()
        draft = ""
        message = "Waiting for your agent…"
    }
    func confirm(_ id:UUID,session:Bool = false,host:String? = nil) {
        guard reviewID == id, !hearing, draft.isEmpty, reply == nil, !closed, !action.isEmpty else {return}
        trustedHost = host
        allowSession = session && !sessionOffer.isEmpty
        approved = true
        turnSignal.signal()
    }
    func takeReply() -> String? {
        guard let text = reply else {return nil}
        reply = nil
        relayed = true
        return text
    }
    func toggleMic() {
        if voice.enabled {voice.stop();hearing = false}
        else {voice.start()}
    }
    private(set) var formattedReply = false
    func display(_ text:String,formatted:Bool = false,review:String = "",button:String = "",preview:NSImage? = nil,offer:String = "") {
        trustedHost = nil
        sessionOffer = offer
        allowSession = false
        reviewID = UUID()
        self.preview = preview
        overlay.hide()
        expiry?.cancel()
        formattedReply = formatted
        message = text
        action = button
        proposal = review
        approved = false
        closed = false
        if panel == nil {
            let p = HarnessPanel(contentRect:.zero,styleMask:[.borderless,.nonactivatingPanel],backing:.buffered,defer:false)
            p.title = "Glide · Agent"
            p.isFloatingPanel = true
            p.level = .floating
            p.isOpaque = false
            p.backgroundColor = .clear
            p.hasShadow = true
            p.hidesOnDeactivate = false
            p.isMovableByWindowBackground = true
            p.collectionBehavior = [.canJoinAllSpaces,.fullScreenAuxiliary]
            let view = NSHostingView(rootView:HarnessView(bar:self,voice:voice))
            view.sizingOptions = [.minSize,.maxSize]
            p.contentView = view
            p.setContentSize(view.fittingSize)
            panel = p
        }
        if let panel, let view = panel.contentView {
            view.layoutSubtreeIfNeeded()
            let top = panel.frame.maxY
            let size = view.fittingSize
            var frame = NSRect(x:panel.frame.minX,y:top-size.height,width:size.width,height:size.height)
            let screens = NSScreen.screens
            let cursor = NSEvent.mouseLocation
            let active = screens.first { $0.frame.contains(cursor) } ?? NSScreen.main ?? screens.first
            if let active {
                let place = !panel.isVisible || !button.isEmpty || panel.screen == nil
                let area = (place ? active : panel.screen ?? active).visibleFrame
                if place { frame.origin = NSPoint(x:area.midX-size.width/2,y:area.maxY-106-size.height) }
                frame.origin.x = max(area.minX,min(frame.minX,area.maxX-size.width))
                frame.origin.y = max(area.minY,min(frame.minY,area.maxY-size.height))
            }
            panel.setFrame(frame,display:true)
        }
        panel?.orderFrontRegardless()
    }
    /// Return true only when idle capture should also stop. Keep the
    /// connection, observation receipts and explicit host grant intact.
    func betweenTurns(trusted:Bool) -> Bool {
        interrupt = nil
        running = false
        guard !closed else {return false}
        if trusted && sessionActive && !voice.enabled && !hearing && draft.isEmpty && reply == nil {
            expiry?.cancel()
            panel?.orderOut(nil)
            return true
        }
        display(sessionActive ? "Agent connected · Close to end access" : voice.enabled ? "Listening · Waiting for your agent…" : "Waiting for your agent…")
        scheduleExpiry()
        return false
    }
    private func scheduleExpiry() {
        guard !sessionActive else {return}
        expiry?.cancel()
        expiry = Task { [weak self] in
            try? await Task.sleep(for:.seconds(45))
            if !Task.isCancelled {self?.close(user:false)}
        }
    }
    func close(user:Bool = true) {
        if user {onUserClose?()}
        steer()
        let notify = onIdleClose
        onIdleClose = nil
        reviewID = UUID()
        preview = nil
        overlay.hide()
        expiry?.cancel()
        interrupt?()
        interrupt = nil
        voice.stop()
        sessionActive = false
        closed = true
        turnSignal.signal()
        approved = false
        hearing = false
        running = false
        draft = ""
        reply = nil
        panel?.orderOut(nil)
        panel?.contentView = nil
        panel = nil
        notify?()
    }
}

private struct HarnessView:View {
    @ObservedObject var bar:HarnessBar
    @ObservedObject var voice:AgentVoice
    var body:some View {
        let review = bar.reviewID
        VStack(alignment:.leading,spacing:10) {
            HStack {
                Image(systemName:"cursorarrow.rays").foregroundStyle(.mint)
                Text("Glide").fontWeight(.semibold)
                Text(voice.enabled ? voice.phase : "Control Computer").foregroundStyle(.secondary)
                Spacer()
                Button(bar.running ? "Stop":"Close") {bar.close()}.buttonStyle(.borderless)
            }
            if !bar.message.isEmpty {
                if bar.formattedReply {
                    let reply = Text(ReplyMarkdown.text(bar.message)).lineSpacing(3)
                        .textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                    ViewThatFits(in: .vertical) {
                        reply.fixedSize(horizontal: false, vertical: true)
                        ScrollView { reply }.frame(height: 180)
                    }.frame(maxHeight: 180, alignment: .topLeading)
                } else {
                    Text(verbatim: bar.message).fixedSize(horizontal: false, vertical: true)
                }
            }
            if let preview = bar.preview {
                Image(nsImage:preview).resizable().scaledToFit()
                    .frame(maxWidth:400,maxHeight:210).accessibilityLabel("Selected window preview")
            }
            if !bar.proposal.isEmpty {
                ScrollView {
                    Text(bar.proposal).frame(maxWidth:.infinity,alignment:.leading).textSelection(.enabled)
                }.frame(height:min(180,CGFloat(bar.proposal.count / 46 + bar.proposal.components(separatedBy:"\n").count + 1)*19))
            }
            if !bar.sessionOffer.isEmpty {
                VStack(alignment:.leading,spacing:6) {
                    Text(bar.sessionOffer).font(.caption).fixedSize(horizontal:false,vertical:true)
                    if let host = bar.hostOffer?() {
                        Text("Trust grants this signed host control, text and images across eligible apps on future connections while Auto and Full access are on. Includes sending and deleting. Revoke in Glide settings.").font(.caption).fixedSize(horizontal:false,vertical:true)
                        Button("Trust "+host) {bar.confirm(review,session:true,host:host)}
                            .disabled(bar.hearing || !bar.draft.isEmpty || bar.reply != nil)
                    }
                    Button("Allow for session") {bar.confirm(review,session:true)}
                        .disabled(bar.hearing || !bar.draft.isEmpty || bar.reply != nil)
                }
            }
            HStack {
                if voice.enabled {
                    if !voice.speaking {VoiceWaveform(meter:voice.meter)}
                    Text(voice.caption.isEmpty ? "Speak to your agent…":voice.caption).lineLimit(3)
                }
                else {
                    TextField(bar.action.isEmpty ? "Ask your agent…":"Change the request…",text:$bar.draft)
                        .textFieldStyle(.plain).onSubmit {bar.submit(bar.draft)}
                }
                Spacer()
                Button {bar.toggleMic()} label:{Image(systemName:voice.enabled ? "mic.fill":"mic")}
                    .help("Send spoken turns to this agent").buttonStyle(.borderless)
                if !bar.action.isEmpty {
                    Button(bar.action) {bar.confirm(review)}.buttonStyle(.borderedProminent)
                        .disabled(bar.hearing || !bar.draft.isEmpty || bar.reply != nil)
                }
            }
        }.padding(15).frame(width:430).frame(minHeight:80).background(.regularMaterial,in:RoundedRectangle(cornerRadius:21))
        .fixedSize(horizontal:true,vertical:true)
    }
}

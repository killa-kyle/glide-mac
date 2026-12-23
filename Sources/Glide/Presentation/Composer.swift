import SwiftUI
import Combine

@MainActor final class ComposerHover:ObservableObject {
    @Published var visible = false
    @Published var key = false
    func update(_ value:Bool) {
        if visible != value {visible = value}
    }
}

@MainActor final class ComposerPanel:NSPanel {
    let hover = ComposerHover()
    private let overlay = ReplyOverlay()
    private var subscriptions = Set<AnyCancellable>()
    override func mouseEntered(with event:NSEvent) {hover.update(true)}
    override func mouseExited(with event:NSEvent) {hover.update(false)}
    private var grabbed:CGPoint?
    override func sendEvent(_ event:NSEvent) {
        if event.type == .leftMouseDown {
            let center = CGPoint(x:(frame.width - Composer.width(for:taskSession?.draft ?? ""))/2+20,
                                 y:frame.height-25)
            let point = event.locationInWindow
            if abs(point.x-center.x) <= 12 && abs(point.y-center.y) <= 12 &&
               hypot(point.x-10,point.y-frame.height+10) > 10 {
                grabbed = point
                return
            }
        } else if let offset = grabbed {
            if event.type == .leftMouseDragged {
                let mouse = convertPoint(toScreen:event.locationInWindow)
                if draggingComposer || hypot(event.locationInWindow.x-offset.x,event.locationInWindow.y-offset.y) > 3 {
                    draggingComposer = true
                    setFrameOrigin(CGPoint(x:mouse.x-offset.x,y:mouse.y-offset.y))
                }
                return
            }
            if event.type == .leftMouseUp {
                grabbed = nil
                if draggingComposer {snap(at:convertPoint(toScreen:event.locationInWindow))}
                return
            }
        }
        if event.type == .mouseMoved || event.type == .leftMouseDown {
            hover.update(contentView?.bounds.contains(event.locationInWindow) == true)
        }
        if event.type == .keyDown, event.keyCode == 53, overlay.visibleFrame != nil,
           let session = taskSession, !session.busy, !session.active, !session.voice.enabled,
           (firstResponder as? NSTextView)?.hasMarkedText() != true {
            overlay.hide()
            return
        }
        super.sendEvent(event)
    }

    override var canBecomeKey:Bool {true}
    private weak var taskSession:TaskSession?
    override func becomeKey() {
        super.becomeKey()
        hover.key = true
        taskSession?.composerFocused(true)
        CaptureFocus.composing(taskSession?.draft.isEmpty == false)
    }
    override func resignKey() {
        CaptureFocus.composing(false)
        taskSession?.composerFocused(false)
        hover.key = false
        super.resignKey()
    }
    private var draggingComposer = false
    private var slot = ComposerSlot(rawValue:UserDefaults.standard.object(forKey:"Composer.slot") as? Int ?? 1) ?? .topMiddle
    private var screenID:NSNumber?
    private var followTask:Task<Void,Never>?
    private var size = NSSize(width:242,height:38)

    var onHide:(()->Void)?
    func stopAndHide() {
        grabbed = nil
        draggingComposer = false
        hover.update(false)
        followTask?.cancel()
        followTask = nil
        overlay.hide()
        taskSession?.stop()
        CaptureFocus.composing(false)
        orderOut(nil)
        onHide?()
    }

    init(agent:TaskSession) {
        super.init(contentRect:NSRect(origin:.zero,size:NSSize(width:242,height:38)),
                   styleMask:[.borderless,.nonactivatingPanel],backing:.buffered,defer:false)
        taskSession = agent
        agent.$displayReply.sink { [weak self] reply in
            guard let self else {return}
            if let reply {self.overlay.show(reply.text,from:self,pointingAt:reply.bounds)}
            else {self.overlay.hide()}
        }.store(in:&subscriptions)
        agent.$draft.sink { [weak self] draft in
            if !draft.isEmpty {self?.overlay.hide()}
        }.store(in:&subscriptions)
        title = "Ask Glide"
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        level = .floating
        collectionBehavior = [.canJoinAllSpaces,.fullScreenAuxiliary]
        acceptsMouseMovedEvents = true
        let root = Composer(agent:agent,hover:hover,hide:{ [weak self] in self?.stopAndHide() },resize:{ [weak self] size in
            guard let self, size.width > 0, size.height > 0 else {return}
            let changedWidth = self.size.width != size.width
            self.size = size
            self.place()
            if changedWidth {
                DispatchQueue.main.async { [weak self] in self?.reflowEditor() }
            }
        })
        let view = NSHostingView(rootView:root)
        view.sizingOptions = []
        contentView = view
        view.addTrackingArea(NSTrackingArea(rect:.zero,options:[.activeAlways,.inVisibleRect,.mouseEnteredAndExited],
                                            owner:self,userInfo:nil))
        place()
        NotificationCenter.default.publisher(for:NSApplication.didChangeScreenParametersNotification)
            .sink { [weak self] _ in
                guard let self else {return}
                self.followPointer()
                self.place()
                self.trackDisplays()
            }.store(in:&subscriptions)
    }

    // AppKit can leave the shared editor wrapping at the compact width after a paste.
    private func reflowEditor() {
        guard let editor = firstResponder as? NSTextView, !editor.hasMarkedText(),
              let field = editor.delegate as? NSTextField, field.window === self else {return}
        let selection = editor.selectedRange()
        guard makeFirstResponder(nil), makeFirstResponder(field),
              let updated = firstResponder as? NSTextView,
              NSMaxRange(selection) <= (updated.string as NSString).length else {return}
        updated.setSelectedRange(selection)
        updated.scrollRangeToVisible(selection)
    }

    private func number(_ display:NSScreen)->NSNumber? {
        display.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber
    }

    func present() {
        // Set the destination before the Dock animation reads the frame.
        followPointer()
        place()
        makeKeyAndOrderFront(nil)
        trackDisplays()
    }

    private func trackDisplays() {
        followTask?.cancel()
        followTask = nil
        guard isVisible, NSScreen.screens.count > 1 else {return}
        followTask = Task { [weak self] in
            while !Task.isCancelled {
                do {try await Task.sleep(for:.milliseconds(100))} catch {return}
                guard let self, self.isVisible else {return}
                self.followPointer()
            }
        }
    }

    // Move the existing panel without activating the app or replacing its
    // field editor. The snap slot persists, the current display is transient.
    func followPointer(at point:CGPoint = NSEvent.mouseLocation,
                       buttons:Int = NSEvent.pressedMouseButtons) {
        guard grabbed == nil, !draggingComposer, buttons == 0,
              let display = NSScreen.screens.first(where:{$0.frame.contains(point)}),
              let id = number(display), id != screenID else {return}
        screenID = id
        hover.update(false)
        place()
    }

    func snap(at point:CGPoint) {
        draggingComposer = false
        guard let display = NSScreen.screens.first(where:{$0.frame.contains(point)}) ?? screen ?? NSScreen.main else {return}
        slot = ComposerSlot.nearest(point,in:display.visibleFrame)
        screenID = number(display)
        UserDefaults.standard.set(slot.rawValue,forKey:"Composer.slot")
        place()
    }

    private func place() {
        guard !draggingComposer,
              let display = NSScreen.screens.first(where:{number($0) == screenID}) ?? NSScreen.main else {return}
        let next = slot.frame(size:size,in:display.visibleFrame)
        if frame != next {setFrame(next,display:true)}
    }
}

struct Composer:View {
    @ObservedObject var agent:TaskSession
    @ObservedObject private var prefs = TaskPreferences.shared
    @Environment(\.openWindow) private var openWindow
    @FocusState private var typing:Bool
    @ObservedObject var hover:ComposerHover
    let hide:()->Void
    let resize:(CGSize)->Void
    @State private var micHover = false
    @State private var closeHover = false
    @State private var showResult = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var showWorking = false
    private var working:Bool {agent.active && agent.busy && agent.proposal.isEmpty && !agent.ready}
    private var running:Bool { agent.busy || agent.active }
    private var stoppable:Bool { running || agent.voice.enabled }
    // Use the same layout for the drag handle and the field. Short drafts
    // should not make the insertion point jump on the first keystroke.
    static func width(for draft:String) -> CGFloat {
        guard draft.utf8.count < 256, !draft.contains(where: \.isNewline) else {return 430}
        let font = NSFont.systemFont(ofSize:13,weight:.medium)
        return (draft as NSString).size(withAttributes:[.font:font]).width > 134 ? 430 : 242
    }
    private func details() {
        NSApp.activate(ignoringOtherApps:true)
        openWindow(id:"main")
    }
    private func submit() {
        guard !agent.draft.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty else {return}
        showResult = true
        agent.submitDraft()
        typing = true
        if agent.displayReply == nil && !prefs.autoTarget && prefs.trusted.isEmpty {details()}
    }

    private var actions:some View {
        HStack(spacing:8) {
            Button {
                agent.listen()
                showResult = !agent.voice.enabled || running
                if !prefs.autoTarget && prefs.trusted.isEmpty {details()}
            } label:{
                Image(systemName:agent.voice.enabled ? "waveform.circle.fill":"mic").foregroundStyle(agent.voice.enabled ? Color.mint:Color.white).font(.system(size:14))
                    .frame(width:24,height:24,alignment:.center)
                    .background(Circle().fill(.white.opacity(micHover ? 0.12:0)).frame(width:24,height:24))
                    .contentShape(Circle())
            }.onHover {micHover = $0}.accessibilityLabel(agent.voice.enabled ? "Stop Voice":"Start Voice")
             .help(agent.voice.enabled ? "Stop Voice" : (agent.openAIVoice ? "Speak to Glide with OpenAI · ⌘D":"Speak to Glide · ⌘D"))
            if stoppable {
                Button {
                    agent.stop()
                    showResult = true
                    typing = true
                } label:{
                    Image(systemName:"stop.fill").font(.system(size:10)).foregroundStyle(.black.opacity(0.72))
                        .frame(width:24,height:24).background(.white,in:Circle())
                }.keyboardShortcut(.cancelAction).accessibilityLabel("Stop Glide")
            }
        }
        .frame(height:24)
        .transaction { transaction in
            transaction.animation = nil
            transaction.disablesAnimations = true
        }
    }

    private var input:some View {
        let multiline = agent.draft.count > 50 || agent.draft.contains("\n")
        return VStack(alignment:.trailing,spacing:6) {
            HStack(spacing:6) {
                TextField("",text:$agent.draft,prompt:Text("Ask Glide…").foregroundColor(.white.opacity(0.72)),axis:.vertical)
                    .textFieldStyle(.plain).focused($typing).lineLimit(1...7)
                    .fixedSize(horizontal:false,vertical:true)
                    .accessibilityLabel("Ask Glide")
                    .onSubmit {submit()}
                    .onChange(of:agent.draft) { _,text in
                        CaptureFocus.composing(!text.isEmpty && NSApp.keyWindow is ComposerPanel)
                        if !running && !text.isEmpty {showResult = false}
                    }
                if !multiline {actions}
            }.frame(minHeight:18)
            if multiline {actions}
        }
        .padding(.leading,37)
        .overlay(alignment:multiline ? .topLeading : .leading) {
            ComposerMark()
                .help("Drag to reposition Glide")
                .padding(.leading,10)
                .accessibilityLabel("Drag to reposition Glide")
        }
        .padding(.trailing,8)
        .padding(.vertical,multiline ? 10:7)
        .frame(width:Self.width(for:agent.draft))
        .background(Color(white:0.132).opacity(0.97),in:RoundedRectangle(cornerRadius:19,style:.continuous))
        .overlay(RoundedRectangle(cornerRadius:19,style:.continuous).strokeBorder(
            typing && hover.key ? Color.accentColor : Color.white.opacity(0.17),
            lineWidth:typing && hover.key ? 2 : 1).allowsHitTesting(false))
    }

    private var feedback:some View {
        VStack(alignment:.leading,spacing:8) {
            if running {
                if !agent.progress.isEmpty {
                    Text(agent.progress).font(.caption.weight(.medium)).foregroundStyle(.mint)
                        .lineLimit(2).truncationMode(.middle)
                }
                let review = agent.ready && agent.proposal.isEmpty
                if review {
                    SwiftUI.Label("Review before continuing",systemImage:"hand.raised")
                        .font(.system(size:13,weight:.semibold))
                    Text(agent.status).foregroundStyle(.white.opacity(0.82))
                        .fixedSize(horizontal:false,vertical:true)
                } else {
                    Text(agent.status).fontWeight(.semibold).fixedSize(horizontal:false,vertical:true)
                }
                if !agent.proposal.isEmpty {
                    ViewThatFits(in:.vertical) {
                        Text(agent.reviewBody).fixedSize(horizontal:false,vertical:true).textSelection(.enabled)
                        ScrollView {Text(agent.reviewBody).textSelection(.enabled).frame(maxWidth:.infinity,alignment:.leading)}
                            .frame(height:126)
                    }.frame(maxHeight:136,alignment:.topLeading).foregroundStyle(.white.opacity(0.86))
                    HStack(spacing:14) {
                        Button(agent.reviewLabel){ [review = agent.reviewID] in agent.apply(review:review) }
                            .disabled(agent.hearing || agent.busy)
                            .buttonStyle(.borderedProminent).controlSize(.regular)
                        Button("Change task"){agent.changeTask(); showResult = false; typing = true}
                            .keyboardShortcut("r",modifiers:.command)
                    }
                } else if review {
                    HStack(spacing:8) {
                        Button("Change task"){agent.changeTask(); showResult = false; typing = true}
                            .keyboardShortcut("r",modifiers:.command).buttonStyle(ResultControl())
                        Spacer()
                        Button("Review data in Glide"){details()}.buttonStyle(.borderedProminent)
                    }
                }
                if agent.proposal.isEmpty && !review {
                    Button("Change task"){agent.changeTask(); showResult = false; typing = true}
                        .keyboardShortcut("r",modifiers:.command)
                }
            } else {
                VStack(alignment:.leading,spacing:7) {
                    HStack(spacing:8) {
                        ComposerMark()
                            .accessibilityHidden(true)
                        Text("Glide").font(.system(size:13,weight:.semibold))
                        Spacer(minLength:12)
                        Button {ReplyOverlay.copy(agent.status)} label:{
                            Image(systemName:"doc.on.doc")
                        }.buttonStyle(ResultControl(compact:true))
                         .accessibilityLabel("Copy result").help("Copy result")
                        if agent.showPlanUsage {
                            Button("Manage usage") {
                                NSWorkspace.shared.open(URL(string: "https://chatgpt.com/settings/usage")!)
                            }.buttonStyle(ResultControl())
                        } else if !AXIsProcessTrusted() && agent.accessRequest != nil {
                            Button("Set Up") {
                                AccessibilitySetup.shared.present {
                                    if AXIsProcessTrusted() {showResult = false;typing = true}
                                }
                            }.buttonStyle(ResultControl())
                        } else {
                            if let request = agent.recoverableRequest, agent.draft.isEmpty {
                                Button("Edit request") {
                                    agent.draft = request
                                    showResult = false
                                    typing = true
                                }.buttonStyle(ResultControl())
                            }
                            Button("Details"){details()}.buttonStyle(ResultControl())
                        }
                        Button {showResult = false; typing = true} label:{
                            Image(systemName:"xmark").font(.system(size:11,weight:.semibold))
                        }
                        .buttonStyle(ResultControl(compact:true))
                        .accessibilityLabel("Dismiss result").help("Dismiss result")
                    }
                    let reply = Text(ReplyMarkdown.text(agent.status))
                        .lineSpacing(3).textSelection(.enabled)
                        .frame(maxWidth:.infinity,alignment:.leading)
                    ViewThatFits(in:.vertical) {
                        reply.fixedSize(horizontal:false,vertical:true)
                        ScrollView {reply}.frame(height:160)
                    }.frame(maxHeight:160,alignment:.topLeading).fixedSize(horizontal:false,vertical:true)
                        .padding(.bottom,5)
                }
            }
        }.frame(maxWidth:.infinity,alignment:.leading).padding(.horizontal,14).padding(.vertical,10)
         .frame(width:430).fixedSize(horizontal:false,vertical:true)
         .background(Color(white:0.132).opacity(0.98),in:RoundedRectangle(cornerRadius:18,style:.continuous))
         .overlay(RoundedRectangle(cornerRadius:18,style:.continuous).strokeBorder(.white.opacity(0.13)).allowsHitTesting(false))
    }

    private struct ResultControl:ButtonStyle {
        var compact = false
        func makeBody(configuration:Configuration) -> some View {
            configuration.label.font(.system(size:12,weight:.medium))
                .foregroundStyle(.white.opacity(0.92))
                .padding(.horizontal,compact ? 0 : 12)
                .frame(minWidth:28,minHeight:28)
                .background(.white.opacity(configuration.isPressed ? 0.22 : 0.09),in:Capsule())
                .contentShape(Capsule())
        }
    }

    var body:some View {
        VStack(spacing:6) {
            input
                .contextMenu {
                    if let reply = agent.displayReply {Button("Copy last reply"){ReplyOverlay.copy(reply.text)}}
                    Button("Glide Controls…"){details()}
                    SettingsLink {Text("Settings…")}
                    Button("Debug Log…"){openWindow(id:"debug-log")}
                }
                .padding(.horizontal,6).padding(.top,6)
                .overlay(alignment:.topLeading) {
                    if hover.visible {
                        Button {
                            hover.update(false)
                            closeHover = false
                            showResult = false
                            hide()
                        } label: {
                            Image(systemName:"xmark").font(.system(size:10,weight:.medium))
                                .foregroundStyle(.white.opacity(closeHover ? 1:0.8))
                                .frame(width:20,height:20)
                                .background(Color(white:closeHover ? 0.29:0.17),in:Circle())
                                .overlay(Circle().strokeBorder(.white.opacity(0.18)))
                                .contentShape(Circle())
                        }.onHover {closeHover = $0}
                         .accessibilityLabel("Stop and hide composer")
                         .help("Stop and hide composer")
                    }
                }
                .contentShape(Rectangle())
            if agent.voice.enabled {
                HStack(spacing:7) {
                    if agent.openAIVoice {Image(systemName:"cloud.fill").foregroundStyle(.mint)}
                    else if agent.voice.speaking {Image(systemName:"waveform").foregroundStyle(.mint)}
                    else {VoiceWaveform(meter:agent.voice.meter)}
                    VStack(alignment:.leading,spacing:2) {
                        Text(agent.voice.caption.isEmpty ? agent.voice.phase : agent.voice.caption).lineLimit(3)
                        if !agent.candidateLabel.isEmpty {
                            Text("Possible target · "+agent.candidateLabel)
                                .font(.caption).foregroundStyle(.mint).lineLimit(1)
                        }
                    }
                    if agent.voice.speaking {
                        Button("Interrupt"){agent.voice.interrupt()}.foregroundStyle(.mint)
                    }
                    Button {agent.listen()} label:{ Image(systemName:"mic.slash.fill") }
                        .accessibilityLabel("Turn off microphone")
                }.frame(maxWidth:400).padding(.horizontal,12).padding(.vertical,7)
                 .background(Color(white:0.132).opacity(0.97),in:RoundedRectangle(cornerRadius:15))
            }
            if working {
                if showWorking {
                    ComposerActivity(goal:agent.goal, started:agent.taskStarted, action:agent.currentAction.isEmpty ? "Working" : agent.currentAction,
                                     progress:agent.progress,status:agent.status)
                }
            } else if running || (showResult && agent.displayReply == nil && !agent.hearing &&
                agent.status != "Listening…" && !agent.status.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty) {
                feedback
            }

        }
        .font(.system(size:13,weight:.medium)).foregroundStyle(.white).buttonStyle(.plain)
        .environment(\.colorScheme,.dark)
        .fixedSize()
        .task(id:working) {
            showWorking = false
            guard working else {return}
            // Short, local replies should never flash the activity pill.
            do {try await Task.sleep(until:ContinuousClock.now.advanced(by:.milliseconds(120)),clock:.continuous)}
            catch {return}
            guard working, !Task.isCancelled else {return}
            showWorking = true
        }
        .onGeometryChange(for:CGSize.self,of:{ $0.size }) {resize($0)}
        .contextMenu {
            CursorSpeedPicker().disabled(running)
            Toggle("Allow macOS system shortcuts",isOn:$prefs.symbolicHotKeys).disabled(running)
            Toggle("Auto app selection",isOn:$prefs.autoTarget).disabled(running)
            Button(agent.voice.enabled ? "Stop Voice":"Start Voice"){agent.listen()}
            Button("New conversation"){agent.newConversation(); showResult = false}
            if !AXIsProcessTrusted() {Button("Set Up Accessibility…"){AccessibilitySetup.shared.present {}}}
            Button("Glide controls…"){details()}
        }
        .onChange(of:agent.accessRequest) { _,_ in
            guard agent.accessRequest != nil else {return}
            AccessibilitySetup.shared.present {
                if AXIsProcessTrusted() {showResult = false;typing = true}
            }
        }
        .onChange(of:agent.voice.enabled) { _,on in if !on {showResult = true} }
        .onAppear {DispatchQueue.main.async {typing = true}}
        .onChange(of:agent.active) { _,active in if active {showResult = true} }
        .onChange(of:prefs.warmCapture) { _,enabled in agent.composerFocused(enabled && typing) }
        .onChange(of:prefs.autoTarget) { _,_ in agent.resetScope() }
        .onChange(of:prefs.trusted) { _,_ in agent.resetScope() }
        .onChange(of:prefs.mode) { _,_ in if agent.active {agent.stop("Approval changed. Start again.")} }
        .onChange(of:prefs.allowed) { _,_ in if agent.active {agent.stop("Approval changed. Start again.")} }
    }
}

struct ComposerActivity:View {
    let goal:String
    let started:Date
    let action:String
    let progress:String
    let status:String
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body:some View {
        VStack(alignment:.leading,spacing:6) {
            if !goal.isEmpty {
                Text(goal).font(.system(size:13,weight:.semibold)).lineLimit(2)
                    .fixedSize(horizontal:false,vertical:true).help(goal)
            }
            HStack(spacing:7) {
                if reduceMotion {
                    Circle().fill(.mint).frame(width:7,height:7)
                } else {
                    ProgressView().controlSize(.small).accessibilityHidden(true)
                }
                Text(action).lineLimit(1).truncationMode(.middle)
                Spacer(minLength:4)
                if progress.hasPrefix("Step ") { Text(progress).lineLimit(1) }
                Text(started,style:.timer).monospacedDigit().fixedSize()
            }
            .font(.system(size:12,weight:.semibold)).foregroundStyle(.mint)
            if !status.isEmpty && status != action && status != goal {
                Text(status).font(.system(size:12)).foregroundStyle(.white.opacity(0.78))
                    .lineLimit(2).fixedSize(horizontal:false,vertical:true)
            }
        }
        .frame(width:366,alignment:.leading)
        .padding(.vertical,10).padding(.horizontal,14)
        .background(Color(white:0.132).opacity(0.97),in:RoundedRectangle(cornerRadius:16,style:.continuous))
        .overlay(RoundedRectangle(cornerRadius:16,style:.continuous).strokeBorder(.white.opacity(0.13)))
        .accessibilityElement(children:.combine)
    }
}

// Use the bundled artwork directly. The Dock image can include a system plate.
private struct ComposerMark: View {
    private static let artwork = Bundle.main.url(forResource: "Glide", withExtension: "icns")
        .flatMap { NSImage(contentsOf: $0) }

    var body: some View {
        Circle()
            .fill(Color(red: 0.005, green: 0.055, blue: 0.25))
            .frame(width: 20, height: 20)
            .overlay {
                if let image = Self.artwork {
                    // The icon has its own rounded-square bevel. Blend it away
                    // outside the artwork so the disk alone defines the edge.
                    Image(nsImage: image).resizable().interpolation(.high)
                        .frame(width: 20, height: 20)
                        .mask(RadialGradient(colors: [.white, .clear], center: .center,
                                             startRadius: 8.5, endRadius: 8.95))
                }
            }
    }
}

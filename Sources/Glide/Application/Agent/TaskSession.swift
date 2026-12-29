import CoreMedia
import ScreenCaptureKit
import Combine
import AppKit
import SwiftUI

/// Composer, voice, approval and local command state. MCP uses GlideMacDriver.
@MainActor final class TaskSession:ObservableObject {
    @Published var draft = ""
    let debugLog = GlideDebugLog()
    @Published private(set) var currentAction = ""
    @Published private(set) var taskStarted = Date()
    private var previousStep = ""
    private var interruptedGoal: String?
    private var recovering = false

    private func actionTitle(_ name: String) -> String {
        switch name {
        case "perform_actions": return "Using controls"
        case "observe_window": return "Checking the window"
        case "desktop_state": return "Finding the right window"
        case "open_app": return "Opening the app"
        case "inspect_files": return "Reading files"
        case "deliver_file": return "Checking the destination"
        case "finish_task": return "Checking the result"
        case "replan": return "Checking what changed"
        default: return "Checking the next step"
        }
    }
    private func activity(_ title:String,_ description:String) {
        if currentAction != title {currentAction = title}
        debugLog.describe(description)
    }

    // MARK: - Immediate feedback

    private var feedback = TaskFeedback()
    private var feedbackRelease:Task<Void,Never>?
    private var latency = TaskLatency()
    private var warmUp = ConnectionWarmUp()
    /// Changes with each acknowledged request, so the composer can report when it appears.
    @Published private(set) var acknowledgement = 0
    /// True from the moment a request is accepted. The composer shows it without delay.
    var acknowledged:Bool {feedback.stage != .idle}

    /// Runs before any network or window work.
    private func acknowledge(_ request:String,spoken:Bool,steering:Bool) {
        feedbackRelease?.cancel()
        currentAction = feedback.begin(request,steering:steering)
        acknowledgement &+= 1
        // The microphone would hear VoiceOver, so speak only for typed requests.
        if !voice.enabled {AccessibilityNotification.Announcement(currentAction).post()}
        if spoken {playAcknowledgement()}
    }
    /// Follows "Read replies aloud" and never plays over the person or a reply. A cloud
    /// recognizer would receive the sound as speech, so OpenAI voice stays silent.
    private func playAcknowledgement() {
        guard voice.enabled, !voice.speaking, !hearing, !usesOpenAIVoice,
              UserDefaults.standard.bool(forKey:"ReadReplies") else {return}
        if AcknowledgementSound.play() {latency.mark(.submitToFirstSound)}
    }
    func acknowledgementAppeared() {latency.mark(.submitToFirstFeedback)}

    private func showProgress(_ title:String) {
        feedbackRelease?.cancel()
        guard let release = feedback.progress(title) else {
            if currentAction != title {currentAction = title}
            return
        }
        feedbackRelease = Task { [weak self] in
            do {try await Task.sleep(until:release,clock:.continuous)} catch {return}
            guard let self, !Task.isCancelled, let title = self.feedback.release() else {return}
            self.currentAction = title
        }
    }
    private func endFeedback() {
        feedbackRelease?.cancel()
        feedbackRelease = nil
        feedback.end()
        latency.end()
        currentAction = ""
    }

    /// Call when someone shows intent: Glide opens, takes focus or starts listening.
    func warmConnection() {
        let ready = ConnectionWarmUp.available(assistant:usesModernAgent,session:route.planSession,
            openAI:route.provider == .openai,key:route.key,model:route.model)
        guard warmUp.claim(available:ready,idle:!busy && !active) else {return}
        ensureModernAgent()?.warmConnection()
    }

    private var modernAgent: GlideAgentController?
    let liveDesktop = LiveDesktop()
    private var submissions = SubmissionFence()
    private var proposedSubmission:UUID?
    private var pictures = PictureLedger()
    private var pictureTicket:PictureLedger.Ticket?
    private var pictureSerial = 0
    private var pictureScope:[String]?
    private var pictureInstruction:String?
    private var observationRefreshes = 0
    private var stabilizeEditor = false
    private func retirePictures() {
        pictures.invalidate(at:CMClockGetTime(CMClockGetHostTimeClock()),through:pictureSerial)
        pictureInstruction = nil
        pictureScope = nil
        pictureTicket = nil
        picture = nil
    }
    private func requireCurrentPicture() throws {
        if let picture {
            guard pictureScope == historyScope, pictureInstruction == goal, picture.route == route,
                  approval == prefs.mode, allowed == prefs.allowed else {
                throw Problem("The request or settings changed. Start again.")
            }
            guard let ticket = pictureTicket, pictures.current(ticket) else {
                throw Problem("The image is outdated. Inspect the window again.")
            }
        }
    }
    @Published var goal = "" {didSet {if oldValue != goal {submissions.retire()}}}
    @Published var route = TaskRoute() {didSet {if oldValue != route {modernAgent?.reset();modernAgent = nil;warmUp.rearm();submissions.retire(); modelScope = nil; interrupted = nil}}}
    let screenPictures = ScreenPictureChoice()
    var connectedToChatGPT:Bool {route.planSession?.isEmpty == false}
    var canSendPictures:Bool {!route.apple && (route.planSession == nil || connectedToChatGPT)}
    var pictureDestination:String {route.planSession != nil ? "ChatGPT" : route.host}
    /// Nil only when pictures are on and macOS confirms Screen Recording.
    var pictureGap:ScreenPictureGap? {
        canSendPictures ? .current(on:route.pictures,permitted:screenPictures.access.permitted()) : nil
    }

    /// Without Screen Recording, a task continues from app text instead of failing.
    var sendsPictures:Bool {canSendPictures && pictureGap == nil}

    /// Applies at once. A running task stops, because its earlier approval covered other content.
    func setScreenPictures(_ on:Bool) {
        guard canSendPictures else {return}
        if connectedToChatGPT {screenPictures.save(on)}
        guard route.pictures != on else {return}
        if active || busy || ready {
            stop(on ? "Screen pictures are on. Start the task again." : "Screen pictures are off. Start the task again.")
        }
        allowedApps = nil
        offerScreenPictures = false
        route.pictures = on
    }
    @Published var apps:[NSRunningApplication] = []
    struct Reply:Identifiable {
        let id = UUID()
        let text:String
        var bounds:CGRect? = nil
        static func fits(_ text:String) -> Bool {
            !text.isEmpty && text.count <= 160 && text.filter(\.isNewline).count < 4
                && !text.contains("](") // links need an interactive reply surface
        }
    }
    @Published private(set) var displayReply:Reply?
    @Published private(set) var accessRequest:UUID?
    static let initialStatus = "Describe what you want to do."
    static let autoStatus = "Describe what you want to do."
    @Published private(set) var showPlanUsage = false
    /// The last reply said it needed sight. Offer the setting next to it.
    @Published private(set) var offerScreenPictures = false
    private func offerPictures(for reply:String) {
        guard pictureGap != nil, ScreenPictureGap.mentioned(in:reply) else {return}
        offerScreenPictures = true
        // Keep the actionable control in the interactive composer.
        displayReply = nil
    }
    @Published var status = TaskSession.initialStatus {
        didSet { showPlanUsage = false; offerScreenPictures = false; displayReply = nil; if accessRequest != nil {accessRequest = nil} }
    }
    @Published var payload = ""
    @Published private(set) var picture:PictureReview?
    var mayRememberSharing:Bool {picture == nil && destinationReview == nil && !shareConversation}
    @Published var proposal = ""
    @Published var history:[String] = []
    @Published var busy = false
    @Published var ready = false
    @Published var active = false
    private let targeting = AutoTarget()
    let focusCapture = FocusCapture()

    func composerFocused(_ focused:Bool) {
        if focused {warmConnection()}
        guard focused, prefs.warmCapture, !busy, !active, !voice.enabled,
              let app = targeting.foreground, let id = app.bundleIdentifier, prefs.trusted.contains(id)
        else {focusCapture.cancel();return}
        if !focusCapture.running {focusCapture.prepare(app)}
    }
    private let marker = DesktopMarker()
    private var inputReview:WindowSequence?
    private var finderReference:FinderReference?
    private var shortcutReview:(MacSystemAction,SymbolicKey.Binding?)?
    private var webReview:WebRequest?
    private var webTrace:SearchTrace?
    private var destinationReview:(String,TaskRoute)?
    var destinationPredictor = WebRequest.infer
    private let webBrowser:(any WebBrowser)?
    private var runningInput:WindowSequence?
    private let observation = WindowObservation()
    private var pointed:(control:TaskScreen.Control,until:ContinuousClock.Instant)?
    private var followingPoint:TaskScreen.Control?
    var reviewBody:String {
        if reviewedComposer != nil {return proposal}
        if keySequence != nil {return proposal}
        if let formBatch {return formBatch.review}
        guard reading == nil, let decision, let control = try? screen?.resolve(decision) else {return proposal}
        let location = proposal.components(separatedBy:"\n").first ?? control.title
        return control.verb == "fill" ? location+"\n"+decision.text : location
    }
    var reviewLabel:String {
        if reviewedComposer != nil {return "Send message"}
        if modernAgent?.isRunning == true {return "Allow"}
        if keySequence != nil {return "Run sequence"}
        if let formBatch {return "Apply \(formBatch.edits.count) edits"}
        if let shortcutReview {return shortcutReview.0.button}
        if webReview != nil {return "Open in browser"}
        if let inputReview {return inputReview.count == 1 ? "Run" : "Run sequence"}
        if note != nil {return "Create note"}
        if reading != nil {return "Copy text"}
        if let decision, let c = try? screen?.resolve(decision) {
            switch c.verb {
            case "check": return "Turn on"
            case "uncheck": return "Turn off"
            case "fill": return "Enter text"
            default: return "Click"
            }
        }
        return "Apply this step"
    }
    private var lastReading:(value:Workspace.Reading,until:ContinuousClock.Instant)?
    private var reading:Workspace.Reading?
    private var workspaceRequest = ""
    private var taskApps:[String] = []
    private var note:NotesAction?
    private var windows:[DesktopWindow] = []
    private var screen:TaskScreen?
    private var formBatch:FormBatch?
    private var editingForm:FormBatch.Progress?
    private var keySequence:[String]?
    private var reviewedComposer: TaskScreen.Composer?
    private var decision:NextMove? {didSet {formBatch = nil; keySequence = nil; reviewedComposer = nil}}
    private var work:Task<Void,Never>?
    private var generation = UUID()
    @Published private(set) var reviewID = UUID()
    @Published private(set) var hearing = false
    private lazy var speechPreview = GlideSpeechPreview { [weak self] in self?.previewScope ?? [] }
    var preview: SpeechPreview? { speechPreview.preview }
    @Published private(set) var candidateLabel = ""
    private(set) var preparedHits = 0
    private(set) var previewHits = 0
    private var executing = false
    private var settleUntil:ContinuousClock.Instant?
    let voice = GlideVoiceSession(readReplies: { UserDefaults.standard.bool(forKey:"ReadReplies") })
    @Published var openAIVoice = false
    @Published var voiceKey = ""
    // The request provider can change while the recognizer is still running.
    // Describe the active microphone until it stops, then the next start.
    private var startedWithOpenAI = false
    var usesOpenAIVoice:Bool {
        voice.enabled ? startedWithOpenAI : (openAIVoice && route.planSession == nil)
    }
    var voiceToggleLabel:String {
        let action = voice.enabled ? "Stop Voice" : "Start Voice"
        return action + (usesOpenAIVoice ? " with OpenAI" : " on this Mac")
    }
    var voiceToggleHelp:String {
        voiceToggleLabel + " (⌘D)"
    }
    private var voiceChanges:AnyCancellable?
    @Published private(set) var conversation = Conversation()
    @Published var shareConversation = false
    @Published private(set) var retention:ConversationArchive.Retention = .session
    @Published private(set) var archiveIssue = ""
    @Published private(set) var awaitingRestore = false
    private let archive:ConversationArchive?
    private var savedCheckpoint:Conversation.History.Checkpoint?
    private var historyScope:[String] {
        let policy = [prefs.autoTarget ? "auto":"selected"] + prefs.trusted.sorted()
        let scope = policy + [""] + taskApps.sorted() + [route.host,route.model]
        return prefs.autoTarget && route.desktopEngine && (route.apple || route.provider == .openai || route.duplex) ? scope + ["engine"] : scope
    }
    private var spokenTurn = false
    private var recalledInput = false
    private var memoryScope:[String] = []
    private var previous = ""
    private lazy var admission = liveDesktop.runtime(interruption:voice.interruption)
    private var approval:ApprovalMode = .ask
    private var allowed:Set<String> = []
    private(set) var calls = 0
    private(set) var routeRecoveries = 0
    private var modelEdits:[(label:String,expected:TaskChain.Expected)] = []
    // A refreshed image can reflect an edit made outside Glide. Keep its
    // state visible as evidence, but do not offer to reverse it in this task.
    private var changedToggles:[TaskScreen.Control] = []
    private func blockedAction(_ c:TaskScreen.Control) -> Bool {
        if c.verb == "press" {return recent.contains(c.location+"\n"+c.name)}
        guard c.verb == "check" || c.verb == "uncheck" else {return false}
        if changedToggles.contains(where:{$0.owner === c.owner && $0.title == c.title && $0.label == c.label}) {
            return true
        }
        return modelEdits.contains { $0.expected.checkbox && $0.expected.owner === c.owner &&
            $0.expected.title == c.title && $0.label == c.label }
    }

    private func verifyEdits(_ state:TaskScreen) throws -> [String] {
        var facts = [String]()
        for (label,edit) in modelEdits where state.containsField(label,edit) {
            guard try state.matches(label,edit) else {throw Problem("“"+label+"” changed after editing. Check before continuing.")}
            let value = edit.checkbox ? (edit.value == "1" ? "checked" : "unchecked") : edit.value
            facts.append(edit.title+" · "+label+" = "+value)
        }
        return facts
    }
    @Published private(set) var progress = ""
    private var chain:TaskChain?
    private var lastVerified:SavedWorkflow?
    private var pointerMonitor:Any?
    private var reviewWatch:Task<Void,Never>?

    // An Accessibility action or a programmatic view change can bypass the
    // global mouse monitor. Watch only while a review is waiting for a click.
    private func watchReview() {
        reviewWatch?.cancel()
        let owner = generation
        observation.start(windows) { [weak self] in
            guard let self, self.generation == owner, !self.busy else {return}
            self.marker.hide()
            do {
                for window in self.windows {try window.validate()}
            } catch {
                self.stop("The window changed. Review canceled.")
            }
        }
        reviewWatch = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for:.milliseconds(450))
                guard !Task.isCancelled, let self, self.generation == owner,
                      !self.busy, self.ready || self.decision != nil,
                      let previous = self.screen else {return}
                do {
                    try self.reading?.check()
                    let fresh = try TaskScreen(self.windows,deadline:.now.advanced(by:.milliseconds(75)))
                    if !fresh.sameView(as:previous) {
                        if self.picture != nil {
                            self.perform { throw AgentPicture.ContentChanged() }
                        } else {
                            self.stop("The screen changed. Review canceled.")
                        }
                        return
                    }
                } catch is CancellationError {
                    // A slow scan falls back to the mandatory check at execution.
                    return
                } catch {
                    self.stop("The window is unavailable. Review canceled.")
                    return
                }
            }
        }
    }

    func manualTakeover() {
        guard busy || active else {return}
        stop("I stopped when you took control. Any changes I made are still in place.")
    }
    private var literal:[String] = []
    private var resolvedLiteral = false
    private var recent:[String] = []
    // Bind repeat sharing to the reviewed task and windows without retaining pixels.
    private struct WindowGrant {
        let turn:UUID
        let instruction:String
        let route:TaskRoute
        let scope:[String]
        let targets:[DesktopWindow]
        let frames:[(CGWindowID,String,CGRect)]
        let expires:ContinuousClock.Instant
    }
    private var windowGrant:WindowGrant?
    var canShareTaskWindows:Bool {
        picture != nil && !shareConversation && !windows.isEmpty && destinationReview == nil
    }
    private func permitsNextObservation() -> Bool {
        guard let grant = windowGrant else {return false}
        guard canShareTaskWindows, let picture, !reviewCorrection,
              generation == grant.turn, goal == grant.instruction, route == grant.route,
              historyScope == grant.scope, approval == prefs.mode, allowed == prefs.allowed,
              grant.expires > .now, windows.elementsEqual(grant.targets,by: { $0 === $1 }),
              picture.frames.elementsEqual(grant.frames,by: { $0.id == $1.0 && $0.title == $1.1 && $0.bounds == $1.2 })
        else {windowGrant = nil; return false}
        return true
    }
    private var allowedApps:[String]?
    private let prefs:TaskPreferences
    init(preferences:TaskPreferences? = nil,webBrowser:(any WebBrowser)? = nil,archive:ConversationArchive? = nil) {
        self.archive = archive
        self.webBrowser = webBrowser
        prefs = preferences ?? .shared
        retention = archive?.retention ?? .session
        awaitingRestore = retention != .session
        if awaitingRestore {
            do {try archive?.prune()}
            catch {archiveFailure(error)}
        }
        if prefs.autoTarget {status = Self.autoStatus}
        voiceChanges = voice.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }
        voice.vocabulary = { [weak self] in
            guard let self, self.active else {return []}
            // Only hint app names in the current selection. Never feed private
            // document titles or paths to the recognizer.
            let names = self.apps.compactMap(\.localizedName).filter {
                (2...48).contains($0.count) && $0.allSatisfy { $0.isLetter || $0.isNumber || $0 == " " }
            }
            let labels = TaskContext.speechLabels((self.screen?.facts ?? "") + "\n" + self.previous)
            return Array((names + labels).prefix(24))
        }
        voice.speechStarted = { [weak self] in self?.speechStarted() }
        voice.speechEnded = { [weak self] in
            guard let self else { return }
            self.clearPreview()
            if let task = self.interruptedGoal, !self.active, !self.busy, self.status == "Listening…" {
                self.interruptedGoal = nil
                self.status = "Stopped when I heard you. Say “continue” to pick up where we left off.\n" + task
            }
        }
        speechPreview.onLabel = { [weak self] in self?.candidateLabel = $0 }
        voice.hypothesis = { [weak self] words in
            guard let self, self.hearing else { return }
            self.latency.heardWord()
            self.speechPreview.update(words)
        }
        voice.clarification = { [weak self] prompt in
            self?.endTask(prompt)
            self?.displayReply = Reply(text:prompt)
        }
        voice.receive = { [weak self] words in self?.heard(words) }
        voice.failed = { [weak self] message in self?.stop(message) }
    }
    private func clearPreview() {
        speechPreview.cancel()
        hearing = false
        interrupted = nil
    }

    private var previewScope:[String] {
        if !prefs.autoTarget {return prefs.trusted}
        guard let id = targeting.foreground?.bundleIdentifier, prefs.trusted.contains(id) else {return []}
        return [id]
    }

    // Preserve observations through a single recognition interval. No review ID,
    // outstanding request, key, or captured image can move to the new turn.
    private struct InterruptedTurn {
        let scope:[String]
        let instruction:String
        let workspace:String
        let policy:ApprovalMode
        let allowlist:Set<String>
        let windows:[DesktopWindow]
        let observation:String
        let form:FormBatch.Progress?
        let previous:String
        let edits:[(label:String,expected:TaskChain.Expected)]
        let until:ContinuousClock.Instant
    }
    private var modelScope:[String]?
    private var interrupted:InterruptedTurn?
    private var reviewCorrection = false

    private func modelTurn() -> InterruptedTurn? {
        guard active, (!executing || editingForm != nil), let screen, !windows.isEmpty,
              editingForm != nil || submissions.awaitingReply || (proposedSubmission != nil && decision != nil) || (ready && !history.isEmpty),
              modelScope == historyScope, approval == prefs.mode, allowed == prefs.allowed,
              chain == nil, reading == nil else {return nil}
        return InterruptedTurn(scope:historyScope,instruction:goal,workspace:workspaceRequest,policy:approval,allowlist:allowed,windows:windows,
            observation:screen.current,form:editingForm,previous:previous,edits:modelEdits,until:.now.advanced(by:.seconds(30)))
    }

    private func steer(_ words:String,from turn:InterruptedTurn?,spoken:Bool) -> Bool {
        guard let turn, words.range(of:#"^(?:actually|instead|no[, ]+i meant|i meant|correction)\b"#,
                                     options:[.regularExpression,.caseInsensitive]) != nil else {return false}
        let revised = turn.instruction+"\nUser correction (supersedes conflicting instructions)\n"+words
        endTask("Checking the corrected request…")
        allowedApps = nil
        guard turn.scope == historyScope, turn.until > .now, turn.instruction == goal,
              turn.policy == prefs.mode, turn.allowlist == prefs.allowed,
              SubmissionFence.fits(revised),TaskGrounding.balancedQuotes(words) else {
            status = "The request changed. Give the full instruction again."
            return true
        }
        goal = revised
        spokenTurn = spoken
        conversation.source = spoken ? .spoken : .typed
        workspaceRequest = turn.workspace
        windows = turn.windows
        previous = turn.previous
        modelEdits = turn.edits
        literal = []
        reviewCorrection = true
        activateTask()
        perform { [self] in
            if turn.form != nil, let deadline = settleUntil {
                try await Task.sleep(until:deadline,clock:.continuous)
                try Task.checkCancellation()
                settleUntil = nil
            }
            let fresh = try TaskScreen(windows)
            if let form = turn.form {
                if let delivered = try form.reconcile(fresh) {
                    record(delivered)
                }
                _ = try verifyEdits(fresh)
                stabilizeEditor = true
            } else if fresh.current != turn.observation {
                throw Problem("The window changed during the correction. Check it before continuing.")
            }
            if let replacement = try Workspace.redirected(windows,by:words) {
                guard modelEdits.isEmpty else {
                    throw Problem("Changes were already made. Check them before switching windows.")
                }
                focusCapture.cancel()
                windows = replacement
                stabilizeEditor = true
                previous = ""
                progress = try windows.map {try $0.title()}.joined(separator:"  →  ")
                try await observe()
            } else {
                try await observe(fresh:fresh)
            }
        }
        return true
    }

    private func speechStarted() {
        clearPreview()
        hearing = true
        reviewID = UUID()
        // A review is inert and stays visible. Never resume canceled work
        // automatically, even if recognition produces an empty transcript.
        if modernAgent?.isRunning == true {
            interruptedGoal = goal
            modernAgent?.interruptForSpeech()
            active = false
            busy = false
            endFeedback()
            status = "Listening…"
        } else if busy || (active && decision == nil && note == nil && inputReview == nil && !ready) {
            let turn = modelTurn()
            let search = finderReference
            endTask("Interrupted by speech. Check any changes already made.")
            finderReference = search
            interrupted = turn
        }
        speechPreview.begin()
        latency.heardWord()
        warmConnection()
    }

    // MARK: - Typed input and task lifetime

    // Editing a follow-up must never change the instruction an outstanding decision uses.
    private let controls = SessionControls()
    private func handleControl(_ text:String) -> Bool {
        guard text.first == "/",let verb = text.dropFirst().split(whereSeparator:{$0.isWhitespace}).first,
              ["hangup","confirm","confirm.cancel","canvas","canvas.list","task.activate","task.dismiss","task.finish"].contains(String(verb))
        else {return false}
        do {
            let command = try GlideSessionCommand(record:String(text.dropFirst()))
            guard command == .hangup || command == .cancelConfirmation || (!busy && !active && !ready && !hearing)
            else {return true}
            draft = ""
            let message = try controls.receive(command,session:self)
            status = message
            displayReply = Reply(text:message)
        } catch {status = "Check the session command and its arguments."}
        return true
    }
    func submitDraft() {
        let received = ContinuousClock.now
        let next = draft.trimmingCharacters(in:.whitespacesAndNewlines)
        guard !next.isEmpty, !handleControl(next) else {return}
        controls.cancel()
        if busy, modernAgent?.isRunning == true {
            switch Conversation.phrase(next) {
            case "stop","stop glide","cancel":
                draft = "";stop();return
            case "new conversation","forget this conversation","clear conversation":
                draft = "";newConversation();return
            default:break
            }
        }
        let turn = interrupted ?? modelTurn()
        voice.restart()
        if usesModernAgent {
            if answerLocally(next, spoken: false) { draft = ""; return }
            submitToModernAgent(next, spoken: false, received: received)
            draft = ""
            return
        }
        if continueFinder(next,spoken:false) || steer(next,from:turn,spoken:false) {
            if active {draft = ""}
            return
        }
        if answerLocally(next, spoken:false) {
            draft = ""
            return
        }
        changeTask()
        goal = next
        begin()
        if active {draft = ""}
    }
    func changeTask() {
        endTask("Stopped. Changes already made remain. Type or speak a new task.")
        goal = ""
    }
    func resetScope() {
        newConversation("Scope changed. Review the next request.")
    }
    func stop(_ message:String = "Stopped. Check any changes already made.") {
        controls.cancel()
        focusCapture.cancel()
        voice.stop()
        warmUp.rearm()
        pointed = nil
        lastReading = nil
        endTask(message)
    }
    @Published private(set) var recoverableRequest:String?
    private func endTask(_ message:String,updating:Bool = false) {
        recoverableRequest = nil
        admission.interrupt()
        liveDesktop.stop()
        endFeedback()
        if modernAgent?.isRunning == true {
            modernAgent?.stop(reason: message)
        }
        windowGrant = nil
        marker.hide()
        observation.stop()
        followingPoint = nil
        finderReference = nil
        shortcutReview = nil
        destinationReview = nil
        editingForm = nil
        changedToggles.removeAll()
        modelEdits.removeAll()
        modelScope = nil
        interrupted = nil
        reviewCorrection = false
        observationRefreshes = 0
        stabilizeEditor = false
        retirePictures()
        webReview = nil
        webTrace = nil
        inputReview = nil
        reading = nil
        workspaceRequest = ""
        resolvedLiteral = false
        reviewWatch?.cancel()
        reviewWatch = nil
        if let pointerMonitor {NSEvent.removeMonitor(pointerMonitor); self.pointerMonitor = nil}
        spokenTurn = false
        recalledInput = false
        if executing {settleUntil = .now.advanced(by:.milliseconds(250))}
        submissions.retire()
        proposedSubmission = nil
        generation = UUID()
        reviewID = UUID()
        work?.cancel()
        runningInput?.release()
        runningInput = nil
        work = nil
        active = false
        busy = false
        ready = false
        screen = nil
        decision = nil
        note = nil
        windows = []
        previous = ""
        chain = nil
        progress = ""
        proposal = ""
        payload = ""
        status = message
    }
    private func archiveFailure(_ error:Error) {
        archiveIssue = (error as? Problem)?.errorDescription ?? "Saved history couldn’t be updated. The current conversation is in memory only."
    }

    private func forgetArchive() {
        awaitingRestore = false
        savedCheckpoint = nil
        do {
            try archive?.clear()
            archiveIssue = ""
        } catch {
            archiveFailure(error)
            status = "Local memory cleared. Couldn’t clear the saved copy."
        }
    }

    func setRetention(_ period:ConversationArchive.Retention) {
        guard let archive,!active,!busy,period != retention else {return}
        do {
            expireHistory()
            try archive.configure(period)
            retention = period
            savedCheckpoint = nil
            if period == .session {
                awaitingRestore = false
                archiveIssue = ""
            } else if !awaitingRestore {
                try conversation.expire(period)
                saveHistory()
            }
        } catch {
            retention = archive.retention
            if retention == .session {awaitingRestore = false}
            archiveFailure(error)
        }
    }

    private func saveHistory() {
        guard let archive, retention != .session, !awaitingRestore, archiveIssue.isEmpty,
              !memoryScope.isEmpty, memoryScope == historyScope, conversation.history.checkpoint != savedCheckpoint else {return}
        do {
            if usesModernAgent, let host = modernAgent?.memoryHost {
                try archive.save(conversation, scope: memoryScope, host: host)
            } else {
                try archive.save(conversation,scope:memoryScope)
            }
            savedCheckpoint = conversation.history.checkpoint
        } catch {archiveFailure(error)}
    }

    func expireHistory() {
        guard retention != .session, !awaitingRestore else {return}
        do {if try conversation.expire(retention) {saveHistory()}}
        catch {archiveFailure(error)}
    }

    private func enterHistoryScope(_ scope:[String]) {
        if memoryScope != scope {
            if !memoryScope.isEmpty {forgetArchive()}
            conversation = Conversation()
            shareConversation = false
            allowedApps = nil
            lastVerified = nil
            memoryScope = scope
        }
        if awaitingRestore,let archive {
            awaitingRestore = false
            do {
                let previous: Conversation?
                if usesModernAgent, let host = modernAgent?.memoryHost {
                    previous = try archive.restore(scope: memoryScope, into: host)
                } else {
                    previous = try archive.restore(scope: memoryScope)
                }
                archiveIssue = ""
                if let restored = previous {
                    conversation = restored
                    savedCheckpoint = restored.history.checkpoint
                }
            } catch {archiveFailure(error)}
        }
        expireHistory()
    }

    func newConversation(_ message:String = "Conversation cleared.") {
        controls.reset()
        modernAgent?.reset()
        modernAgent = nil
        stop(message)
        draft = ""
        allowedApps = nil
        shareConversation = false
        lastVerified = nil
        forgetArchive()
        memoryScope = []
        conversation = Conversation()
        goal = ""
        history = []
    }
    func clear() {
        newConversation("Choose apps and describe your next task.")
        goal = ""; draft = ""; history = []; route.key = ""; apps = []
    }
    func perform(_ operation:@escaping @MainActor () async throws -> Void) {
        guard !busy else {return}
        busy = true
        let id = generation
        work = Task {
            guard id == generation else { return }
            defer { if self.generation == id { self.busy = false } }
            do {
                do { try await operation() }
                catch is AgentPicture.ContentChanged {
                    try Task.checkCancellation()
                    guard self.generation == id else {return}
                    try await self.refreshPicture()
                }
            }
            catch let clarification as FinderReveal.NeedsOrder {
                guard self.generation == id else {return}
                let reference = self.finderReference
                self.answer(clarification.localizedDescription,remember:false)
                self.finderReference = reference?.renewed()
            }
            catch {
                if self.generation == id {
                    let detail = (error as? OverlayBlock)?.errorDescription ?? (error as? WindowLookupTimeout)?.errorDescription ?? (error as? InspectionTimeout)?.errorDescription ?? (error as? Problem)?.errorDescription
                    if let detail, !(error is InspectionTimeout) {
                        self.finish(detail,remember:false)
                        return
                    }
                    let target = "the current window"
                    let uncertain = self.executing || !self.history.isEmpty
                    self.debugLog.describe("Stopped during "+self.currentAction+" ("+String(describing:type(of:error))+")")
                    let message:String
                    if error is InspectionTimeout {
                        message = "I couldn’t get an updated view of "+target+". Bring it to the front."
                    } else if let network = error as? URLError, network.code == .notConnectedToInternet {
                        message = "Your Mac is offline. Reconnect to continue."
                    } else if error is CancellationError {
                        message = "I lost track of "+target+". Bring it to the front."
                    } else {
                        message = "I stopped while working with "+target+"."
                    }
                    let request = self.goal
                    self.finish(message + (uncertain ? " Check the last change before continuing." : ""),remember:false)
                    if !uncertain, self.draft.isEmpty, !request.isEmpty {self.recoverableRequest = request}
                }
            }
        }
    }

    // MARK: - Voice input and replies

    func listen() {
        focusCapture.cancel()
        if voice.enabled {
            voice.stop()
            spokenTurn = false
            if !active {status = "Voice off"}
        } else {
            guard prefs.autoTarget || !prefs.trusted.isEmpty else {status = "Choose trusted apps before starting voice.";return}
            if usesOpenAIVoice {
                let key = voiceKey.trimmingCharacters(in:.whitespacesAndNewlines)
                guard !key.isEmpty, !key.contains(where: { $0.isWhitespace }) else {
                    status = "Enter an OpenAI key in Screen & voice in Glide Settings."
                    return
                }
                startedWithOpenAI = true
                voice.startOpenAI(key:key)
            } else {
                startedWithOpenAI = false
                voice.start()
            }
            AcknowledgementSound.prepare()
            warmConnection()
        }
    }

    private func answerLocally(_ words:String, spoken:Bool) -> Bool {
        guard let text = Conversation.socialReply(words) else {return false}
        focusCapture.cancel()
        if !active && !busy {status = text}
        displayReply = Reply(text:text)
        if spoken {voice.say(text)}
        return true
    }

    private func heard(_ words:String) {
        let received = ContinuousClock.now
        let shot = preview
        let choice = speechPreview.prepared
        let turn = interrupted ?? modelTurn()
        clearPreview()
        if answerLocally(words, spoken:true) {return}
        switch GlideSpokenCommand(words) {
        case .stopListening:
            voice.stop()
            spokenTurn = false
            if !active {status = "Voice off"}
        case .cancel:
            stop()
        case .newConversation:
            newConversation()
        case .confirmation:
            if active {voice.say("Use the button to confirm.")}
            else {voice.say("What would you like me to do?")}
        case .request:
            if usesModernAgent {
                submitToModernAgent(words, spoken: true, received: received)
                return
            }
            if continueFinder(words,spoken:true) || steer(words,from:turn,spoken:true) {return}
            changeTask()
            spokenTurn = true
            goal = words
            begin(prefetched:shot,choice:choice)
            if !active {spokenTurn = false; voice.say(status)}
            else {playAcknowledgement()}
        }
    }

    private func answer(_ message:String,remember:Bool = true,reading:String? = nil,bounds:CGRect? = nil) {
        let reply = message
        finish(reply,remember:remember,reading:reading)
        if Reply.fits(reply) {displayReply = Reply(text:reply,bounds:bounds)}
    }

    private func finish(_ message:String,remember:Bool = true,reading:String? = nil) {
        let speak = spokenTurn
        if remember { _ = conversation.remember(goal,message,reading:reading) }
        saveHistory()
        endTask(message)
        if speak {voice.say(message)}
    }

    private func activateTask() {
        taskStarted = Date()
        approval = prefs.mode
        allowed = prefs.allowed
        active = true
        let owner = generation
        if !CommandLine.arguments.contains("--test") || CommandLine.arguments.contains("--input-replay") {
            pointerMonitor = NSEvent.addGlobalMonitorForEvents(matching:[.leftMouseDown,.rightMouseDown,.otherMouseDown,.scrollWheel,.keyDown]) { [weak self] event in
                guard let self, self.generation == owner,
                      event.cgEvent?.getIntegerValueField(.eventSourceUserData) != VirtualInput.tag else {return}
                if event.type == .keyDown && event.keyCode == 53 {
                    self.manualTakeover()
                    return
                }
                if let agent = self.modernAgent, agent.isRunning {
                    agent.recordPhysicalUserActivity()
                    return
                }
                self.manualTakeover()
            }
        }
    }
    private func continueFinder(_ words:String,spoken:Bool) -> Bool {
        guard let reference = finderReference,let request = reference.revised(words) else {return false}
        changeTask()
        guard reference.valid(for:prefs) else {
            status = "Please repeat the full Finder search."
            if spoken {voice.say(status)}
            return true
        }
        goal = request
        spokenTurn = spoken
        begin(recalledFinder:true)
        return true
    }

    private func runShortcut(_ shortcut:MacSystemAction,_ binding:SymbolicKey.Binding?) {
        shortcutReview = nil
        proposal = ""
        status = shortcut.progress
        perform { [self] in
            let message = try await admission.withLease {
                guard self.prefs.autoTarget, self.prefs.symbolicHotKeys, self.approval == self.prefs.mode else {
                    throw Problem("Settings changed. Start again.")
                }
                self.executing = true
                defer {self.executing = false}
                return try await shortcut.run(expected:binding) {
                    self.prefs.autoTarget && self.prefs.symbolicHotKeys && self.approval == self.prefs.mode
                }
            }
            try Task.checkCancellation()
            let reference = finderReference
            finish(message,remember:false)
            finderReference = reference?.renewed()
        }
    }

    private func resolveWebsite(_ name:String,using selected:TaskRoute) {
        ready = false
        destinationReview = nil
        payload = ""
        status = "Identifying the website · "+selected.host
        perform { [self] in
            let answer = try await destinationPredictor(name,selected)
            try Task.checkCancellation()
            guard prefs.autoTarget, approval == prefs.mode else {throw Problem("Settings changed. Start again.")}
            let result = WebRequest.destination(for:name,answer:answer)
            if !result.review && approval == .full {
                try await navigate(result.request)
            } else {reviewWebsite(result.request)}
        }
    }

    private func reviewWebsite(_ web:WebRequest) {
        webReview = web
        reviewID = UUID()
        proposal = web.review
        status = "Review the browser request."
        if spokenTurn {voice.say(status)}
    }

    private func startWeb(_ web:WebRequest,requireReview:Bool = false) {
        pointed = nil
        history = []
        activateTask()
        if !requireReview && approval == .full {openWeb(web)}
        else {reviewWebsite(web)}
    }

    private func openWeb(_ request:WebRequest) {
        webReview = nil
        proposal = ""
        let trace = webTrace ?? SearchTrace()
        webTrace = nil
        perform { [self] in try await navigate(request,trace:trace) }
    }

    private func navigate(_ request:WebRequest,trace:SearchTrace = SearchTrace()) async throws {
        let message = try await admission.withLease {
            guard self.prefs.autoTarget, self.approval == self.prefs.mode else {throw Problem("Settings changed. Start again.")}
            let browser = self.webBrowser ?? MacWebBrowser(preferred:self.targeting.foreground)
            self.executing = true
            defer {self.executing = false}
            return try await request.run(in:browser,trace:trace) { self.status = $0 }
        }
        try Task.checkCancellation()
        finish(message,remember:false)
    }

    // MARK: - Route a new task

    func begin(prefetched:SpeechPreview? = nil,choice:SpeechPreview.Prepared? = nil,recalledFinder:Bool = false) {
        guard !busy, !active else {return}
        finderReference = nil
        var preparingWindow = false
        defer {if !preparingWindow {focusCapture.cancel()}}
        guard SubmissionFence.fits(goal) else {status = "Shorten the request to 8,192 UTF-8 bytes or fewer.";return}
        guard !goal.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty,
              usesModernAgent || TaskGrounding.balancedQuotes(goal) else {status = "Enter a request and check the quotation marks.";return}
        if answerLocally(goal, spoken:spokenTurn) {return}
        if spokenTurn && LocalActionGate.needsRestatement(goal) {
            status = "Please repeat the corrected command on its own."
            return
        }
        if [.duplex,.chatStream].contains(route.provider) && !route.apple &&
            (!prefs.autoTarget || route.streamingURL == nil || route.model.isEmpty || route.key.contains(where:{$0.isNewline})) {
            status = "Enable Auto and enter a streaming URL and model ID."
            return
        }
        if route.planSession != nil && (!prefs.autoTarget || !route.desktopEngine || route.apple || route.provider != .openai) {
            status = "Enable Auto and select ChatGPT for desktop planning."
            return
        }
        if usesModernAgent {
            submitToModernAgent(goal, spoken: spokenTurn)
            return
        }
        do {
            if prefs.autoTarget, let shortcut = try MacSystemAction.parse(goal) {
                guard prefs.symbolicHotKeys else {throw Problem("Enable macOS system shortcuts in Glide’s approval settings.")}
                let binding = try shortcut.binding()
                pointed = nil
                history = []
                activateTask()
                if case .reveal(let target) = shortcut {
                    finderReference = FinderReference(target,policy:approval)
                }
                if approval == .full && !recalledFinder {runShortcut(shortcut,binding)}
                else {
                    shortcutReview = (shortcut,binding)
                    reviewID = UUID()
                    proposal = shortcut.review
                    status = "Review the macOS action."
                    if spokenTurn {voice.say(status)}
                }
                return
            }
        } catch {status = error.localizedDescription;return}
        if prefs.autoTarget, let web = WebRequest.parse(goal) {
            startWeb(web)
            return
        }
        if prefs.autoTarget, let site = SearchPlan.service(goal) {
            pointed = nil
            history = []
            activateTask()
            let input = goal
            let trace = SearchTrace()
            trace.event("interpreting search locally")
            status = "Planning the search…"
            perform { [self] in
                let plan = try? await SearchPlan.interpret(input,site:site)
                try Task.checkCancellation()
                guard let plan else {
                    trace.event("clarification required")
                    finish("What should I search for, and should I open a result?",remember:false)
                    return
                }
                trace.event(plan.openVideo ? "inferred search and open" : "inferred search only")
                guard prefs.autoTarget, approval == prefs.mode else {throw Problem("Settings changed. Start again.")}
                if approval == .full, plan.openVideo,
                   TaskGrounding.match(input,#"\b(?:and|then|or|except|without|instead|but)\b"#) == nil {
                    try await navigate(plan,trace:trace)
                } else {
                    webTrace = trace
                    reviewWebsite(plan)
                }
            }
            return
        }
        let target:AutoTarget.Target?
        let scopes:[InputScope]?
        do {
            scopes = try InputScope.sequence(goal)
            workspaceRequest = goal
            let phrase = Conversation.phrase(goal)
            let pointing = ["click it","click that","press it","press that","select it","turn it on","turn that on","turn it off","turn that off","check it","uncheck it"]
            if pointing.contains(phrase) {
                guard let point = pointed, point.until > .now else {
                    throw Problem("Which control? Say its name or ask me to point to it first.")
                }
                followingPoint = point.control
            }
            pointed = nil
            let mentioned = prefs.autoTarget ? try Workspace.mentionedApps(goal) : []
            let scoped = TaskGrounding.match(goal,#"^(?:please )?in (.+?) window ["“]([^"”]+)["”],?\s+(.+)$"#)
            if let scopes {
                let running = NSWorkspace.shared.runningApplications
                var ids:[String] = []
                for part in scopes {
                    guard let id = try part.application(in:running).bundleIdentifier,
                          prefs.autoTarget || prefs.trusted.contains(id) else {throw Problem("Check trusted apps for this sequence.")}
                    if !ids.contains(id) {ids.append(id)}
                }
                taskApps = ids
                target = nil
            } else if prefs.autoTarget, let scoped {
                guard let match = mentioned.first(where:{$0.localizedName?.caseInsensitiveCompare(scoped[0]) == .orderedSame}),
                      let id = match.bundleIdentifier else {throw Problem("Open "+scoped[0]+" first.")}
                taskApps = [id]
                target = nil
                goal = scoped[2]
            } else if prefs.autoTarget && (mentioned.count > 1 || (!mentioned.isEmpty &&
                        goal.range(of:#"^(?:please )?(?:copy|take|transfer|put|show me|where|point|find|enter|type)\b"#,options:[.regularExpression,.caseInsensitive]) != nil)) {
                taskApps = mentioned.compactMap(\.bundleIdentifier)
                target = nil
            } else {
                target = prefs.autoTarget ? try targeting.resolve(goal) : nil
                taskApps = target.map {[$0.id]} ?? prefs.trusted
            }
            if let target {goal = target.instruction}
            note = target?.id == "com.apple.Notes" ? try NotesAction(goal) : nil
            if note != nil && target?.url.resolvingSymlinksInPath().path != "/System/Applications/Notes.app" {
                throw Problem("Open the system copy of Apple Notes.")
            }
        } catch let miss as AutoTarget.UnresolvedOpen {
            let name = miss.name
            if let address = TaskGrounding.match(name,#"^(?:https://)?([^/]+)/?$"#),
               let host = WebRequest.domain(address[0]) {
                startWeb(WebRequest(site:.website(host),query:"",openVideo:false),requireReview:true)
            } else if WebRequest.candidate(name) {
                pointed = nil
                history = []
                activateTask()
                if route.apple {resolveWebsite(name,using:route)}
                else {
                    destinationReview = (name,route)
                    payload = name
                    reviewID = UUID()
                    ready = true
                    status = "Share this name with "+route.host+" to identify the website?"
                }
            } else {status = "Couldn’t find "+name+". Try a website address or a more specific app name."}
            return
        } catch {status = error.localizedDescription;return}
        let launchOnly = target?.launch == true && goal.isEmpty
        if !launchOnly && !AXIsProcessTrusted() {status = "Glide needs Accessibility to continue.";accessRequest = UUID();return}
        apps = taskApps.compactMap { key in
            let matches = NSRunningApplication.runningApplications(withBundleIdentifier:key)
            return matches.count == 1 ? matches.first : nil
        }
        guard target != nil || (!apps.isEmpty && apps.count == taskApps.count && apps.count <= 6) else {
            status = "Open the requested apps or use Auto.";return
        }
        if prefs.autoTarget, let previous = lastReading, previous.until > .now,
           let destination = TaskGrounding.match(goal,#"^(?:please )?(?:put|enter|copy|type) (?:that|it|that amount|that number|that value) (?:in|into|to) (.+?)[.!]?$"#)?.first {
            var field = destination
            for app in apps {
                guard let name = app.localizedName else {continue}
                field = field.replacingOccurrences(of:"(?i) (?:in|on|into) "+NSRegularExpression.escapedPattern(for:name)+"$",with:"",options:.regularExpression)
            }
            if !apps.contains(previous.value.source.owner) && !apps.isEmpty {
                reading = previous.value
                goal = "Put that in "+field
            }
        }
        lastReading = nil
        enterHistoryScope(historyScope)
        conversation.source = spokenTurn ? .spoken : .typed
        // A local history question does not depend on provider availability.
        // Keep the same app and model scope checks as a normal desktop task.
        if target?.launch != true, scopes == nil, note == nil, followingPoint == nil {
            var local = conversation
            let answer:String?
            if let fact = local.fact(goal) {answer = fact}
            else if case .answer(let reply) = local.followUp(goal) {answer = reply}
            else {answer = nil}
            if let answer {
                activateTask()
                perform { [self] in
                    try Task.checkCancellation()
                    conversation = local
                    self.answer(answer,remember:false)
                }
                return
            }
        }
        let input:InputBatch?
        do {input = scopes != nil || launchOnly || note != nil || followingPoint != nil ? nil : try InputBatch.parse(goal)}
        catch {status = error.localizedDescription;return}
        if !launchOnly && note == nil && input == nil && scopes == nil && !route.apple {
            guard (try? Proposal.endpoint(route.address,local:route.provider.local)) != nil,
                  !route.model.isEmpty, route.provider.local || !route.key.isEmpty else {
                status = "Check the endpoint, model ID and key.";return
            }
        }
        do {
            switch try WorkflowCommand.resolve(goal,preferences:prefs,last:lastVerified,spoken:spokenTurn,apps:taskApps) {
            case .message(let text):
                status = text
                if !spokenTurn {draft = ""}
                return
            case .run(let plan): chain = plan
            case nil: chain = input == nil && scopes == nil ? try TaskChain.parse(goal) : nil
            }
        }
        catch {status = error.localizedDescription; return}
        activateTask()
        status = "Reading the current window…"
        history = []
        calls = 0
        recent = []
        literal = TaskGrounding.clauses(goal)
        if let note {
            reviewID = UUID()
            proposal = "Apple Notes · New note or current blank draft\n"+(note.text.isEmpty ? "Blank note" : note.text)
            status = "Review before creating a new note."
            if spokenTurn {voice.say(status)}
            return
        }
        preparingWindow = true
        if taskApps.count != 1 || !prefs.trusted.contains(taskApps[0]) || target?.launch == true || input != nil {
            focusCapture.cancel()
        }
        let request = generation
        perform { [self] in
            defer {if generation == request {focusCapture.cancel()}}
            if let target, target.launch {
                status = "Opening "+target.name+"…"
                let app = try await admission.withLease {
                    try Task.checkCancellation()
                    return try await NSWorkspace.shared.openApplication(at:target.url,configuration:.init())
                }
                try Task.checkCancellation()
                guard app.bundleIdentifier == target.id, !app.isTerminated else {throw Problem("Couldn’t confirm the requested app.")}
                apps = [app]
                if launchOnly {
                    finish("Opened "+target.name,remember:false)
                    return
                }
                for _ in 0..<25 {
                    if (try? DesktopWindow(app)) != nil {break}
                    try await Task.sleep(for:.milliseconds(120))
                }
            } else if let target {
                guard let running = target.running, !running.isTerminated else {throw Problem("The foreground app closed.")}
                apps = [running]
            }
            if let deadline = settleUntil {
                try await admission.withLease {
                    try await Task.sleep(until:deadline,clock:.continuous)
                }
                try Task.checkCancellation()
                settleUntil = nil
            }
            // Conversation-only turns do not need to inspect the screen.
            if let answer = conversation.fact(goal) {
                self.answer(answer,remember:false)
                return
            }
            if let followUp = conversation.followUp(goal) {
                switch followUp {
                case .answer(let reply): self.answer(reply,remember:false)
                case .reading(let reply,let value): self.answer(reply,reading:value)
                case .lookup(let label):
                    let current = try await initialRead {try TaskScreen(Workspace.select(apps,for:workspaceRequest))}
                    if !current.partial, let value = try TaskGrounding.number(label,lines:current.staticLines) {
                        self.answer(label+" · "+value,reading:value)
                    } else {
                        finish("Which number did you mean? Say its label.",remember:false)
                    }
                }
                return
            }
            if let answer = conversation.recall(goal) {
                let value = conversation.turns.last(where:{$0.response == answer})?.reading
                self.answer(answer,reading:value)
                return
            }
            if let prior = followingPoint {
                guard apps.contains(prior.owner.owner), prior.document == .current(prior.owner), try prior.owner.title() == prior.title,
                      prior.owner.visible(prior.node) else {throw Problem("The control I pointed to is no longer visible.")}
                windows = [prior.owner]
                let snapshot = try TaskScreen(windows)
                let action = Conversation.phrase(goal)
                let verb = action.hasSuffix(" on") || action == "check it" ? "check" :
                    (action.hasSuffix(" off") || action == "uncheck it" ? "uncheck" : prior.verb)
                guard verb != "fill", let i = snapshot.controls.firstIndex(where:{
                    $0.verb == prior.verb && $0.verb == verb && $0.label == prior.label && CFEqual($0.node,prior.node)
                }) else {throw Problem("That control has changed or is already in the requested state.")}
                screen = snapshot
                resolvedLiteral = true
                try await offer(NextMove(target:i+1,text:""),requireReview:true)
                return
            }
            if input != nil || scopes != nil {
                let pending:WindowSequence
                if let scopes {
                    pending = try WindowSequence(scopes.map {try $0.resolve(in:apps)})
                } else if let input, apps.count == 1, let app = apps.first {
                    let selection = workspaceRequest.range(of:#"^(?:please )?in .+? window ["“]"#,options:[.regularExpression,.caseInsensitive]) == nil ? "" : workspaceRequest
                    let selected = try await initialRead {try Workspace.select([app],for:selection)}
                    guard selected.count == 1, let window = selected.first else {throw Problem("Choose one window.")}
                    pending = try WindowSequence([(window,input)])
                } else {throw Problem("Name an app for each part of the sequence.")}
                windows = pending.targets
                inputReview = pending
                reviewID = UUID()
                proposal = pending.review
                status = scopes == nil ? "Run in "+(apps.first?.localizedName ?? "this window")+"?" : "Run across these windows?"
                if spokenTurn {voice.say(status)}
                return
            }
            let selected = try await initialRead {try selectWindows(apps,workspaceRequest)}
            let shot = prefetched.flatMap { candidate in
                candidate.matches(taskApps,apps) && candidate.windows.count == selected.count &&
                zip(candidate.windows,selected).allSatisfy {CFEqual($0.window,$1.window) && $0.pinnedTitle == $1.pinnedTitle} ? candidate : nil
            }
            windows = shot?.windows ?? selected
            if windows.count > 1 {
                progress = windows.compactMap {try? $0.title()}.joined(separator:"  →  ")
            }
            if spokenTurn && chain == nil && windows.count == 1 && reading == nil && followingPoint == nil {
                let state:TaskScreen
                if let shot {state = shot.state}
                else {state = try await initialRead {try TaskScreen(windows)}}
                let scope = prefs.trusted
                if let (move,reused,review) = try await state.selection(goal,preview:shot,prepared:choice,route:route) {
                    try Task.checkCancellation()
                    guard scope == prefs.trusted else {throw CancellationError()}
                    screen = state
                    resolvedLiteral = true
                    if reused {preparedHits += 1}
                    if shot != nil {previewHits += 1}
                    try await offer(move,requireReview:review)
                    return
                }
                if shot == nil {
                    try await observe(fresh:state)
                    return
                }
            }
            let first = try await initialRead {try TaskScreen(windows)}
            try await observe(fresh:first)
        }
    }

    var selectWindows: ([NSRunningApplication],String) throws -> [DesktopWindow] = Workspace.select

    // A busy app may still be restoring its windows. Only retry synchronous
    // discovery, never the action, model request or enclosing task.
    private func initialRead<T>(_ read:() throws -> T) async throws -> T {
        let turn = generation
        let scope = historyScope
        let instruction = goal
        do {return try read()}
        catch is WindowLookupTimeout {
            try await Task.sleep(for:.milliseconds(150))
            try Task.checkCancellation()
            guard active, generation == turn, historyScope == scope, goal == instruction,
                  approval == prefs.mode, allowed == prefs.allowed else {
                throw Problem("Task changed while waiting for the app.")
            }
            return try read()
        }
    }

    private var availableKeys:[String] {
        guard windows.count == 1, history.isEmpty, !TaskGrounding.readOnly(goal) else {return []}
        return screen?.keypadLabels ?? []
    }

    private func preparePayload(_ state:TaskScreen) throws {
        let verified = try verifyEdits(state)
        let blocked = Set(state.controls.enumerated().compactMap { blockedAction($0.element) ? $0.offset+1 : nil })
        let observed = state.modelObservation(excluding:blocked)
        payload = TaskContext(goal:goal,history:Array(history.suffix(6)),previous:previous,current:observed,conversation:route.apple || shareConversation ? conversation.context : "",verified:verified,sequenceAvailable:!availableKeys.isEmpty).prompt
    }

    private func capturePicture(for state:TaskScreen) async throws {
        if windows.count > 1 && !prefs.autoTarget {
            let named = try Workspace.mentionedApps(workspaceRequest.isEmpty ? goal : workspaceRequest)
            guard windows.allSatisfy({$0.pinnedTitle != nil && named.contains($0.owner)}) else {
                throw Problem("Name each app and window title to share multiple images, or use Auto.")
            }
        }
        status = windows.count == 1 ? "Preparing a window image for review…" : "Preparing images of all selected windows…"
        let scope = historyScope
        let instruction = goal
        let epoch = pictures.generation
        let started = CMClockGetTime(CMClockGetHostTimeClock())
        let captured = try await PictureReview.capture(windows,route:route,warmup:focusCapture,
                                                       stabilizeEditor:stabilizeEditor)
        try Task.checkCancellation()
        guard scope == historyScope, instruction == goal, captured.route == route else {throw Problem("Model changed. Start again.")}
        pictureSerial += 1
        guard epoch == pictures.generation, let ticket = pictures.admit(serial:pictureSerial,at:started) else {
            throw Problem("The window capture expired. Try again.")
        }
        pictureTicket = ticket
        pictureInstruction = instruction
        pictureScope = scope
        picture = captured
        guard try state.sameView(as:TaskScreen(windows)) else {throw AgentPicture.ContentChanged()}
    }

    // An observation may expire during sharing, inference or review. Never replay
    // input or send the replacement picture with an earlier approval.
    private func refreshPicture() async throws {
        guard active, !executing, !hearing, let old = picture, old.route == route,
              old.deadline > .now, pictureScope == historyScope, approval == prefs.mode,
              allowed == prefs.allowed, !windows.isEmpty,
              reading == nil, chain == nil, calls < 15 else {
            throw Problem("The window or settings changed. Start again.")
        }
        try requireCurrentPicture()
        try invalidateObservation()
        stabilizeEditor = true
        retirePictures()
        let state = try TaskScreen(windows)
        do { try await capturePicture(for:state) }
        catch is AgentPicture.ContentChanged {throw Problem("The window changed again while capturing. Wait for it to settle.")}
        guard let fresh = picture, old.matches(fresh), approval == prefs.mode, allowed == prefs.allowed else {
            throw Problem("The target window changed. Check the app before continuing.")
        }
        try adoptObservation(state)
        ready = true
        watchReview()
        status = "The view changed. Review the new image before sharing it with "+route.host+"."
        if spokenTurn {voice.say("The view changed. Review the new image in Glide.")}
    }

    private func invalidateObservation() throws {
        windowGrant = nil
        guard observationRefreshes < 2 else {throw Problem("The window keeps changing. Wait for it to settle and try again.")}
        observationRefreshes += 1
        marker.hide()
        reviewWatch?.cancel()
        observation.stop()
        reviewID = UUID()
        ready = false
        decision = nil
        proposal = ""
        payload = ""
        submissions.retire()
        proposedSubmission = nil
    }

    private func adoptObservation(_ state:TaskScreen) throws {
        if let screen {
            for control in state.controls where control.verb == "check" || control.verb == "uncheck" {
                let opposite = control.verb == "check" ? "uncheck" : "check"
                if screen.controls.contains(where:{
                    $0.owner === control.owner && $0.title == control.title &&
                    $0.label == control.label && $0.verb == opposite
                }) {changedToggles.append(control)}
            }
        }
        screen = state
        try preparePayload(state)
        reviewCorrection = true
    }

    // Only replace an observation before issuing input. Never retry a write.
    private func refreshIfStale(_ fresh:TaskScreen) async throws -> Bool {
        guard let screen else {throw Problem("No active observation.")}
        let refresh = try GlideExecutionPolicy.refresh(sameView: screen.sameView(as:fresh),
            active: active, executing: executing, hearing: hearing,
            hasImage: picture != nil || sendsPictures, localSystem: route.apple,
            sameScope: modelScope == historyScope, sameAuthorization: approval == prefs.mode && allowed == prefs.allowed,
            inSequence: reading != nil || chain != nil, calls: calls, partial: fresh.partial,
            editsMatch: { try verifyEdits(fresh).count == modelEdits.count })
        guard refresh != .unchanged else {return false}
        try invalidateObservation()
        try adoptObservation(fresh)
        if refresh == .replan {
            try await ask()
        } else {
            // A refreshed context needs fresh consent, even with remembered sharing.
            ready = true
            watchReview()
            status = "The window changed. Review the updated request before sharing."
            if spokenTurn {voice.say(status)}
        }
        return true
    }

    // MARK: - Single-window observation

    private func observe(fresh:TaskScreen? = nil) async throws {
        try Task.checkCancellation()
        guard chain != nil || (history.count < 12 && calls < 15) else { throw Problem("Step limit reached. Review the result.") }
        let state = try fresh ?? TaskScreen(windows)
        screen = state
        if history.isEmpty, chain == nil, !reviewCorrection {
            if route.apple, windows.count == 1, let composer = state.composer,
               let intent = ConversationIntent(goal: goal, header: composer.title.label, windowTitle: composer.field.title) {
                try await offer(NextMove(target: composer.index, text: intent.body), requireReview: true)
                reviewedComposer = composer
                proposal = "Send to " + intent.header + "\n" + intent.body
                status = "Send this message?"
                return
            }
            if let reading, let label = TaskGrounding.match(goal,#"^Put that in (.+)$"#)?.first {
                try reading.check()
                let ids = state.controls.indices.filter {i in
                    let c = state.controls[i]
                    return c.verb == "fill" && c.label.caseInsensitiveCompare(label) == .orderedSame
                }
                guard ids.count == 1, let i = ids.first, state.uniqueLabel(label,verb:"fill") else {
                    throw Problem("I need one empty field named "+label+".")
                }
                try await offer(NextMove(target:i+1,text:reading.text),requireReview:true)
                return
            }
            if let (value,move) = try Workspace.transfer(goal,windows:windows,screen:state) {
                reading = value
                try await offer(move,requireReview:true)
                return
            }
            if var label = TaskGrounding.match(goal,#"^(?:please )?(?:where is|where’s|where's|show me|point (?:to|at)|find) (?:the )?(.+?)(?: button)?[?.!]?$"#)?.first {
                if apps.count == 1, let app = apps.first?.localizedName {
                    label = label.replacingOccurrences(of:"(?i) in "+NSRegularExpression.escapedPattern(for:app)+"$",with:"",options:.regularExpression)
                }
                let matches = state.controls.filter { $0.label.caseInsensitiveCompare(label) == .orderedSame }
                if matches.count == 1, let c = matches.first, state.uniqueLabel(c.label,verb:c.verb) {
                    try await c.owner.reveal()
                    guard c.owner.visible(c.node) else {throw Problem("I found "+c.label+", but it’s covered.")}
                    answer("Here’s "+c.label+" in "+c.title+".",remember:false,bounds:c.owner.bounds(of:c.node))
                    pointed = (c,.now.advanced(by:.seconds(45)))
                    marker.show(c,duration:.seconds(5))
                    return
                }
                guard matches.isEmpty, windows.count == 1, let window = windows.first else {
                    throw Problem("Give me the window and exact label so I can point to one place.")
                }
                status = "Looking for “"+label+"”…"
                let picture = LocalPicture()
                defer {withExtendedLifetime(picture) {}}
                let area = try await picture.locate(label,in:window,warmup:focusCapture)
                try Task.checkCancellation()
                answer("Here’s "+label+".",remember:false,bounds:area)
                marker.show(area,duration:.seconds(5))
                return
            }
        }
        if history.isEmpty, !reviewCorrection, windows.count == 1, let source = windows.first,
           let document = state.documentEditor(in:source),
           let label = TaskGrounding.match(goal,#"^(?:what is|what['’]s) (?:the )?([^?]+?)[?.!]?$"#)?.first,
           let bound = try? Workspace.read(label,from:source,identity:state.documentIdentity(in:source),document:document),
           bound.text.range(of:#"^[$€£]?[0-9]+(?:\.[0-9]+)?$"#,options:.regularExpression) != nil {
            let value = bound.text
            lastReading = (bound,.now.advanced(by:.seconds(60)))
            self.answer(label+" · "+value,reading:value)
            return
        }
        if history.isEmpty, !reviewCorrection, !state.partial,
           let answer = try TaskGrounding.answer(goal, lines:state.staticLines, apps:apps.compactMap(\.localizedName),context:state.current) {
            let value = TaskGrounding.match(answer,#"^.+ · ([$€£]?[0-9]+(?:\.[0-9]+)?)$"#)?.first
            if let value, windows.count == 1, let source = windows.first,
               let label = answer.components(separatedBy:" · ").first,
               let bound = try? Workspace.read(label,from:source,identity:state.documentIdentity(in:source)), bound.text == value {
                lastReading = (bound,.now.advanced(by:.seconds(60)))
            }
            self.answer(answer,reading:value)
            return
        }
        if var plan = chain {
            payload = state.current
            while plan.index < plan.steps.count {
                try Task.checkCancellation()
                progress = plan.progress
                if let move = try plan.next(state) {
                    chain = plan
                    try await offer(move)
                    return
                }
                switch plan.steps[plan.index] {
                case .read(let name): history.append("Read "+name+" · "+(plan.readings[name.lowercased()] ?? ""))
                case .verify(let name): history.append("Verified "+name)
                default: throw Problem("Missing action.")
                }
                plan.index += 1
            }
            if try TaskChain.parse(goal) != nil {
                lastVerified = SavedWorkflow(apps:taskApps.sorted(),instruction:goal)
            }
            finish("Finished · Verified all edits in the current window (\(plan.steps.count) steps).")
            return
        }
        try preparePayload(state)
        if let part=literal.first {
            let items=state.controls.enumerated().map { TaskGrounding.Item(id:$0.offset+1,verb:$0.element.verb,label:$0.element.label) }
            if let recalled = try conversation.fill(part,items:items) {
                guard !state.partial, state.uniqueLabel(state.controls[recalled.target-1].label,verb:"fill") else {
                    throw Problem("The destination is ambiguous or incomplete.")
                }
                recalledInput = true
                resolvedLiteral = true
                try await offer(recalled)
                return
            }
            if let direct=TaskGrounding.resolve(part,items:items,facts:previous+"\n"+state.facts) {
                resolvedLiteral = true
                try await offer(direct)
                return
            }
        }
        resolvedLiteral = false
        literal = []
        if sendsPictures {
            try await capturePicture(for:state)
        }
        if route.apple || permitsNextObservation() || (allowedApps == taskApps && mayRememberSharing) {
            try await ask()
        } else {
            reviewID = UUID()
            ready = true
            watchReview()
            status = "Review the request before sharing it with "+route.host+"."
            if spokenTurn {voice.say("Review the request in Glide before sharing it.")}
        }
    }

    // MARK: - Review and sharing

    func send(review:UUID,remember:Bool=false,forTask:Bool=false) {
        guard !hearing, review == reviewID, ready, active, !busy else {return}
        reviewWatch?.cancel()
        observation.stop()
        if let (name,selected) = destinationReview {
            guard prefs.autoTarget, approval == prefs.mode, selected.address == route.address,
                  selected.apple == route.apple, selected.model == route.model, selected.key == route.key else {
                endTask("Settings changed. Start again.")
                return
            }
            resolveWebsite(name,using:selected)
            return
        }
        windowGrant = nil
        if forTask, canShareTaskWindows, let picture, picture.route == route {
            windowGrant = WindowGrant(turn:generation,instruction:goal,route:route,scope:historyScope,
                targets:windows,frames:picture.frames.map {($0.id,$0.title,$0.bounds)},
                expires:.now.advanced(by:.seconds(120)))
        }
        if remember && mayRememberSharing {allowedApps = taskApps}
        perform { [self] in try await ask() }
    }
    private func ask() async throws {
        ready = false
        status = "Planning · "+route.host
        let selected = route
        try requireCurrentPicture()
        modelScope = historyScope
        if picture == nil, try await refreshIfStale(TaskScreen(windows)) {return}
        let ticket = submissions.submit()
        let frame = picture
        try await frame?.check(windows,against:screen,using:selected)
        try Task.checkCancellation()
        try requireCurrentPicture()
        guard selected == route, submissions.awaitingReply, modelScope == historyScope,
              approval == prefs.mode, allowed == prefs.allowed else {throw Problem("The request or settings changed. Start again.")}
        calls += 1
        let groupEdits = (windows.count == 1 || frame != nil) && screen?.partial == false &&
            (screen?.controls.filter {$0.verb == "fill"}.count ?? 0) >= 2 &&
            chain == nil && reading == nil && !TaskGrounding.readOnly(goal)
        var editIDs = [TaskRoute.EditTarget]()
        if groupEdits, let screen {
            for (i,c) in screen.controls.enumerated() where c.verb != "press" && !blockedAction(c) &&
                screen.uniqueLabel(c.label,verb:c.verb) {
                editIDs.append(.init(id:i+1,verb:c.verb))
            }
        }
        var choices = [Int:String]()
        if selected.apple, let screen {
            for (index,control) in screen.controls.enumerated() where !blockedAction(control) {
                choices[index+1] = control.name
            }
        }
        var verified = [String]()
        if selected.apple, let screen, !modelEdits.isEmpty, try verifyEdits(screen).count == modelEdits.count {
            verified = modelEdits.map { label,edit in
                label+" = "+(edit.checkbox ? (edit.value == "1" ? "checked" : "unchecked") : edit.value)
            }
        }
        let keys = availableKeys
        let moves = try await GlideRuntimeTrace.$sink.withValue(GlideTraceOutput.sink) {
            let span = GlideRuntimeTrace.start(.modelTurn)
            do {
                let result = try await selected.plan(payload,images:frame?.frames.map(\.jpeg) ?? [],editIDs:editIDs,
                                            choices:choices,previous:previous,verified:verified,keypad:keys)
                span?.finish(.completed, calls: 1)
                return result
            } catch {
                span?.finish(Task.isCancelled ? .interrupted : .failed, calls: 1)
                throw error
            }
        }
        let move = moves[0]
        try Task.checkCancellation()
        try await frame?.check(windows,against:screen,using:route)
        try Task.checkCancellation()
        try requireCurrentPicture()
        try submissions.receive(ticket)
        let latest = frame == nil ? try TaskScreen(windows) : nil
        if let latest, try await refreshIfStale(latest) {return}
        if !modelEdits.isEmpty || !changedToggles.isEmpty {
            let fresh = try latest ?? TaskScreen(windows)
            guard fresh.current == screen?.current else {throw Problem("The window changed during planning. Inspect it again.")}
            let stillPresent = try verifyEdits(fresh)
            guard verified.isEmpty || verified.count == stillPresent.count else {
                throw Problem("A verified field disappeared. Check the form before continuing.")
            }
            if move.target > 0 {
                let next = try fresh.resolve(move)
                if blockedAction(next) {throw Problem("“"+next.label+"” was already used. Stopped before repeating or reversing it.")}
            }
        }
        proposedSubmission = ticket
        let review = reviewCorrection
        reviewCorrection = false
        if move.target == -2 {
            let labels = try GlideExecutionPolicy.sequence(move.text, moves: moves.count,
                                                             available: Array(keys), terminal: "Equals")
            guard let screen, try screen.sameView(as:latest ?? TaskScreen(windows)) else {
                throw Problem("The sequence doesn't match the visible controls.")
            }
            reviewID = UUID()
            decision = move
            keySequence = labels
            if GlideExecutionPolicy.mayRunGroup(fullAccess: approval == .full,
                authorizationUnchanged: prefs.mode == approval && allowed == prefs.allowed,
                trusted: prefs.trusted.contains(screen.controls[0].owner.owner.bundleIdentifier ?? ""),
                correction: review, recalledInput: recalledInput) {
                try await runKeys(labels,on:screen)
                return
            }
            proposal = screen.controls[0].location+"\n"+labels.joined(separator:" → ")
            status = "Review the sequence"
            watchReview()
            if spokenTurn {voice.say("Review the sequence in Glide.")}
            return
        }
        if moves.count > 1 {
            guard GlideExecutionPolicy.admitsGroup(enabled: groupEdits, steps: history.count, count: moves.count), let screen else {
                throw Problem("This edit group exceeds the remaining steps.")
            }
            guard try screen.sameView(as:latest ?? TaskScreen(windows)) else {
                throw Problem("The form changed during planning. Review the window again.")
            }
            let batch = try FormBatch(moves,on:screen)
            guard batch.edits.allSatisfy({!blockedAction($0.control) && !recent.contains($0.description)}) else {
                throw Problem("Stopped before repeating a previous edit.")
            }
            reviewID = UUID()
            decision = move
            formBatch = batch
            if GlideExecutionPolicy.mayRunGroup(fullAccess: approval == .full,
                authorizationUnchanged: prefs.mode == approval && allowed == prefs.allowed,
                trusted: prefs.trusted.contains(batch.owner.owner.bundleIdentifier ?? ""),
                correction: review, recalledInput: recalledInput) {
                try await runForm(batch)
                return
            }
            proposal = batch.review
            status = "Review \(moves.count) edits in one form"
            watchReview()
            if spokenTurn {voice.say("Review the edits in Glide.")}
            return
        }
        try await offer(move,requireReview:review)
    }
    private func offer(_ move:NextMove,requireReview:Bool = false) async throws {
        guard let screen else {throw Problem("No active window.")}
        if move.target == 0 || move.target == -1 {
            if move.target == 0 {answer("Model answer · "+move.text)}
            else {finish("Needs help · "+move.text,remember:false)}
            return
        }
        if TaskGrounding.readOnly(goal) {
            throw Problem("Blocked an action because this request is read-only.")
        }
        let c = try screen.resolve(move)
        let description = c.location+"\n"+c.name+(c.verb == "fill" ? " → "+move.text : "")
        guard chain != nil || !recent.contains(description) else {throw Problem("Repeated action blocked. Review what changed.")}
        reviewID = UUID()
        if let reading {
            progress = (try reading.source.title())+"  →  "+c.title
            proposal = reading.label+"  →  "+c.label+"\n"+move.text
        } else {proposal = description}
        if c.owner.visible(c.node) {marker.show(c)}
        decision = move
        guard approval == prefs.mode, allowed == prefs.allowed else {
            throw Problem("Approval changed. Start again.")
        }
        if (!prefs.autoTarget || prefs.trusted.contains(c.owner.owner.bundleIdentifier ?? "")) && !requireReview && !recalledInput && approval.automatic(c.verb,c.label,allowed:allowed) {
            status = "Running · "+c.name
            try await runOne(move,screen)
        } else {
            watchReview()
            if reading != nil {
                status = "Copy this to "+(c.owner.owner.localizedName ?? c.title)+"?"
            } else {
                switch c.verb {
                case "check": status = "Turn on “"+c.label+"”?"
                case "uncheck": status = "Turn off “"+c.label+"”?"
                case "fill": status = (recalledInput ? "Use the remembered value in “" : "Enter this in “")+c.label+"”?"
                default: status = "Click “"+c.label+"”?"
                }
            }
            if spokenTurn {voice.say("Review the next step in Glide.")}
        }
    }

    // MARK: - Reviewed actions

    func apply(review:UUID) {
        guard !hearing, review == reviewID, active, !busy else {return}
        if let agent = modernAgent, agent.isRunning, !proposal.isEmpty {
            guard agent.canContinue else { stop("Settings changed. Start again."); return }
            proposal = ""
            busy = true
            status = "Running approved step…"
            agent.resolveApproval(true)
            return
        }
        if let (shortcut,binding) = shortcutReview {runShortcut(shortcut,binding);return}
        if let web = webReview {openWeb(web);return}
        if let pending = inputReview {
            inputReview = nil
            proposal = ""
            perform { [self] in
                try await admission.withLease {
                    guard self.approval == self.prefs.mode, self.allowed == self.prefs.allowed else {throw Problem("Approval changed. Start again.")}
                    self.executing = true
                    self.runningInput = pending
                    defer {self.executing = false; self.runningInput = nil}
                    do {
                        try await pending.run { index,command in
                            self.progress = "Step "+String(index+1)+" of "+String(pending.count)
                            self.status = String(command.prefix(90)) + (command.count > 90 ? "…" : "")
                        }
                    } catch {
                        guard pending.sent > 0, !Task.isCancelled else {throw error}
                        throw Problem("Stopped at step "+String(pending.completed+1)+". "+error.localizedDescription+" Check earlier input.")
                    }
                }
                try Task.checkCancellation()
                finish(pending.count == 1 ? "Sent one action." : "Sent all "+String(pending.completed)+" steps.",remember:false)
            }
            return
        }
        if let note {
            self.note = nil
            proposal = ""
            status = "Creating a new note…"
            perform { [self] in
                try await admission.withLease {
                    try await note.save()
                }
                try Task.checkCancellation()
                finish(note.text.isEmpty ? "Blank note ready in Apple Notes." : "Verified the text in Apple Notes.",remember:false)
            }
            return
        }
        guard let move=decision,let screen else {return}
        reviewWatch?.cancel()
        observation.stop()
        if let keySequence {
            perform { [self] in try await runKeys(keySequence,on:screen) }
        } else if let formBatch {
            perform { [self] in try await runForm(formBatch) }
        } else {
            perform { [self] in try await runOne(move,screen) }
        }
    }

    private func record(_ edit:FormBatch.Edit) {
        history.append(edit.description)
        recent = Array((recent+[edit.description]).suffix(3))
        modelEdits.append((edit.control.label,edit.expected))
    }

    private func runForm(_ batch:FormBatch) async throws {
        guard let ticket = proposedSubmission, windows.contains(where:{$0 === batch.owner}),
              (windows.count == 1 || picture != nil), sendsPictures == (picture != nil) else {
            throw Problem("Missing reviewed edits.")
        }
        let reviewed = picture
        let selected = route
        // The form changes with each write. Only other windows need a
        // separate, unchanged image after the first input.
        let sources = windows.count > 1 ? try reviewed?.sources(windows,excluding:batch.owner) : nil
        let sourceState = try sources.map { try TaskScreen($0.1) }
        let originalGoal = goal
        let scope = historyScope
        let owner = generation
        editingForm = FormBatch.Progress(initial:batch.initial)
        defer {if owner == generation {editingForm = nil}}
        decision = nil
        proposal = ""
        marker.hide()
        let final = try await admission.withLease { [self] in
            executing = true
            defer {executing = false}
            var attempted = false
            do {
                try requireCurrentPicture()
                try await reviewed?.check(windows,against:batch.initial,using:route)
                try await GlideExecutionPolicy.runVerifiedSteps(batch.edits) { [self] index, edit in
                    try Task.checkCancellation()
                    if index > 0, let (sources,others) = sources {
                        try await sources.check(others,against:sourceState,using:self.route)
                    }
                    try Task.checkCancellation()
                    guard self.goal == originalGoal, self.historyScope == scope, self.route == selected,
                          self.approval == self.prefs.mode, self.allowed == self.prefs.allowed, reviewed.map({$0.deadline > .now}) ?? true,
                          self.active, !self.hearing else {throw Problem("The task, approval or window changed.")}
                    let state = try TaskScreen(self.windows)
                    let move = try batch.next(index,on:state)
                    _ = try self.verifyEdits(state)
                    self.status = "Editing \(index+1) of \(batch.edits.count) · "+edit.control.label
                    _ = try await state.execute(move,windows:self.windows) { [self] in
                        try Task.checkCancellation()
                        if index == 0 {
                            try self.requireCurrentPicture()
                            try self.submissions.consume(ticket)
                            self.proposedSubmission = nil
                            self.retirePictures()
                        }
                        self.editingForm?.issued.append(edit)
                        attempted = true
                    }
                    try Task.checkCancellation()
                    self.record(edit)
                    self.editingForm?.verified += 1
                    await Task.yield()
                }
                try Task.checkCancellation()
                let fresh = try TaskScreen(windows)
                for edit in batch.edits {
                    guard try fresh.matches(edit.control.label,edit.expected,node:edit.control.node) else {
                        throw Problem("An earlier edit changed.")
                    }
                }
                return fresh
            } catch {
                guard attempted, !Task.isCancelled else {throw error}
                throw Problem("Stopped after starting the form. Check earlier edits before continuing.")
            }
        }
        try Task.checkCancellation()
        observationRefreshes = 0
        previous = String((previous+"\n"+batch.initial.facts).suffix(1000))
        try await observe(fresh:final)
    }

    private func runKeys(_ labels:[String],on initial:TaskScreen) async throws {
        guard let ticket = proposedSubmission, windows.count == 1, let window = windows.first,
              modelScope == historyScope else {throw Problem("Review the sequence again.")}
        let selected = route, scope = historyScope, original = goal
        let reviewed = picture
        decision = nil
        proposal = ""
        var state = initial
        try await admission.withLease { [self] in
            executing = true
            defer {executing = false}
            if prefs.autoTarget && !window.owner.isActive {try await window.reveal()}
            try await GlideExecutionPolicy.runVerifiedSteps(labels) { [self] index, label in
                try Task.checkCancellation()
                // SwiftUI can replace the button nodes after an operator settles.
                // Rebind only within the same verified display and keypad.
                if index > 0 {
                    let fresh = try TaskScreen([window])
                    guard fresh.facts == state.facts, fresh.controls.map(\.name) == state.controls.map(\.name) else {
                        throw Problem("Display changed before step "+String(index+1)+". Check the result.")
                    }
                    state = fresh
                }
                guard let id = state.controls.firstIndex(where:{$0.verb == "press" && $0.label == label}),
                      state.keypadLabels.contains(label) else {throw Problem("Keypad changed. Check the display.")}
                self.progress = "Step "+String(index+1)+" of "+String(labels.count)
                let result = try await state.execute(NextMove(target:id+1,text:""),windows:self.windows) { [self] in
                    if index == 0 {try await reviewed?.check(self.windows,against:initial,using:selected)}
                    try Task.checkCancellation()
                    guard self.active, !self.hearing, self.route == selected, scope == self.historyScope, self.goal == original,
                          self.prefs.mode == self.approval, self.prefs.allowed == self.allowed else {throw Problem("Task changed. Check the display.")}
                    if index == 0 {
                        try self.submissions.consume(ticket)
                        self.proposedSubmission = nil
                        self.retirePictures()
                    }
                }
                guard let next = result.observed else {throw Problem("Check the display before continuing.")}
                state = next
            }
        }
        try Task.checkCancellation()
        history.append("Pressed "+labels.joined(separator:" → "))
        previous = initial.facts
        try await observe(fresh:state)
    }

    private func runOne(_ move:NextMove,_ screen:TaskScreen) async throws {
            try Task.checkCancellation()
            let item = proposal
            let composer = reviewedComposer
            let interruption = voice.interruption.ticket()
            let planned = proposedSubmission != nil
            proposal = ""
            decision = nil
            status = "Checking the same window and control…"
            let result = try await admission.withLease { [self] in
                guard approval == prefs.mode, allowed == prefs.allowed else {throw Problem("Approval changed. Start again.")}
                executing = true
                defer {executing = false}
                let target = try screen.resolve(move)
                marker.hide()
                // These AX operations target the reviewed node directly. Raising the destination
                // first changes both window images and invalidates the decision.
                let directWindowAction = windows.count > 1 && picture != nil && ["fill","press","check","uncheck"].contains(target.verb)
                if !directWindowAction && prefs.autoTarget && (windows.count > 1 || !target.owner.owner.isActive) {
                    try await target.owner.reveal()
                    try Task.checkCancellation()
                }
                try reading?.check()
                if let composer {
                    guard route.apple, composer.same(as: try TaskScreen(windows).composer) else {
                        throw Problem("The conversation changed. Nothing was submitted.")
                    }
                    if !target.owner.owner.isActive {try await target.owner.reveal()}
                    try interruption.check()
                    try composer.validate(text: "")
                }
                let outcome = try await screen.execute(move,windows:windows,reviewedPicture:picture != nil,ticket:composer == nil ? nil : interruption) { [self] in
                    try await picture?.check(windows,against:screen,using:route)
                    try Task.checkCancellation()
                    guard approval == prefs.mode, allowed == prefs.allowed else {throw Problem("Approval changed. Start again.")}
                    try reading?.check()
                    try requireCurrentPicture()
                    if let ticket = proposedSubmission {
                        try submissions.consume(ticket)
                        proposedSubmission = nil
                    }
                    if planned && !modelEdits.isEmpty { _ = try verifyEdits(TaskScreen(windows)) }
                    retirePictures()
                    if target.owner.visible(target.node) {marker.show(target,duration:.milliseconds(650))}
                }
                if let composer {
                    try Task.checkCancellation()
                    guard approval == prefs.mode, allowed == prefs.allowed, route.apple else {
                        throw Problem("Settings changed. Your draft was left unsent.")
                    }
                    let message = try await composer.submit(move.text, ticket: interruption)
                    return TaskScreen.Outcome(message: message, observed: nil)
                }
                return outcome
            }
            try Task.checkCancellation()
            if composer != nil {
                finish(result.message, remember: false)
                return
            }
            observationRefreshes = 0
            recalledInput = false
            previous = String((previous+"\n"+screen.facts).suffix(1000))
            if reading != nil {
                let c = try screen.resolve(move)
                finish("Copied to "+c.label+" in "+c.title+".",remember:false)
                return
            }
            if planned {
                let c = try screen.resolve(move)
                if c.verb != "press" {
                    modelEdits.append((c.label,.init(owner:c.owner,title:c.title,
                        value:c.verb == "fill" ? move.text : (c.verb == "check" ? "1" : "0"),checkbox:c.verb != "fill")))
                }
            }
            history.append(item)
            recent = Array((recent+[item]).suffix(3))
            if var plan = chain {
                let control = try screen.resolve(move)
                if control.verb != "press" {
                    let value = control.verb == "fill" ? move.text : (control.verb == "check" ? "1":"0")
                    plan.expected[control.label.lowercased()] = .init(owner:control.owner,title:control.title,
                        value:value,checkbox:control.verb != "fill")
                }
                plan.index += 1
                chain = plan
            } else if resolvedLiteral {
                literal.removeFirst()
                if literal.isEmpty {
                    finish("Finished · "+result.message)
                    return
                }
            }
            status = result.message
            // A lease can be acquired synchronously. Give already queued speech
            // and takeover events a turn before preparing another input.
            await withCheckedContinuation { continuation in
                DispatchQueue.main.async { continuation.resume() }
            }
            try Task.checkCancellation()
            try await observe(fresh:result.observed)
    }
}

extension TaskSession {
    private var usesModernAgent: Bool {
        route.planner(autoTarget: prefs.autoTarget) == .assistant
    }

    @discardableResult
    private func ensureModernAgent() -> GlideAgentController? {
        if let existing = modernAgent, existing.matches(route), existing.canContinue,
           existing.isRunning || existing.pictureGap == pictureGap {
            return existing
        }
        modernAgent?.reset()
        modernAgent = nil
        if let token = route.planSession {
            guard UUID(uuidString: token) != nil else { return nil }
        } else if route.provider == .openai, (route.key.isEmpty || route.model.isEmpty) {
            return nil
        }
        do {
            let controller = try GlideAgentController(
                route: route,
                pictureGap: pictureGap,
                voice: voice,
                debugLog: debugLog,
                includeImages: { [weak self] in self?.route.pictures == true },
                settingsValid: { [weak self, mode = prefs.mode, route] in
                    guard let self else { return false }
                    return self.usesModernAgent && self.route == route && self.prefs.mode == mode
                },
                needsApproval: { [weak self] in
                    guard let self else { return true }
                    return self.approval != .full
                },
                onStatus: { [weak self] title, detail in
                    guard let self else { return }
                    guard self.active else {return}
                    self.latency.mark(.submitToFirstProgress)
                    self.showProgress(GlideActivity.title(title,detail))
                    self.status = detail
                    self.debugLog.describe(detail)
                },
                onRequestApproval: { [weak self] summary in
                    guard let self else { return }
                    self.proposal = summary
                    self.reviewID = UUID()
                    self.busy = false
                    self.status = "Review the next step."
                    if self.spokenTurn { self.voice.say(self.status) }
                },
                onEvent: { [weak self] event in
                    self?.handleModernAgentEvent(event)
                }
            )
            modernAgent = controller
            return controller
        } catch {
            status = error.localizedDescription
            return nil
        }
    }

    private func submitToModernAgent(_ text: String, spoken: Bool, received: ContinuousClock.Instant = .now) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        latency.begin(spoken: spoken, at: received)
        guard SubmissionFence.fits(trimmed) else {
            status = "Shorten the request to 8,192 UTF-8 bytes or fewer."
            return
        }
        guard AXIsProcessTrusted() else {
            status = "Glide needs Accessibility to continue."
            accessRequest = UUID()
            return
        }
        if let token = route.planSession, UUID(uuidString: token) == nil {
            status = "Choose ChatGPT in model settings and sign in."
            return
        }
        guard let controller = ensureModernAgent() else {
            status = "Check your model settings and sign in."
            return
        }

        let steering = controller.isRunning
        if !steering && retention != .session {
            enterHistoryScope(historyScope)
        }
        interruptedGoal = nil
        previousStep = ""
        recovering = false
        progress = ""
        taskStarted = Date()
        if !steering {
            calls = 0
            history = []
            proposal = ""
            if let pointerMonitor { NSEvent.removeMonitor(pointerMonitor); self.pointerMonitor = nil }
            activateTask()
        }
        spokenTurn = spoken
        goal = trimmed
        active = true
        busy = true
        ready = false
        displayReply = nil
        acknowledge(trimmed, spoken: spoken, steering: steering)
        status = steering ? "Applying your update…" : "Working on it…"
        debugLog.record(.started, activity: (steering ? "Steered task — " : "Task — ") + trimmed)
        controller.submit(trimmed, spoken: spoken, reviewSharing: approval != .full)
        warmUp.rearm()
    }

    private func handleModernAgentEvent(_ event: GlideAgentEvent) {
        switch event {
        case .started: break
        case .modelRequest(let step):
            calls = step
            debugLog.record(.request(step))
            guard active else { return }
            // The first request is not progress yet. Keep the acknowledgement until something happens.
            if recovering {showProgress("Trying another approach")}
            else if step > 1 {showProgress("Checking the result")}
            status = previousStep.isEmpty ? "Working out the next step…" : previousStep
        case .firstToken(let dur):
            debugLog.record(.duration(.firstChunk, dur))
            latency.mark(.submitToFirstModelByte)
        case .assistantDelta:
            break
        case .toolStarted(let call):
            guard active else { return }
            latency.mark(.submitToFirstProgress)
            if ["open_app", "perform_actions", "deliver_file"].contains(call.name) { latency.mark(.submitToFirstAction) }
            showProgress(actionTitle(call.name))
            status = previousStep
        case .toolFinished(let call, let result, let dur):
            let statusWord = result.interrupted ? "interrupted" : (result.isError ? "error" : "ok")
            let ms = Int(dur.components.seconds * 1000 + dur.components.attoseconds / 1_000_000_000_000_000)
            guard active else { return }
            let action = feedback.latest.isEmpty ? actionTitle(call.name) : feedback.latest
            recovering = result.interrupted || result.isError || result.requiresReplan
            let outcome = result.interrupted ? "Interrupted" : (result.isError ? "Unsuccessful" : (result.requiresReplan ? "Changed" : "Ran"))
            history.append("\(outcome) · \(action)")
            previousStep = recovering ? "Checking what changed after “\(action)”." : "Last step · " + action
            showProgress(recovering ? "Checking what changed" : "Checking the result")
            status = previousStep
            debugLog.describe("\(call.name) → \(statusWord) (\(ms) ms)")
        case .usage: break
        case .interrupted(let reason):
            debugLog.describe("Interrupted: \(reason)")
        case .finished(let reply, let steps, let toolCalls):
            debugLog.record(.ended(steps, toolCalls, true), activity: "Finished. \(reply)")
            _ = conversation.remember(goal, reply)
            saveHistory()
            if let pointerMonitor { NSEvent.removeMonitor(pointerMonitor); self.pointerMonitor = nil }
            proposal = ""
            endFeedback()
            active = false
            busy = false
            ready = false
            spokenTurn = false
            status = reply
            displayReply = Reply(text: reply)
            offerPictures(for: reply)
        case .needsUser(let message), .incomplete(let message), .failed(let message):
            if case .needsUser = event {
                _ = conversation.remember(goal, message)
                saveHistory()
            }
            debugLog.record(.ended(calls, history.count, false), activity: "Stopped. \(message)")
            if let pointerMonitor { NSEvent.removeMonitor(pointerMonitor); self.pointerMonitor = nil }
            proposal = ""
            endFeedback()
            active = false
            busy = false
            ready = false
            spokenTurn = false
            status = message
            if case .needsUser = event {
                displayReply = Reply(text: message)
            } else {
                status = "Task unfinished\n" + (message.isEmpty ? "I couldn't verify the result." : message)
                // Keep the actionable control in the interactive composer.
                if modernAgent?.planUsageLimited == true {
                    showPlanUsage = true
                } else {
                    displayReply = Reply(text: status)
                }
            }
            if !showPlanUsage { offerPictures(for: message) }
        }
    }
}

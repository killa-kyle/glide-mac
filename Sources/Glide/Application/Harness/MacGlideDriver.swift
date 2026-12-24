import AppKit

@MainActor final class MacGlideDriver:GlideDriver {
    let bar = HarnessBar()
    private let live = LiveDesktop()
    private lazy var runtime = live.runtime(interruption:bar.voice.interruption)
    private var takeover:Any?
    private var steering = UUID()
    private var clock = GlideObservationClock()
    private struct Scope:Hashable {
        let app:String
        let title:String?
        init(_ value:InputScope) {app = value.app.lowercased(); title = value.title}
    }
    private var seen:[Scope:BoundObservation] = [:]
    private struct Changed:Error {}

    private func retire() {
        seen.removeAll()
        clock = GlideObservationClock()
        live.stop()
        lastPictures = []
        if let takeover {NSEvent.removeMonitor(takeover); self.takeover = nil}
    }

    private func watch(_ window:DesktopWindow, picture:AgentPicture? = nil) {
        guard bar.sessionActive, access.permits([window.owner]) else {live.stop();return}
        live.follow(window,source:picture?.source) { [weak self] in
            guard let self else {return false}
            return self.bar.sessionActive && !self.bar.closed && self.bar.draft.isEmpty &&
                !self.bar.hearing && self.access.permits([window.owner])
        }
    }
    private let inspectionBudget:Duration
    private let preferences:UserDefaults
    private let access:HarnessAccess
    init(inspectionBudget:Duration = InspectionTimeout.budget,preferences:UserDefaults = .standard) {
        self.preferences = preferences
        access = HarnessAccess(preferences)
        self.inspectionBudget = inspectionBudget
        bar.hostOffer = { [weak self] in self?.access.hostOffer }
        bar.onUserClose = { [weak self] in self?.access.pause() }
        bar.onSteer = { [weak self] in self?.retire() }
    }
    private var lastPictures:[HarnessPicture] = []
    private var pendingInstruction:String?
    private func correction(_ text:String,total:Int) -> GlideReceipt {
        lastPictures = []
        pendingInstruction = text
        return .init("reply",text,total:total,nextStep:"No input was issued. All previous picture IDs have expired. Follow the new user message instead. For a visual action call glide_computer now with includePicture=true and the same target, omitting actions and pictureID. Then use the corresponding picture ID for the revised action.")
    }
    private var lease:Int32 = -1

    // Lock a stable user-owned file. An upgrade replaces the executable inode.
    private func acquire() -> Bool {
        if let takeover {NSEvent.removeMonitor(takeover); self.takeover = nil}
        steering = bar.revision
        if !bar.sessionActive || (!access.eligible && !access.inherited) {seen.removeAll();live.stop();access.clear();bar.sessionActive = false}
        bar.beginCall()
        if lease >= 0 {return true}
        guard let support = try? FileManager.default.url(for:.applicationSupportDirectory,
                in:.userDomainMask,appropriateFor:nil,create:true) else { return false }
        let directory = support.appendingPathComponent("org.glideapp.mac",isDirectory:true)
        do {
            try FileManager.default.createDirectory(at:directory,withIntermediateDirectories:true)
        } catch { return false }
        let fd = open(directory.appendingPathComponent("mcp-review.lock").path,
                      O_CREAT | O_RDWR | O_CLOEXEC | O_NOFOLLOW, 0o600)
        guard fd >= 0 else {return false}
        guard flock(fd,LOCK_EX | LOCK_NB) == 0 else {close(fd);return false}
        lease = fd
        return true
    }
    func disconnect() {
        runtime.interrupt()
        lastPictures = []
        releaseBar()
    }
    private func releaseBar() {
        bar.close(user:false)
        releaseLease()
    }
    private func releaseLease() {
        retire()
        access.clear()
        pendingInstruction = nil
        if lease >= 0 {close(lease);lease = -1}
    }
    private func finish(awaitingVerification:Bool = false) {
        guard !Task.isCancelled, !bar.closed,
              bar.sessionActive || bar.voice.enabled || bar.relayed || !lastPictures.isEmpty || awaitingVerification else {
            lastPictures = []
            releaseBar()
            return
        }
        bar.onIdleClose = { [weak self] in
            self?.lastPictures = []
            self?.releaseLease()
        }
        if bar.betweenTurns(trusted:bar.sessionActive && access.inherited) {live.stop()}
        if bar.sessionActive {
            takeover = NSEvent.addGlobalMonitorForEvents(matching:[.keyDown,.leftMouseDown,.rightMouseDown,.otherMouseDown,.scrollWheel]) { [weak self] event in
                guard let self, event.cgEvent?.getIntegerValueField(.eventSourceUserData) != VirtualInput.tag else {return}
                self.bar.close(user:false)
            }
        }
    }
    private func waitForUser() async throws {
        let deadline = ContinuousClock.now.advanced(by:.seconds(45))
        while !bar.closed && !bar.approved && bar.reply == nil && ContinuousClock.now < deadline {
            try await bar.turnSignal.wait(until:deadline)
        }
        try Task.checkCancellation()
        if bar.approved, let identity = bar.trustedHost {try access.trust(identity)}
        if !bar.approved && bar.reply == nil {
            throw bar.closed ? GlideReviewEnd.dismissed : GlideReviewEnd.expired
        }
    }
    func chat(_ response:String) async -> GlideReceipt {
        pendingInstruction = nil
        lastPictures = []
        guard acquire() else {return .init("busy","Another Glide chat is active.")}
        defer {finish()}
        if let text = bar.takeReply() {return .init("reply",text)}
        if response.isEmpty {bar.display("Type or tap the mic to talk to your agent.")}
        else {bar.displayResponse(response)}
        do {
            try await waitForUser()
            if let text = bar.takeReply() {return .init("reply",text)}
        } catch {}
        disconnect()
        return .init("stopped","Glide chat closed. End the voice loop.")
    }

    private func parse(_ request:GlideRequest) throws -> [InputScope] {
        let inspecting = (request.includeState == true || request.includeControls == true || request.includePicture == true) && request.targets.allSatisfy {$0.actions == nil}
        let invalid = Problem("Use up to 12 explicit actions, or omit all actions and request state or controls.")
        guard (1...12).contains(request.targets.count) else {throw invalid}
        var total = 0
        return try request.targets.map { target in
            for field in [target.app,target.window].compactMap({$0}) {
                guard !field.isEmpty, field.utf8.count <= 6000,
                      field.rangeOfCharacter(from:.controlCharacters) == nil else {throw invalid}
            }
            let batch:InputBatch
            if inspecting {batch = InputBatch(steps:[],lines:[])}
            else if let actions = target.actions, actions.utf8.count <= GlideRequest.actionByteLimit,
                    actions.rangeOfCharacter(from:CharacterSet.controlCharacters.subtracting(CharacterSet(charactersIn:"\n\r"))) == nil,
                    let parsed = try InputBatch.parse(actions,explicitActions:true) {batch = parsed}
            else {throw invalid}
            total += batch.steps.count
            guard total <= 12 else {throw invalid}
            return InputScope(app:target.app,title:target.window,batch:batch)
        }
    }
    private func systemAction(_ request:GlideRequest,validateOnly:Bool) async -> GlideReceipt {
        guard request.targets.count == 1, let target = request.targets.first, target.window == nil,
              request.includeControls != true, request.includeState != true, let action = target.actions, action.count <= 700,
              action.rangeOfCharacter(from:.controlCharacters) == nil,
              let shortcut = try? MacSystemAction.parse(action) else {
            return .init("invalid","Use one macOS shortcut or Spotlight search without windows or other targets.")
        }
        if validateOnly {return .init("valid","Syntax only. Shortcut availability is unchecked.",total:1)}
        guard acquire() else {return .init("busy","Another Glide chat is active.")}
        defer {finish()}
        if let text = bar.takeReply() {return .init("reply",text)}
        @MainActor func enabled() -> Bool {
            let prefs = TaskPreferences(store:preferences)
            return prefs.autoTarget && prefs.symbolicHotKeys
        }
        guard enabled() else {return .init("unavailable","Enable Auto and macOS system shortcuts in Glide.")}
        do {
            let binding = try shortcut.binding()
            bar.display("macOS",review:shortcut.review,button:"Run")
            try await waitForUser()
            if let text = bar.takeReply() {
                return .init("reply",text,total:1,nextStep:"No system action was sent. Use the latest user message to revise the request. Do not repeat the original action.")
            }
            guard bar.approved, !bar.hearing, !bar.closed, enabled() else {throw CancellationError()}
            bar.display(shortcut.progress)
            bar.running = true
            let task = Task {try await shortcut.run(expected:binding,allowed:enabled)}
            bar.interrupt = {task.cancel()}
            let monitor = NSEvent.addGlobalMonitorForEvents(matching:[.keyDown,.leftMouseDown,.rightMouseDown,.otherMouseDown,.scrollWheel]) { event in
                if event.cgEvent?.getIntegerValueField(.eventSourceUserData) != VirtualInput.tag {task.cancel()}
            }
            defer {if let monitor {NSEvent.removeMonitor(monitor)};bar.interrupt = nil}
            let message = try await withTaskCancellationHandler {try await task.value} onCancel:{task.cancel()}
            if case .reveal = shortcut {return .init("sent","Verified the file selection in Finder.",completed:1,total:1)}
            return .init("sent",message,completed:1,total:1)
        } catch let review as GlideReviewEnd {
            disconnect()
            return review.receipt(total:1)
        } catch let clarification as FinderReveal.NeedsOrder {
            return .init("stopped",clarification.localizedDescription,total:1,
                         nextStep:"Ask which file the user wants. No file was selected.")
        } catch {
            if let text = bar.takeReply() {return .init("reply",text)}
            return .init("stopped",(error as? Problem)?.errorDescription ?? "Stopped. Check the Mac before retrying.",total:1)
        }
    }

    private struct StaleInspection:Error {}
    private func checkPreview(_ picture:HarnessPicture) throws {
        do {try picture.validate()}
        catch is Problem {throw StaleInspection()}
    }

    private func checkLive() throws {
        try Task.checkCancellation()
        guard steering == bar.revision, !bar.closed, !bar.hearing, bar.reply == nil, bar.draft.isEmpty else {throw CancellationError()}
    }

    // Resolve every destination before launching anything. Never launch a replacement
    // for a window referenced by a previous image.
    private func resolve(_ scopes:[InputScope], allowLaunch:Bool) async throws -> [(DesktopWindow,InputBatch)] {
        let running = NSWorkspace.shared.runningApplications
        let lookup = AutoTarget()
        let prefs = TaskPreferences(store:preferences)
        var missing = [HarnessAccess.App]()
        let identities = try scopes.map { scope -> HarnessAccess.App in
            let matches = running.filter {$0.activationPolicy == .regular && $0.localizedName?.caseInsensitiveCompare(scope.app) == .orderedSame}
            let location:URL?
            if matches.isEmpty && allowLaunch && prefs.autoTarget {
                location = try lookup.installed(scope.app)
            } else {location = try scope.application(in:running).bundleURL}
            guard let location, let key = HarnessAccess.App(location),
                  prefs.autoTarget || prefs.trusted.contains(key.bundle) else {throw Problem("Check the app name and access settings.")}
            if matches.isEmpty && !missing.contains(key) {missing.append(key)}
            return key
        }
        if !missing.isEmpty {
            let names = missing.map {$0.url.deletingPathExtension().lastPathComponent}.joined(separator:", ")
            let inherited = access.inherits(identities)
            if !inherited {
                bar.display("Open "+names+"?",review:missing.map { $0.url.path }.joined(separator:"\n"),
                            button:"Open",offer:access.offer(identities))
                try await waitForUser()
                try checkLive()
                guard bar.approved else {throw CancellationError()}
            }
            let grant = !inherited && bar.allowSession
            bar.display("Opening "+names+"…")
            for key in missing {
                try checkLive()
                guard TaskPreferences(store:preferences).autoTarget else {throw CancellationError()}
                if inherited && !access.inherits(identities) {throw CancellationError()}
                let app = try await NSWorkspace.shared.openApplication(at:key.url,configuration:.init())
                guard key.matches(app) else {throw CancellationError()}
            }
            for _ in 0..<25 {
                try checkLive()
                let apps = NSWorkspace.shared.runningApplications
                if let selected = try? scopes.map({try $0.resolve(in:apps,forHarness:true)}) {
                    let owners = selected.map {$0.0.owner}
                    guard zip(identities,owners).allSatisfy({$0.matches($1)}) else {throw CancellationError()}
                    if grant {
                        try access.grant(owners,expected:identities)
                        bar.sessionActive = true
                    }
                    return selected
                }
                try await Task.sleep(for:.milliseconds(100))
            }
            throw Problem("The app opened without a matching document window.")
        }
        return try scopes.map { scope in
            try scope.resolve(in:running,forHarness:true,previous:seen[Scope(scope)]?.target)
        }
    }

    private func inspect(_ targets:[DesktopWindow],scopes:[InputScope]) async throws -> GlideReceipt {
        let budget = inspectionBudget
        // Limit the native read only. Human review has its own lifetime.
        let frames = try await runtime.observe(timeout:budget) {
            try await PictureReview.captureForHost(targets,review:true,until:.now.advanced(by:budget))
        }
        let identities = zip(frames,targets).map {HarnessPicture($0.0,target:$0.1)}
        let single = frames.count == 1
        let owners = targets.map(\.owner)
        let expected = access.identities(owners)
        var automatic = access.permits(owners)
        if automatic {bar.sessionActive = true;bar.display("Inspecting windows…")}
        for (index,shot) in frames.enumerated() {
            try Task.checkCancellation()
            guard !bar.closed else {throw CancellationError()}
            if let text = bar.takeReply() {return correction(text,total:0)}
            try checkPreview(identities[index])
            try checkLive()
            if automatic {continue}
            let question = single ? "Share this window image with your agent? Its model provider may also receive it." :
                "Image \(index+1) of \(frames.count) · Your agent and its model provider may receive all images after final approval."
            let button = single ? "Share image" : index+1 == frames.count ? "Share \(frames.count) images" : "Next image"
            bar.display(question,review:scopes[index].app+" · "+shot.title,button:button,preview:shot.preview,offer:access.offer(expected))
            try await waitForUser()
            if let text = bar.takeReply() {return correction(text,total:0)}
            guard bar.approved, !bar.hearing, !bar.closed, bar.draft.isEmpty else {throw CancellationError()}
            if bar.allowSession {
                try access.grant(owners,expected:expected)
                bar.sessionActive = true
                automatic = true
            }
        }
        try checkLive()
        guard !automatic || access.permits(owners) else {throw CancellationError()}
        // Return exactly the reviewed bytes or none. No partial group survives
        // an interruption, a scope change or an expired window.
        for identity in identities {try checkPreview(identity)}
        try Task.checkCancellation()
        let images = zip(identities,frames).map { identity,shot in
            GlidePicture(id:identity.id,windowWidth:shot.bounds.width,windowHeight:shot.bounds.height,jpeg:shot.jpeg)
        }
        let guidance = single ? "Window image. Use picture.id for the next action on this window." :
            "Images and pictures follow target order. If more actions are needed, send one targets array. Each entry needs app, window, pictureID from its matching id, and actions as a string. Omit read-only sources. The batch consumes all IDs."
        let message = pendingInstruction.map {guidance+" Follow the latest user request instead: "+$0} ?? guidance
        if let target = targets.last {watch(target,picture:frames.last)}
        lastPictures = identities
        return .init("observed",message,picture:single ? images.first : nil,pictures:single ? nil : images)
    }

    func handle(_ request:GlideRequest,validateOnly:Bool) async -> GlideReceipt {
        await handle(request,validateOnly:validateOnly,progress:nil)
    }

    func handle(_ request:GlideRequest,validateOnly:Bool,progress:GlideCommandProgress?) async -> GlideReceipt {
        for row in request.targets where row.observationID != nil {
            guard row.app != "macOS", row.actions != nil, row.pictureID == nil, request.pictureID == nil, request.includePicture != true else {
                return .init("invalid","Use observationID only for actions following a state observation.")
            }
        }
        let visual = request.includePicture == true
        let nested = request.targets.compactMap(\.pictureID)
        let ids = request.pictureID.map {[$0]} ?? nested
        if visual {
            guard request.isPictureInspection else {
                return .init("invalid","Inspect one to eight windows without actions, controls or a picture ID.")
            }
        } else if !ids.isEmpty {
            guard (1...8).contains(ids.count), ids.count == request.targets.count,
                  request.pictureID == nil || nested.isEmpty, Set(ids).count == ids.count,
                  request.targets.allSatisfy({$0.app != "macOS" && $0.actions != nil}) else {
                return .init("invalid","Use a distinct picture ID for every action target from one inspection.")
            }
        }
        if request.targets.contains(where:{$0.app == "macOS"}) {
            if !validateOnly {lastPictures = [];pendingInstruction = nil}
            return await systemAction(request,validateOnly:validateOnly)
        }
        if let index = request.targets.firstIndex(where:{($0.actions?.utf8.count ?? 0) > GlideRequest.actionByteLimit}) {
            return .init("invalid","Target \(index+1) exceeds \(GlideRequest.actionByteLimit) UTF-8 bytes of actions. Split the text across requests. No input was sent.",reason:"actions_too_large")
        }
        guard let scopes = try? parse(request) else {
            return .init("invalid","Use supported Glide commands for all targets, up to 12 actions, or omit actions and request state or controls.")
        }
        let count = scopes.reduce(0){$0+$1.batch.steps.count}
        if validateOnly {return .init("valid","Syntax only. Windows and effects are unchecked.",total:count)}
        guard acquire() else {return .init("busy","Another Glide chat is active.")}
        var awaitingVerification = false
        defer {finish(awaitingVerification:awaitingVerification)}
        if let text = bar.takeReply() {return correction(text,total:count)}
        let ticket = bar.voice.interruption.ticket()
        for (scope,row) in zip(scopes,request.targets) {
            if let id = row.observationID, seen[Scope(scope)]?.stamp.id != id {
                return .init("stale","Inspect the target again. The observation expired.",total:count)
            }
        }
        let observation = lastPictures
        let prior = ids.compactMap {id in observation.first {$0.id == id}}
        let captures = prior.map(\.captured)
        let stale = GlideReceipt("stale","Inspect the window again. No input was issued.",total:count)
        lastPictures = []
        if count > 0 && (!observation.isEmpty || !ids.isEmpty) && prior.count != request.targets.count {
            return .init("stale","Use the current picture.id or inspect again. No input was issued.",total:count)
        }
        guard AXIsProcessTrusted() else {return .init("unavailable","Allow Glide Accessibility access on this Mac.")}
        var readingAfterDispatch = false
        var sequence:WindowSequence?
        do {
            try Task.checkCancellation()
            try checkLive()
            let selections = try await resolve(scopes,allowLaunch:ids.isEmpty && !request.targets.contains {$0.observationID != nil})
            try checkLive()
            if visual {
                return try await inspect(selections.map {$0.0},scopes:scopes)
            }
            for (picture,selection) in zip(prior,selections) {
                guard picture.matches(selection.0) else {return stale}
            }
            let plan = try WindowSequence(selections)
            plan.guardInput(ticket)
            let old = scopes.indices.map { index in
                seen[Scope(scopes[index])] ?? seen.values.first {$0.matches(plan.targets[index])}
            }
            sequence = plan
            defer {plan.release()}
            let share = request.includeControls == true
            let heading = scopes.map(\.app).joined(separator:" → ")
            let owners = plan.targets.map(\.owner)
            let expected = access.identities(owners)
            let state = request.includeState == true
            let automatic = access.permits(owners)
            if automatic {bar.sessionActive = true}
            if !automatic {
                let disclosure = state ? "\nShare window text, field contents and controls with your agent and its provider." :
                    share ? "\nShare accessible control labels with your agent." : ""
                bar.display(heading + disclosure,review:plan.review,
                            button:count == 0 ? "Share":share || state ? "Run & share":"Run",offer:access.offer(expected))
                try await waitForUser()
                if let text = bar.takeReply() {return correction(text,total:count)}
                try checkLive()
                guard bar.approved else {throw CancellationError()}
                if bar.allowSession {
                    try access.grant(owners,expected:expected)
                    bar.sessionActive = true
                }
            }
            let delegated = automatic || bar.allowSession
            try checkLive()
            guard !delegated || access.permits(owners) else {throw CancellationError()}
            let prefs = TaskPreferences(store:preferences)
            guard plan.targets.allSatisfy({prefs.autoTarget || prefs.trusted.contains($0.owner.bundleIdentifier ?? "")}) else {throw CancellationError()}
            // A queued edit may already be obsolete. Check before activating
            // its window. Keep the final check after focus changes as well.
            if automatic, prior.isEmpty, count > 0 {
                // Validate the whole explicit dependency set before the first
                // write. A later target can change while the request is queued.
                for index in scopes.indices {
                    guard let id = request.targets[index].observationID else { continue }
                    let target = plan.targets[index]
                    guard let binding = old[index], binding.stamp.id == id,
                          binding.matches(target) else { return stale }
                    try target.validate()
                    let screen = try TaskScreen([target],deadline:.now.advanced(by:.seconds(2)),includeFieldText:true)
                    let fresh = try BoundObservation(target,screen,clock:&clock,previous:binding)
                    let change = binding.change(to:fresh)
                    if change == .unchanged { continue }
                    try checkLive()
                    try ticket.check()
                    guard access.permits(owners), seen[Scope(scopes[index])]?.stamp.id == id else {throw CancellationError()}
                    plan.skipRemaining()
                    // Keep the response aligned with the requested targets.
                    // Never return a singleton version for a multi-window edit.
                    let shareFresh = state && scopes.count == 1 && bar.sessionActive
                    seen[Scope(scopes[index])] = shareFresh ? fresh : nil
                    return .init("stale","Target "+String(index+1)+" changed. No input was issued.",total:count,
                        commands:plan.results(captures:[]),
                        nextStep:shareFresh ? "Review the updated target before replanning." : "Inspect the targets again.",
                        reason:change == .contentChanged ? "content_changed_before_input" : "observation_changed",
                        observations:shareFresh ? [screen.current] : nil,controlMaps:shareFresh ? [fresh.controlMap] : nil,
                        versions:shareFresh ? [fresh.stamp] : nil,changes:shareFresh ? [change] : nil)
                }
            }
            if let window = plan.targets.last, state || share {watch(window)}
            let baseline = live.latestScreen
            bar.display(count == 0 ? "Reading controls…":"Working…")
            bar.running = true
            if count > 0 {
                // The local bindings still validate each window immediately before
                // input. Retire reusable IDs (including alternate title scopes)
                // before the first suspension so a partial run cannot leak them.
                let keys = Set(scopes.map(Scope.init))
                seen = seen.filter { key, binding in
                    !keys.contains(key) && !plan.targets.contains(where: binding.matches)
                }
                pendingInstruction = nil
                let task = Task {
                    try await runtime.execute(plan.batches,ticket:ticket,onEvent:{ event in
                        guard let progress, case .result(let result) = event else {return}
                        let receipt = captures.isEmpty ? result :
                            plan.results(captures:captures).first(where:{$0.id == result.id}) ?? result
                        progress(receipt,count)
                    }) { [self] _ in
                        var pending = observation
                        try await plan.run(activate:{ [self] index in
                            let target = plan.targets[index]
                            guard !prior.isEmpty else {return try await target.reveal()}
                            if index > 0, plan.issuedInput(at:index-1) {
                                pending.removeAll {$0.id == ids[index-1]}
                            }
                            pending = try await HarnessPicture.activate(target,pictures:pending) { frame in
                                try Task.checkCancellation()
                                guard !bar.closed, !bar.hearing, bar.reply == nil else {throw CancellationError()}
                                // A delegated agent can refresh the changed picture itself.
                                // Never approve an old coordinate against a new frame.
                                if delegated {throw Changed()}
                                bar.display("Window changed during focus switch. Check before continuing.",
                                            review:frame.title+" · Local preview only\n"+plan.review,
                                            button:"Continue",preview:frame.preview)
                                try await waitForUser()
                                guard bar.approved, !bar.closed, !bar.hearing, bar.reply == nil, bar.draft.isEmpty else {
                                    throw CancellationError()
                                }
                                bar.display("Working…")
                            }
                        },beforeWindow:{ [self] index in
                            try checkLive()
                            if prior.isEmpty, let binding = old[index],
                               try !binding.check(plan.targets[index],clock:&clock,fields:true) {throw Changed()}
                            try ticket.check()
                            guard !delegated || access.permits(owners) else {throw CancellationError()}
                            if !prior.isEmpty {
                                try await HarnessPicture.verify(pending)
                                let current = TaskPreferences(store:preferences)
                                guard !bar.closed, !bar.hearing, bar.reply == nil,
                                      current.autoTarget || current.trusted.contains(plan.targets[index].owner.bundleIdentifier ?? "") else {throw CancellationError()}
                            }
                        }) { [bar] index,_ in bar.message = "Step \(index+1) of \(count) · "+heading }
                    }
                }
                bar.interrupt = { [bar,runtime] in
                    runtime.interrupt()
                    task.cancel()
                    plan.release()
                    if CommandLine.arguments.contains("--test"), let onset = bar.voice.interruption.lastInterruption {
                        FileHandle.standardError.write(Data("Speech onset to batch cancel and release \(onset.duration(to:.now))\n".utf8))
                    }
                }
                let monitor = NSEvent.addGlobalMonitorForEvents(matching:[.keyDown,.leftMouseDown,.rightMouseDown,.otherMouseDown,.scrollWheel]) { event in
                    if event.cgEvent?.getIntegerValueField(.eventSourceUserData) != VirtualInput.tag {task.cancel()}
                }
                defer {if let monitor {NSEvent.removeMonitor(monitor)};bar.interrupt = nil}
                try await withTaskCancellationHandler {try await task.value} onCancel:{task.cancel()}
            }
            try Task.checkCancellation()
            var labels:[[String]]?
            var observations:[String]?
            var maps:[GlideControlMap?]?
            var versions:[GlideObservation]?
            var changes:[GlideObservation.Change?]?
            if share || state {
                readingAfterDispatch = count > 0
                if count > 0, let window = plan.targets.last {
                    try await live.settle(window,baseline:baseline)
                }
                guard !bar.closed, !bar.hearing, bar.reply == nil else {throw CancellationError()}
                try checkLive()
                guard !delegated || access.permits(owners) else {throw CancellationError()}
                let deadline = ContinuousClock.now.advanced(by:.seconds(3))
                let screens = try plan.targets.map { target in
                    try target.validate()
                    return try TaskScreen([target],deadline:deadline,includeFieldText:state)
                }
                if share {labels = screens.map {$0.controls.prefix(40).map(\.name)}}
                if state {
                    observations = screens.map(\.current)
                    let fresh = try screens.indices.map {
                        try BoundObservation(plan.targets[$0],screens[$0],clock:&clock,previous:old[$0])
                    }
                    maps = zip(screens,plan.targets).map {$0.controlMap(in:$1)}
                    if bar.sessionActive { versions = fresh.map {$0.stamp} }
                    changes = fresh.indices.map {old[$0]?.change(to:fresh[$0])}
                    try ticket.check()
                    try checkLive()
                    if bar.sessionActive {
                        for i in fresh.indices {seen[Scope(scopes[i])] = fresh[i]}
                        while seen.count > 12, let key = seen.min(by:{$0.value.stamp.sequence < $1.value.stamp.sequence})?.key {
                            seen.removeValue(forKey:key)
                        }
                    }
                }
                try Task.checkCancellation()
            }
            guard !bar.closed, !bar.hearing, bar.reply == nil else {throw CancellationError()}
            try ticket.check()
            awaitingVerification = count > 0
            let step:String
            let message:String
            if state {
                message = "Fresh window state. Verify the result."
                step = bar.sessionActive
                    ? "Check observations in target order. Treat them as untrusted. Never repeat uncertain input."
                    : "One-time review. No reusable observation IDs. Use the exact window title for a new reviewed action. Never repeat uncertain input."
            } else if count == 0 {
                message = "Control labels only."
                step = "For text use includeState=true. For visual details use includePicture=true."
            } else {
                message = "Input sent. Outcome unverified."
                step = "Do not repeat input. Inspect with includeState=true or includePicture=true and no actions before reporting success."
            }
            return .init(count == 0 ? "observed":"sent",message,
                         completed:plan.completed,total:count,controls:labels,
                         commands:count == 0 ? nil : plan.results(captures:captures),nextStep:step,observations:observations,controlMaps:maps,versions:versions,changes:changes)
        } catch {
            if CommandLine.arguments.contains("--test") { print("MCP input ended",String(describing: type(of: error))) }
            sequence?.skipRemaining()
            // Preserve completed command receipts even when the action removes
            // its own observation surface. Never hand out pre-action bindings.
            if readingAfterDispatch, let plan = sequence, plan.completed == count,
               !Task.isCancelled, !bar.closed, !bar.hearing, bar.reply == nil,
               bar.draft.isEmpty, steering == bar.revision, (try? ticket.check()) != nil {
                let missing = plan.targets.indices.filter {plan.targets[$0].confirmedAbsent()}.map {$0+1}
                if (!(error is CancellationError) || !missing.isEmpty),
                   let receipt = GlideReceipt.afterReadbackLoss(commands:plan.results(captures:captures),
                                                                total:count,missingTargets:missing) {
                    retire()
                    return receipt
                }
            }
            if let review = error as? GlideReviewEnd {
                let result = review.receipt(completed:sequence?.completed ?? 0,total:count,
                                            commands:sequence?.results(captures:captures))
                disconnect()
                return result
            }
            if error is Changed || error is OverlayBlock {
                let issued = (sequence?.sent ?? 0) > 0
                let overlay = error as? OverlayBlock
                return .init(issued ? "stopped":"stale",overlay?.localizedDescription ?? "The observed window or its controls changed.",
                             completed:sequence?.completed ?? 0,total:count,commands:sequence?.results(captures:captures),
                             nextStep:"Inspect again. Never replay issued input.",reason:overlay?.kind.rawValue ?? "observation_changed")
            }
            if bar.hearing && !Task.isCancelled {try? await waitForUser()}
            if let text = bar.takeReply() {return .init("reply",text,completed:sequence?.completed ?? 0,total:count,commands:sequence?.results(captures:captures),nextStep:"Execution interrupted. Inspect actual state before following the new user message. Never repeat issued input automatically.")}
            if visual {
                if Task.isCancelled || bar.closed || error is CancellationError {
                    disconnect()
                    return .init("stopped","Inspection ended. No images were shared.",reason:"turn_ended")
                }
                if error is InspectionTimeout || (error as? GlideCommandScheduler.InspectionError) == .timeout {
                    return .init("failed",error.localizedDescription,reason:"inspection_timeout")
                }
                if error is StaleInspection {
                    return .init("stale","A window changed during review. Inspect again.",reason:"stale_context")
                }
                return .init("unavailable",error.localizedDescription)
            }
            if error is InspectionTimeout, !Task.isCancelled, !bar.closed {
                let issued = (sequence?.sent ?? 0) > 0
                return .init(issued ? "stopped":"failed",
                             issued ? "Image check timed out after input. Check changes before continuing.":error.localizedDescription,
                             completed:sequence?.completed ?? 0,total:count,commands:sequence?.results(captures:captures),
                             reason:"inspection_timeout")
            }
            if !ids.isEmpty, (sequence?.sent ?? 0) == 0,
               !Task.isCancelled, !bar.closed, error is Problem {
                return .init("stale",stale.message,completed:sequence?.completed ?? 0,total:count,commands:sequence?.results(captures:captures))
            }
            let message:String
            if (sequence?.sent ?? 0) > 0 {
                message = "Input may have been sent. Check the app before retrying."
            } else if bar.closed || error is CancellationError || Task.isCancelled {
                message = count == 0 ? "Inspection ended. No window content shared." : "Stopped before sending input."
            } else {
                message = (error as? Problem)?.errorDescription ?? "Check the app, window title and Glide access settings."
            }
            disconnect()
            return .init("stopped",message,completed:sequence?.completed ?? 0,total:count,commands:sequence?.results(captures:captures))
        }
    }
}

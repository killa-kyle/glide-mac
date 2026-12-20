import SwiftUI

struct AgentPanel:View {
    @ObservedObject var agent:TaskSession
    @ObservedObject private var prefs = TaskPreferences.shared
    @FocusState private var editingGoal:Bool
    @State private var model = false
    @State private var settings = false
    @State private var inspect = false
    @State private var memory = false
    @State private var voiceSettings = false
    @State private var available:[NSRunningApplication] = []
    private func refresh() {
        available = NSWorkspace.shared.runningApplications.filter {
            $0.activationPolicy == .regular && $0.processIdentifier != getpid() && $0.bundleIdentifier != nil
        }.sorted { ($0.localizedName ?? "") < ($1.localizedName ?? "") }
    }
    private var running:Bool {agent.busy || agent.active}
    private var showActivity:Bool {
        running || agent.ready || !agent.proposal.isEmpty || !agent.history.isEmpty ||
        (!agent.status.isEmpty && agent.status != TaskSession.initialStatus && agent.status != TaskSession.autoStatus)
    }

    var body:some View {
        VStack(alignment:.leading,spacing:18) {
            HStack(spacing:10) {
                Image(nsImage:NSApp.applicationIconImage).resizable().frame(width:40,height:40)
                VStack(alignment:.leading,spacing:2) {
                    Text("Glide").font(.system(size:19,weight:.semibold))
                    Button {model = true} label:{
                        HStack(spacing:4) {
                            Text(agent.route.planSession != nil ? "ChatGPT" : agent.route.apple ? "Apple Intelligence" : agent.route.provider.rawValue)
                            Image(systemName:"chevron.down").font(.caption2.bold())
                        }.font(.callout).foregroundStyle(.secondary)
                    }.buttonStyle(.plain).disabled(running).help("Change connection")
                }
                Spacer()
                Button {memory = true} label:{Image(systemName:"clock.arrow.circlepath")}
                    .help("Conversation history").accessibilityLabel("Conversation history")
                SettingsLink {Image(systemName:"gearshape")}.help("Settings").accessibilityLabel("Settings")
            }.buttonStyle(.borderless).font(.title3)
            VStack(alignment:.leading,spacing:18) {
                Group {
                    if running {
                        Text(agent.goal).textSelection(.enabled).lineLimit(5)
                    } else {
                        TextField("Ask Glide…",text:$agent.draft,axis:.vertical)
                            .textFieldStyle(.plain).lineLimit(2...6)
                            .focused($editingGoal).onSubmit {agent.submitDraft()}
                    }
                }.font(.system(size:17)).frame(maxWidth:.infinity,alignment:.leading)
                HStack(spacing:12) {
                    if running {
                        Button("Review"){inspect=true}
                        Text(agent.progress).font(.callout).foregroundStyle(.secondary).lineLimit(1)
                        Spacer()
                        Button("Change task"){agent.changeTask();editingGoal = true}.keyboardShortcut("r",modifiers:.command)
                        Button("Stop"){agent.stop()}.keyboardShortcut(.cancelAction)
                    } else {
                        Button {agent.listen()} label:{
                            SwiftUI.Label(agent.voice.enabled ? "Stop listening":"Speak to Glide",systemImage:agent.voice.enabled ? "mic.slash.fill":"mic.fill")
                        }.buttonStyle(.plain).foregroundStyle(agent.voice.enabled ? Color.accentColor : .secondary)
                        Button {voiceSettings = true} label:{Image(systemName:"slider.horizontal.3")}
                            .buttonStyle(.borderless).accessibilityLabel("Voice settings").help("Voice settings")
                            .disabled(agent.voice.enabled)
                        Spacer()
                        Button {agent.submitDraft()} label:{
                            Image(systemName:"arrow.up").font(.system(size:16,weight:.bold)).foregroundStyle(.white)
                                .frame(width:32,height:32).background(Color.accentColor,in:Circle())
                        }.buttonStyle(.plain).keyboardShortcut(.defaultAction)
                            .accessibilityLabel("Send task").help("Send task (Return)")
                            .disabled(agent.draft.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty)
                    }
                }
            }.padding(16).background(.background.opacity(0.7),in:RoundedRectangle(cornerRadius:18))
                .overlay(RoundedRectangle(cornerRadius:18).strokeBorder(editingGoal ? Color.accentColor.opacity(0.55) : Color.secondary.opacity(0.22)))
            HStack {
                Menu {
                    Button("Choose automatically"){prefs.autoTarget = true}
                    Button("Use trusted apps only"){prefs.autoTarget = false}
                    if !prefs.autoTarget {
                        Divider()
                        ForEach(available,id:\.processIdentifier) { app in
                            if let key = app.bundleIdentifier, !prefs.trusted.contains(key) {
                                Button("Trust "+(app.localizedName ?? key)){prefs.trusted.append(key)}.disabled(prefs.trusted.count >= 2)
                            }
                        }
                        Button("Refresh list"){refresh()}
                    }
                } label:{ SwiftUI.Label(prefs.autoTarget ? "Auto-select apps":"Trusted apps",systemImage:"macwindow.on.rectangle") }
                    .menuStyle(.borderlessButton).fixedSize()
                Spacer()
                Button {settings = true} label:{SwiftUI.Label(prefs.mode.rawValue,systemImage:prefs.mode.symbol)}
                    .buttonStyle(.borderless)
            }.disabled(running).padding(.horizontal,4)
            if !prefs.autoTarget {
                HStack {
                    if prefs.trusted.isEmpty {Text("Choose an app from Trusted apps to get started.").foregroundStyle(.secondary)}
                    ForEach(prefs.trusted,id:\.self) { key in
                        Button {prefs.trusted.removeAll{$0 == key}} label:{
                            SwiftUI.Label(available.first(where:{$0.bundleIdentifier == key})?.localizedName ?? key,systemImage:"xmark.circle")
                        }.help("Remove from trusted apps")
                    }
                }.disabled(running)
            }
            if showActivity {
            Divider()
            ScrollView {
                VStack(alignment:.leading,spacing:9) {
                    HStack(alignment:.top) {
                        if agent.busy {ProgressView().controlSize(.small)}
                        Text(agent.status).textSelection(.enabled)
                    }
                    if !agent.proposal.isEmpty {
                        Text(agent.proposal).font(.body.monospaced()).textSelection(.enabled)
                    }
                    ForEach(agent.history.indices.reversed(),id:\.self) { i in
                        SwiftUI.Label(agent.history[i],systemImage:"checkmark.circle.fill").foregroundStyle(.secondary)
                    }
                }.frame(maxWidth:.infinity,alignment:.leading)
            }.frame(height:running || !agent.history.isEmpty || !agent.proposal.isEmpty ? 115:64)
            Group {
            if !agent.proposal.isEmpty {
                Button(agent.reviewLabel){ [review = agent.reviewID] in agent.apply(review:review) }.disabled(agent.hearing).disabled(agent.busy).buttonStyle(.borderedProminent)
            } else if agent.ready {
                Button("Review data for "+agent.route.host){inspect=true}.buttonStyle(.borderedProminent)
            } else if agent.accessRequest != nil {
                Button("Set Up Accessibility"){AccessibilitySetup.shared.present {}}

            }
            }
            }
        }.onAppear {refresh()}
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for:NSWorkspace.didLaunchApplicationNotification)) { _ in refresh() }
        .onChange(of:prefs.autoTarget) { _,_ in agent.resetScope() }
        .onChange(of:prefs.trusted) { _,_ in agent.resetScope() }
        .onChange(of:prefs.mode) { _,_ in if agent.active {agent.stop("Approval changed. Start again.")} }
        .onChange(of:prefs.allowed) { _,_ in if agent.active {agent.stop("Approval changed. Start again.")} }
        .onDisappear{if agent.active || agent.busy {agent.stop()}}
        .sheet(isPresented:$voiceSettings) { VoiceSettings(agent:agent) }
        .sheet(isPresented:$memory) { ConversationPanel(agent:agent) }
        .sheet(isPresented:$settings) { VStack {TaskSettings();Button("Done"){settings=false}.keyboardShortcut(.defaultAction).padding(.bottom,18)} }
        .sheet(isPresented:$model) { AgentConnection(agent:agent) }
        .sheet(isPresented:$inspect) {
            VStack(alignment:.leading,spacing:14) {
                Text(agent.route.host).font(.headline)
                Text(agent.route.planSession != nil ? "Shared directly with OpenAI using your ChatGPT plan." : agent.route.apple ? "On-device window context" : "This text, command rules, model ID and any key go directly to this endpoint. The provider may store it and charge you.")
                if let review = agent.picture {
                    Text(review.frames.count == 1 ? "Includes the entire window" : "Includes all \(review.frames.count) windows").font(.headline)
                    ScrollView {
                        ForEach(review.frames.indices,id:\.self) { index in
                            let frame = review.frames[index]
                            VStack(alignment:.leading,spacing:5) {
                                Text("\(index+1) · "+frame.title).font(.subheadline).lineLimit(2)
                                Image(nsImage:frame.preview).resizable().scaledToFit()
                                    .frame(maxWidth:490,maxHeight:210).accessibilityLabel(frame.title)
                            }.padding(.bottom,8)
                        }
                    }.frame(height:review.frames.count == 1 ? 246 : 305)
                    Text("Check for private information. Task sharing includes new content in these windows for up to two minutes.").foregroundStyle(.secondary)
                } else {Text("No screenshot included.").foregroundStyle(.secondary)}
                ScrollView {Text(agent.payload.isEmpty ? "No active task" : agent.payload).textSelection(.enabled).font(.body.monospaced()).frame(maxWidth:.infinity,alignment:.leading)}.frame(height:agent.picture == nil ? 300:130)
                let named = agent.namedTaskApps
                if !named.isEmpty {
                    Text(agent.namedSharingLabel(named)).fixedSize(horizontal:false,vertical:true)
                    Button("Allow for this task") { [review = agent.reviewID] in
                        agent.sendNamedTask(review:review,apps:named)
                        if !agent.ready {inspect=false}
                    }.buttonStyle(.borderedProminent)
                }
                HStack {
                    Button("Close"){inspect=false}
                    Spacer()
                    if agent.ready && !agent.hearing {
                        Button(agent.route.apple ? "Use once" : (agent.picture?.frames.count ?? 0) > 1 ? "Send all once" : "Send once"){ [review = agent.reviewID] in inspect=false;agent.send(review:review)}
                        if let label = agent.engineSharingLabel {
                            Button(label) { [review = agent.reviewID] in
                                inspect=false
                                agent.send(review:review,forTask:true)
                            }
                        } else if agent.canShareTaskWindows {
                            Button("Share these windows for this task") { [review = agent.reviewID] in
                                inspect=false
                                agent.send(review:review,forTask:true)
                            }.help("Share updated images and text from these windows for up to two minutes. Stop the task to end sharing.")
                        }
                        if agent.mayRememberSharing { Button("Allow for these apps this session"){ [review = agent.reviewID] in inspect=false;agent.send(review:review,remember:true)}.buttonStyle(.borderedProminent) }
                    }
                }
            }.padding(24).frame(width:560)
        }
    }
}

struct AgentConnection:View {
    @State private var signingIn:Task<Void,Never>?
    @State private var signInError = ""
    @State private var models = [ChatGPTPlan.Model]()
    @State private var catalogIssue = ""
    @State private var refreshID = UUID()

    private func refreshModels(_ token:String) async {
        models = []
        catalogIssue = ""
        do {
            let choices = try await ChatGPTPlan.catalog(token:token)
            guard !Task.isCancelled, agent.route.planSession == token else {return}
            models = choices
            if choices.isEmpty {catalogIssue = "No models were listed for this account."}
        } catch {
            guard !Task.isCancelled, agent.route.planSession == token else {return}
            catalogIssue = "Could not load your ChatGPT model list."
        }
    }

    private func cancelLogin() {
        signingIn?.cancel()
        signingIn = nil
        signInError = ""
    }

    @State private var signingOut = false
    private func signOut() {
        cancelLogin()
        UserDefaults.standard.removeObject(forKey:"ChatGPT.windowImages")
        signingOut = true
        agent.stop()
        agent.route = .chatGPT
        UserDefaults.standard.set(false,forKey:"ChatGPT.selected")
        Task { @MainActor in
            do {
                if try await !ChatGPTSignIn.signOut() {
                    signInError = "Signed out locally. Remote revocation was not confirmed. Disconnect Glide in ChatGPT Settings."
                }
            } catch {signInError = "Could not clear the saved session. Unlock Keychain and retry sign-out."}
            signingOut = false
        }
    }

    private func signIn(interactive:Bool = true,differentAccount:Bool = false) {
        cancelLogin()
        signingIn = Task { @MainActor in
            do {
                let token:String
                if let saved = try await ChatGPTSignIn.restore() {token = saved}
                else if interactive {token = try await ChatGPTSignIn.signIn(differentAccount:differentAccount)}
                else {if !Task.isCancelled {agent.route.planSession = "";signingIn = nil};return}
                guard !Task.isCancelled, agent.route.planSession != nil else {return}
                if differentAccount {
                    UserDefaults.standard.removeObject(forKey:"ChatGPT.windowImages")
                    agent.route.pictures = false
                }
                agent.route.planSession = token
                UserDefaults.standard.set(true,forKey:"ChatGPT.selected")
            } catch {
                guard !Task.isCancelled else {return}
                agent.route.planSession = ""
                signInError = (error as? Problem)?.errorDescription ?? "Sign-in could not finish. Check your connection and try again."
            }
            signingIn = nil
            if interactive {NSApp.activate(ignoringOtherApps:true)}
        }
    }

    @ObservedObject var agent:TaskSession
    @Environment(\.dismiss) private var dismiss
    var body:some View {
        VStack(alignment:.leading,spacing:16) {
            Text("Choose a model").font(.title2.bold())
            Picker("Inference",selection:Binding(
                get:{agent.route.apple ? 0 : agent.route.planSession != nil ? 1 : 2},
                set:{choice in
                    cancelLogin()
                    agent.route = choice == 1 ? .chatGPT : TaskRoute(apple:choice == 0)
                    UserDefaults.standard.set(false,forKey:"ChatGPT.selected")
                    if choice == 1 {signIn(interactive:false)}
                    agent.resetScope()
                })) {
                Text("On Mac").tag(0)
                Text("ChatGPT").tag(1)
                Text("Bring your own").tag(2)
            }.pickerStyle(.segmented).disabled(signingOut)
            if agent.route.planSession != nil {
                if signingOut {ProgressView("Signing out…")} else if signingIn != nil {
                    HStack {
                        ProgressView().controlSize(.small)
                        Text("Finish signing in with your browser.")
                        Spacer()
                        Button("Cancel"){cancelLogin()}
                    }
                } else if let token = agent.route.planSession, !token.isEmpty {
                    SwiftUI.Label("Connected to ChatGPT",systemImage:"checkmark.circle.fill")
                    Group {
                        if !models.isEmpty {
                            Picker("Desktop model",selection:$agent.route.model) {
                                if !models.contains(where:{$0.slug == agent.route.model}) {
                                    Text(agent.route.model+" (unlisted)").tag(agent.route.model)
                                }
                                ForEach(models) {model in Text(model.display_name).tag(model.slug)}
                            }
                        } else if !catalogIssue.isEmpty {
                            HStack {
                                Text(catalogIssue)
                                Button("Retry"){refreshID = UUID()}
                            }
                        } else {ProgressView("Loading models…").controlSize(.small)}
                    }.task(id:refreshID) {await refreshModels(token)}
                    Toggle("Include window images",isOn:Binding(get:{agent.route.pictures},set:{ enabled in
                        UserDefaults.standard.set(enabled,forKey:"ChatGPT.windowImages")
                        agent.route.pictures = enabled
                    }))
                    if agent.route.pictures {
                        Text("Shares the whole selected window with ChatGPT, including visible private content.").font(.caption)
                    }
                    Button("Sign out"){signOut()}
                } else {
                    HStack {
                        Button("Continue with ChatGPT"){signIn()}.buttonStyle(.borderedProminent)
                        if UserDefaults.standard.data(forKey:"ChatGPT.registration") != nil {
                            Button("Use another account"){signIn(differentAccount:true)}
                        }
                    }
                    if !signInError.isEmpty {
                        Text(signInError).foregroundStyle(.red)
                        Button("Clear saved session"){signOut()}
                    }
                }
                Text("Auto mode uses your ChatGPT plan. With Full access, tasks can share text and enabled window images from trusted apps or running apps you name. Glide saves your session in this Mac’s Keychain until you sign out.").foregroundStyle(.secondary)
            } else if !agent.route.apple {
                Picker("Provider",selection:$agent.route.provider) {
                    ForEach(Connection.allCases,id:\.self) {p in Text(p.rawValue).tag(p)}
                }.onChange(of:agent.route.provider) { _,_ in agent.route.key="";agent.route.custom="";agent.route.desktopEngine = [.openai,.duplex,.chatStream].contains(agent.route.provider);agent.route.model=agent.route.provider == .openai ? "gpt-4.1-mini" : "" }
                if agent.route.provider.url.isEmpty { TextField(agent.route.provider == .duplex ? "Streaming URL (wss://)" : "Chat Completions URL",text:$agent.route.custom).onChange(of:agent.route.custom){_,_ in agent.route.key=""} }
                else {Text(agent.route.address).font(.callout.monospaced())}
                if agent.route.provider == .chatStream {
                    Text("Auto mode sends approved observations and action results to your model. A changed view can start another billable request. Use HTTPS or local HTTP on 127.0.0.1.").font(.caption)
                }
                if agent.route.provider == .duplex {
                    Text("Auto streams approved observations and results to your server. Use WSS or local ws://127.0.0.1. For OpenRouter Realtime use wss://openrouter.ai/api/alpha/realtime with a vision model such as microsoft/azure-realtime. MiniCPM-o video uses /v1/realtime?mode=video.").font(.caption)
                }
                if agent.route.provider == .openai {
                    Toggle("Let OpenAI plan across apps in Auto mode",isOn:$agent.route.desktopEngine)
                }
                TextField("Model ID",text:$agent.route.model)
                SecureField(agent.route.provider.local || [.duplex,.chatStream].contains(agent.route.provider) ? "Optional key" : "API key",text:$agent.route.key)
                Toggle("Include selected window images for vision models",isOn:$agent.route.pictures)
                if agent.route.pictures {
                    Text("Review each step or share updates for one task. Each selected window is shared in full and may contain private content.").foregroundStyle(.secondary)
                }
                Text("Review the first request before connecting. The endpoint can receive app text, window titles, goals and prior steps. Keys stay in memory.").foregroundStyle(.secondary)
            } else {
                if #available(macOS 26.0,*) {
                    Toggle("Plan across apps in Auto mode",isOn:$agent.route.desktopEngine)
                }
                Text("Apple Intelligence uses app text on this Mac. No hosted fallback.").foregroundStyle(.secondary)
            }
            HStack {
                Button(agent.route.planSession != nil ? "Use On Mac" : "Disconnect"){
                    cancelLogin()
                    UserDefaults.standard.set(false,forKey:"ChatGPT.selected")
                    agent.route = TaskRoute();agent.resetScope();dismiss()
                }.disabled(signingOut)
                Spacer()
                Button("Done"){dismiss()}.keyboardShortcut(.defaultAction).disabled(signingIn != nil || signingOut)
            }
        }.padding(24).frame(width:470).textFieldStyle(.roundedBorder)
        .onAppear {
            if agent.route.planSession != nil {signIn(interactive:false)}
        }
        .onDisappear {cancelLogin()}
        .onChange(of:agent.route.desktopEngine){_,_ in agent.resetScope()}
        .onChange(of:agent.route.pictures){_,_ in agent.resetScope()}
        .onChange(of:agent.route.address){_,_ in agent.resetScope()}
        .onChange(of:agent.route.planSession){_,_ in agent.resetScope()}
        .onChange(of:agent.route.key){_,_ in agent.resetScope()}
        .onChange(of:agent.route.model){_,_ in agent.resetScope()}
        .onChange(of:agent.route.apple){_,_ in agent.route.key="";agent.resetScope()}
    }
}

struct ConversationPanel:View {
    @ObservedObject var agent:TaskSession
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var limit = 16
    @State private var removeCopy = false
    var body:some View {
        let results = agent.conversation.matches(query,limit:limit+1)
        VStack(alignment:.leading,spacing:14) {
            Text("Conversation").font(.title2.bold())
            Picker("Keep conversation on this Mac",selection:Binding(get:{agent.retention},set:{ period in
                if period == .session {removeCopy = true} else {agent.setRetention(period)}
            })) {
                ForEach(ConversationArchive.Retention.allCases,id:\.self) { option in Text(option.label).tag(option) }
            }.disabled(agent.active || agent.busy)
            Text(agent.retention == .session
                ? "Up to 128 turns stay in memory. Choose a duration to save requests and replies encrypted on this Mac."
                : "Saved history resumes with the same apps and model. Changing scope or starting a new conversation clears the saved copy.").foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
            if !agent.archiveIssue.isEmpty {Text(agent.archiveIssue).foregroundStyle(.orange).fixedSize(horizontal:false,vertical:true)}
            TextField("Search requests and replies",text:$query).onChange(of:query) { _,_ in limit = 16 }
            ScrollView {
                LazyVStack(alignment:.leading,spacing:12) {
                    if results.isEmpty {
                        Text(agent.awaitingRestore ? "History will be checked when you start a task." : query.isEmpty ? "No completed turns yet." : "No matching turns.")
                    }
                    ForEach(results.prefix(limit)) { entry in
                        VStack(alignment:.leading,spacing:4) {
                            SwiftUI.Label(entry.value.request,systemImage:entry.value.source == .spoken ? "mic" : "keyboard").font(.headline)
                            Text(entry.value.response).foregroundStyle(.secondary)
                        }
                        Divider()
                    }
                    if results.count > limit {Button("Show earlier turns"){limit += 16}}
                }.textSelection(.enabled).frame(maxWidth:.infinity,alignment:.leading)
            }.frame(height:240)
            Text("Only the latest eight turns from this launch can be used as model context.").font(.caption).foregroundStyle(.secondary)
            if !agent.route.apple {
                Text("In Full Access, a direct follow-up can include Glide’s last answer for the same window. New conversation clears it.").font(.caption)
                Toggle("Include wider conversation history in requests to "+agent.route.host,isOn:$agent.shareConversation)
                    .disabled(agent.active || agent.busy || agent.conversation.turns.isEmpty)
                Text("Review each request before sending. Your provider may retain this text.").font(.caption)
            }
            HStack {
                Button("New conversation"){agent.newConversation();dismiss()}
                Spacer()
                Button("Done"){dismiss()}.keyboardShortcut(.defaultAction)
            }
        }.padding(22).frame(width:480)
        .onAppear {agent.expireHistory()}
        .alert("Remove saved history from this Mac?",isPresented:$removeCopy) {
            Button("Cancel",role:.cancel){}
            Button("Remove saved copy",role:.destructive){agent.setRetention(.session)}
        } message: {Text("The current conversation stays in memory until you quit.")}
    }
}

private struct VoiceSettings:View {
    @ObservedObject var agent:TaskSession
    @Environment(\.dismiss) private var dismiss
    @AppStorage("ReadReplies") private var speak = false
    @State private var cloud = false
    @State private var key = ""
    var body:some View {
        VStack(alignment:.leading,spacing:14) {
            Text("Voice input").font(.title2.bold())
            Toggle("Read replies aloud",isOn:$speak)
            Picker("Recognition",selection:$cloud) {
                Text("On this Mac").tag(false)
                Text("OpenAI Realtime").tag(true)
            }.pickerStyle(.segmented).disabled(agent.route.planSession != nil)
            if cloud {
                SecureField("OpenAI API key",text:$key).textFieldStyle(.roundedBorder)
                if !agent.route.apple && agent.route.provider == .openai && !agent.route.key.isEmpty {
                    Button("Use my OpenAI model key"){key = agent.route.key}
                }
                Text("Start Voice streams microphone audio to OpenAI, including during replies. API charges apply. The key stays in memory until you switch back or quit.")
                Text("Say “Hey Glide” during a reply, then wait for Listening. Use headphones to reduce echo.")
            } else {
                Text("US English recognition stays on this Mac. Switching back clears the voice key.")
            }
            HStack {
                Button("Cancel"){dismiss()}.keyboardShortcut(.cancelAction)
                Spacer()
                Button("Save"){
                    agent.voiceKey = cloud ? key.trimmingCharacters(in:.whitespacesAndNewlines) : ""
                    agent.openAIVoice = cloud
                    dismiss()
                }.keyboardShortcut(.defaultAction).disabled(agent.voice.enabled || (cloud && key.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty))
            }
        }.padding(24).frame(width:440).fixedSize(horizontal:false,vertical:true)
        .onAppear {cloud=agent.route.planSession == nil && agent.openAIVoice;key=agent.voiceKey}
    }
}

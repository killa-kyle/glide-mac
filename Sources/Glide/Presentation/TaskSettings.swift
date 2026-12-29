import SwiftUI

enum SettingsPage: String, CaseIterable {
    case approvals = "Approvals", screen = "Screen & voice", connections = "Connected apps"
    static let key = "Glide.settingsPage"
}

extension ApprovalMode {
    // The raw values also identify stored permissions. Change only the visible labels.
    var displayTitle: String {
        switch self {
        case .ask: "Ask every time"
        case .balanced: "Ask before most actions"
        case .full, .custom: rawValue
        }
    }

    fileprivate var explanation: String {
        switch self {
        case .ask: "Review each click and edit."
        case .balanced: "Allow simple navigation and filling empty fields."
        case .full: "Glide can send and delete without asking."
        case .custom: "Choose which actions Glide can take on its own."
        }
    }
}

struct TaskSettings: View {
    @ObservedObject var agent: TaskSession
    @ObservedObject private var prefs = TaskPreferences.shared
    @AppStorage(SettingsPage.key) private var page = SettingsPage.approvals
    @AppStorage(SignedMCPHost.key) private var trustedHost = ""
    @AppStorage(SignedMCPHost.delegationKey) private var approvalHost = ""
    @State private var warn = false
    @State private var hovered: ApprovalMode?

    private var delegated: Bool { !trustedHost.isEmpty && approvalHost == trustedHost }

    // Only the complete signing identity can supply a friendly name for a command-line app.
    // Never use client-provided names or a bundle identifier alone for an approval.
    private var hostName: String? {
        trustedHost == "Q6L2SF6YDW/com.anthropic.claude-code" ? "Claude Code" : nil
    }

    var body: some View {
        VStack(spacing: 0) {
            Picker("Settings", selection: $page) {
                ForEach(SettingsPage.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
            .labelsHidden().pickerStyle(.segmented).padding(.horizontal, 24).padding(.top, 16)
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    switch page {
                    case .approvals: approvals
                    case .screen: screen
                    case .connections: connections
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(24)
            }
            .id(page)
            .scrollBounceBehavior(.basedOnSize)
        }
        .frame(width: 490, height: min(540, (NSScreen.main?.visibleFrame.height ?? 700) - 80))
        .alert("Enable full access?", isPresented: $warn) {
            Button("Cancel", role: .cancel) {}
            Button("Enable full access", role: .destructive) { prefs.mode = .full }
        } message: {
            Text("Glide can send or delete without asking. With automatic app selection, it can control any regular app except Glide and excluded credential apps. It can share window titles, text and any screen pictures you allow throughout the conversation. Full access stays on until you change it.")
        }
    }

    @ViewBuilder private var approvals: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("When should Glide ask?").font(.title2.weight(.semibold)).padding(.bottom, 4)
            ForEach(ApprovalMode.allCases, id: \.self) { mode in
                let selected = prefs.mode == mode
                Button {
                    if !selected {
                        if mode == .full { warn = true } else { prefs.mode = mode }
                    }
                } label: {
                    HStack(alignment: .top, spacing: 12) {
                        Image(systemName: selected ? "circle.inset.filled" : "circle")
                            .font(.system(size: 15)).frame(width: 16, height: 17)
                            .foregroundStyle(selected ? Color.accentColor : .secondary).accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(mode.displayTitle).fontWeight(.medium)
                            Text(mode.explanation).font(.callout)
                                .foregroundStyle(mode == .full ? Color.orange : .secondary)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.vertical, 8).contentShape(Rectangle())
                    .background(hovered == mode ? Color.primary.opacity(0.06) : .clear,
                                in: RoundedRectangle(cornerRadius: 6).inset(by: -4))
                }
                .buttonStyle(.plain).onHover { hovered = $0 ? mode : nil }
                .accessibilityAddTraits(selected ? .isSelected : [])
                .accessibilityLabel(mode.displayTitle).accessibilityHint(mode.explanation)
            }
            if prefs.mode == .custom {
                HStack(spacing: 16) {
                    ForEach(["fill","press","check","uncheck"], id: \.self) { key in
                        Toggle(key.capitalized, isOn: Binding(get: { prefs.allowed.contains(key) }, set: { on in
                            if on { prefs.allowed.insert(key) } else { prefs.allowed.remove(key) }
                        }))
                    }
                }.padding(.leading, 28)
            }
        }
        Toggle("Allow system shortcuts when Glide selects apps", isOn: $prefs.symbolicHotKeys)
            .help("Allow navigation and Spotlight searches. Screenshots and system settings changes still require review.")
        if !trustedHost.isEmpty {
            Divider()
            Button { page = .connections } label: {
                HStack {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(delegated ? "\(hostName ?? "A connected app") manages its own approvals" : hostName ?? "Connected app")
                            .fontWeight(.medium)
                        Text(delegated ? "With automatic app selection, it can send and delete without asking here." : "Review access and manage trust.")
                            .font(.callout).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Image(systemName: "chevron.right").foregroundStyle(.secondary)
                }.contentShape(Rectangle())
            }.buttonStyle(.plain)
        }
        Text("These choices stay on until you change them. Glide checks action labels and can miss risks. Stop cancels future steps.")
            .font(.callout).foregroundStyle(.secondary)
    }

    @ViewBuilder private var screen: some View {
        Text("Screen access").font(.title2.weight(.semibold))
        if agent.canSendPictures { ScreenPictureSetting(agent: agent) }
        VStack(alignment: .leading, spacing: 6) {
            Toggle("Capture the last trusted window when I focus the Glide bar", isOn: $prefs.warmCapture)
            Text("Glide captures up to five seconds on this Mac. Focusing the bar sends nothing, records no audio and takes no actions.")
                .font(.callout).foregroundStyle(.secondary)
        }
        Divider()
        VoiceSettings(agent: agent)
    }

    @ViewBuilder private var connections: some View {
        if trustedHost.isEmpty {
            Text("No trusted apps").font(.title2.weight(.semibold))
            Text("Apps you trust to control your Mac through Glide will appear here.").foregroundStyle(.secondary)
        } else {
            Text(hostName ?? "Trusted app").font(.title2.weight(.semibold))
            if hostName == nil { identity }
            Toggle("Let \(hostName ?? "this app") manage approvals", isOn: Binding(
                get: { delegated },
                set: { [trustedHost] enabled in
                    guard !trustedHost.isEmpty, trustedHost == self.trustedHost else { return }
                    approvalHost = enabled ? trustedHost : ""
                }))
            Text("When Glide selects apps automatically, this allows every connection from \(hostName ?? "the trusted app") to read and control eligible apps, including sending and deleting, even when Glide normally asks first. Glide can’t tell which chat mode you’re using.")
            Text("Without this permission, trusted connections require automatic app selection and full access.")
                .font(.callout).foregroundStyle(.secondary)
            if hostName != nil {
                Divider()
                DisclosureGroup("App identity") { identity.padding(.top, 8) }
            }
            Divider()
            Button(hostName.map { "Remove trust for " + $0 } ?? "Remove trust") {
                approvalHost = ""
                trustedHost = ""
            }
        }
    }

    private var identity: some View {
        Text(trustedHost).font(.system(.callout, design: .monospaced)).textSelection(.enabled)
            .fixedSize(horizontal: false, vertical: true)
    }
}

private struct VoiceSettings: View {
    @ObservedObject var agent: TaskSession
    @AppStorage("ReadReplies") private var speak = false
    @State private var cloud = false
    @State private var key = ""
    private var trimmedKey: String { key.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var locked: Bool { agent.voice.enabled || agent.route.planSession != nil }

    private func reset() {
        cloud = agent.usesOpenAIVoice
        key = cloud ? agent.voiceKey : ""
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Voice").font(.title2.weight(.semibold))
            Toggle("Read replies aloud", isOn: $speak)
            if locked {
                Text(agent.usesOpenAIVoice ? "OpenAI transcribes your voice, including during replies." : "Your Mac transcribes your voice.")
                if agent.voice.enabled { Text("Stop voice input to change transcription.").foregroundStyle(.secondary) }
            } else {
                Picker("Transcription", selection: $cloud) {
                    Text("On this Mac").tag(false)
                    Text("OpenAI Realtime").tag(true)
                }.pickerStyle(.segmented)
                if cloud {
                    SecureField("OpenAI API key", text: $key).textFieldStyle(.roundedBorder)
                    if !agent.route.apple && agent.route.provider == .openai && !agent.route.key.isEmpty {
                        Button("Use my OpenAI model key") { key = agent.route.key }
                    }
                    Text("While voice is on, OpenAI receives microphone audio, including during replies. API charges apply. The key stays in memory until you switch back or quit.")
                        .font(.callout).foregroundStyle(.secondary)
                        .help("To interrupt a reply, say “Hey Glide” and wait for Listening. Headphones reduce echo.")
                } else {
                    Text(agent.openAIVoice ? "Saving clears your voice key and switches to US English recognition on this Mac." : "Your Mac transcribes US English on this device.")
                        .font(.callout).foregroundStyle(.secondary)
                }
                if cloud != agent.openAIVoice || (cloud && trimmedKey != agent.voiceKey) {
                    HStack {
                        Button("Cancel", action: reset)
                        Spacer()
                        Button("Save voice settings") {
                            agent.voiceKey = cloud ? trimmedKey : ""
                            agent.openAIVoice = cloud
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(cloud && (trimmedKey.isEmpty || trimmedKey.contains(where: { $0.isWhitespace })))
                    }
                }
            }
        }
        .onAppear(perform: reset)
        .onChange(of: locked) { _, _ in reset() }
    }
}

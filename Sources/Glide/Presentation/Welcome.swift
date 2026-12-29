import SwiftUI
#if canImport(FoundationModels)
import FoundationModels
#endif

struct Welcome: View {
    enum Choice: Hashable { case chatGPT, apple, custom }

    private let enter: (TaskRoute) -> Void
    @State private var selection: Choice
    @State private var custom = TaskRoute(apple: false)
    @State private var pending: Task<Void, Never>?
    @State private var issue = ""

    init(selection: Choice = .chatGPT, enter: @escaping (TaskRoute) -> Void) {
        self.enter = enter
        _selection = State(initialValue: selection)
    }

    private var appleAvailable: Bool {
        #if canImport(FoundationModels)
        if #available(macOS 26.0, *) { return SystemLanguageModel.default.isAvailable }
        #endif
        return false
    }

    private var endpoint: URL? {
        if custom.duplex { return custom.streamingURL }
        return try? Proposal.endpoint(custom.address, local: custom.provider.local)
    }

    private var disclosure: String {
        switch selection {
        case .chatGPT:
            return "ChatGPT receives your request and the app content you allow."
        case .apple:
            return "Apple Intelligence processes your request and the app content you allow on this Mac."
        case .custom:
            guard let host = endpoint?.host else {
                return custom.address.isEmpty ? "Choose where Glide sends your request and the app content you allow." :
                    "Check the server address for this provider."
            }
            if host == "127.0.0.1" {
                return "Glide sends your request and allowed app content to a server on this Mac. Check whether your server forwards requests."
            }
            return "\(host) receives your request and the app content you allow. Glide keeps your key in memory only."
        }
    }

    private var action: String {
        switch selection {
        case .chatGPT: return "Continue with ChatGPT"
        case .apple: return "Use Apple Intelligence"
        case .custom: return "Use my model"
        }
    }

    private var ready: Bool {
        switch selection {
        case .chatGPT: return true
        case .apple: return appleAvailable
        case .custom:
            return endpoint != nil && !custom.model.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
                !custom.key.contains(where: { $0.isNewline }) &&
                (custom.provider.local || custom.duplex || !custom.key.trimmingCharacters(in: .whitespaces).isEmpty)
        }
    }

    private func connect() {
        guard pending == nil, ready else { return }
        switch selection {
        case .apple: enter(TaskRoute(desktopEngine: true))
        case .custom:
            custom.model = custom.model.trimmingCharacters(in: .whitespacesAndNewlines)
            custom.key = custom.key.trimmingCharacters(in: .whitespacesAndNewlines)
            enter(custom)
        case .chatGPT:
            issue = ""
            pending = Task { @MainActor in
                do {
                    let token = try await ChatGPTSignIn.signIn()
                    try Task.checkCancellation()
                    pending = nil
                    var route = TaskRoute.chatGPT
                    route.planSession = token
                    enter(route)
                } catch {
                    guard !Task.isCancelled else { return }
                    issue = (error as? Problem)?.errorDescription ?? "Couldn’t connect. Try signing in again."
                    pending = nil
                }
            }
        }
    }

    var body: some View {
        VStack(spacing: 18) {
            Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 52, height: 52)
                .accessibilityHidden(true)
            Text("Choose a model for Glide").font(.title2.weight(.semibold))
            Picker("Model", selection: $selection) {
                Text("ChatGPT").tag(Choice.chatGPT)
                if appleAvailable { Text("Apple Intelligence").tag(Choice.apple) }
                Text("My own model").tag(Choice.custom)
            }
            .labelsHidden().pickerStyle(.menu).controlSize(.large).disabled(pending != nil)
            .onChange(of: selection) { _, _ in issue = ""; custom.key = "" }
            if selection == .custom {
                VStack(alignment: .leading, spacing: 10) {
                    CustomModelFields(route: $custom)
                }.textFieldStyle(.roundedBorder)
            }
            VStack(spacing: 3) {
                Text(disclosure)
                Text("Your Mac transcribes your voice.")
            }.font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center)
            if !issue.isEmpty { Text(issue).foregroundStyle(.red).textSelection(.enabled) }
            if pending != nil {
                HStack {
                    ProgressView().controlSize(.small)
                    Text("Finish signing in with your browser.")
                    Spacer()
                    Button("Cancel") { pending?.cancel(); pending = nil }.keyboardShortcut(.cancelAction)
                }
            } else {
                Button(action: connect) { Text(action).frame(maxWidth: .infinity) }
                    .buttonStyle(.borderedProminent).controlSize(.large).keyboardShortcut(.defaultAction)
                    .disabled(!ready)
            }
        }
        .padding(.horizontal, 36).padding(.top, 40).padding(.bottom, 32).frame(width: 440)
        .fixedSize(horizontal: false, vertical: true)
        .onDisappear { pending?.cancel(); pending = nil }
    }
}

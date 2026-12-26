import SwiftUI
#if canImport(FoundationModels)
import FoundationModels
#endif

struct Welcome:View {
    let enter:(String?)->Void
    @State private var pending:Task<Void,Never>?
    @State private var issue = ""

    private func connect() {
        issue = ""
        pending = Task { @MainActor in
            do {
                let token = try await ChatGPTSignIn.signIn()
                try Task.checkCancellation()
                pending = nil
                enter(token)
            } catch {
                guard !Task.isCancelled else {return}
                issue = (error as? Problem)?.errorDescription ?? "Couldn’t connect. Try signing in again."
                pending = nil
            }
        }
    }

    var body:some View {
        VStack(spacing:18) {
            Image(nsImage:NSApp.applicationIconImage).resizable().frame(width:80,height:80)
            VStack(spacing:8) {
                Text("Welcome to Glide").font(.system(size:26,weight:.semibold))
                Text("Type or speak a task. Follow the result right above your work.")
                    .font(.body).foregroundStyle(.secondary)
            }
            VStack(spacing:12) {
                if pending != nil {
                    HStack {
                        ProgressView().controlSize(.small)
                        Text("Keep Glide open and finish signing in on the web.")
                    }
                    Button("Cancel") {pending?.cancel();pending = nil;issue = "Sign-in cancelled. You can try again."}
                } else {
                    Button {connect()} label:{
                        Text("Continue with ChatGPT").fontWeight(.medium).frame(width:234)
                    }.buttonStyle(.borderedProminent).controlSize(.large).keyboardShortcut(.defaultAction)
                    #if canImport(FoundationModels)
                    if #available(macOS 26.0,*), SystemLanguageModel.default.isAvailable {
                        Button("Use Apple Intelligence on this Mac"){enter(nil)}.buttonStyle(.link)
                    }
                    #endif
                }
                if !issue.isEmpty {Text(issue).foregroundStyle(.orange).textSelection(.enabled)}
            }.padding(.vertical,5)
            Divider()
            Text("ChatGPT receives your request and the app content you allow. Voice is transcribed on this Mac.")
                .font(.callout).foregroundStyle(.secondary)
        }
        .multilineTextAlignment(.center).fixedSize(horizontal:false,vertical:true)
        .padding(.horizontal,36).padding(.top,40).padding(.bottom,28).frame(width:420)
        .onDisappear {pending?.cancel();pending = nil}
    }
}

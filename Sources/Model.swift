import SwiftUI

final class NoRedirects: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

enum Proposal {
    static func endpoint(_ address:String, local:Bool) throws -> URL {
        guard let u = URL(string:address), let host=u.host, !host.isEmpty,
              u.user == nil, u.password == nil, u.query == nil, u.fragment == nil,
              local ? (host == "127.0.0.1" && u.scheme == "http") : u.scheme == "https"
        else { throw Problem(local ? "Use http://127.0.0.1 with a port." : "Enter a trusted HTTPS endpoint without credentials.") }
        return u
    }

    static func draft(local:Bool,address:String,model:String,key:String,request:String) async throws -> String {
        let endpoint = try endpoint(address,local:local)
        guard !model.isEmpty, !request.isEmpty, local || !key.isEmpty else { throw Problem("Complete all fields.") }
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.httpShouldSetCookies = false
        let client = URLSession(configuration:config, delegate:NoRedirects(), delegateQueue:nil)
        defer { client.invalidateAndCancel() }
        var req = URLRequest(url:endpoint,timeoutInterval:30)
        req.httpMethod = "POST"
        req.setValue("application/json",forHTTPHeaderField:"Content-Type")
        if !key.isEmpty {req.setValue("Bearer "+key,forHTTPHeaderField:"Authorization")}
        let rules = """
        Return only a sequence of 1 to 10 desktop steps separated by semicolons. No code fences or explanations.
        Allowed steps: Open "label" (button or link), Switch to "label" (tab), Check "label", Read "label" (number following label), Use lowest or Use highest (select window title associated with numeric reading), Fill "label" (empty field with last reading or selected title), Open newest dated link (ISO date), Wait 1 (seconds up to 20).
        Keep user-supplied labels exact. Never invent targets. Return UNSUPPORTED if instructions are ambiguous, unsafe or impossible.
        """
        req.httpBody = try JSONSerialization.data(withJSONObject:["model":model,"messages":[["role":"system","content":rules],["role":"user","content":request]]])
        let (data,response) = try await client.data(for:req)
        guard let http=response as? HTTPURLResponse, http.statusCode == 200 else {throw Problem("Request rejected. Check the address, model and credentials.")}
        guard let obj = try JSONSerialization.jsonObject(with:data) as? [String:Any],
              let choices = obj["choices"] as? [[String:Any]],
              let message = choices.first?["message"] as? [String:Any],
              let raw = message["content"] as? String else {throw Problem("Expected a Chat Completions response.")}
        let answer = raw.trimmingCharacters(in:.whitespacesAndNewlines)
        guard !answer.isEmpty, answer.count <= 800, !answer.contains("UNSUPPORTED"), !answer.contains("\n") else { throw Problem("No supported command sequence. Try exact labels.") }
        return answer
    }
}

enum Connection: String, CaseIterable {
    case ollama = "Ollama", studio = "LM Studio", localServer = "Other local"
    case openai = "OpenAI", router = "OpenRouter", hosted = "Other HTTPS"
    var local: Bool { self == .ollama || self == .studio || self == .localServer }
    var url: String {
        switch self {
        case .ollama: return "http://127.0.0.1:11434/v1/chat/completions"
        case .studio: return "http://127.0.0.1:1234/v1/chat/completions"
        case .openai: return "https://api.openai.com/v1/chat/completions"
        case .router: return "https://openrouter.ai/api/v1/chat/completions"
        default: return ""
        }
    }
}

struct ModelPanel: View {
    @Binding var steps:String
    @Environment(\.dismiss) private var dismiss
    @State private var local = true
    @State private var provider = Connection.ollama
    @State private var custom = ""
    @State private var model = ""
    @State private var key = ""
    @State private var request = ""
    @State private var proposal = ""
    @State private var message = ""
    @State private var fetching = false
    var address:String { provider.url.isEmpty ? custom : provider.url }
    var destination:String? { (try? Proposal.endpoint(address,local:local))?.host }
    func clearDraft() { proposal = ""; message = "" }
    func reset() { key = ""; model = ""; custom = ""; clearDraft() }
    var body: some View {
        VStack(alignment:.leading,spacing:13) {
            Text("Connect a model").font(.title.bold())
            Text("Optional. A model writes steps. Only you can start them in Glide.")
            Picker("Draft with",selection:$local) {
                Text("Local server").tag(true)
                Text("Hosted provider").tag(false)
            }.pickerStyle(.segmented).onChange(of:local) { _,here in
                provider = here ? .ollama : .openai
                reset()
            }
            Picker("Provider",selection:$provider) {
                ForEach(Connection.allCases.filter { $0.local == local },id:\.self) { item in
                    Text(item.rawValue).tag(item)
                }
            }.onChange(of:provider) { _,_ in reset() }
            if provider.url.isEmpty {
                TextField("Full Chat Completions URL",text:$custom).onChange(of:custom) { _,_ in key = ""; clearDraft() }
            } else {
                Text(address).font(.callout.monospaced()).textSelection(.enabled)
            }
            Text(local ? "Start your server, load a model and enter its exact ID. Local servers can log or forward requests." : "Enter a model ID available on your account. The provider may charge you and retain your request.").foregroundStyle(.secondary)
            HStack {
                TextField("Model ID",text:$model).onChange(of:model) { _,_ in clearDraft() }
                SecureField(local ? "Key if required" : "Provider API key",text:$key).onChange(of:key) { _,_ in clearDraft() }
            }
            Divider()
            Text("What should Glide do?").font(.headline)
            TextField("Example: Check the box labeled Review",text:$request,axis:.vertical).lineLimit(2...3).onChange(of:request) { _,_ in clearDraft() }
            VStack(alignment:.leading,spacing:6) {
                Text("To " + (destination ?? "a valid endpoint") + "  →  Typed request, step rules, model ID and any key.").bold()
                Text("On your Mac  →  Screen, accessibility tree, clicks and verification. Glide clears the key when you close this sheet.")
            }.font(.callout).padding(12).background(.quaternary,in:RoundedRectangle(cornerRadius:10))
            if !message.isEmpty { Text(message).foregroundStyle(.orange) }
            if !proposal.isEmpty {
                ScrollView { Text(proposal).font(.body.monospaced()).textSelection(.enabled) }.frame(maxHeight:90)
            }
            HStack {
                Button("Cancel"){dismiss()}
                Spacer()
                if fetching { ProgressView().controlSize(.small) }
                Button(local ? "Draft locally" : "Send to provider") {
                    fetching=true; clearDraft()
                    Task {
                        defer { fetching=false }
                        do {proposal=try await Proposal.draft(local:local,address:address,model:model,key:key,request:request)}
                        catch {message=(error as? Problem)?.errorDescription ?? "Connection failed. Check the server and model ID."}
                    }
                }.disabled(destination == nil || model.isEmpty || request.isEmpty || (!local && key.isEmpty))
                Button("Review in editor"){steps=proposal;dismiss()}.disabled(proposal.isEmpty)
            }
        }.disabled(fetching).interactiveDismissDisabled(fetching).textFieldStyle(.roundedBorder).padding(24).frame(width:560)
    }
}

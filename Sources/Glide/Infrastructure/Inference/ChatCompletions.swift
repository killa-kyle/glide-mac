import Foundation

final class NoRedirects: NSObject, URLSessionTaskDelegate {
    // Correlate upload completion with the initiating task without logging its payload.
    @TaskLocal static var onUpload:(@Sendable () -> Void)?
    private let uploaded = NoRedirects.onUpload
    func urlSession(_ session:URLSession,task:URLSessionTask,didSendBodyData bytesSent:Int64,
                    totalBytesSent:Int64,totalBytesExpectedToSend:Int64) {
        if totalBytesSent > 0, totalBytesSent == totalBytesExpectedToSend {uploaded?()}
    }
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
        let rules = """
        Return only a sequence of 1 to 10 desktop steps separated by semicolons. No code fences or explanations.
        Allowed steps: Open "label" (button or link), Switch to "label" (tab), Check "label", Read "label" (number following label), Use lowest or Use highest (select window title associated with numeric reading), Fill "label" (empty field with last reading or selected title), Open newest dated link (ISO date), Wait 1 (seconds up to 20).
        Keep user-supplied labels exact. Never invent targets. Return UNSUPPORTED if instructions are ambiguous, unsafe or impossible.
        """
        return try await complete(local:local,address:address,model:model,key:key,request:request,rules:rules)
    }
    static func makeClient() -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.httpShouldSetCookies = false
        return URLSession(configuration:config, delegate:NoRedirects(), delegateQueue:nil)
    }

    static func complete(local:Bool,address:String,model:String,key:String,request:String,rules:String,decision:Bool=false,images:[Data]=[],structuredEdits:Bool=false,checkboxIDs:[Int]=[],keypad:[String]=[],transport:EngineTransport?=nil,firstChunk:@escaping @Sendable () async -> Void = {}) async throws -> String {
        let endpoint = try endpoint(address,local:local)
        guard !model.isEmpty, !request.isEmpty, local || !key.isEmpty else { throw Problem("Complete all fields.") }
        var req = URLRequest(url:endpoint,timeoutInterval:30)
        req.httpMethod = "POST"
        req.setValue("application/json",forHTTPHeaderField:"Content-Type")
        if !key.isEmpty {req.setValue("Bearer "+key,forHTTPHeaderField:"Authorization")}
        let content:Any
        if !images.isEmpty {
            guard decision, images.count <= 8, images.allSatisfy({!$0.isEmpty && $0.count <= 2_000_000})
            else {throw Problem("Invalid window image selection.")}
            var blocks:[[String:Any]] = [["type":"text","text":request]]
            for image in images {
                blocks.append(["type":"image_url","image_url":["url":"data:image/jpeg;base64,"+image.base64EncodedString()]])
            }
            content = blocks
        } else {content = request}
        let messages:[[String:Any]] = [["role":"system","content":rules],["role":"user","content":content]]
        var body:[String:Any] = ["model":model,"messages":messages]
        // Reduce variance when selecting a desktop control. Other endpoints and
        // model families may not accept temperature overrides.
        if decision, endpoint.absoluteString == Connection.openai.url,
           model == "gpt-4.1" || model.hasPrefix("gpt-4.1-") {
            body["temperature"] = 0
            if !keypad.isEmpty {
                let keys:[String:Any] = ["type":"array","items":["type":"string","enum":keypad] as [String:Any]]
                let schema:[String:Any] = ["type":"object","additionalProperties":false,
                    "properties":["keys":keys,"target":["type":"integer"],"text":["type":"string"]],
                    "required":["keys","target","text"]]
                body["response_format"] = ["type":"json_schema",
                    "json_schema":["name":"key_sequence","strict":true,"schema":schema] as [String:Any]]
            } else if structuredEdits {
                let move:[String:Any] = ["type":"object","additionalProperties":false,
                    "properties":["target":["type":"integer"],"text":["type":"string"]],"required":["target","text"]]
                var fields:[String:Any] = ["edits":["type":"array","items":move] as [String:Any]]
                if !checkboxIDs.isEmpty {
                    fields["finalCheckbox"] = ["type":"integer","enum":[0]+checkboxIDs] as [String:Any]
                }
                let plan:[String:Any] = ["type":"object","additionalProperties":false,
                    "properties":fields,"required":fields.keys.sorted()]
                body["response_format"] = ["type":"json_schema",
                    "json_schema":["name":"form_edits","strict":true,"schema":plan] as [String:Any]]
            }
        }
        if transport != nil {
            body["stream"] = true
            req.setValue("text/event-stream",forHTTPHeaderField:"Accept")
            body["response_format"] = ["type":"json_schema",
                "json_schema":["name":"desktop_decision","strict":true,"schema":GlideDesktopPrompt.planSchema] as [String:Any]]
        }
        req.httpBody = try JSONSerialization.data(withJSONObject:body)
        try Task.checkCancellation()
        if let transport {return try await transport.decision(req,firstChunk:firstChunk)}
        let client = makeClient()
        defer { client.invalidateAndCancel() }
        let (data,response) = try await client.data(for:req)
        guard let http=response as? HTTPURLResponse, http.statusCode == 200 else {throw Problem("Request rejected. Check the address, model and credentials.")}
        guard let obj = try JSONSerialization.jsonObject(with:data) as? [String:Any],
              let choices = obj["choices"] as? [[String:Any]],
              let message = choices.first?["message"] as? [String:Any],
              let raw = message["content"] as? String else {throw Problem("Expected a Chat Completions response.")}
        let answer = raw.trimmingCharacters(in:.whitespacesAndNewlines)
        if decision, !answer.isEmpty, answer.count <= 2400 { return answer }
        guard !answer.isEmpty, answer.count <= 800, !answer.contains("UNSUPPORTED"), !answer.contains("\n") else { throw Problem("No supported command sequence. Try exact labels.") }
        return answer
    }
}

enum Connection: String, CaseIterable {
    case ollama = "Ollama", studio = "LM Studio", localServer = "Other local"
    case chatStream = "Streaming Chat Completions"
    case duplex = "GlideKit streaming"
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

extension Proposal {

}

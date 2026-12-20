import Foundation

/// No cookies, redirects, credential storage or helper process. Only the HTTP
/// connection pool is shared. Each goal supplies its own context and token.
enum ChatGPTPlan {
    enum Recovery:Error {case connectionReset}

    final class ConnectionAttempt:@unchecked Sendable {
        private let lock = NSLock()
        private var sent = false
        private var observed = false
        func firstSend() -> Bool {lock.withLock {defer {sent = true};return !sent}}
        func received() {lock.withLock {observed = true}}
        static func isReset(_ error:Error) -> Bool {
            let ns = error as NSError
            let lost = ns.domain == NSURLErrorDomain && ns.code == NSURLErrorNetworkConnectionLost
            let reset = ns.domain == NSPOSIXErrorDomain &&
                [ECONNRESET,ENOTCONN,EPIPE,ECONNABORTED].contains(Int32(clamping:ns.code))
            return lost || reset
        }
        func canRetrySilentFailure(_ reason:GlideContinuousLoop.Rejection?) -> Bool {
            (reason == .failed || reason == .unavailable) && lock.withLock {sent && !observed}
        }
        func canReconnect(_ error:Error,committedInput:Bool) -> Bool {
            Self.isReset(error) && !committedInput && lock.withLock {!observed}
        }
    }

    static let luna = "gpt-6-luna"
    static let sol = "gpt-6.2-sol"
    private static let client = Proposal.makeClient()
    private static let invalid = Problem("ChatGPT returned an invalid response. No new step issued.")

    /// Report one response. A plan may cover the usage. Never infer a balance.
    static func usageReporter(_ log:GlideDebugLog,lunaPlan:Bool,trace:Bool) -> @Sendable (GlideResponseUsage)->Void {
        { [weak log] usage in
            if trace {print("Provider usage",usage)}
            var details = [String]()
            if let input = usage.inputTokens {details.append("\(input) input tokens")}
            if let cached = usage.cachedInputTokens {details.append("\(cached) cached")}
            if let output = usage.outputTokens {details.append("\(output) output tokens")}
            if let credits = usage.credits {
                details.append("\(credits) reported credits")
            } else if lunaPlan, let estimate = usage.estimatePerMillion(input:2.5,cached:0.25,output:12.5) {
                details.append("Luna standard estimate \(estimate) credits")
                if trace {print("Provider usage estimate",estimate,"credits")}
            }
            if let remaining = usage.remainingCredits {details.append("\(remaining) credits remaining")}
            guard !details.isEmpty else {return}
            let message = (["Model usage"] + details).joined(separator:" · ")
            Task { @MainActor [weak log] in log?.describe(message) }
        }
    }

    struct Model:Decodable,Identifiable {
        let slug:String
        let display_name:String
        let visibility:String
        var id:String {slug}
    }

    static func catalog(token:String) async throws -> [Model] {
        let token = try await ChatGPTSignIn.access(for:token)
        struct Catalog:Decodable {let models:[Model]}
        var request = URLRequest(url:URL(string:"https://api.openai.com/v1/models")!,timeoutInterval:15)
        request.setValue("Bearer "+token,forHTTPHeaderField:"Authorization")
        let (data,response) = try await client.data(for:request)
        guard (response as? HTTPURLResponse)?.statusCode == 200,
              let catalog = try? JSONDecoder().decode(Catalog.self,from:data) else {
            throw Problem("Could not load your ChatGPT model list.")
        }
        var seen = Set<String>()
        return catalog.models.filter {$0.visibility == "list" && !$0.slug.isEmpty && seen.insert($0.slug).inserted}
    }

    // A local eligibility check only. OpenAI authenticates the bearer token.
    @discardableResult static func validate(_ token:String) throws -> Double {
        let parts = token.split(separator:".",omittingEmptySubsequences:false)
        guard token.utf8.count <= 32768, parts.count == 3, parts.allSatisfy({!$0.isEmpty}),
              token.range(of:"^[A-Za-z0-9_.-]+$",options:.regularExpression) != nil else {
            throw Problem("Choose ChatGPT in model settings and sign in.")
        }
        var payload = parts[1].replacingOccurrences(of:"-",with:"+").replacingOccurrences(of:"_",with:"/")
        payload += String(repeating:"=",count:(4-payload.count%4)%4)
        guard let data = Data(base64Encoded:payload),
              let claims = try? JSONSerialization.jsonObject(with:data) as? [String:Any],
              claims["iss"] as? String == "https://auth.openai.com",
              (claims["aud"] as? String == "https://api.openai.com/v1" ||
               (claims["aud"] as? [String])?.contains("https://api.openai.com/v1") == true),
              let scope = claims["scope"] as? String,
              scope.split(separator:" ").contains("chatgpt.tokens.use.direct"),
              let expiry = claims["exp"] as? Double, expiry > Date().timeIntervalSince1970 else {
            throw Problem("Sign in again with ChatGPT plan usage enabled.")
        }
        return expiry
    }

    static func inspectWindows(token:String,loop:GlideContinuousLoop,goal:String,candidates:[String],
                               steeringObserver:GlideResponseSteering.Observer? = nil,
                               inspect:@escaping GlideInspectionStream.Inspect) async throws -> GlideInspectionStream {
        let input = [["role":"user","content":[["type":"input_text","text":goal]]]] as [[String:Any]]
        let parameters:[String:Any] = ["type":"object","properties":["app":["type":"string","enum":candidates]],
                                       "required":["app"],"additionalProperties":false]
        let tool:[String:Any] = ["type":"function","name":"inspect_window","strict":true,
            "description":"Inspect one named running window without activation. Labeled screen evidence follows separately.",
            "parameters":parameters]
        let body:[String:Any] = ["model":luna,"store":false,"stream":true,"reasoning":["effort":"none"],
            "instructions":"Call inspect_window once per requested source in this response. Issue independent calls together. Wait for evidence before answering.",
            "input":input,"tools":[tool],"tool_choice":"required","parallel_tool_calls":true]
        let access = try await ChatGPTSignIn.access(for:token)
        return try await loop.inspections(session:client,request:upgrade(access),
            body:JSONSerialization.data(withJSONObject:body),incrementalInput:JSONSerialization.data(withJSONObject:input),
            allowing:["inspect_window"],timeout:.seconds(18),steeringObserver:steeringObserver,inspect:inspect)
    }

    private static func upgrade(_ token:String) -> URLRequest {
        var request = URLRequest(url:URL(string:"wss://api.openai.com/v1/responses")!,timeoutInterval:40)
        request.setValue("Bearer "+token,forHTTPHeaderField:"Authorization")
        return request
    }

    static func prepare(_ loop:GlideContinuousLoop, session:String, probe:Bool = true) async throws -> UUID? {
        let token = try await ChatGPTSignIn.access(for:session)
        try Task.checkCancellation()
        try await loop.prepare(session:client,request:upgrade(token))
        if !probe {return await loop.preparedConnection}
        return await loop.probePreparedConnection()
    }

    static func content(_ text:String,jpeg:Data?,priorJPEG:Data?,sources:[GlideVisionInput.Source]) throws -> [[String:String]] {
        if !sources.isEmpty {
            guard let jpeg, priorJPEG == nil else {throw GlideVisionInput.Failure.invalidFrame}
            return try GlideVisionInput(prompt:text,sources:sources + [.init(label:"Current window",jpeg:jpeg)]).content
        }
        guard let priorJPEG else {return try GlideVisionInput(prompt:text,jpeg:jpeg).content}
        return try GlideVisionInput(prompt:text,jpeg:priorJPEG).content +
            GlideVisionInput(prompt:"Current window",jpeg:jpeg).content
    }

    static func decide(token:String,model:String,rules:String,prompt:String,jpeg:Data? = nil,priorJPEG:Data? = nil,sources:[GlideVisionInput.Source] = [],schema:[String:Any],
                       loop:GlideContinuousLoop? = nil, update:String? = nil, routing:Bool = false, firstOpening:Bool = false, visualGesture:Bool = false,
                       independentDecision:Bool = false,
                       recoverReset:Bool = false, committedInput:Bool = false,
                       reusedImage:Int? = nil,
                       steeringObserver:GlideResponseSteering.Observer? = nil,
                       output:GlideResponseSteering.Output? = nil,
                       sent: (@Sendable (ContinuousClock.Instant) async throws -> Void)? = nil,
                       firstChunk:@escaping @Sendable () async -> Void = {},
                       progress: @escaping @MainActor (String) throws -> Void = {_ in}) async throws -> String {
        let token = try await ChatGPTSignIn.access(for:token)
        guard !model.isEmpty else {throw Problem("Unsupported desktop model.")}
        var request = URLRequest(url:URL(string:"https://api.openai.com/v1/responses")!,timeoutInterval:40)
        request.httpMethod = "POST"
        request.setValue("Bearer "+token,forHTTPHeaderField:"Authorization")
        request.setValue("application/json",forHTTPHeaderField:"Content-Type")
        request.setValue("text/event-stream",forHTTPHeaderField:"Accept")
        let format:[String:Any] = ["type":"json_schema","name":"decision","strict":true,"schema":schema]
        let body:[String:Any] = ["model":model,"store":false,"stream":true,"instructions":rules,
            "input":[["role":"user","content":try content(prompt,jpeg:jpeg,priorJPEG:priorJPEG,sources:sources)]],"reasoning":["effort":(routing || visualGesture) && model == luna ? "none" : "low"],"text":["format":format]]
        let fullBody = try JSONSerialization.data(withJSONObject:body,options:[.sortedKeys])
        request.httpBody = fullBody
        try Task.checkCancellation()
        if let loop, let update {
            let upgrade = upgrade(token)
            // A full reconnect always includes all images.
            let parts:[[String:String]]
            if let reusedImage, let jpeg, priorJPEG == nil {
                let ordered = sources + [GlideVisionInput.Source(label:"Current window",jpeg:jpeg)]
                parts = try GlideVisionInput(prompt:update,sources:ordered,previouslySent:reusedImage).content
            } else {parts = try content(update,jpeg:jpeg,priorJPEG:priorJPEG,sources:sources)}
            let input = [["role":"user","content":parts]]
            let initial = routing && jpeg == nil && model == luna
            do {
                let incremental = try JSONSerialization.data(withJSONObject:input)
                let timeout:Duration = initial ? .seconds(18) : .seconds(40)
                let limits:GlideContinuousLoop.ProgressTimeout? = initial
                    ? .init(first:.seconds(firstOpening ? 6 : 12),idle:.seconds(6),generation:firstOpening ? .seconds(6) : nil)
                    : (visualGesture && model == luna ? .init(first:.seconds(10),idle:.seconds(10)) : nil)
                let connection = client
                let requestBody = fullBody
                let receive:@Sendable (@Sendable (String)->Void) async throws -> Data = { publish in
                    if independentDecision {
                        let call = try await loop.decision(using:.init(name:"desktop_decision"),
                            session:connection,request:upgrade,body:requestBody,incrementalInput:incremental,
                            timeout:timeout,progressTimeout:limits,sent:sent,steeringObserver:steeringObserver,output:output,progress:{publish($0)})
                        return call.arguments
                    }
                    // The loop discards a broken socket before throwing. Replay
                    // only a silent inference request, never a desktop command.
                    let gate = ConnectionAttempt()
                    let started = ContinuousClock.now
                    let observer = steeringObserver.map { downstream -> GlideResponseSteering.Observer in
                        { event in gate.received(); downstream(event) }
                    }
                    for attempt in 0...1 {
                        do {
                            return try await loop.exchange(session:connection,request:upgrade,
                                body:requestBody,incrementalInput:incremental,
                                timeout:timeout-started.duration(to:.now),
                                progressTimeout:limits,sent:{ instant in
                                    if gate.firstSend() {try await sent?(instant)}
                                },steeringObserver:observer,output:output,
                                progress:{ delta in
                                    gate.received()
                                    publish(delta)
                                })
                        } catch GlideContinuousLoop.Failure.rejected {
                            // The loop has closed this socket. Retry the inference
                            // once with full context only if it yielded no output
                            // or steering. Native input still needs a fresh check.
                            try Task.checkCancellation()
                            guard attempt == 0, visualGesture, model == luna,
                                  started.duration(to:.now) < .seconds(10),
                                  gate.canRetrySilentFailure(await loop.lastRejection)
                            else {throw GlideContinuousLoop.Failure.rejected}
                        } catch {
                            try Task.checkCancellation()
                            guard attempt == 0, started.duration(to:.now) < .seconds(3),
                                  gate.canReconnect(error,committedInput:committedInput) else {throw error}
                        }
                    }
                    throw invalid
                }
                let data:Data
                if CommandLine.arguments.contains("--stall-first-route") && initial && !independentDecision {
                    // Preserve the live timeout test's deliberate transport stall.
                    var started = false
                    data = try await loop.exchange(session:client,request:upgrade,
                        body:fullBody,incrementalInput:incremental,timeout:timeout,
                        progressTimeout:limits,sent:sent) { text in
                        try await progress(text)
                        if !started {started = true;await firstChunk()}
                    }
                } else {
                    data = try await GlideProgressRelay.run(firstChunk:firstChunk,
                        progress:{try progress($0)},receive:receive)
                }
                try Task.checkCancellation()
                if independentDecision {
                    if CommandLine.arguments.contains("--desktop-engine") {
                        print("Independent desktop decision received",data.count,"bytes")
                    }
                    return String(decoding:data,as:UTF8.self)
                }
                guard let event = try JSONSerialization.jsonObject(with:data) as? [String:Any] else {throw invalid}
                if CommandLine.arguments.contains("--test") && CommandLine.arguments.contains("--desktop-engine"),
                   let result = event["response"] as? [String:Any] {
                    let usage = result["usage"] as? [String:Any]
                    let items = result["output"] as? [[String:Any]] ?? []
                    let commentary = items.filter { $0["phase"] as? String == "commentary" }
                    let sizes = commentary.flatMap { $0["content"] as? [[String:Any]] ?? [] }
                        .map { ($0["text"] as? String)?.utf8.count ?? 0 }
                    print("Response events commentary",commentary.count,"bytes",sizes.reduce(0,+),
                          "input tokens",usage?["input_tokens"] as? Int ?? -1,"output tokens",usage?["output_tokens"] as? Int ?? -1)
                }
                return try finalDecision(event)
            } catch where recoverReset && model == luna && ConnectionAttempt.isReset(error) {
                try Task.checkCancellation()
                throw Recovery.connectionReset
            } catch GlideContinuousLoop.Failure.timedOut where recoverReset && visualGesture && model == luna {
                // Return to the host's one-shot recovery gate. A timed-out
                // generation must never retry desktop input on its own.
                try Task.checkCancellation()
                throw Recovery.connectionReset
            } catch let failure as GlideResponseSteering.Failure {throw failure}
            catch GlideContinuousLoop.Failure.timedOut where initial {
                throw GlideContinuousLoop.Failure.timedOut
            } catch GlideContinuousLoop.Failure.rejected {
                try Task.checkCancellation()
                switch await loop.lastRejection {
                case .limit: throw Problem("ChatGPT reached a usage or rate limit.")
                case .access: throw Problem("ChatGPT denied access. Check the account and model permissions.")
                case .unavailable: throw Problem("ChatGPT is temporarily unavailable.")
                case .invalidRequest: throw Problem("ChatGPT rejected the format of the request.")
                case .refused: throw Problem("ChatGPT declined the requested step.")
                case .incomplete: throw Problem("ChatGPT returned an incomplete decision.")
                default: throw Problem("ChatGPT reported a failed request before returning a decision.")
                }
            } catch {
                if CommandLine.arguments.contains("--desktop-engine") {
                    print("Socket error",(error as NSError).domain,(error as NSError).code)
                }
                try Task.checkCancellation()
                throw Problem("ChatGPT connection stopped before a complete decision arrived.")
            }
        }
        let (stream,response) = try await client.bytes(for:request)
        defer {stream.task.cancel()}
        switch (response as? HTTPURLResponse)?.statusCode {
        case 200: break
        case 401,403: throw Problem("Check your ChatGPT plan access token and model permission.")
        case 429: throw Problem("ChatGPT usage limit reached.")
        default: throw Problem("ChatGPT rejected the request. Check model availability.")
        }
        var started = false
        var bytes = 0
        for try await line in stream.lines {
            try Task.checkCancellation()
            bytes += line.utf8.count
            guard bytes <= 2_097_152 else {throw invalid}
            guard line.hasPrefix("data:") else {continue}
            guard let event = try? JSONSerialization.jsonObject(with:Data(line.dropFirst(5).utf8)) as? [String:Any],
                  let type = event["type"] as? String else {throw invalid}
            switch type {
            case "response.output_text.delta":
                guard let fragment = event["delta"] as? String else {throw invalid}
                try await progress(fragment)
                if !started {started = true;await firstChunk()}
            case "response.completed":
                try Task.checkCancellation()
                return try finalDecision(event)
            case "response.refusal.delta","response.refusal.done":
                throw Problem("ChatGPT declined the request. No new step issued.")
            case "response.incomplete":
                throw Problem("ChatGPT stopped before completing the decision.")
            case "error","response.failed":
                throw Problem("ChatGPT reported a failed response. No new step issued.")
            default: continue
            }
        }
        throw Problem("The ChatGPT stream ended before a final decision arrived.")
    }

    // Ignore only explicitly marked progress messages. Never execute a partial,
    // a refusal, ambiguous unmarked messages, or a second final answer.
    private static func finalDecision(_ event:[String:Any]) throws -> String {
        guard let result = event["response"] as? [String:Any], result["status"] as? String == "completed",
              let output = result["output"] as? [[String:Any]] else {throw invalid}
        var final:String?
        var progress = false
        for item in output {
            if item["type"] as? String == "reasoning" {continue}
            guard item["type"] as? String == "message",
                  item["role"] as? String == "assistant", item["status"] as? String == "completed",
                  let parts = item["content"] as? [[String:Any]], !parts.isEmpty,
                  parts.allSatisfy({$0["type"] as? String == "output_text" && $0["text"] is String}) else {
                throw Problem("ChatGPT returned an unsupported decision item.")
            }
            guard final == nil else {throw Problem("ChatGPT returned multiple decisions. No new step issued.")}
            let phase = item["phase"] as? String
            if phase == "commentary" {progress = true;continue}
            let unmarked = item["phase"] == nil || item["phase"] is NSNull
            guard phase == "final_answer" || (unmarked && !progress),
                  parts.count == 1, let text = parts[0]["text"] as? String,
                  !text.isEmpty, text.utf8.count <= 9600 else {
                throw Problem("ChatGPT returned an ambiguous or oversized decision.")
            }
            final = text
        }
        guard let final else {throw Problem("ChatGPT finished without a final decision.")}
        return final
    }
}

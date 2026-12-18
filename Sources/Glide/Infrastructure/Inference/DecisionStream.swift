import Foundation

/// Only publish a decision after a clean finish and the end-of-stream event.
/// A prefix may be valid JSON even if the server later refuses or truncates it.
struct DecisionStream {
    private var text = ""
    private var stopped = false
    private var bytes = 0
    private let invalid = Problem("Incomplete model decision. No commands issued for this step.")

    mutating func consume(_ line:String) throws -> String? {
        bytes += line.utf8.count
        guard bytes <= 1_048_576 else {throw invalid}
        if line.isEmpty || line.hasPrefix(":") {return nil}
        guard line.hasPrefix("data:") else {throw invalid}
        let data = line.dropFirst(5).trimmingCharacters(in:.whitespaces)
        if data == "[DONE]" {
            guard stopped, !text.isEmpty else {throw invalid}
            return text
        }
        guard !stopped, let object = try? JSONSerialization.jsonObject(with:Data(data.utf8)) as? [String:Any],
              let choices = object["choices"] as? [[String:Any]], choices.count == 1,
              let choice = choices.first, choice["index"] as? Int == 0,
              let delta = choice["delta"] as? [String:Any],
              delta["refusal"] as? String == nil, delta["tool_calls"] == nil else {throw invalid}
        if let fragment = delta["content"] as? String {
            text += fragment
            guard text.utf8.count <= 9600 else {throw invalid}
        }
        if let reason = choice["finish_reason"] as? String {
            guard reason == "stop" else {throw invalid}
            stopped = true
        }
        return nil
    }
}

/// One credential-free ephemeral connection pool per goal. Never automatically
/// retry a partial model response or publish fragments to the input executor.
final class EngineTransport {
    let client = Proposal.makeClient()
    func stop() {client.invalidateAndCancel()}
    deinit {stop()}

    func decision(_ request:URLRequest,firstChunk:@escaping @Sendable () async -> Void) async throws -> String {
        let (stream,response) = try await client.bytes(for:request)
        defer {stream.task.cancel()}
        guard (response as? HTTPURLResponse)?.statusCode == 200 else {
            throw Problem("OpenAI rejected the request. Check the model and API key.")
        }
        var parser = DecisionStream()
        var started = false
        for try await line in stream.lines {
            try Task.checkCancellation()
            if let decision = try parser.consume(line) {
                try Task.checkCancellation()
                return decision
            }
            if !started && line.hasPrefix("data:") {
                started = true
                await firstChunk()
            }
        }
        throw Problem("Decision stream ended early. No commands issued for this step.")
    }
}

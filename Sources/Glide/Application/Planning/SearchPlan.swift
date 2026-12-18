import Foundation
import FoundationModels
import OSLog
import CryptoKit

struct SearchTrace {
    private let logger = Logger(subsystem:"Glide", category:"SearchLoop")
    private let id = UUID().uuidString.prefix(8)
    private let start = ContinuousClock.now
    func event(_ stage:String) {
        let elapsed = start.duration(to:.now).components
        let ms = elapsed.seconds * 1000 + elapsed.attoseconds / 1_000_000_000_000_000
        logger.notice("\(String(id), privacy:.public) +\(ms)ms \(stage, privacy:.public)")
    }
    func verified(_ video:String) {
        let digest = SHA256.hash(data:Data(video.utf8)).prefix(6).map {String(format:"%02x",$0)}.joined()
        event("verified watch fingerprint "+digest)
    }
}

/// The planner may extract a search phrase, never supply a URL or browser input.
enum SearchPlan {
    static func service(_ text:String) -> WebRequest.Site? {
        let services:[(String,WebRequest.Site)] = [(#"you\s*tube"#,.youtube),("google",.google),("duckduckgo",.duck)]
        guard TaskGrounding.match(text,#"://|\b(?:you\s*tube|google|duckduckgo)\.[a-z]|\bgoogle\s+(?!(?:for|and|then|to|please)\b)\w"#) == nil else {return nil}
        let matches = services.filter {TaskGrounding.match(text,#"\b"# + $0.0 + #"\b"#) != nil}
        guard matches.count == 1, text.rangeOfCharacter(from:.controlCharacters) == nil,
              TaskGrounding.match(text,#"\b(find|look up|search|watch|play|open|show|pull up|bring up|take me to)\b"#) != nil,
              TaskGrounding.match(text,#";|\b(send|type|write|delete|email|password|paste|click|press|like|unlike|subscribe|don't|never|not|if|unless)\b"#) == nil else {return nil}
        return matches[0].1
    }

    static func interpret(_ text:String,site:WebRequest.Site) async throws -> WebRequest? {
        guard #available(macOS 26.0,*), SystemLanguageModel.default.isAvailable else {return nil}
        let rules = """
        Extract a single public search request. Output one line SEARCH|phrase for showing results, or VIDEO|phrase when asked to open or play a specific YouTube video, including finding it and then opening it. Copy phrase verbatim from the user, excluding site, action words and trailing instructions. Return NONE for multiple goals, conditions, other actions or private information. No explanation.
        """
        let answer = try await LanguageModelSession(instructions:rules).respond(to:text,
            options:GenerationOptions(samplingMode:.greedy,maximumResponseTokens:96))
        return validate(answer.content,for:text,site:site)
    }

    static func validate(_ answer:String,for text:String,site:WebRequest.Site) -> WebRequest? {
        let fields = answer.trimmingCharacters(in:.whitespacesAndNewlines).components(separatedBy:"|")
        guard fields.count == 2, service(text) == site else {return nil}
        let phrase = fields[1].trimmingCharacters(in:.whitespaces)
        guard !phrase.isEmpty, let range = text.range(of:phrase,options:.caseInsensitive) else {return nil}
        let context = text.replacingCharacters(in:range,with:" ")
        guard service(context) == site else {return nil}
        let play = fields[0] == "VIDEO"
        if play {
            guard site == .youtube, TaskGrounding.match(context,#"\b(?:results?|only|just search)\b"#) == nil,
                  TaskGrounding.match(context,#"\b(play|watch|open|pull up|bring up|take me to)\b"#) != nil else {return nil}
        } else if fields[0] != "SEARCH" {return nil}
        var request = WebRequest(site:site,query:String(text[range]),openVideo:play)
        if let quoted = TaskGrounding.match(text,#"["“]([^"”]+)["”]"#) {
            guard quoted[0] == request.query else {return nil}
            request.exactTitle = true
        }
        return request
    }
}

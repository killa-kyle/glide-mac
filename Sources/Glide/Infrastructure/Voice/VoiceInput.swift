import Foundation

typealias VoiceInput = GlideSpeechInput
extension GlideSpeechInput {
    static func accepts(_ words:String) -> Bool {
        let phrase = words.lowercased().components(separatedBy:CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty }.joined(separator:" ").replacingOccurrences(of:"git hub",with:"github")
        return ["open github copy the link and draft an email","open github copy the link draft an email",
                "open github copy the link and draft an e mail"].contains(phrase)
    }
}

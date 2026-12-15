import Foundation
struct Problem:LocalizedError {
    let errorDescription:String?
    init(_ text:String) {errorDescription = text}
}
@main struct VoiceTests {
    @MainActor static func main() async {
        precondition(!VoiceInput.accepts("Don't open GitHub copy the link and draft an email"))
        precondition(!VoiceInput.accepts("Open GitHub copy the link and send an email"))
        do {
            let result = try await VoiceInput().hear(file:URL(fileURLWithPath:"docs/command.wav")) {print($0)}
            guard VoiceInput.accepts(result) else { print("Rejected",result);exit(1) }
            print("Approved command")
        } catch { print(error.localizedDescription);exit(1) }
    }
}

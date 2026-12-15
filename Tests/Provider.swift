import Foundation
struct Problem: LocalizedError { let errorDescription: String?; init(_ message:String) { errorDescription=message } }
@main struct ProviderTests {
    static func main() async throws {
        precondition((try? Proposal.endpoint("http://remote.invalid",local:true)) == nil)
        precondition((try? Proposal.endpoint("http://remote.invalid",local:false)) == nil)
        precondition((try? Proposal.endpoint("https://key@localhost",local:false)) == nil)
        precondition((try? Proposal.endpoint("https://example.org/api?token=a",local:false)) == nil)
        let result = try await Proposal.draft(local:true,address:"http://127.0.0.1:18459/v1/chat/completions",model:"example",key:"",request:"Check Review")
        precondition(result == "Check \"Review\"")
        print("Local request passed")
    }
}

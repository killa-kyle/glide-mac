import Foundation

@main struct ShareTests {
    static func main() throws {
        let link = ShareLinkTask.example
        precondition(ShareLinkTask.page(link)?.absoluteString == link)
        for unsafe in ["http://example.org","https://user@example.org","https://example.org/?token=x","https://example.org/#private","file:///tmp/demo","mailto:demo@example.org"] {
            precondition(ShareLinkTask.page(unsafe) == nil)
        }
        let body = "Test\n\n" + link + "&cc=demo@example.invalid"
        let mail = URLComponents(url:ShareLinkTask.compose(body)!,resolvingAgainstBaseURL:false)!
        precondition(mail.scheme == "mailto" && mail.path.isEmpty)
        precondition(mail.queryItems?.map(\.name) == ["subject","body"])
        precondition(mail.queryItems?.last?.value == body)
        print("Public URL and recipient-free mail draft checks passed")
    }
}

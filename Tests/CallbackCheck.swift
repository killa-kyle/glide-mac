import Foundation

@main enum CallbackCheck {
    static func main() async throws {
        let session = URLSession(configuration:.ephemeral)
        defer {session.invalidateAndCancel()}
        @Sendable func request(_ redirect:String,_ state:String,_ status:Int) async throws -> String {
            let url = URL(string:redirect+"?code=sample-only&state="+state)!
            let (bytes,response) = try await session.data(from:url)
            let http = response as! HTTPURLResponse
            precondition(http.statusCode == status && http.value(forHTTPHeaderField:"Cache-Control") == "no-store")
            let body = String(decoding:bytes,as:UTF8.self)
            precondition(!body.contains("sample-only") && body.contains("history.replaceState"))
            return body
        }
        for (page,title) in [(SignInPage.connected,"You’re connected"),(.failed,"Sign-in didn’t finish"),(.cancelled,"Sign-in cancelled")] {
            let callback = try LoopbackCallback()
            let waiter = Task {try await callback.wait(state:"expected")}
            let stale = try await request(callback.redirect,"wrong",400)
            precondition(stale.contains("expired"))
            let body:String
            if page == .cancelled {
                waiter.cancel()
                do {_ = try await waiter.value;fatalError("Unexpected completion")} catch is CancellationError {}
                callback.finish(page,state:"expected")
                body = try await request(callback.redirect,"expected",200)
            } else {
                async let browser = request(callback.redirect,"expected",200)
                let fields = try await waiter.value
                precondition(fields["code"] == "sample-only")
                callback.finish(page,state:"expected")
                body = try await browser
                let replay = try await request(callback.redirect,"expected",200)
                precondition(replay.contains("expired"))
            }
            precondition(body.contains(title))
            if let folder = CommandLine.arguments.dropFirst().first {
                try body.write(toFile:folder+"/\(page).html",atomically:true,encoding:.utf8)
            }
            print("Passed",page)
        }
    }
}

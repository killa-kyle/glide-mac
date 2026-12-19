import Foundation
import Darwin

/// One short-lived IPv4 loopback listener. Ignore unrelated or stale callbacks.
final class LoopbackCallback {
    private let socketFD:Int32
    let redirect:String
    private let host:String

    init() throws {
        let fd = socket(AF_INET,SOCK_STREAM,0)
        guard fd >= 0 else {throw Problem("Cannot open a local sign-in callback.")}
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        var size = socklen_t(address.sin_len)
        let ready = withUnsafeMutablePointer(to:&address) {
            $0.withMemoryRebound(to:sockaddr.self,capacity:1) {
                bind(fd,$0,size) == 0 && listen(fd,8) == 0 && getsockname(fd,$0,&size) == 0
            }
        }
        guard ready, fcntl(fd,F_SETFL,O_NONBLOCK) == 0 else {
            close(fd)
            throw Problem("Cannot listen on localhost for ChatGPT sign-in.")
        }
        socketFD = fd
        host = "127.0.0.1:"+String(UInt16(bigEndian:address.sin_port))
        redirect = "http://"+host+"/auth/callback"
    }

    private var browser:Int32?
    deinit {
        if let browser {close(browser)}
        close(socketFD)
    }

    func wait(state:String) async throws -> [String:String] {
        let deadline = ContinuousClock.now.advanced(by:.seconds(300))
        while ContinuousClock.now < deadline {
            try Task.checkCancellation()
            let peer = accept(socketFD,nil,nil)
            if peer < 0 {
                guard errno == EAGAIN || errno == EINTR else {throw Problem("Sign-in callback closed.")}
                try await Task.sleep(for:.milliseconds(50))
                continue
            }
            guard configure(peer) else {close(peer); continue}
            browser = peer
            if let fields = try await readRequest(peer,state:state) {return fields}
            browser = nil
            await Self.respond(.invalid,to:peer)
        }
        throw Problem("ChatGPT sign-in timed out. Try again.")
    }

    private func configure(_ peer:Int32) -> Bool {
        fcntl(peer,F_SETFL,O_NONBLOCK) == 0 && fcntl(peer,F_SETNOSIGPIPE,1) == 0
    }

    // The detached responder outlives a cancelled sign-in, but cannot
    // exchange a code. Late redirects can only receive an inactive page.
    func finish(_ page:SignInPage,state:String) {
        let client = browser
        browser = nil
        Task.detached { [self] in
            if let client {await Self.respond(page,to:client)}
            let until = ContinuousClock.now.advanced(by:.seconds(page == .cancelled ? 120 : 30))
            while ContinuousClock.now < until {
                let peer = accept(socketFD,nil,nil)
                if peer < 0 {
                    guard errno == EAGAIN || errno == EINTR else {return}
                    try? await Task.sleep(for:.milliseconds(150))
                    continue
                }
                guard configure(peer) else {close(peer);continue}
                let valid = (try? await readRequest(peer,state:state)) != nil
                await Self.respond(valid && page == .cancelled ? .cancelled : .expired,to:peer)
            }
        }
    }

    private static func respond(_ page:SignInPage,to peer:Int32) async {
        defer {close(peer)}
        let bytes = page.response()
        let deadline = ContinuousClock.now.advanced(by:.seconds(2))
        var offset = 0
        while offset < bytes.count, ContinuousClock.now < deadline {
            let count = bytes.withUnsafeBytes { raw in
                Darwin.write(peer,raw.baseAddress!.advanced(by:offset),raw.count-offset)
            }
            if count > 0 {offset += count}
            else if count < 0 && (errno == EAGAIN || errno == EINTR) {
                try? await Task.sleep(for:.milliseconds(10))
            } else {break}
        }
    }

    private func readRequest(_ fd:Int32,state:String) async throws -> [String:String]? {
        var bytes = Data()
        var part = [UInt8](repeating:0,count:4096)
        let limit = ContinuousClock.now.advanced(by:.seconds(2))
        while bytes.count < 16384, ContinuousClock.now < limit {
            try Task.checkCancellation()
            let n = Darwin.read(fd,&part,part.count)
            if n < 0 && (errno == EAGAIN || errno == EINTR) {
                try await Task.sleep(for:.milliseconds(10))
                continue
            }
            guard n > 0 else {return nil}
            bytes.append(contentsOf:part.prefix(n))
            guard let end = bytes.range(of:Data("\r\n\r\n".utf8)) else {continue}
            let lines = String(decoding:bytes[..<end.lowerBound],as:UTF8.self).components(separatedBy:"\r\n")
            let request = lines[0].split(separator:" ")
            guard request.count == 3, request[0] == "GET", request[1].hasPrefix("/auth/callback?"),
                  lines.filter({$0.lowercased().hasPrefix("host:")}).map({$0.lowercased()}) == ["host: "+host],
                  let items = URLComponents(string:String(request[1]))?.queryItems else {return nil}
            var fields = [String:String]()
            for item in items {
                guard fields[item.name] == nil else {return nil}
                fields[item.name] = item.value ?? ""
            }
            return fields["state"] == state ? fields : nil
        }
        return nil
    }
}

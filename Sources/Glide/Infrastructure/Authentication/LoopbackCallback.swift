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

    deinit {close(socketFD)}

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
            defer {close(peer)}
            guard fcntl(peer,F_SETFL,O_NONBLOCK) == 0, fcntl(peer,F_SETNOSIGPIPE,1) == 0 else {continue}
            let fields = try await readRequest(peer,state:state)
            let body = fields == nil ? "Invalid callback." : "Return to Glide to check your sign-in. You can close this tab."
            let status = fields == nil ? "400 Bad Request" : "200 OK"
            let reply = "HTTP/1.1 "+status+"\r\nContent-Type: text/plain\r\nCache-Control: no-store\r\nReferrer-Policy: no-referrer\r\nContent-Security-Policy: default-src 'none'\r\nConnection: close\r\n\r\n"+body
            _ = reply.withCString {Darwin.write(peer,$0,reply.utf8.count)}
            if let fields {return fields}
        }
        throw Problem("ChatGPT sign-in timed out. Try again.")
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

import AppKit
import CryptoKit
import Security

private extension Data {
    var url64:String {
        base64EncodedString().replacingOccurrences(of:"+",with:"-")
            .replacingOccurrences(of:"/",with:"_").replacingOccurrences(of:"=",with:"")
    }
    init?(url64:String) {
        let value = url64.replacingOccurrences(of:"-",with:"+").replacingOccurrences(of:"_",with:"/")
        self.init(base64Encoded:value+String(repeating:"=",count:(4-value.count%4)%4))
    }
}

enum ChatGPTSignIn {
    private static let issuer = "https://auth.openai.com"
    private static let resource = "https://api.openai.com/v1"
    private static let rejected = Problem("Could not verify ChatGPT sign-in. Try again.")
    private static let registrationKey = "ChatGPT.registration"
    private static let hostKey = "ChatGPT.host"
    private struct Registration:Codable {let client:String;let subjectHash:String}
    private struct RefreshDate:Decodable {
        let seconds:Double
        init(from decoder:Decoder) throws {
            let value = try decoder.singleValueContainer()
            if let number = try? value.decode(Double.self) {seconds = number;return}
            let text = try value.decode(String.self)
            let iso = ISO8601DateFormatter()
            iso.formatOptions = [.withInternetDateTime,.withFractionalSeconds]
            guard let time = Double(text) ?? (iso.date(from:text) ?? ISO8601DateFormatter().date(from:text))?.timeIntervalSince1970
            else {throw rejected}
            seconds = time
        }
    }
    private struct Tokens:Decodable {
        let access_token:String
        let id_token:String?
        let refresh_token:String?
        let expires_in:Double?
        let earliest_refresh_at:RefreshDate?
        let token_type:String
        let scope:String?
    }
    private static func random() throws -> String {
        var bytes = [UInt8](repeating:0,count:32)
        guard SecRandomCopyBytes(kSecRandomDefault,bytes.count,&bytes) == errSecSuccess else {throw rejected}
        return Data(bytes).url64
    }
    private static func form(_ params:[String:String]) -> String {
        let safe = CharacterSet.alphanumerics.union(CharacterSet(charactersIn:"-._~"))
        return params.map {key,value in key+"="+(value.addingPercentEncoding(withAllowedCharacters:safe) ?? "")}
            .joined(separator:"&")
    }

    @MainActor static func signIn(differentAccount:Bool = false) async throws -> String {
        let defaults = UserDefaults.standard
        let host = defaults.string(forKey:hostKey) ?? "urn:uuid:"+UUID().uuidString.lowercased()
        defaults.set(host,forKey:hostKey)
        let saved = differentAccount ? nil : defaults.data(forKey:registrationKey).flatMap {try? JSONDecoder().decode(Registration.self,from:$0)}
        let state = try random(), nonce = try random(), verifier = try random()
        let callback = try LoopbackCallback()
        var query = ["client_id":saved?.client ?? "dynamic_agent_client","ext_agent_host_id":host,
                     "response_type":"code","redirect_uri":callback.redirect,"resource":resource,
                     "scope":"openid profile email offline_access resource.invoke chatgpt.tokens.use.direct",
                     "state":state,"nonce":nonce,"code_challenge_method":"S256",
                     "code_challenge":Data(SHA256.hash(data:Data(verifier.utf8))).url64]
        if saved == nil {query["agent_name_hint"] = "Glide"}
        guard let url = URL(string:issuer+"/api/accounts/authorize?"+form(query)),
              NSWorkspace.shared.open(url) else {throw Problem("Could not open the sign-in page.")}
        var page = SignInPage.failed
        defer {callback.finish(page == .connected ? page : (Task.isCancelled ? .cancelled : page),state:state)}
        let fields = try await callback.wait(state:state)
        try Task.checkCancellation()
        guard fields["error"] == nil else {throw Problem("ChatGPT sign-in was declined or unavailable.")}
        guard let code = fields["code"], !code.isEmpty else {throw Problem("No authorization code in callback.")}
        guard let client = fields["client_id"] ?? saved?.client, !client.isEmpty,
              client != "dynamic_agent_client", saved == nil || saved?.client == client else {throw Problem("Missing or mismatched ChatGPT client registration.")}
        let session = Proposal.makeClient()
        defer {session.invalidateAndCancel()}
        var request = URLRequest(url:URL(string:issuer+"/api/accounts/oauth/token")!,timeoutInterval:25)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded",forHTTPHeaderField:"Content-Type")
        request.httpBody = Data(form(["grant_type":"authorization_code","client_id":client,"code":code,
            "code_verifier":verifier,"redirect_uri":callback.redirect,"resource":resource]).utf8)
        let (data,response) = try await session.data(for:request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 else {throw Problem("ChatGPT code exchange failed (HTTP \(status)).")}
        guard let tokens = try? JSONDecoder().decode(Tokens.self,from:data),
              tokens.token_type.lowercased() == "bearer" else {
            throw Problem("Incomplete ChatGPT token response.")
        }
        guard let idToken = tokens.id_token else {throw rejected}
        let subject = try await verify(idToken,client:client,nonce:nonce,session:session)
        let hash = Data(SHA256.hash(data:Data((client+"|"+subject).utf8))).url64
        guard saved == nil || saved?.subjectHash == hash else {throw Problem("The selected ChatGPT account changed.")}
        try Task.checkCancellation()
        let registration = Registration(client:client,subjectHash:hash)
        let record = try credential(tokens,registration:registration,host:host)
        try await store.locked {
            guard try store.read() == nil else {throw Problem("A ChatGPT session already exists. Reopen model settings.")}
            try store.save(JSONEncoder().encode(record))
            defaults.set(try JSONEncoder().encode(registration),forKey:registrationKey)
        }
        page = .connected
        return record.id
    }

    private static let store = SessionKeychain()
    private static let loginRequired = Problem("Sign in with ChatGPT in Glide’s model settings.")
    private struct Credential:Codable {
        let id:String
        let registration:Registration
        let host:String
        let access:String
        let refresh:String?
        let identity:String
        let scope:String
        let expires:Double
        let earliest:Double
    }

    private static func credential(_ tokens:Tokens,registration:Registration,host:String,
                                   replacing prior:Credential? = nil) throws -> Credential {
        guard tokens.token_type.lowercased() == "bearer",
              let identity = prior?.identity ?? tokens.id_token,
              let scope = tokens.scope ?? prior?.scope,
              scope.split(separator:" ").contains("chatgpt.tokens.use.direct") else {
            throw Problem("Enable ChatGPT plan usage for Glide and sign in again.")
        }
        let expiry = try ChatGPTPlan.validate(tokens.access_token)
        let now = Date().timeIntervalSince1970
        let expires = min(expiry,tokens.expires_in.map {now+$0} ?? expiry)
        guard expires > now else {throw rejected}
        return Credential(id:prior?.id ?? UUID().uuidString,registration:registration,host:host,
                          access:tokens.access_token,refresh:tokens.refresh_token.flatMap {$0.isEmpty ? nil : $0} ?? prior?.refresh,
                          identity:identity,scope:scope,expires:expires,earliest:tokens.earliest_refresh_at?.seconds ?? 0)
    }

    private static func load() throws -> Credential? {
        guard let data = try store.read() else {return nil}
        guard let saved = try? JSONDecoder().decode(Credential.self,from:data),
              UUID(uuidString:saved.id) != nil else {throw Problem("Unreadable ChatGPT session. Sign out and try again.")}
        return saved
    }

    /// Only the opaque session ID leaves authentication, except for the bearer
    /// resolved immediately before an authorized OpenAI request.
    static func restore() async throws -> String? {
        try await store.locked {
            guard let saved = try load() else {return nil}
            // Repair missing preferences from the existing registration before
            // renewal, even if an expired grant will require reauthorization.
            let defaults = UserDefaults.standard
            if defaults.string(forKey:hostKey) == nil {
                defaults.set(saved.host,forKey:hostKey)
            }
            if defaults.data(forKey:registrationKey) == nil {
                defaults.set(try JSONEncoder().encode(saved.registration),forKey:registrationKey)
            }
            _ = try await current(saved)
            return saved.id
        }
    }
    static func access(for id:String) async throws -> String {
        let token = try await store.locked {
            guard let saved = try load(), saved.id == id else {throw loginRequired}
            return try await current(saved)
        }
        try Task.checkCancellation()
        return token
    }

    private static func current(_ saved:Credential) async throws -> String {
        let now = Date().timeIntervalSince1970
        if now < saved.expires, (now < saved.earliest || saved.expires-now > 90 || saved.refresh == nil) {
            return saved.access
        }
        guard let refresh = saved.refresh, now >= saved.earliest else {
            if saved.refresh == nil {try store.remove();throw loginRequired}
            throw Problem("ChatGPT renewal is not available yet. Check the system clock.")
        }
        // Finish a rotating exchange even if the caller cancels its own task.
        return try await Task.detached {
            let client = Proposal.makeClient()
            defer {client.invalidateAndCancel()}
            let request = post(URL(string:issuer+"/api/accounts/oauth/token")!,[
                "grant_type":"refresh_token","refresh_token":refresh,
                "client_id":saved.registration.client,"resource":resource])
            let (data,response) = try await client.data(for:request)
            guard let http = response as? HTTPURLResponse else {throw rejected}
            if http.statusCode != 200 {
                let body = try? JSONSerialization.jsonObject(with:data) as? [String:Any]
                let code = body?["error"] as? String ?? (body?["error"] as? [String:Any])?["code"] as? String ?? ""
                if [400,401].contains(http.statusCode),
                   ["invalid_grant","invalid_refresh_token","token_expired","refresh_token_expired",
                    "refresh_token_invalidated","refresh_token_reused"].contains(code) {
                    try store.remove()
                    throw loginRequired
                }
                throw Problem("Could not renew ChatGPT access (HTTP \(http.statusCode)). Try again.")
            }
            guard let tokens = try? JSONDecoder().decode(Tokens.self,from:data) else {throw rejected}
            let next = try credential(tokens,registration:saved.registration,host:saved.host,replacing:saved)
            try store.save(JSONEncoder().encode(next))
            return next.access
        }.value
    }

    private static func post(_ url:URL,_ fields:[String:String]) -> URLRequest {
        var request = URLRequest(url:url,timeoutInterval:15)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded",forHTTPHeaderField:"Content-Type")
        request.httpBody = Data(form(fields).utf8)
        return request
    }

    static func signOut() async throws -> Bool {
        try await store.locked {
            var confirmed = true
            if let data = try store.read() {
                if let saved = try? JSONDecoder().decode(Credential.self,from:data) {
                    if let refresh = saved.refresh {
                        confirmed = await revoke(refresh,client:saved.registration.client)
                    }
                } else {confirmed = false}
            }
            try store.remove()
            return confirmed
        }
    }

    private static func revoke(_ token:String,client:String) async -> Bool {
        let session = Proposal.makeClient()
        defer {session.invalidateAndCancel()}
        for attempt in 0...1 {
            if attempt > 0 {try? await Task.sleep(for:.milliseconds(500))}
            do {
                let (data,response) = try await session.data(for:URLRequest(url:URL(string:issuer+"/.well-known/openid-configuration")!,timeoutInterval:5))
                guard (response as? HTTPURLResponse)?.statusCode == 200 else {continue}
                let config = try JSONSerialization.jsonObject(with:data) as? [String:Any]
                guard let raw = config?["revocation_endpoint"] as? String,
                      let url = URL(string:raw),url.scheme == "https",url.host == "auth.openai.com",
                      url.user == nil,url.password == nil,url.port == nil else {return false}
                let (_,result) = try await session.data(for:post(url,["token":token,"token_type_hint":"refresh_token","client_id":client]))
                let status = (result as? HTTPURLResponse)?.statusCode ?? 0
                if status == 200 {return true}
                if status < 500 {return false}
            } catch {continue}
        }
        return false
    }

    private struct Header:Decodable {let alg:String;let kid:String}
    private struct Keys:Decodable {
        struct Key:Decodable {let kid:String;let kty:String;let n:String?;let e:String?}
        let keys:[Key]
    }
    private struct Identity:Decodable {
        let iss:String
        let sub:String
        let nonce:String?
        let exp:Double
        let azp:String?
        let aud:Audience
    }

    private struct Audience:Decodable {
        let values:[String]
        init(from decoder:Decoder) throws {
            let container = try decoder.singleValueContainer()
            if let single = try? container.decode(String.self) {values = [single]}
            else {values = try container.decode([String].self)}
        }
    }

    private static func verify(_ jwt:String,client:String,nonce:String,session:URLSession) async throws -> String {
        let parts = jwt.components(separatedBy:".")
        guard parts.count == 3, let headerData = Data(url64:parts[0]),
              let header = try? JSONDecoder().decode(Header.self,from:headerData),header.alg == "RS256",
              let payload = Data(url64:parts[1]),let signature = Data(url64:parts[2]) else {throw Problem("Unsupported ChatGPT identity signature format.")}
        let (data,response) = try await session.data(from:URL(string:issuer+"/.well-known/jwks.json")!)
        guard (response as? HTTPURLResponse)?.statusCode == 200,
              let jwks = try? JSONDecoder().decode(Keys.self,from:data),
              let key = jwks.keys.first(where:{$0.kid == header.kid && $0.kty == "RSA"}),
              let modulus = Data(url64:key.n ?? ""), (256...1024).contains(modulus.count),
              let exponent = Data(url64:key.e ?? ""), (1...8).contains(exponent.count) else {throw Problem("ChatGPT signing key unavailable.")}
        let der = element(0x30,element(0x02,modulus)+element(0x02,exponent))
        let attrs = [kSecAttrKeyType:kSecAttrKeyTypeRSA,kSecAttrKeyClass:kSecAttrKeyClassPublic] as CFDictionary
        guard let publicKey = SecKeyCreateWithData(der as CFData,attrs,nil),
              SecKeyVerifySignature(publicKey,.rsaSignatureMessagePKCS1v15SHA256,
                Data((parts[0]+"."+parts[1]).utf8) as CFData,signature as CFData,nil) else {throw Problem("ChatGPT identity signature failed verification.")}
        guard let claims = try? JSONDecoder().decode(Identity.self,from:payload) else {
            throw Problem("Missing required ChatGPT identity claims.")
        }
        guard claims.iss == issuer else {throw Problem("Unexpected ChatGPT issuer.")}
        guard claims.aud.values.contains(client),
              claims.azp == client || (claims.azp == nil && claims.aud.values.count == 1)
        else {throw Problem("ChatGPT identity is for another client.")}
        guard claims.nonce == nonce else {throw Problem("ChatGPT sign-in nonce did not match.")}
        guard claims.exp > Date().timeIntervalSince1970,!claims.sub.isEmpty else {throw Problem("Invalid or expired ChatGPT identity.")}
        return claims.sub
    }

    // ASN.1 DER for an RSA public key (sequence of two unsigned integers).
    private static func element(_ tag:UInt8,_ value:Data) -> Data {
        var bytes = value
        if tag == 2, let first = bytes.first, first >= 128 {bytes.insert(0,at:0)}
        let n = bytes.count
        var result = Data([tag])
        if n < 128 {result.append(UInt8(n))}
        else if n < 256 {result.append(contentsOf:[0x81,UInt8(n)])}
        else {result.append(contentsOf:[0x82,UInt8(n >> 8),UInt8(n & 255)])}
        return result+bytes
    }
}

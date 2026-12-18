import Foundation
import Security

/// One local, non-synchronizing generic password per signed Glide installation.
/// The lock contains no secrets. All readers reload after acquiring it so a
/// rotated refresh token is never reused by a second process.
struct SessionKeychain:Sendable {
    private let account:String
    init(account:String = "active") {self.account = account}
    private var query:[String:Any] {
        [kSecClass as String:kSecClassGenericPassword,
         kSecAttrService as String:"org.glideapp.mac.chatgpt.v1",
         kSecAttrAccount as String:account,
         kSecAttrSynchronizable as String:false]
    }
    private var issue:Problem {Problem("Could not access Glide’s saved ChatGPT session. Check the login keychain.")}
    func read() throws -> Data? {
        var request = query
        request[kSecReturnData as String] = true
        request[kSecMatchLimit as String] = kSecMatchLimitOne
        var item:CFTypeRef?
        let status = SecItemCopyMatching(request as CFDictionary,&item)
        if status == errSecItemNotFound {return nil}
        guard status == errSecSuccess, let bytes = item as? Data else {throw issue}
        return bytes
    }
    func save(_ bytes:Data) throws {
        let update = [kSecValueData as String:bytes]
        let status = SecItemUpdate(query as CFDictionary,update as CFDictionary)
        if status == errSecItemNotFound {
            var record = query
            record[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
            record[kSecValueData as String] = bytes
            guard SecItemAdd(record as CFDictionary,nil) == errSecSuccess else {throw issue}
        } else if status != errSecSuccess {throw issue}
    }
    func remove() throws {
        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {throw issue}
    }

    func locked<T>(_ operation:() async throws -> T) async throws -> T {
        let root = try FileManager.default.url(for:.applicationSupportDirectory,in:.userDomainMask,
                                              appropriateFor:nil,create:true)
        let dir = root.appendingPathComponent("org.glideapp.mac/Authentication",isDirectory:true)
        try FileManager.default.createDirectory(at:dir,withIntermediateDirectories:true,
                                                attributes:[.posixPermissions:0o700])
        let fd = open(dir.appendingPathComponent("session.lock").path,O_CREAT|O_RDWR|O_NOFOLLOW|O_CLOEXEC,0o600)
        guard fd >= 0 else {throw issue}
        defer {close(fd)}
        let deadline = ContinuousClock.now.advanced(by:.seconds(45))
        while flock(fd,LOCK_EX|LOCK_NB) != 0 {
            guard errno == EWOULDBLOCK, ContinuousClock.now < deadline else {
                throw Problem("Another Glide process is updating your ChatGPT session. Try again.")
            }
            try await Task.sleep(for:.milliseconds(75))
        }
        try Task.checkCancellation()
        return try await operation()
    }
}

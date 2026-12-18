import Foundation
import CryptoKit
import Security

/// One local history writer per profile. App launches only, never the MCP service.
final class ConversationArchive {
    typealias Retention = HistoryRetention

    private struct Saved:Codable {
        let scope:[String]
        let checkpoint:Conversation.History.Checkpoint
        let snapshot:Data
    }
    private let directory:URL
    private let account:String
    private let defaults:UserDefaults
    private var writer:Int32 = -1
    private var cachedKey:SymmetricKey?
    private var file:URL {directory.appendingPathComponent("conversation.sealed")}
    private let setting = "conversation.retentionDays"
    private var keyQuery:[String:Any] {
        [kSecClass as String:kSecClassGenericPassword,
         kSecAttrService as String:"org.glideapp.mac.conversation.v1",
         kSecAttrAccount as String:account]
    }
    var retention:Retention {Retention(rawValue:defaults.integer(forKey:setting)) ?? .session}

    init(directory:URL,account:String,defaults:UserDefaults) {
        self.directory = directory
        self.account = account
        self.defaults = defaults
    }
    static func local() -> ConversationArchive {
        let root = FileManager.default.urls(for:.applicationSupportDirectory,in:.userDomainMask)[0]
        return ConversationArchive(directory:root.appendingPathComponent("org.glideapp.mac/History",isDirectory:true),
                                   account:"local",defaults:.standard)
    }
    deinit {if writer >= 0 {close(writer)}}

    private func lock() throws {
        guard writer < 0 else {return}
        try FileManager.default.createDirectory(at:directory,withIntermediateDirectories:true,
                                                attributes:[.posixPermissions:0o700])
        let fd = open(directory.path,O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else {throw Problem("Glide can’t access the history folder.")}
        guard flock(fd,LOCK_EX | LOCK_NB) == 0 else {
            close(fd)
            throw Problem("Another Glide window is saving history. Close the other copy first.")
        }
        writer = fd
    }

    private func key(create:Bool) throws -> SymmetricKey {
        if let cachedKey {return cachedKey}
        var lookup = keyQuery
        lookup[kSecReturnData as String] = true
        var item:CFTypeRef?
        let status = SecItemCopyMatching(lookup as CFDictionary,&item)
        let key:SymmetricKey
        if status == errSecSuccess,let data = item as? Data,data.count == 32 {
            key = SymmetricKey(data:data)
        } else if status == errSecItemNotFound && create {
            key = SymmetricKey(size:.bits256)
            var record = keyQuery
            record[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
            record[kSecValueData as String] = key.withUnsafeBytes {Data($0)}
            guard SecItemAdd(record as CFDictionary,nil) == errSecSuccess else {
                throw Problem("Couldn’t save the Glide history key in Keychain.")
            }
        } else {throw Problem("Unlock the login keychain to use saved history.")}
        cachedKey = key
        return key
    }

    func configure(_ period:Retention,now:Date = Date()) throws {
        try lock()
        if period == .session {
            try clear()
            // Keychain cleanup must not turn saving back on.
            defaults.set(0,forKey:setting)
            cachedKey = nil
            defer {close(writer);writer = -1}
            let status = SecItemDelete(keyQuery as CFDictionary)
            guard status == errSecSuccess || status == errSecItemNotFound else {
                throw Problem("The saved conversation was cleared. Couldn’t remove its Keychain key.")
            }
            return
        }
        _ = try key(create:!FileManager.default.fileExists(atPath:file.path))
        if retention != .session {
            // Extending a period must not bring back already expired entries.
            try prune(now:now,period:retention.rawValue < period.rawValue ? retention : period)
        }
        defaults.set(period.rawValue,forKey:setting)
    }

    func clear() throws {
        guard retention != .session || writer >= 0 else {return}
        try lock()
        do {try FileManager.default.removeItem(at:file)}
        catch CocoaError.fileNoSuchFile {return}
    }

    func save(_ conversation:Conversation,scope:[String]) throws {
        guard retention != .session else {return}
        try lock()
        guard !scope.isEmpty,!conversation.history.entries.isEmpty else {try clear();return}
        let saved = Saved(scope:scope,checkpoint:conversation.history.checkpoint,snapshot:try conversation.history.snapshot())
        let bytes = try JSONEncoder().encode(saved)
        let box = try AES.GCM.seal(bytes,using:key(create:false))
        guard let sealed = box.combined else {throw Problem("Couldn’t encrypt the conversation.")}
        try sealed.write(to:file,options:.atomic)
    }

    private func read() throws -> Saved? {
        guard retention != .session else {return nil}
        try lock()
        guard FileManager.default.fileExists(atPath:file.path) else {return nil}
        let attributes = try file.resourceValues(forKeys:[.fileSizeKey,.isRegularFileKey,.isSymbolicLinkKey])
        guard attributes.isRegularFile == true, attributes.isSymbolicLink != true,
              let size = attributes.fileSize,size <= 10 * 1024 * 1024 else {throw Problem("Invalid saved conversation.")}
        let box = try AES.GCM.SealedBox(combined:Data(contentsOf:file))
        let bytes = try AES.GCM.open(box,using:key(create:false))
        return try JSONDecoder().decode(Saved.self,from:bytes)
    }

    func prune(now:Date = Date(),period:Retention? = nil) throws {
        guard let saved = try read() else {return}
        var contents = try Conversation(restoring:saved.snapshot,checkpoint:saved.checkpoint)
        if try contents.expire(period ?? retention,now:now) {try save(contents,scope:saved.scope)}
    }

    func restore(scope:[String],now:Date = Date()) throws -> Conversation? {
        guard let saved = try read() else {return nil}
        guard saved.scope == scope else {try clear();return nil}
        var restored = try Conversation(restoring:saved.snapshot,checkpoint:saved.checkpoint)
        if try restored.expire(retention,now:now) {try save(restored,scope:scope)}
        return restored
    }
}

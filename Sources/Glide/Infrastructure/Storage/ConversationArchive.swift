import Foundation

extension ConversationArchive {
    static func local() -> ConversationArchive {
        let root = FileManager.default.urls(for:.applicationSupportDirectory,in:.userDomainMask)[0]
        return ConversationArchive(directory:root.appendingPathComponent("org.glideapp.mac/History",isDirectory:true),
                                   account:"local",defaults:.standard, service:"org.glideapp.mac.conversation.v1")
    }
}

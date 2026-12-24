// Compile alongside HarnessAccess.swift in a standalone test executable.
// Fakes only the signed parent, host preferences and the excluded bundle set.
import AppKit

struct SignedMCPHost {
    static let key = "mcp.trustedHost"
    static let delegationKey = "mcp.approvalHost"
    static var alive = true
    var connected:Bool {Self.alive}
    var identity = "TEAM/test"
    init?() {}
}
struct MacAgentHost {
    static let excludedBundles:Set<String> = ["com.apple.TextEdit"]
}
struct TaskPreferences {
    enum Mode {case ask, full}
    let store:UserDefaults
    var mode:Mode {store.bool(forKey:"full") ? .full : .ask}
    var autoTarget:Bool {store.bool(forKey:"auto")}
}
@main struct AccessCheck {
    @MainActor static func main() throws {
        let name = Bundle.main.bundleIdentifier!
        precondition(name.hasPrefix("test.glide."))
        let prefs = UserDefaults.standard
        defer {prefs.removePersistentDomain(forName:name)}
        let session = HarnessAccess(prefs)
        let target = HarnessAccess.App(URL(fileURLWithPath:"/System/Applications/Calculator.app"))!
        let blocked = HarnessAccess.App(URL(fileURLWithPath:"/System/Applications/TextEdit.app"))!
        precondition(session.hostOffer == nil)
        prefs.set(true,forKey:"full")
        precondition(!session.inherited)
        prefs.set(true,forKey:"auto")
        precondition(!session.inherited)
        do {try session.trust("OTHER/test");fatalError()} catch is CancellationError {}
        try session.trust("TEAM/test")
        precondition(session.inherits([target]))
        precondition(!session.inherits([target,blocked]) && !session.inherits([]))
        session.clear()
        precondition(session.inherits([target]))
        session.pause()
        precondition(!session.inherited)
        let next = HarnessAccess(prefs)
        precondition(next.inherited)
        SignedMCPHost.alive = false
        precondition(!next.inherited)
        SignedMCPHost.alive = true
        for key in ["full","auto"] {
            prefs.set(false,forKey:key)
            precondition(!next.inherited)
            prefs.set(true,forKey:key)
        }
        prefs.set(false,forKey:"full")
        precondition(!next.inherited)
        prefs.set("TEAM/test",forKey:SignedMCPHost.delegationKey)
        let reconnect = HarnessAccess(prefs)
        precondition(reconnect.inherits([target]) && !reconnect.inherits([blocked]))
        reconnect.pause()
        precondition(!reconnect.inherited)
        prefs.set(false,forKey:"auto")
        precondition(!next.inherited)
        prefs.set(true,forKey:"auto")
        SignedMCPHost.alive = false
        precondition(!next.inherited)
        SignedMCPHost.alive = true
        prefs.set("OTHER/test",forKey:SignedMCPHost.delegationKey)
        precondition(!next.inherited)
        prefs.set("TEAM/test",forKey:SignedMCPHost.delegationKey)
        precondition(next.inherited)
        prefs.set("OTHER/test",forKey:SignedMCPHost.key)
        precondition(!next.inherited)
        prefs.removeObject(forKey:SignedMCPHost.key)
        precondition(!next.inherited)
        print("MCP host trust, scope, takeover, pause, reconnect and revocation passed")
    }
}

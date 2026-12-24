import AppKit

/// Local approval only. No MCP argument can create it.
@MainActor final class HarnessAccess {
    struct App: Hashable {
        let url: URL
        let bundle: String

        init?(_ location: URL) {
            let path = location.resolvingSymlinksInPath()
            guard let id = Bundle(url:path)?.bundleIdentifier, id != Bundle.main.bundleIdentifier else {return nil}
            url = path
            bundle = id
        }

        func matches(_ app:NSRunningApplication) -> Bool {
            !app.isTerminated && app.bundleIdentifier == bundle && app.bundleURL?.resolvingSymlinksInPath() == url
        }
    }

    private let store:UserDefaults
    private let host = SignedMCPHost()
    private var trustedDomain:String {Bundle.main.bundleIdentifier ?? ""}
    private var paused = false
    var hostOffer:String? {
        guard let host, host.connected else {return nil}
        let prefs = TaskPreferences(store:store)
        guard prefs.autoTarget, prefs.mode == .full || delegates(to:host.identity) else {return nil}
        return host.identity
    }
    // Existing grants were conditional on the standalone approval mode.
    // Only an explicit local setting may decouple them from that mode.
    private func delegates(to identity:String) -> Bool {
        guard let domain = store.persistentDomain(forName:trustedDomain) else {return false}
        return domain[SignedMCPHost.key] as? String == identity &&
            domain[SignedMCPHost.delegationKey] as? String == identity
    }
    var inherited:Bool {
        guard !paused, let identity = hostOffer else {return false}
        return store.persistentDomain(forName:trustedDomain)?[SignedMCPHost.key] as? String == identity
    }
    func trust(_ identity:String) throws {
        guard hostOffer == identity else {throw CancellationError()}
        granted.removeAll()
        if store.string(forKey:SignedMCPHost.key) != identity {
            store.removeObject(forKey:SignedMCPHost.delegationKey)
        }
        store.set(identity,forKey:SignedMCPHost.key)
        paused = false
    }
    func pause() {paused = true;clear()}
    func inherits(_ apps:[App]) -> Bool {
        !apps.isEmpty && apps.allSatisfy {!MacAgentHost.excludedBundles.contains($0.bundle)} && inherited
    }

    private var granted = [App:NSRunningApplication]()
    init(_ store:UserDefaults) {self.store = store}

    var eligible:Bool {
        let prefs = TaskPreferences(store:store)
        return prefs.autoTarget && prefs.mode == .full
    }

    func clear() {granted.removeAll()}

    func offer(_ apps:[App]) -> String {
        guard eligible, !apps.isEmpty, !apps.contains(where:{MacAgentHost.excludedBundles.contains($0.bundle)}) else {return ""}
        let names = Set(apps.map {$0.url.deletingPathExtension().lastPathComponent}).sorted().joined(separator:", ")
        return "Allow this agent to control all windows in "+names+" and share their text and images with its provider until Close. Includes sending and deleting."
    }

    func permits(_ apps:[NSRunningApplication]) -> Bool {
        if inherits(identities(apps)) {return true}
        guard eligible else {clear();return false}
        return !apps.isEmpty && apps.allSatisfy { app in
            guard let url = app.bundleURL, let key = App(url), key.matches(app),
                  let owner = granted[key], !owner.isTerminated else {return false}
            return owner.processIdentifier == app.processIdentifier
        }
    }

    func grant(_ apps:[NSRunningApplication], expected:[App]) throws {
        guard eligible, !apps.isEmpty, apps.count == expected.count,
              zip(expected,apps).allSatisfy({$0.matches($1)}) else {throw CancellationError()}
        // Never turn inherited trust into a second independent session grant.
        // Forgetting the host must take effect on the very next operation.
        if inherits(expected) {return}
        for (key,app) in zip(expected,apps) {granted[key] = app}
    }

    func identities(_ apps:[NSRunningApplication]) -> [App] {
        let resolved = apps.compactMap {$0.bundleURL.flatMap(App.init)}
        return resolved.count == apps.count ? resolved : []
    }
}

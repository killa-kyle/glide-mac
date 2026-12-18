import AppKit

@MainActor final class AutoTarget {
    private var last: NSRunningApplication?
    private var observer:NSObjectProtocol?
    init() {
        remember(NSWorkspace.shared.frontmostApplication)
        observer = NSWorkspace.shared.notificationCenter.addObserver(
            forName:NSWorkspace.didActivateApplicationNotification,object:nil,queue:.main
        ) { [weak self] event in
            MainActor.assumeIsolated {
                self?.remember(event.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)
            }
        }
    }
    deinit {
        if let observer {NSWorkspace.shared.notificationCenter.removeObserver(observer)}
    }
    private func remember(_ app:NSRunningApplication?) {
        guard let app, app.activationPolicy == .regular, app.bundleIdentifier != nil,
              app.bundleIdentifier != Bundle.main.bundleIdentifier else {return}
        last = app
    }
    var foreground:NSRunningApplication? {
        remember(NSWorkspace.shared.frontmostApplication)
        return last?.isTerminated == false ? last : nil
    }

    struct Target {
        let id:String
        let url:URL
        let instruction:String
        let launch:Bool
        let running:NSRunningApplication?
        var name:String {url.deletingPathExtension().lastPathComponent}
    }

    struct UnresolvedOpen:Error {let name:String}

    func resolve(_ request:String) throws -> Target {
        let open = TaskGrounding.match(request,#"^(?:please )?(?:open|launch|start) (.+?)(?:(?:,? (?:and then|then|and) |, +)(.+)|[.!]?)$"#)
        let newNote = ["create a new note","new note","create a note","make a new note"].contains(Conversation.phrase(request))
        let named = newNote ? ["Notes",request] : TaskGrounding.match(request,#"^(?:please )?in (.+?)(?: only)?,\s*(.+)$"#)
        if let parts = named ?? open {
            let name = parts[0].trimmingCharacters(in:.whitespaces)
            // A literal application name wins before stripping spoken qualifiers.
            let spokenName = TaskGrounding.match(name,#"^(?:(?:my|the) )?(.+?) (?:app|application)$"#)?.first
                ?? TaskGrounding.match(name,#"^(?:my|the) (.+)$"#)?.first
            let candidate = try installed(name) ?? spokenName.flatMap {try installed($0)}
            if let url = candidate, let id = Bundle(url:url)?.bundleIdentifier {
                guard id != Bundle.main.bundleIdentifier else {throw Problem("Choose an app other than Glide.")}
                let matches = NSRunningApplication.runningApplications(withBundleIdentifier:id)
                guard matches.count <= 1 else {throw Problem("Several copies of "+name+" are running. Close the extras.")}
                return Target(id:id,url:url,instruction:parts[1],launch:true,running:matches.first)
            }
            // Bare "Open Job log" can be a control in the current window.
            guard named == nil, request.lowercased().hasPrefix("open ") || request.lowercased().hasPrefix("please open "),
                  let app = foreground, let window = try? DesktopWindow(app),
                  let screen = try? TaskScreen([window]), !screen.partial,
                  screen.uniqueLabel(name,verb:"press") else {
                if named == nil, let open, open[1].isEmpty,
                   TaskGrounding.match(request,#"^(?:please )?open (.+)$"#) != nil {
                    throw UnresolvedOpen(name:name)
                }
                throw Problem("Couldn't find "+name+". Open it and try again.")
            }
        }
        guard let app = foreground, let id = app.bundleIdentifier, let url = app.bundleURL else {
            throw Problem("Name an app, or bring it forward before starting.")
        }
        return Target(id:id,url:url,instruction:request,launch:false,running:app)
    }
    func installed(_ name:String) throws -> URL? {
        guard !name.isEmpty, !name.contains("/") else {return nil}
        func same(_ text:String?) -> Bool {text?.caseInsensitiveCompare(name) == .orderedSame}
        var urls = Set<URL>()
        for app in NSWorkspace.shared.runningApplications where app.activationPolicy == .regular {
            if let url = app.bundleURL, same(app.localizedName) || same(url.deletingPathExtension().lastPathComponent) {
                urls.insert(url.resolvingSymlinksInPath())
            }
        }
        for root in ["/Applications","/Applications/Utilities","/System/Applications","/System/Applications/Utilities",NSHomeDirectory()+"/Applications","/System/Library/CoreServices"] {
            guard let names = try? FileManager.default.contentsOfDirectory(atPath:root) else {continue}
            for file in names where same(file) || same(String(file.dropLast(4))) {
                guard file.hasSuffix(".app") else {continue}
                let url = URL(fileURLWithPath:root).appendingPathComponent(file,isDirectory:true)
                if Bundle(url:url)?.bundleIdentifier != nil {urls.insert(url.resolvingSymlinksInPath())}
            }
        }
        guard urls.count <= 1 else {throw Problem("More than one app is named "+name+". Bring the intended app forward and use a control name.")}
        return urls.first
    }
}

import AppKit
import Darwin

/// Turn-scoped destination intent and folder identity continuity.
/// Inspects only directory metadata/identities and app-reported document URLs.
/// It never grants filesystem authority, probes arbitrary paths, or reads contents.
struct TargetContinuity {
    struct FolderIntent: Equatable {
        enum Origin: Equatable { case namedInGoal, createdThisTurn, explicitOutput }
        let name: String
        var url: URL
        var identity: GlideFileDelivery.FileIdentity?
        var origin: Origin
        var stale = false
    }

    private(set) var active = false
    private(set) var workingFolder: URL?
    private(set) var workingIdentity: GlideFileDelivery.FileIdentity?
    private var baselineEntries: Set<String> = []
    private(set) var dynamicFolderExpected = false
    private(set) var intents: [FolderIntent] = []
    private(set) var pendingOutputs: Set<URL> = []
    private(set) var lastFolder: URL?
    private(set) var lastTransfer: String?

    mutating func reset() {
        active = false
        workingFolder = nil
        workingIdentity = nil
        baselineEntries = []
        dynamicFolderExpected = false
        intents = []
        pendingOutputs = []
        lastFolder = nil
        lastTransfer = nil
    }

    static func directoryIdentity(_ url: URL) -> GlideFileDelivery.FileIdentity? {
        guard url.isFileURL, url.path != "/", url.standardizedFileURL.path == url.path else { return nil }
        var info = stat()
        // lstat checks the leaf only, so system ancestor symlinks such as /var remain valid.
        guard lstat(url.path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR else { return nil }
        return GlideFileDelivery.FileIdentity(info)
    }

    private static func folderEntries(_ url: URL) -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: url.path)) ?? [])
            .filter { !$0.hasPrefix(".") }
            .sorted()
    }

    private static func mentions(_ goal: String, name: String) -> Bool {
        let clean = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return false }
        let text = goal as NSString
        let needle = clean as NSString
        var search = NSRange(location: 0, length: text.length)
        func isWord(_ unit: unichar) -> Bool {
            guard let scalar = UnicodeScalar(unit) else { return false }
            return CharacterSet.alphanumerics.contains(scalar)
        }
        while search.length > 0 {
            let hit = text.range(of: needle as String, options: [.caseInsensitive, .diacriticInsensitive], range: search)
            guard hit.location != NSNotFound else { return false }
            let before = hit.location == 0 || !isWord(text.character(at: hit.location - 1))
            let end = hit.location + hit.length
            let after = end >= text.length || !isWord(text.character(at: end))
            if before && after { return true }
            let next = hit.location + 1
            guard next < text.length else { return false }
            search = NSRange(location: next, length: text.length - next)
        }
        return false
    }

    private mutating func addIntent(name: String, url: URL, origin: FolderIntent.Origin) {
        if let index = intents.firstIndex(where: { $0.url == url }) {
            if intents[index].origin == .namedInGoal || intents[index].origin == .createdThisTurn {
                intents[index].origin = origin
            }
            let live = Self.directoryIdentity(url)
            if let old = intents[index].identity, let live, old != live { intents[index].stale = true }
            if let live { intents[index].identity = live }
            return
        }
        intents.append(.init(name: name, url: url, identity: Self.directoryIdentity(url),
                             origin: origin, stale: false))
    }

    private mutating func mergeOutputs(_ grant: GlidePathGrant) {
        for output in grant.allowedDestinations {
            if !FileManager.default.fileExists(atPath: output.path) {
                pendingOutputs.insert(output)
            }
            let folder = output.deletingLastPathComponent().standardizedFileURL
            guard Self.directoryIdentity(folder) != nil else { continue }
            addIntent(name: folder.lastPathComponent, url: folder, origin: .explicitOutput)
        }
    }

    mutating func begin(goal: String, finderFolder: URL?, pathGrant: GlidePathGrant, steering: Bool) {
        if steering && active {
            mergeOutputs(pathGrant)
            return
        }
        reset()
        let lower = goal.lowercased()
        let folder = finderFolder?.standardizedFileURL
        let folderUsable = folder.flatMap { Self.directoryIdentity($0) == nil ? nil : $0 }
        let mentionsWorking = folderUsable.map { lower.contains($0.lastPathComponent.lowercased()) } ?? false
        let mentionsFolder = ["finder", "folder", "directory"].contains { lower.contains($0) } || mentionsWorking
        let hasOutputs = !pathGrant.allowedDestinations.isEmpty
        guard mentionsFolder || hasOutputs else { return }

        active = true
        if let folder = folderUsable {
            workingFolder = folder
            workingIdentity = Self.directoryIdentity(folder)
            baselineEntries = Set(Self.folderEntries(folder))
            if mentionsFolder,
               let children = try? FileManager.default.contentsOfDirectory(
                   at: folder, includingPropertiesForKeys: [.isDirectoryKey], options: []
               ) {
                for child in children {
                    let normalized = child.standardizedFileURL
                    let name = normalized.lastPathComponent
                    guard !name.hasPrefix("."), Self.directoryIdentity(normalized) != nil,
                          Self.mentions(goal, name: name) else { continue }
                    addIntent(name: name, url: normalized, origin: .namedInGoal)
                }
            }
        }
        let asksCreate = (lower.contains("folder") || lower.contains("directory")) &&
            ["put", "move", "copy", "organize", "sort", "collect", "place", "file "].contains { lower.contains($0) }
        dynamicFolderExpected = asksCreate && !intents.contains(where: { $0.origin == .namedInGoal }) && !hasOutputs
        mergeOutputs(pathGrant)
    }

    mutating func observeFolder(_ raw: URL) {
        let folder = raw.standardizedFileURL
        let identity = Self.directoryIdentity(folder)
        guard identity != nil else { return }
        lastFolder = folder
        if let working = workingFolder,
           folder.deletingLastPathComponent().standardizedFileURL == working,
           !baselineEntries.contains(folder.lastPathComponent) {
            if !intents.contains(where: { $0.url == folder && $0.origin == .createdThisTurn }) {
                addIntent(name: folder.lastPathComponent, url: folder, origin: .createdThisTurn)
            }
        }
        if let index = intents.firstIndex(where: { $0.url == folder }) {
            if let old = intents[index].identity, old != identity { intents[index].stale = true }
            intents[index].identity = identity
        }
    }

    mutating func noteOutputCreated(_ output: URL) {
        let url = output.standardizedFileURL
        pendingOutputs.remove(url)
        observeFolder(url.deletingLastPathComponent())
    }

    /// Compare observed transfer results against destination continuity and return
    /// a factual suffix for the action receipt. Does not assert success from names alone.
    mutating func noteTransfer(_ files: [URL], folder: URL, moving: Bool) -> String? {
        let dest = folder.standardizedFileURL
        observeFolder(dest)
        let removed = files.filter { !FileManager.default.fileExists(atPath: $0.path) }.count
        let present = files.filter { FileManager.default.fileExists(atPath: dest.appendingPathComponent($0.lastPathComponent).path) }.count
        let destID = Self.directoryIdentity(dest)
        var note: String
        if let index = intents.firstIndex(where: { $0.url == dest || ($0.identity != nil && $0.identity == destID) }) {
            let intent = intents[index]
            note = "Landed in destination \"\(intent.name)\": \(present)/\(files.count) file name(s) present; \(removed)/\(files.count) original path(s) removed."
            if let old = intent.identity, let destID, old != destID {
                intents[index].stale = true
                note += " Destination folder identity changed."
            }
        } else if let target = intents.first {
            note = "Warning: transfer landed in folder \"\(dest.lastPathComponent)\", not the tracked destination \"\(target.name)\" at \(target.url.path). Move the files into that destination and verify."
        } else if dynamicFolderExpected, let working = workingFolder, dest == working {
            note = "Warning: transfer landed in the source folder \"\(working.lastPathComponent)\"; no destination folder has been created or observed yet."
        } else {
            note = "Transfer observation: \(present)/\(files.count) file name(s) in \"\(dest.lastPathComponent)\"; \(removed)/\(files.count) original path(s) removed."
        }
        lastTransfer = note
        return note
    }

    func statusLine(currentFolder: URL?, copiedFiles: [URL], pathGrant: GlidePathGrant) -> String? {
        guard active else { return nil }
        var parts: [String] = []
        let current = currentFolder?.standardizedFileURL
        let currentID = current.flatMap { Self.directoryIdentity($0) }
        if let working = workingFolder {
            parts.append("Working folder \"\(working.lastPathComponent)\" at \(working.path).")
        }
        if intents.isEmpty && dynamicFolderExpected {
            parts.append("No destination folder created or observed yet in the working folder; create it before moving or copying files.")
        }
        for intent in intents {
            let exists = FileManager.default.fileExists(atPath: intent.url.path)
            var desc = "\(intent.origin == .createdThisTurn ? "Turn-created destination" : "Destination") \"\(intent.name)\" at \(intent.url.path)"
            if !exists {
                desc += " (missing)"
            } else {
                let count = Self.folderEntries(intent.url).count
                desc += " (\(count) item\(count == 1 ? "" : "s"))"
                let live = Self.directoryIdentity(intent.url)
                if intent.stale || (intent.identity != nil && live != intent.identity) {
                    desc += " [folder identity changed]"
                }
                if let current, current == intent.url || (intent.identity != nil && currentID == intent.identity) {
                    desc += " [CURRENT FOLDER]"
                }
            }
            parts.append(desc + ".")
        }
        if let current {
            let matches = intents.contains { $0.url == current || ($0.identity != nil && currentID == $0.identity) }
            if !matches {
                parts.append("Current folder is \"\(current.lastPathComponent)\" (not a tracked destination).")
            }
        }
        let missing = pathGrant.allowedDestinations
            .filter { !FileManager.default.fileExists(atPath: $0.path) }
            .sorted { $0.path < $1.path }
        if !missing.isEmpty {
            parts.append("Pending output path(s) missing: " + missing.prefix(4).map { $0.lastPathComponent }.joined(separator: ", ") + ".")
        }
        if !copiedFiles.isEmpty {
            let sources = Set(copiedFiles.map { $0.deletingLastPathComponent().lastPathComponent }).sorted()
            let names = copiedFiles.prefix(4).map { $0.lastPathComponent }.joined(separator: ", ")
            parts.append("Copied file(s) awaiting destination: \(copiedFiles.count) from \"\(sources.joined(separator: ", "))\" (\(names)).")
        }
        return parts.isEmpty ? nil : "Target continuity: " + parts.joined(separator: " ")
    }
}

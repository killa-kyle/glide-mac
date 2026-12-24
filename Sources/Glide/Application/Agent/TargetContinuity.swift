import AppKit
import Darwin

/// Turn-scoped factual continuity for observed folders and authorized outputs.
/// Reports only folder/document identities, directory metadata and clipboard
/// metadata. It does not interpret the user's goal, judge success, veto answers,
/// or decide retries; the upstream intelligence owns those decisions.
struct TargetContinuity {
    struct FolderRecord: Equatable {
        let name: String
        var url: URL
        var identity: GlideFileDelivery.FileIdentity?
        var stale = false
    }

    private(set) var active = false
    private(set) var workingFolder: URL?
    private(set) var workingIdentity: GlideFileDelivery.FileIdentity?
    private var baselineEntries: Set<String> = []
    private(set) var outputFolders: [URL] = []
    private(set) var createdFolders: [FolderRecord] = []
    private(set) var pendingOutputs: Set<URL> = []
    private(set) var lastFolder: URL?
    private(set) var lastTransfer: String?

    mutating func reset() {
        active = false
        workingFolder = nil
        workingIdentity = nil
        baselineEntries = []
        outputFolders = []
        createdFolders = []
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

    private mutating func mergeOutputs(_ grant: GlidePathGrant) {
        for output in grant.allowedDestinations {
            if !FileManager.default.fileExists(atPath: output.path) {
                pendingOutputs.insert(output)
            }
            let folder = output.deletingLastPathComponent().standardizedFileURL
            guard Self.directoryIdentity(folder) != nil else { continue }
            if !outputFolders.contains(folder) { outputFolders.append(folder) }
            if let index = createdFolders.firstIndex(where: { $0.url == folder }) {
                let live = Self.directoryIdentity(folder)
                if let old = createdFolders[index].identity, old != live { createdFolders[index].stale = true }
            }
        }
    }

    mutating func begin(finderFolder: URL?, pathGrant: GlidePathGrant, steering: Bool) {
        if steering && active {
            mergeOutputs(pathGrant)
            return
        }
        reset()
        let folder = finderFolder?.standardizedFileURL
        let folderUsable = folder.flatMap { Self.directoryIdentity($0) == nil ? nil : $0 }
        let hasOutputs = !pathGrant.allowedDestinations.isEmpty
        guard folderUsable != nil || hasOutputs else { return }

        active = true
        if let folder = folderUsable {
            workingFolder = folder
            workingIdentity = Self.directoryIdentity(folder)
            baselineEntries = Set(Self.folderEntries(folder))
        }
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
            if let index = createdFolders.firstIndex(where: { $0.url == folder }) {
                if let old = createdFolders[index].identity, old != identity { createdFolders[index].stale = true }
                createdFolders[index].identity = identity
            } else {
                createdFolders.append(.init(name: folder.lastPathComponent, url: folder, identity: identity, stale: false))
            }
        }
        if let index = createdFolders.firstIndex(where: { $0.url == folder }) {
            if let old = createdFolders[index].identity, old != identity { createdFolders[index].stale = true }
            createdFolders[index].identity = identity
        }
    }

    mutating func noteOutputCreated(_ output: URL) {
        let url = output.standardizedFileURL
        pendingOutputs.remove(url)
        observeFolder(url.deletingLastPathComponent())
    }

    /// Factual receipt suffix for a transfer. Never judges whether the folder
    /// was the intended destination; reports where files are and what changed.
    mutating func noteTransfer(_ files: [URL], folder: URL, moving: Bool) -> String? {
        let dest = folder.standardizedFileURL
        observeFolder(dest)
        let removed = files.filter { !FileManager.default.fileExists(atPath: $0.path) }.count
        let present = files.filter { FileManager.default.fileExists(atPath: dest.appendingPathComponent($0.lastPathComponent).path) }.count
        var note = "Transfer observation in folder \"\(dest.lastPathComponent)\": \(present)/\(files.count) file name(s) present; \(removed)/\(files.count) original path(s) removed."
        if let record = createdFolders.first(where: { $0.url == dest }) {
            note += " Folder was created during this turn."
            if record.stale { note += " Folder identity changed." }
        } else if let working = workingFolder, dest == working {
            note += " This is the tracked working folder."
        } else if outputFolders.contains(dest) {
            note += " This folder contains an authorized output path."
        }
        lastTransfer = note
        return note
    }

    func statusLine(currentFolder: URL?, copiedFiles: [URL], pathGrant: GlidePathGrant) -> String? {
        guard active else { return nil }
        var parts: [String] = []
        let current = currentFolder?.standardizedFileURL
        if let working = workingFolder {
            parts.append("Working folder \"\(working.lastPathComponent)\" at \(working.path).")
        }
        for record in createdFolders {
            let exists = FileManager.default.fileExists(atPath: record.url.path)
            var desc = "New folder observed this turn: \"\(record.name)\" at \(record.url.path)"
            if exists {
                let count = Self.folderEntries(record.url).count
                desc += " (\(count) item\(count == 1 ? "" : "s"))"
                let live = Self.directoryIdentity(record.url)
                if record.stale || (record.identity != nil && live != record.identity) {
                    desc += " [folder identity changed]"
                }
            } else {
                desc += " (missing)"
            }
            parts.append(desc + ".")
        }
        let missing = pathGrant.allowedDestinations
            .filter { !FileManager.default.fileExists(atPath: $0.path) }
            .sorted { $0.path < $1.path }
        if !missing.isEmpty {
            parts.append("Authorized output path(s) missing: " + missing.prefix(4).map { $0.lastPathComponent }.joined(separator: ", ") + ".")
        }
        if let current {
            var desc = "Current folder is \"\(current.lastPathComponent)\" at \(current.path)"
            if let record = createdFolders.first(where: { $0.url == current }), record.stale {
                desc += " [folder identity changed]"
            }
            parts.append(desc + ".")
        }
        if !copiedFiles.isEmpty {
            let sources = Set(copiedFiles.map { $0.deletingLastPathComponent().lastPathComponent }).sorted()
            let names = copiedFiles.prefix(4).map { $0.lastPathComponent }.joined(separator: ", ")
            parts.append("Copied file(s) awaiting destination: \(copiedFiles.count) from \"\(sources.joined(separator: ", "))\" (\(names)).")
        }
        return parts.isEmpty ? nil : "Target continuity: " + parts.joined(separator: " ")
    }
}

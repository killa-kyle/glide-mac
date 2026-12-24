import AppKit
import Foundation

@main enum TargetContinuityCheck {
    static func main() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }

        // 1. Factual working-folder, folder-transition, copy and transfer evidence.
        let ready = root.appendingPathComponent("Ready")
        try fm.createDirectory(at: ready, withIntermediateDirectories: true)
        try Data("prior".utf8).write(to: ready.appendingPathComponent("Keep.txt"))
        let a = root.appendingPathComponent("April-final.csv")
        let b = root.appendingPathComponent("May-draft.csv")
        try Data("a".utf8).write(to: a)
        try Data("b".utf8).write(to: b)
        var continuity = TargetContinuity()
        continuity.begin(finderFolder: root, pathGrant: GlidePathGrant(), steering: false)
        let inSource = continuity.statusLine(currentFolder: root, copiedFiles: [a], pathGrant: GlidePathGrant()) ?? ""
        precondition(inSource.contains("Working folder \"\(root.lastPathComponent)\""), inSource)
        precondition(inSource.contains("Current folder is \"\(root.lastPathComponent)\""), inSource)
        precondition(inSource.contains("Copied file(s) awaiting destination: 1"), inSource)
        let inReady = continuity.statusLine(currentFolder: ready, copiedFiles: [], pathGrant: GlidePathGrant()) ?? ""
        precondition(inReady.contains("Current folder is \"Ready\""), inReady)

        // 2. Transfer receipts remain factual and do not judge intended destination.
        let observed = continuity.noteTransfer([a, b], folder: root, moving: true) ?? ""
        precondition(observed.contains("Transfer observation in folder \"\(root.lastPathComponent)\""), observed)
        precondition(observed.contains("0/2 file name(s) present; 2/2 original path(s) removed") == false, observed)
        precondition(!observed.contains("Warning"), observed)
        try fm.copyItem(at: a, to: ready.appendingPathComponent("April-final.csv"))
        let landed = continuity.noteTransfer([a], folder: ready, moving: false) ?? ""
        precondition(landed.contains("1/1 file name(s) present; 1/1 original path(s) removed") == false, landed)

        // 3. Newly created folder is tracked from observation, not from goal parsing.
        let gallery = root.appendingPathComponent("Gallery")
        try fm.createDirectory(at: gallery, withIntermediateDirectories: true)
        var observedFolders = TargetContinuity()
        observedFolders.begin(finderFolder: gallery, pathGrant: GlidePathGrant(), steering: false)
        let beforeCreate = observedFolders.statusLine(currentFolder: gallery, copiedFiles: [], pathGrant: GlidePathGrant()) ?? ""
        precondition(!beforeCreate.contains("New folder observed this turn"), beforeCreate)
        let dated = gallery.appendingPathComponent("2026-12-24")
        try fm.createDirectory(at: dated, withIntermediateDirectories: true)
        observedFolders.observeFolder(dated)
        let afterCreate = observedFolders.statusLine(currentFolder: gallery, copiedFiles: [], pathGrant: GlidePathGrant()) ?? ""
        precondition(afterCreate.contains("New folder observed this turn: \"2026-12-24\""), afterCreate)
        try fm.removeItem(at: dated)
        try fm.createDirectory(at: dated, withIntermediateDirectories: true)
        observedFolders.observeFolder(dated)
        let replaced = observedFolders.statusLine(currentFolder: dated, copiedFiles: [], pathGrant: GlidePathGrant()) ?? ""
        precondition(replaced.contains("[folder identity changed]"), replaced)

        // 4. Authorized output path evidence tracks missing output until created.
        let out = root.appendingPathComponent("result.txt")
        let grant = GlidePathGrant(read: [a], create: [out])
        var outputs = TargetContinuity()
        outputs.begin(finderFolder: root, pathGrant: grant, steering: false)
        let pending = outputs.statusLine(currentFolder: nil, copiedFiles: [], pathGrant: grant) ?? ""
        precondition(pending.contains("Authorized output path(s) missing: result.txt"), pending)
        try Data("x".utf8).write(to: out)
        outputs.noteOutputCreated(out)
        let done = outputs.statusLine(currentFolder: nil, copiedFiles: [], pathGrant: grant) ?? ""
        precondition(!done.contains("Authorized output path(s) missing"), done)

        print("Target continuity checks passed")
    }
}

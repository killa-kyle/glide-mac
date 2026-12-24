import AppKit
import Foundation

@main enum TargetContinuityCheck {
    static func main() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }

        // 1. Existing named destination folder stays tracked across folder transitions.
        let ready = root.appendingPathComponent("Ready")
        try fm.createDirectory(at: ready, withIntermediateDirectories: true)
        try Data("prior".utf8).write(to: ready.appendingPathComponent("Keep.txt"))
        let a = root.appendingPathComponent("April-final.csv")
        let b = root.appendingPathComponent("May-draft.csv")
        try Data("a".utf8).write(to: a)
        try Data("b".utf8).write(to: b)
        var continuity = TargetContinuity()
        continuity.begin(goal: "In the open Finder folder \(root.lastPathComponent), move the final CSVs into Ready.",
                         finderFolder: root, pathGrant: GlidePathGrant(), steering: false)
        let inSource = continuity.statusLine(currentFolder: root, copiedFiles: [], pathGrant: GlidePathGrant()) ?? ""
        precondition(inSource.contains("Destination \"Ready\""), inSource)
        precondition(inSource.contains("CURRENT FOLDER") == false, inSource)
        precondition(inSource.contains("not a tracked destination"), inSource)
        let inReady = continuity.statusLine(currentFolder: ready, copiedFiles: [a], pathGrant: GlidePathGrant()) ?? ""
        precondition(inReady.contains("[CURRENT FOLDER]"), inReady)
        precondition(inReady.contains("Copied file(s) awaiting destination: 1"), inReady)

        // 2. A transfer accidentally performed in the source folder reports the mismatch.
        let wrong = continuity.noteTransfer([a, b], folder: root, moving: true) ?? ""
        precondition(wrong.contains("Warning: transfer landed in folder"), wrong)
        precondition(wrong.contains("Ready"), wrong)

        // 3. A transfer inside the destination folder is reported as landed there.
        try fm.copyItem(at: a, to: ready.appendingPathComponent("April-final.csv"))
        let right = continuity.noteTransfer([a], folder: ready, moving: false) ?? ""
        precondition(right.contains("Landed in destination \"Ready\""), right)

        // 4. Dynamic folder created during the turn is discovered and tracked.
        let gallery = root.appendingPathComponent("Gallery")
        try fm.createDirectory(at: gallery, withIntermediateDirectories: true)
        var dynamic = TargetContinuity()
        dynamic.begin(goal: "In the open Finder folder Gallery, put this week's images into a folder named for the week's start date.",
                      finderFolder: gallery, pathGrant: GlidePathGrant(), steering: false)
        let beforeCreate = dynamic.statusLine(currentFolder: gallery, copiedFiles: [], pathGrant: GlidePathGrant()) ?? ""
        precondition(beforeCreate.contains("No destination folder created or observed yet"), beforeCreate)
        let dated = gallery.appendingPathComponent("2026-12-24")
        try fm.createDirectory(at: dated, withIntermediateDirectories: true)
        dynamic.observeFolder(dated)
        let afterCreate = dynamic.statusLine(currentFolder: gallery, copiedFiles: [], pathGrant: GlidePathGrant()) ?? ""
        precondition(afterCreate.contains("Turn-created destination \"2026-12-24\""), afterCreate)
        let createdID = try XCTUnwrap(TargetContinuity.directoryIdentity(dated))
        try fm.removeItem(at: dated)
        try fm.createDirectory(at: dated, withIntermediateDirectories: true)
        dynamic.observeFolder(dated)
        let replaced = dynamic.statusLine(currentFolder: dated, copiedFiles: [], pathGrant: GlidePathGrant()) ?? ""
        precondition(replaced.contains("[folder identity changed]"), replaced)

        // 5. Explicit output path authorization tracks pending output until created.
        let out = root.appendingPathComponent("result.txt")
        let grant = GlidePathGrant(read: [a], create: [out])
        var outputs = TargetContinuity()
        outputs.begin(goal: "Save result.txt in \(root.path).", finderFolder: root, pathGrant: grant, steering: false)
        let pending = outputs.statusLine(currentFolder: nil, copiedFiles: [], pathGrant: grant) ?? ""
        precondition(pending.contains("Pending output path(s) missing: result.txt"), pending)
        try Data("x".utf8).write(to: out)
        outputs.noteOutputCreated(out)
        let done = outputs.statusLine(currentFolder: nil, copiedFiles: [], pathGrant: grant) ?? ""
        precondition(!done.contains("Pending output path(s) missing"), done)

        print("Target continuity checks passed")
    }
}

private enum CheckError: Error { case unwrapNil }
private func XCTUnwrap<T>(_ value: T?) throws -> T {
    guard let value else { throw CheckError.unwrapNil }
    return value
}

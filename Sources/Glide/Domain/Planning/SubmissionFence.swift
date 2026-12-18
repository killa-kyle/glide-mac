import Foundation

/// Local correlation for one outstanding model turn. Never retain a key,
/// screenshot or instruction in the receipt. Replacing a turn retires its ID.
struct SubmissionFence {
    static func fits(_ text:String) -> Bool {text.utf8.count <= 8192}
    private var pending:UUID?
    private var accepted:UUID?
    var awaitingReply:Bool {pending != nil}

    mutating func submit() -> UUID {
        let id = UUID()
        pending = id
        accepted = nil
        return id
    }
    mutating func receive(_ id:UUID) throws {
        guard pending == id else {throw Problem("The request changed. Ignored an outdated reply.")}
        pending = nil
        accepted = id
    }
    mutating func consume(_ id:UUID) throws {
        guard accepted == id else {throw Problem("The request changed. Inspect the window again.")}
        accepted = nil
    }
    mutating func retire() {
        pending = nil
        accepted = nil
    }
}

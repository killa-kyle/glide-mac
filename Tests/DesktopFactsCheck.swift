import Foundation

@main enum DesktopFactsCheck {
    static func main() throws {
        let defaults = DesktopFacts.defaultApps { url in
            precondition(url.absoluteString == url.scheme! + ":")
            switch url.scheme {
            case "sms": return URL(fileURLWithPath: "/Applications/Test Chat.app")
            case "mailto": return URL(fileURLWithPath: "/Applications/Test Mail.app")
            default: return nil
            }
        }
        precondition(defaults.contains("personal messages = Test Chat"))
        precondition(defaults.contains("email = Test Mail"))
        precondition(!defaults.contains("/Applications"))
        precondition(DesktopFacts.defaultApps { _ in nil }.isEmpty)
        let candidates = ["Slack", "Mail", "Messages", "Slack"]
        precondition(DesktopFacts.mentionedApps(in: "Send Sam a message", candidates: candidates).isEmpty)
        precondition(DesktopFacts.mentionedApps(in: "email Sam", candidates: candidates).isEmpty)
        precondition(DesktopFacts.mentionedApps(in: "reply in SLACK.", candidates: candidates)
            == "App names mentioned in this request: Slack\n")
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/New_York")!
        let iso = ISO8601DateFormatter()
        func interval(_ instant: String, _ start: Int, _ range: String) {
            calendar.firstWeekday = start
            let context = DesktopFacts.localTime(iso.date(from: instant)!, calendar: calendar)
            precondition(context.contains(range), context)
        }
        interval("2027-01-01T17:00:00Z", 1, "2026-12-27 through 2027-01-02")
        interval("2027-01-01T17:00:00Z", 2, "2026-12-28 through 2027-01-03")
        interval("2026-03-09T02:00:00Z", 2, "2026-03-02 through 2026-03-08")
        interval("2026-11-01T17:00:00Z", 1, "2026-11-01 through 2026-11-07")
        func hint(_ mods: [String], _ app: String = "com.apple.finder") -> String? {
            DesktopFacts.pasteHint(bundle: app, key: "V", modifiers: mods)
        }
        precondition(hint(["command"])?.contains("copy") == true)
        precondition(hint(["option", "command"])?.contains("move") == true)
        precondition(hint(["command", "shift"]) == nil)
        precondition(hint(["command"], "com.apple.TextEdit") == nil)
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let dest = root.appendingPathComponent("Box")
        try fm.createDirectory(at: dest, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        var evidence = SelectedFileEvidence()
        let file = root.appendingPathComponent("Example.dat")
        try Data([1]).write(to: file)
        let selected = evidence.observe(file)
        precondition(selected.contains("modified ") && selected.contains("bytes=1"))
        precondition(evidence.observe(file) == selected)
        precondition(evidence.observe(dest).isEmpty)
        let copy = dest.appendingPathComponent("Copy.dat")
        try fm.copyItem(at: file, to: copy)
        precondition(evidence.changes() == nil)
        try fm.moveItem(at: file, to: dest.appendingPathComponent("Example.dat"))
        let moved = evidence.changes() ?? ""
        precondition(moved.contains("1 prior paths confirmed absent") && moved.contains("Box/Example.dat"), moved)
        precondition(moved.contains(selected))
        try Data([2]).write(to: file)
        precondition(evidence.observe(file).isEmpty) // different identity at the same path
        precondition(evidence.changes()?.contains("0 prior paths confirmed absent") == true)
        print("Calendar, shortcut and file identity checks passed")
    }
}

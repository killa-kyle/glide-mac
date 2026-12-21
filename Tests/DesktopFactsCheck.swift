import Foundation

@main enum DesktopFactsCheck {
    static func main() {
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
        print("Calendar and shortcut checks passed")
    }
}

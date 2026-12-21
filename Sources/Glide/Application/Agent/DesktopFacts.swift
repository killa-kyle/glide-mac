import Foundation

enum DesktopFacts {
    static func localTime(_ now: Date, calendar: Calendar = .current) -> String {
        let zone = calendar.timeZone
        let local = now.formatted(Date.FormatStyle(date: .complete, time: .shortened,
                                                    calendar: calendar, timeZone: zone))
        let clock = "Local time: \(local) (\(zone.identifier))"
        guard let week = calendar.dateInterval(of: .weekOfYear, for: now),
              let last = calendar.date(byAdding: .day, value: -1, to: week.end) else { return clock }
        let date = Date.ISO8601FormatStyle(timeZone: zone).year().month().day()
        return clock + "\nSystem calendar week (inclusive): \(week.start.formatted(date)) through \(last.formatted(date))."
    }

    // Describe shortcut semantics only. The resulting state still needs readback.
    static func pasteHint(bundle: String?, key: String?, modifiers: [String]) -> String? {
        guard bundle == "com.apple.finder", key?.lowercased() == "v" else { return nil }
        let flags = Set(modifiers.map { $0.lowercased() })
        if flags == ["command"] { return "Finder Paste requests a copy of files, leaving sources in place." }
        if flags == ["command", "option"] { return "Finder Move Item Here requests a move of copied files." }
        return nil
    }
}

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

/// Turn-scoped clipboard provenance for file-URL transfers.
/// Inspects only changeCount and file-URL metadata — never reads clipboard text or file contents.
struct ClipboardProvenance {
    private(set) var copiedChangeCount: Int?
    private(set) var copiedFileURLs: [URL] = []

    mutating func reset() {
        copiedChangeCount = nil
        copiedFileURLs = []
    }

    mutating func recordCopy(before: Int, after: Int, fileURLs: [URL]) -> String {
        guard after != before else {
            // A failed or no-op Copy in the same turn must invalidate any prior
            // turn-local copy so subsequent Paste/Move cannot transfer the earlier set.
            reset()
            return "Copy did not update the clipboard (previous copy cleared; check selection and keyboard focus before pasting)."
        }
        copiedChangeCount = after
        copiedFileURLs = fileURLs
        if !fileURLs.isEmpty {
            let names = fileURLs.prefix(10).map(\.lastPathComponent).joined(separator: ", ")
            let suffix = fileURLs.count > 10 ? ", …" : ""
            return "Clipboard updated with \(fileURLs.count) file item(s): \(names)\(suffix)."
        }
        return "Clipboard updated."
    }

    func validateFileTransfer(currentChangeCount: Int, pasteboardFileURLs: [URL], userRequestedClipboard: Bool = false) -> String? {
        guard !pasteboardFileURLs.isEmpty else { return nil }
        if userRequestedClipboard { return nil }
        guard copiedChangeCount == currentChangeCount, copiedFileURLs == pasteboardFileURLs else {
            return "No file transfer sent: the clipboard contains \(pasteboardFileURLs.count) file item(s) not copied in this task (or the last Copy did not update the clipboard). Select only the intended items, copy them, and verify the clipboard updated before pasting or moving."
        }
        return nil
    }

    mutating func consumeMove() {
        copiedChangeCount = nil
        copiedFileURLs = []
    }
}

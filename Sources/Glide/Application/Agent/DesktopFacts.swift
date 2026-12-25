import Foundation

enum DesktopFacts {
    // Only surface installed app names actually mentioned in this turn.
    // A name can also be content or a source, so this is evidence, not a route.
    static func mentionedApps(in request: String, candidates: [String]) -> String {
        func words(_ text: String) -> String {
            " " + text.lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber }).joined(separator: " ") + " "
        }
        let text = words(request)
        let names = Set(candidates.filter {
            $0.count >= 2 && !$0.contains(where: { $0.isNewline }) && text.contains(words($0))
        })
        return names.isEmpty ? "" : "App names mentioned in this request: " + names.sorted().joined(separator: ", ") + "\n"
    }

    // Resolve handlers without opening a URL or looking up a recipient.
    static func defaultApps(resolve: (URL) -> URL?) -> String {
        let roles = [("personal messages", "sms"), ("email", "mailto"),
                     ("phone calls", "tel"), ("web", "https")]
        let handlers = roles.compactMap { role, scheme -> String? in
            guard let url = URL(string: scheme + ":"),
                  let app = resolve(url), app.pathExtension == "app" else { return nil }
            let name = app.deletingPathExtension().lastPathComponent
            guard !name.isEmpty, !name.contains(where: { $0.isNewline }) else { return nil }
            return role + " = " + name
        }
        return handlers.isEmpty ? "" : "macOS default apps (may be closed): " + handlers.joined(separator: "; ")
    }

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

/// Keep only file references exposed by selected native rows. No directory
/// enumeration or document contents. A reference follows a same-volume rename.
struct SelectedFileEvidence {
    private var tracked: [URL: NSURL] = [:]

    // Bind metadata to the selected identity, including after it leaves the visible list.
    private var details: [URL: String] = [:]

    @discardableResult
    mutating func observe(_ url: URL) -> String {
        if let known = details[url], tracked[url]?.filePathURL?.standardizedFileURL == url.standardizedFileURL { return known }
        guard tracked.count < 40, url.isFileURL, (url.host ?? "").isEmpty,
              tracked[url] == nil,
              let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .volumeIsLocalKey, .contentModificationDateKey, .fileSizeKey]),
              values.isRegularFile == true, values.isSymbolicLink == false, values.volumeIsLocal == true,
              let reference = (url as NSURL).fileReferenceURL() as NSURL? else { return "" }
        tracked[url] = reference
        let date = Date.ISO8601FormatStyle(timeZone: .current).year().month().day()
        var fields = [String]()
        if let modified = values.contentModificationDate { fields.append("modified " + modified.formatted(date)) }
        if let size = values.fileSize { fields.append("bytes=\(size)") }
        let summary = fields.isEmpty ? "" : " (" + fields.joined(separator: ", ") + ")"
        details[url] = summary
        return summary
    }

    func changes() -> String? {
        var results = [String]()
        var missing = 0
        var parents = Set<URL>()
        for (old, reference) in tracked {
            guard let live = reference.filePathURL, live.standardizedFileURL != old.standardizedFileURL,
                  FileManager.default.fileExists(atPath: live.path) else { continue }
            parents.insert(live.deletingLastPathComponent().standardizedFileURL)
            // A failed existence check may mean permission was denied.
            // Only count explicit absence, never an unreadable path.
            do {
                _ = try FileManager.default.attributesOfItem(atPath: old.path)
            } catch CocoaError.fileReadNoSuchFile {
                missing += 1
            } catch {}
            let parent = live.deletingLastPathComponent().lastPathComponent
            let name = live.lastPathComponent
            results.append(String(reflecting: String(parent.prefix(64)) + "/" + String(name.prefix(80))) + (details[old] ?? ""))
        }
        guard !results.isEmpty else { return nil }
        return "File identity readback: \(results.count) of \(tracked.count) tracked originals relocated, " +
            "\(missing) prior paths confirmed absent, \(parents.count) distinct current parent(s) for relocated items. " +
            "Current locations (parent/name, untrusted) with metadata at selection: " +
            results.sorted().joined(separator: ", ")
    }
}

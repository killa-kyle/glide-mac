import Foundation

/// Bounded, cancellable polling for Finder folder focus with identity validation.
enum FinderFocusPoll {
    struct Snapshot: Sendable, Equatable {
        let bundleIdentifier: String?
        let isActive: Bool
        let isFocusedWindow: Bool
        let windowTitle: String?
        let documentFolder: URL?
    }

    static func matches(_ snapshot: Snapshot, folder: URL) -> Bool {
        guard snapshot.bundleIdentifier == "com.apple.finder",
              snapshot.isActive,
              snapshot.isFocusedWindow,
              snapshot.windowTitle == folder.lastPathComponent else { return false }
        if let doc = snapshot.documentFolder {
            return doc.standardizedFileURL.path == folder.standardizedFileURL.path
        }
        return true
    }

    @MainActor
    static func wait<T>(
        timeout: Duration = .milliseconds(2000),
        interval: Duration = .milliseconds(80),
        sleep: (Duration) async throws -> Void = { try await Task.sleep(for: $0) },
        checkAccess: () throws -> Void,
        poll: () -> T?
    ) async throws -> T? {
        let deadline = ContinuousClock.now.advanced(by: timeout)
        while true {
            try Task.checkCancellation()
            try checkAccess()
            if let value = poll() { return value }
            let remaining = ContinuousClock.now.duration(to: deadline)
            guard remaining > .zero else { return nil }
            try await sleep(min(interval, remaining))
        }
    }
}

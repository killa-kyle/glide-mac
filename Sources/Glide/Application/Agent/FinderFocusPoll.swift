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

    /// Issue at most one explicit Finder activation, and only while the original
    /// non-Finder frontmost app has not changed (never steal focus after a user switch).
    static func shouldActivateFinder(
        initialFrontmostPID: pid_t?,
        currentFrontmostPID: pid_t?,
        currentBundleID: String?,
        alreadyAttempted: Bool
    ) -> Bool {
        guard !alreadyAttempted,
              currentBundleID != "com.apple.finder",
              let initial = initialFrontmostPID,
              let current = currentFrontmostPID,
              current == initial else { return false }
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

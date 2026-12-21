import Foundation

@main enum FinderFocusCheck {
    @MainActor
    static func main() async throws {
        let folder = URL(fileURLWithPath: "/tmp/Stage90R13-source", isDirectory: true)
        let wrongFolder = URL(fileURLWithPath: "/var/tmp/Stage90R13-source", isDirectory: true)

        // Identity checks: require Finder, active, AXFocusedWindow, matching title and same folder
        precondition(!FinderFocusPoll.matches(.init(bundleIdentifier: "com.apple.TextEdit", isActive: true, isFocusedWindow: true, windowTitle: "Stage90R13-source", documentFolder: folder), folder: folder))
        precondition(!FinderFocusPoll.matches(.init(bundleIdentifier: nil, isActive: true, isFocusedWindow: true, windowTitle: "Stage90R13-source", documentFolder: folder), folder: folder))
        precondition(!FinderFocusPoll.matches(.init(bundleIdentifier: "com.apple.finder", isActive: false, isFocusedWindow: true, windowTitle: "Stage90R13-source", documentFolder: folder), folder: folder))
        precondition(!FinderFocusPoll.matches(.init(bundleIdentifier: "com.apple.finder", isActive: true, isFocusedWindow: false, windowTitle: "Stage90R13-source", documentFolder: folder), folder: folder))
        precondition(!FinderFocusPoll.matches(.init(bundleIdentifier: "com.apple.finder", isActive: true, isFocusedWindow: true, windowTitle: "Other", documentFolder: folder), folder: folder))
        precondition(!FinderFocusPoll.matches(.init(bundleIdentifier: "com.apple.finder", isActive: true, isFocusedWindow: true, windowTitle: "Stage90R13-source", documentFolder: wrongFolder), folder: folder))
        precondition(FinderFocusPoll.matches(.init(bundleIdentifier: "com.apple.finder", isActive: true, isFocusedWindow: true, windowTitle: "Stage90R13-source", documentFolder: folder), folder: folder))
        precondition(FinderFocusPoll.matches(.init(bundleIdentifier: "com.apple.finder", isActive: true, isFocusedWindow: true, windowTitle: "Stage90R13-source", documentFolder: nil), folder: folder))

        // One-shot Finder activation guard: only when original non-Finder app is still frontmost
        precondition(FinderFocusPoll.shouldActivateFinder(initialFrontmostPID: 100, currentFrontmostPID: 100, currentBundleID: "com.apple.TextEdit", alreadyAttempted: false))
        precondition(!FinderFocusPoll.shouldActivateFinder(initialFrontmostPID: 100, currentFrontmostPID: 100, currentBundleID: "com.apple.TextEdit", alreadyAttempted: true))
        precondition(!FinderFocusPoll.shouldActivateFinder(initialFrontmostPID: 100, currentFrontmostPID: 200, currentBundleID: "com.apple.Safari", alreadyAttempted: false))
        precondition(!FinderFocusPoll.shouldActivateFinder(initialFrontmostPID: 100, currentFrontmostPID: 100, currentBundleID: "com.apple.finder", alreadyAttempted: false))
        precondition(!FinderFocusPoll.shouldActivateFinder(initialFrontmostPID: nil, currentFrontmostPID: 100, currentBundleID: "com.apple.TextEdit", alreadyAttempted: false))
        precondition(!FinderFocusPoll.shouldActivateFinder(initialFrontmostPID: 100, currentFrontmostPID: nil, currentBundleID: nil, alreadyAttempted: false))

        // Immediate match performs zero sleeps
        var sleeps = 0
        let immediate: String? = try await FinderFocusPoll.wait(
            timeout: .milliseconds(200),
            interval: .milliseconds(20),
            sleep: { _ in sleeps += 1 },
            checkAccess: {},
            poll: { "ok" }
        )
        precondition(immediate == "ok" && sleeps == 0)

        // Delayed transition: TextEdit -> inactive Finder -> unfocused window -> wrong folder -> focused target folder
        let sequence: [FinderFocusPoll.Snapshot] = [
            .init(bundleIdentifier: "com.apple.TextEdit", isActive: true, isFocusedWindow: true, windowTitle: "Stage90R13.txt", documentFolder: nil),
            .init(bundleIdentifier: "com.apple.finder", isActive: false, isFocusedWindow: true, windowTitle: "Stage90R13-source", documentFolder: folder),
            .init(bundleIdentifier: "com.apple.finder", isActive: true, isFocusedWindow: false, windowTitle: "Stage90R13-source", documentFolder: folder),
            .init(bundleIdentifier: "com.apple.finder", isActive: true, isFocusedWindow: true, windowTitle: "Stage90R13-source", documentFolder: wrongFolder),
            .init(bundleIdentifier: "com.apple.finder", isActive: true, isFocusedWindow: true, windowTitle: "Stage90R13-source", documentFolder: folder)
        ]
        var idx = 0
        var delayedSleeps = 0
        let matched: FinderFocusPoll.Snapshot? = try await FinderFocusPoll.wait(
            timeout: .milliseconds(500),
            interval: .milliseconds(10),
            sleep: { duration in
                delayedSleeps += 1
                try await Task.sleep(for: duration)
            },
            checkAccess: {},
            poll: {
                let current = sequence[min(idx, sequence.count - 1)]
                idx += 1
                return FinderFocusPoll.matches(current, folder: folder) ? current : nil
            }
        )
        precondition(matched == sequence[4] && delayedSleeps == 4)

        // Bounded timeout fails closed (returns nil even if earlier attempts failed)
        let start = ContinuousClock.now
        var timeoutPolls = 0
        let timedOut: String? = try await FinderFocusPoll.wait(
            timeout: .milliseconds(90),
            interval: .milliseconds(25),
            checkAccess: {},
            poll: {
                timeoutPolls += 1
                return nil
            }
        )
        let elapsed = start.duration(to: .now)
        precondition(timedOut == nil && timeoutPolls >= 2 && elapsed < .milliseconds(500))

        // Revoked access aborts immediately on checkAccess
        var allowed = true
        var revokedPolls = 0
        do {
            let _: String? = try await FinderFocusPoll.wait(
                timeout: .seconds(2),
                interval: .milliseconds(10),
                sleep: { _ in allowed = false },
                checkAccess: { if !allowed { throw CancellationError() } },
                poll: {
                    revokedPolls += 1
                    return nil
                }
            )
            preconditionFailure("Expected CancellationError on revoked access")
        } catch is CancellationError {
            precondition(revokedPolls == 1)
        }

        // External Task cancellation aborts during sleep
        let cancelStart = ContinuousClock.now
        let task = Task { @MainActor in
            let _: String? = try await FinderFocusPoll.wait(
                timeout: .seconds(5),
                interval: .seconds(2),
                checkAccess: {},
                poll: { nil }
            )
        }
        try await Task.sleep(for: .milliseconds(40))
        task.cancel()
        do {
            _ = try await task.value
            preconditionFailure("Expected CancellationError on Task.cancel()")
        } catch is CancellationError {
            precondition(cancelStart.duration(to: .now) < .seconds(1))
        }

        print("Finder focus polling and identity checks passed")
    }
}

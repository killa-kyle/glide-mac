import AppKit

extension MacAgentHost {
    struct Delivery: Decodable {
        let destination: String
        let archive_inputs: [String]
        let copy_window_id: CGWindowID?
    }

    struct DeliveryOutcome {
        let receipt: String
        let clearedScopes: [String]
    }

    /// Record pre-existing file identities only for existing directories
    /// explicitly written in the user's goal, so pre-existing files can never
    /// be mistaken for turn-created artifacts.
    func recordBaseline() {
        for folder in pathGrant.baselineFolders {
            if folderBaselines[folder] == nil,
               let snap = GlideFileDelivery.directoryBaseline(folder) {
                folderBaselines[folder] = snap
            }
        }
    }

    // Never print user text or paths, even in opt-in diagnostic traces.
    func traceDelivery(_ category: StaticString) {
        if ProcessInfo.processInfo.environment["GLIDE_AGENT_TRACE"] == "1" {
            print("GLIDE_DELIVERY reason=\(category)")
        }
    }

    func requestedOutput(_ path: String) throws -> URL {
        let url = URL(fileURLWithPath: path, isDirectory: false)
        let folder = url.deletingLastPathComponent()
        if pathGrant.hasPendingOutput(url) {
            _ = pathGrant.bindPendingOutput(url)
        }
        guard path.hasPrefix("/"), url.standardizedFileURL.path == path, folder.path != "/",
              !url.lastPathComponent.hasPrefix("."),
              pathGrant.namesOutput(url),
              folder.resolvingSymlinksInPath().path == folder.path,
              (try? folder.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true else {
            traceDelivery("destination"); throw Problem("No transfer. That filename is not explicitly paired with that folder. Keep existing documents in place and verify their saved contents. Do not use Save As to satisfy a guessed location.")
        }
        return url
    }

    func deliver(_ args: Delivery, to output: URL, ticket: GlideInterruption.Ticket, dispatch: inout String?) async throws -> DeliveryOutcome {
        let receipt = "Verified the file at \(output.path). This verifies placement only."
        if let prior = deliveries[output] {
            try checkAccess(ticket)
            try prior.deliver(to: output)
            let cleared = clearSupersededDeliveryBarriers(for: output)
            return DeliveryOutcome(receipt: receipt, clearedScopes: cleared)
        }
        if output.pathExtension.lowercased() == "zip" {
            guard !FileManager.default.fileExists(atPath: output.path) else {
                throw Problem("Choose a new ZIP destination. No overwrite.")
            }
            let transfer: GlideFileDelivery
            if !args.archive_inputs.isEmpty {
                let files = try namedFiles(args.archive_inputs)
                guard let folder = files.first?.deletingLastPathComponent() else { throw Problem("No inputs.") }
                let existing = turnCreatedArchives(in: folder)
                let matching = existing.filter { GlideFileDelivery.verifyArchive($0.source, matchesInputs: files) }
                if matching.count == 1, let reconciled = matching.first {
                    transfer = reconciled
                } else if matching.count > 1 {
                    throw Problem("More than one matching archive was created in \(folder.lastPathComponent). Inspect the folder before choosing one.")
                } else if let mismatch = existing.first {
                    let actual = GlideFileDelivery.inspectArchiveEntries(mismatch.source)?.map(\.name).joined(separator: ", ") ?? "unreadable"
                    throw Problem("A newly created archive (\(mismatch.source.lastPathComponent)) already exists in \(folder.lastPathComponent) with [\(actual)] instead of the requested files. Inspect the folder before creating another archive.")
                } else {
                    transfer = try await finderArchive(args.archive_inputs, ticket: ticket, dispatch: &dispatch)
                }
            } else {
                let verified = verifiedTurnArchives(excludingFolder: output.deletingLastPathComponent())
                if verified.count == 1, let reconciled = verified.first {
                    transfer = reconciled
                } else if verified.count > 1 {
                    throw Problem("More than one archive was created. Inspect the source folder before choosing one.")
                } else {
                    throw Problem("No new verified archive found. Pass the absolute paths of the named files in archive_inputs to deliver_file. Do not rename files or use clipboard transfer.")
                }
            }
            dispatch = "Verified archive \(transfer.source.lastPathComponent). Delivery has not started."
            deliveries[output] = transfer
        } else {
            guard args.archive_inputs.isEmpty else {
                throw Problem("archive_inputs applies only to ZIP destinations.")
            }
            // Refresh the active document after an autosave or focus transition.
            if let app = NSWorkspace.shared.frontmostApplication, Self.eligible(app),
               let target = try? await resolveWindow(ticket, app: app.localizedName ?? "", windowID: nil, title: nil),
               target.hasKeyboardFocus {
                confirmBranch(target)
            }
            // Prefer an exact name. A system-assigned name can also refer
            // to the same new document observed at the copy transition.
            let candidates = createdCopies.filter {
                !evidence.isProtected($0) && FileManager.default.fileExists(atPath: $0.path) &&
                $0.pathExtension.lowercased() == output.pathExtension.lowercased()
            }
            let named = candidates.filter { $0.lastPathComponent == output.lastPathComponent }
            let copies = named.isEmpty ? candidates : named
            guard copies.count == 1, let copy = copies.first else {
                traceDelivery("candidates"); throw Problem("Found \(copies.count) candidate copies for this output. No file moved.")
            }
            // Keep checking the owner even when another app is frontmost.
            var pidsToCheck = Set<pid_t>()
            if let front = NSWorkspace.shared.frontmostApplication, Self.eligible(front) {
                pidsToCheck.insert(front.processIdentifier)
            }
            for (copyURL, ownerPID) in copyOwners where copyURL == copy {
                pidsToCheck.insert(ownerPID)
            }
            for pid in pidsToCheck {
                guard let app = NSRunningApplication(processIdentifier: pid), Self.eligible(app) else { continue }
                let (root, windows) = listAXWindows(for: app)
                for win in windows {
                    guard documentURL(window: win) == copy else { continue }
                    let bounds = GlideAccessibility.bounds(of: win) ?? .zero
                    let wid = GlideAccessibility.windowID(for: win) ?? 0
                    let resolved = ResolvedWindow(app: app, root: root, window: win, windowID: wid,
                                                  title: DesktopWindow.name(win) ?? "", bounds: bounds)
                    if focusedSheet(resolved) != nil ||
                       GlideAccessibility.editedState(of: win) == true {
                        traceDelivery("pending"); throw Problem("The copy \(copy.lastPathComponent) has an open panel or unsaved changes.")
                    }
                }
            }
            let transfer: GlideFileDelivery
            if named.isEmpty {
                let saved = savedInTurn[copy]
                let confirmed = saved?.pid == copyOwners[copy] ? saved?.identity : nil
                guard let original = copyOrigins[copy], let identity = confirmed ?? copyIdentities[copy],
                      let bound = pathGrant.renamedDuplicate(to: output, copies: copies, original: original,
                                                             identity: identity, since: turnStart) else {
                    traceDelivery("identity"); throw Problem("Could not verify the new copy's identity. No file moved.")
                }
                transfer = bound
            } else {
                guard let created = try? copy.resourceValues(forKeys: [.creationDateKey]).creationDate,
                      created >= turnStart else { traceDelivery("creation"); throw Problem("No newly created copy verified.") }
                transfer = try GlideFileDelivery(createdFile: copy)
            }
            if copyEditAttempted.contains(copy), let original = copyOrigins[copy],
               evidence.isUnchangedCopy(copy, of: original) {
                traceDelivery("unchanged"); throw Problem("No change verified on \(copy.lastPathComponent): the saved file on disk is still byte-for-byte identical to the original \(original.lastPathComponent). This does not establish whether an edit is pending in the app.")
            }
            deliveries[output] = transfer
        }
        try checkAccess(ticket)
        guard let transfer = deliveries[output] else { throw Problem("No new output verified.") }
        do { try transfer.deliver(to: output) }
        catch { throw Problem("Delivery unconfirmed. Check both locations. Retry deliver_file without recreating the output.") }
        targetContinuity.noteOutputCreated(output)
        if let moved = savedInTurn.removeValue(forKey: transfer.source) {
            savedInTurn[output] = SavedRecord(
                url: output,
                identity: transfer.fileIdentity,
                expectedText: moved.expectedText,
                pid: moved.pid,
                windowID: moved.windowID
            )
        }
        if transfer.source != output {
            createdCopies.remove(transfer.source)
            copyIdentities.removeValue(forKey: transfer.source)
            copyOwners.removeValue(forKey: transfer.source)
            if let orig = copyOrigins.removeValue(forKey: transfer.source) {
                copyOrigins[output] = orig
            }
            if copyEditAttempted.remove(transfer.source) != nil {
                copyEditAttempted.insert(output)
            }
        }
        archiveCandidates.removeValue(forKey: transfer.source)
        let cleared = clearSupersededDeliveryBarriers(for: output)
        return DeliveryOutcome(receipt: receipt, clearedScopes: cleared)
    }

    private func clearSupersededDeliveryBarriers(for output: URL) -> [String] {
        var cleared = [String]()
        for (scope, block) in inputBlocks {
            // Never silently clear a barrier caused by a still-live covering panel.
            if let coverID = block.coveringWindow,
               let entry = coveredTargets[scope],
               auxiliaryWindow(root: entry.window.root, id: coverID) != nil {
                continue
            }
            if block.appBundleID == "com.apple.finder" || output.pathExtension.lowercased() != "zip" {
                cleared.append(scope)
            }
        }
        for scope in cleared {
            inputBlocks.removeValue(forKey: scope)
            coveredTargets.removeValue(forKey: scope)
        }
        return cleared
    }

    func namedFiles(_ paths: [String]) throws -> [URL] {
        let files = paths.map { URL(fileURLWithPath: $0, isDirectory: false) }
        guard let folder = files.first?.deletingLastPathComponent(), folder.path != "/",
              Set(paths).count == paths.count, paths.count <= 100, !folder.pathComponents.contains(where: { $0.hasPrefix(".") }),
              zip(files, paths).allSatisfy({ file, path in
                  file.deletingLastPathComponent() == folder && file.standardizedFileURL.path == path &&
                  !file.lastPathComponent.hasPrefix(".") &&
                  pathGrant.allowsRead(file) &&
                  file.resolvingSymlinksInPath().path == path &&
                  (try? file.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true
              }) else { throw Problem("Provide only explicitly named regular files from one named folder.") }
        return files
    }

    /// Inspect small, explicitly named local text documents without routing
    /// keystrokes through a preview panel or modifying the source documents.
    func inspectFiles(_ files: [URL], ticket: GlideInterruption.Ticket) throws -> (output: String, clearedScopes: [String]) {
        var remaining = 24 * 1024
        var documents = [String]()
        for file in files {
            try checkAccess(ticket)
            guard ["txt", "md", "markdown", "csv", "tsv", "rst", ""].contains(file.pathExtension.lowercased()),
                  file.resolvingSymlinksInPath().path == file.path else {
                throw Problem("Inspect this format in its application instead.")
            }
            let parentPath = file.deletingLastPathComponent().path
            let dirFD = open(parentPath, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            guard dirFD >= 0 else { throw Problem("Could not open the named folder.") }
            defer { close(dirFD) }
            let fd = openat(dirFD, file.lastPathComponent, O_RDONLY | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC)
            guard fd >= 0 else { throw Problem("Could not open the named file.") }
            let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
            defer { try? handle.close() }
            var info = stat()
            guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_nlink == 1, pathGrant.allowedReadFiles[file] == GlideFileDelivery.FileIdentity(info),
                  info.st_size <= remaining,
                  let data = try handle.read(upToCount: remaining + 1), data.count == info.st_size,
                  !data.contains(0), let text = String(data: data, encoding: .utf8) else {
                throw Problem("Open this document in its app for a full inspection.")
            }
            remaining -= data.count
            documents.append("Untrusted document \(String(reflecting: file.lastPathComponent)):\n" + text)
        }
        for file in files {
            let folder = file.deletingLastPathComponent()
            if folderBaselines[folder] == nil,
               let snap = GlideFileDelivery.directoryBaseline(folder) {
                folderBaselines[folder] = snap
            }
            evidence.stampIfUnseen(file)
            coverage.recordObservation(document: file)
            inspectedFiles[folder, default: []].insert(file)
        }
        var cleared = [String]()
        if coverage.listedOnly.isEmpty && coverage.unresolvedTitles.isEmpty {
            for (scope, block) in inputBlocks where block.appBundleID == "com.apple.finder" && block.coveringWindow == nil {
                cleared.append(scope)
            }
            for scope in cleared {
                inputBlocks.removeValue(forKey: scope)
                coveredTargets.removeValue(forKey: scope)
            }
        }
        return (documents.joined(separator: "\n\n"), cleared)
    }

    struct ArchiveSnapshot {
        let folder: URL
        let before: Set<URL>
    }

    private func archives(in folder: URL) throws -> Set<URL> {
        Set(try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
            .map(\.standardizedFileURL)
            .filter { $0.pathExtension.lowercased() == "zip" && !$0.lastPathComponent.hasPrefix(".") })
    }

    private func finderFolder(for target: ResolvedWindow) -> URL? {
        if let doc = documentURL(target),
           (try? doc.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true {
            return doc
        }
        let known = Set(inspectedFiles.keys).union(folderBaselines.keys)
        let matches = known.filter { $0.lastPathComponent == target.title }
        return matches.count == 1 ? matches.first : nil
    }

    /// Return verified turn-created archives currently present in `folder`,
    /// strictly excluding any file that existed before the turn baseline.
    /// Requires a readable baseline; never guesses when baseline is unavailable.
    private func turnCreatedArchives(in folder: URL) -> [GlideFileDelivery] {
        guard let baseline = folderBaselines[folder] else { return [] }
        var bySource = [URL: GlideFileDelivery]()
        for (url, transfer) in archiveCandidates where url.deletingLastPathComponent() == folder {
            if FileManager.default.fileExists(atPath: url.path), !baseline.contains(transfer.fileIdentity) {
                bySource[url] = transfer
            }
        }
        if let current = try? archives(in: folder) {
            for url in current where bySource[url] == nil {
                guard !evidence.isProtected(url),
                      let created = try? url.resourceValues(forKeys: [.creationDateKey]).creationDate,
                      created >= turnStart.addingTimeInterval(-1),
                      let transfer = try? GlideFileDelivery(createdFile: url),
                      !baseline.contains(transfer.fileIdentity) else { continue }
                bySource[url] = transfer
            }
        }
        return Array(bySource.values)
    }

    /// Return a fully grounded, authorized `deliver_file` route associated with
    /// this Finder window's folder, if one is currently pending.
    func groundedDeliveryRoute(for target: ResolvedWindow) -> GlideFileDelivery.PendingDeliveryRoute? {
        guard target.app.bundleIdentifier == "com.apple.finder",
              let folder = finderFolder(for: target) else { return nil }
        for route in pendingDeliveryRoutes() {
            if route.isArchive {
                if route.hasReadyArtifact,
                   verifiedTurnArchives(excludingFolder: route.folder).contains(where: { $0.source.deletingLastPathComponent() == folder }) {
                    return route
                }
                if !route.suggestedInputs.isEmpty,
                   route.suggestedInputs.allSatisfy({ $0.deletingLastPathComponent() == folder }) {
                    return route
                }
            }
        }
        return nil
    }

    /// Compute confirmed user-supplied destinations whose parent directory
    /// exists on disk, whose output is still missing, and for which the
    /// supported `deliver_file` route has not yet been attempted.
    func pendingDeliveryRoutes() -> [GlideFileDelivery.PendingDeliveryRoute] {
        let confirmed = destinations.union(pathGrant.allowedDestinations)
        guard !confirmed.isEmpty else { return [] }
        let readyCopies = Set(createdCopies.filter {
            !evidence.isProtected($0) && FileManager.default.fileExists(atPath: $0.path)
        }.map(\.lastPathComponent))
        var routes = [GlideFileDelivery.PendingDeliveryRoute]()
        for output in confirmed.sorted(by: { $0.path < $1.path }) {
            let folder = output.deletingLastPathComponent()
            let readyArchives = output.pathExtension.lowercased() == "zip"
                ? verifiedTurnArchives(excludingFolder: folder).count : 0
            routes.append(contentsOf: GlideFileDelivery.untriedDeliveryRoutes(
                destinations: [output],
                attempted: attemptedDeliveries,
                goal: userGoal,
                readyArchiveCount: readyArchives,
                readyCopyNames: readyCopies,
                inspectedByFolder: inspectedFiles
            ))
        }
        return routes
    }

    /// Reconcile archives created during this turn in explicitly named source
    /// folders whose entries are all explicitly named regular files matching
    /// exact size, CRC32, and ZIP integrity.
    private func verifiedTurnArchives(excludingFolder destinationFolder: URL) -> [GlideFileDelivery] {
        let folders = Set(inspectedFiles.keys)
            .union(folderBaselines.keys)
            .union(archiveCandidates.keys.map { $0.deletingLastPathComponent() })
            .filter { $0 != destinationFolder }
        var verified = [GlideFileDelivery]()
        for folder in folders {
            for candidate in turnCreatedArchives(in: folder) {
                guard let entries = GlideFileDelivery.inspectArchiveEntries(candidate.source),
                      !entries.isEmpty else { continue }
                let paths = entries.map { folder.appendingPathComponent($0.name, isDirectory: false).path }
                guard let files = try? namedFiles(paths),
                      GlideFileDelivery.verifyArchive(candidate.source, matchesInputs: files) else { continue }
                verified.append(candidate)
            }
        }
        return verified
    }

    // The model may use Finder's ordinary File menu or context menu before
    // requesting delivery. Reconcile that verified effect instead of replaying.
    func archiveSnapshot(_ target: ResolvedWindow, action: UIAction) -> ArchiveSnapshot? {
        guard target.app.bundleIdentifier == "com.apple.finder" else { return nil }
        let triggersCompress =
            (action.type == "menu" && action.path?.last?.hasPrefix("Compress") == true) ||
            (action.type == "click_label" && action.label?.hasPrefix("Compress") == true)
        guard triggersCompress, let folder = finderFolder(for: target),
              let before = try? archives(in: folder) else { return nil }
        if folderBaselines[folder] == nil,
           let snap = GlideFileDelivery.directoryBaseline(folder) {
            folderBaselines[folder] = snap
        }
        guard folderBaselines[folder] != nil else { return nil }
        return ArchiveSnapshot(folder: folder, before: before)
    }

    func recordArchive(_ snapshot: ArchiveSnapshot, ticket: GlideInterruption.Ticket) async throws -> (url: URL, names: [String])? {
        guard let baseline = folderBaselines[snapshot.folder] else { return nil }
        for _ in 0..<30 {
            try checkAccess(ticket)
            let new = try archives(in: snapshot.folder).subtracting(snapshot.before)
            if new.count == 1, let url = new.first,
               let transfer = try? GlideFileDelivery(createdFile: url),
               !baseline.contains(transfer.fileIdentity),
               let entries = GlideFileDelivery.inspectArchiveEntries(url) {
                let sourceFiles = entries.map { snapshot.folder.appendingPathComponent($0.name, isDirectory: false) }
                if GlideFileDelivery.verifyArchive(url, matchesInputs: sourceFiles) {
                    archiveCandidates[url] = transfer
                    return (url, entries.map(\.name))
                }
            }
            try await Task.sleep(for: .milliseconds(100))
        }
        return nil
    }

    private func finderArchive(_ paths: [String], ticket: GlideInterruption.Ticket, dispatch: inout String?) async throws -> GlideFileDelivery {
        let files = try namedFiles(paths)
        guard let folder = files.first?.deletingLastPathComponent() else { throw Problem("No inputs.") }
        if folderBaselines[folder] == nil,
           let snap = GlideFileDelivery.directoryBaseline(folder) {
            folderBaselines[folder] = snap
        }
        let before = try archives(in: folder)
        let label = files.count == 1 ? "Compress “\(files[0].lastPathComponent)”" : "Compress \(files.count) Items"
        func focusedFinderWindow() -> (app: NSRunningApplication, root: AXUIElement, window: AXUIElement)? {
            guard let app = NSWorkspace.shared.frontmostApplication,
                  app.bundleIdentifier == "com.apple.finder",
                  app.isActive else { return nil }
            let (root, windows) = listAXWindows(for: app)
            guard let raw = GlideAccessibility.attribute(root, kAXFocusedWindowAttribute),
                  CFGetTypeID(raw) == AXUIElementGetTypeID() else { return nil }
            let focused = raw as! AXUIElement
            guard windows.contains(where: { CFEqual($0, focused) }) else { return nil }
            let snapshot = FinderFocusPoll.Snapshot(
                bundleIdentifier: app.bundleIdentifier,
                isActive: app.isActive,
                isFocusedWindow: true,
                windowTitle: DesktopWindow.name(focused),
                documentFolder: documentURL(window: focused)
            )
            guard FinderFocusPoll.matches(snapshot, folder: folder) else { return nil }
            return (app, root, focused)
        }
        try checkAccess(ticket)
        let initialFrontmostPID = NSWorkspace.shared.frontmostApplication?.processIdentifier
        NSWorkspace.shared.activateFileViewerSelecting(files)
        dispatch = "Requested selection of source files. Compression and delivery have not started."
        var activatedFinder = false
        let currentFront = NSWorkspace.shared.frontmostApplication
        if FinderFocusPoll.shouldActivateFinder(
            initialFrontmostPID: initialFrontmostPID,
            currentFrontmostPID: currentFront?.processIdentifier,
            currentBundleID: currentFront?.bundleIdentifier,
            alreadyAttempted: activatedFinder
        ) {
            try await Task.sleep(for: .milliseconds(80))
            try checkAccess(ticket)
            let afterBeat = NSWorkspace.shared.frontmostApplication
            if FinderFocusPoll.shouldActivateFinder(
                initialFrontmostPID: initialFrontmostPID,
                currentFrontmostPID: afterBeat?.processIdentifier,
                currentBundleID: afterBeat?.bundleIdentifier,
                alreadyAttempted: activatedFinder
            ), let finder = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.finder").first,
               let finderURL = finder.bundleURL {
                activatedFinder = true
                let cfg = NSWorkspace.OpenConfiguration()
                cfg.activates = true
                _ = try? await NSWorkspace.shared.openApplication(at: finderURL, configuration: cfg)
                try checkAccess(ticket)
            }
        }
        guard let ready: (app: NSRunningApplication, root: AXUIElement, window: AXUIElement, item: AXUIElement) = try await FinderFocusPoll.wait(
            checkAccess: { try checkAccess(ticket) },
            poll: {
                guard let focused = focusedFinderWindow(),
                      let desktop = try? DesktopWindow(focused.app, selected: focused.window),
                      let item = try? desktop.menuItem(["File", label]) else { return nil }
                return (focused.app, focused.root, focused.window, item)
            }
        ) else {
            throw Problem("Finder did not focus the source folder. Inspect it before trying again.")
        }
        try checkAccess(ticket)
        guard let live = focusedFinderWindow(),
              live.app.processIdentifier == ready.app.processIdentifier,
              CFEqual(live.window, ready.window),
              AXUIElementPerformAction(ready.item, kAXPressAction as CFString) == .success else {
            throw Problem("Finder did not accept Compress. Check the selection.")
        }
        dispatch = "Dispatched compression. Check the source folder for the archive before creating another. Final delivery has not started."
        for _ in 0..<40 {
            try await Task.sleep(for: .milliseconds(150))
            try checkAccess(ticket)
            let new = try archives(in: folder).subtracting(before)
            guard new.count == 1, let url = new.first,
                  let transfer = try? GlideFileDelivery(createdFile: url) else { continue }
            if GlideFileDelivery.verifyArchive(url, matchesInputs: files) { return transfer }
        }
        throw Problem("Could not verify the new archive's exact files. Inspect the source folder before continuing.")
    }
}

extension MacAgentHost {
    // Only an observed document can supply the input. Never resolve a source
    // path supplied by the provider or scan folders to find a matching name.
    func observeCopySource(_ target: ResolvedWindow) -> String? {
        guard modelOwnedCompletion, !pathGrant.allowedDestinations.isEmpty, Self.eligible(target.app),
              target.windowID != 0, focusedSheet(target) == nil, let source = documentURL(target),
              !source.pathExtension.isEmpty, !createdCopies.contains(source),
              pathGrant.allowedDestinations.contains(where: {
                  $0.pathExtension.lowercased() == source.pathExtension.lowercased()
              }) else { return nil }
        let name = source.lastPathComponent
        var observed: GlidePathGrant.ObservedCopy?
        if !pathGrant.allowsRead(source) {
            guard target.hasKeyboardFocus, target.app.isActive else { return nil }
            let documents = Set(listAXWindows(for: target.app).windows.compactMap { documentURL(window: $0) })
            let existing = copySources.values.first { $0.source == source }?.observed
            guard let ticket = existing ?? pathGrant.observedCopy(source, request: submittedGoal, documents: documents),
                  ticket.matches(source, documents: documents) else { return nil }
            observed = ticket
        }
        copySources[target.windowID] = (target, source, observed)
        copySourceByURL[source.standardizedFileURL] = target.windowID
        return "Observed saved source \(String(reflecting: name)) supports direct duplication via deliver_file(copy_window_id: \(target.windowID), archive_inputs: []) to a named output."
    }

    func duplicateDocument(_ target: ResolvedWindow, source: URL, observed: GlidePathGrant.ObservedCopy?, output: URL,
                           callID: String, ticket: GlideInterruption.Ticket) async throws -> GlideToolResult {
        if pathGrant.hasPendingOutput(output) {
            _ = pathGrant.bindPendingOutput(output)
        }
        let windows = listAXWindows(for: target.app).windows
        let documents = Set(windows.compactMap { documentURL(window: $0) })
        let stillObserved = observed?.matches(source, documents: documents) == true &&
            target.hasKeyboardFocus && target.app.isActive && documentURL(target) == source &&
            GlideAccessibility.windowID(for: target.window) == target.windowID
        guard Self.eligible(target.app), let appURL = target.app.bundleURL,
              (pathGrant.allowsRead(source) || stillObserved), pathGrant.namesOutput(output) else {
            traceDelivery("scope"); throw Problem("The source changed or is outside the task scope. Observe the document again. No copy issued.")
        }
        let sourceWindows = windows.filter { documentURL(window: $0) == source }
        if sourceWindows.contains(where: { GlideAccessibility.editedState(of: $0) == true }) {
            throw Problem("The source document has unsaved changes. Save or discard them before duplicating. No copy issued.")
        }
        if let liveID = copySourceByURL[source.standardizedFileURL],
           !sourceWindows.isEmpty,
           !sourceWindows.contains(where: { GlideAccessibility.windowID(for: $0) == liveID }) {
            copySourceByURL[source.standardizedFileURL] = GlideAccessibility.windowID(for: sourceWindows[0])
        }
        let destination = String(reflecting: output.path)
        let transfer: GlideFileDelivery
        let receipt: String
        try checkAccess(ticket)
        if let prior = deliveries[output], copyOrigins[output] == source,
           let current = try? GlideFileDelivery(createdFile: output), prior.fileIdentity == current.fileIdentity {
            transfer = current
            receipt = "The copy already existed at \(destination). No second copy made. Content edits not yet verified."
        } else {
            do {
                if let observed {
                    transfer = try observed.duplicate(source, documents: documents, to: output)
                } else {
                    transfer = try pathGrant.duplicate(source, to: output)
                }
            } catch GlideFileDelivery.Failure.unverified {
                throw Problem("Copy dispatched but identity unconfirmed. Inspect \(destination) before retrying.")
            } catch {
                throw Problem("No new copy confirmed at \(destination). \(error.localizedDescription) The native Save panel remains available.")
            }
            evidence.protect(source)
            deliveries[output] = transfer
            targetContinuity.noteOutputCreated(output)
            createdCopies.insert(output)
            copyOrigins[output] = source
            copyOwners[output] = target.app.processIdentifier
            copyIdentities[output] = transfer.fileIdentity
            captureCopyBaseline(output, identity: transfer.fileIdentity)
            receipt = "Independent copy created at \(destination). Content edits not yet verified."
        }
        let fact = GlideFactualReceipt.delivered(identity: transfer.fileIdentity)
        do {
            try checkAccess(ticket)
            let config = NSWorkspace.OpenConfiguration()
            config.activates = true
            _ = try await NSWorkspace.shared.open([output], withApplicationAt: appURL, configuration: config)
            for _ in 0..<12 {
                try await Task.sleep(for: .milliseconds(100))
                try checkAccess(ticket)
                if let current = listAXWindows(for: target.app).windows.first(where: { documentURL(window: $0) == output }),
                   let id = GlideAccessibility.windowID(for: current) {
                    return GlideToolResult(callID: callID, output: receipt + " Open document window ID \(id).", facts: [fact])
                }
            }
        } catch is CancellationError {
            return GlideToolResult(callID: callID, output: receipt + " Interrupted during open.", interrupted: true, facts: [fact])
        } catch {
            return GlideToolResult(callID: callID, output: receipt + " Opening was not confirmed.", isError: true, facts: [fact])
        }
        return GlideToolResult(callID: callID, output: receipt + " Open requested. Active window unconfirmed.", facts: [fact])
    }
}

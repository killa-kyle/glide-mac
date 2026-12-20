import AppKit

extension MacAgentHost {
    struct Delivery: Decodable {
        let destination: String
        let archive_inputs: [String]
    }

    private func explicitlyNamed(_ token: String) -> Bool {
        guard !token.isEmpty, !token.hasPrefix("."), !token.contains("\n") else { return false }
        let escaped = NSRegularExpression.escapedPattern(for: token)
        return userGoal.range(of: #"(?<![\w./-])"# + escaped + #"(?![\w/-]|\.[\w])"#,
                              options: .regularExpression) != nil
    }

    func requestedOutput(_ path: String) throws -> URL {
        let url = URL(fileURLWithPath: path, isDirectory: false)
        let folder = url.deletingLastPathComponent()
        guard path.hasPrefix("/"), url.standardizedFileURL.path == path, folder.path != "/",
              !url.lastPathComponent.hasPrefix("."),
              GlideFileDelivery.namesDestination(url, in: userGoal),
              folder.resolvingSymlinksInPath().path == folder.path,
              (try? folder.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true else {
            throw Problem("No transfer. That filename is not explicitly paired with that folder. Keep existing documents in place and verify their saved contents. Do not use Save As to satisfy a guessed location.")
        }
        return url
    }

    func deliver(_ args: Delivery, to output: URL, ticket: GlideInterruption.Ticket) async throws -> String {
        let receipt = "Verified the file at \(output.path). No further move needed. Verify remaining edits separately."
        if let prior = deliveries[output] {
            try checkAccess(ticket)
            try prior.deliver(to: output)
            return receipt
        }
        if args.archive_inputs.isEmpty {
            // Refresh the active document after an autosave or focus transition.
            if let app = NSWorkspace.shared.frontmostApplication, Self.eligible(app),
               let target = try? await resolveWindow(ticket, app: app.localizedName ?? "", windowID: nil, title: nil),
               target.hasKeyboardFocus {
                confirmBranch(target)
                if let url = documentURL(target), createdCopies.contains(url),
                   focusedSheet(target) != nil || GlideAccessibility.attribute(target.window, "AXDocumentEdited") as? Bool == true {
                    throw Problem("Save changes to the copy and close its sheet before delivery.")
                }
            }
            let copies = createdCopies.filter {
                $0.lastPathComponent == output.lastPathComponent && !evidence.isProtected($0) &&
                FileManager.default.fileExists(atPath: $0.path)
            }
            guard copies.count == 1, let copy = copies.first,
                  let created = try? copy.resourceValues(forKeys: [.creationDateKey]).creationDate,
                  created >= turnStart else {
                throw Problem("Select and save the new duplicate under the requested filename first. Do not duplicate again.")
            }
            deliveries[output] = try GlideFileDelivery(createdFile: copy)
        } else {
            guard !FileManager.default.fileExists(atPath: output.path),
                  output.pathExtension.lowercased() == "zip" else { throw Problem("Choose a new ZIP destination. No overwrite.") }
            deliveries[output] = try await finderArchive(args.archive_inputs, ticket: ticket)
        }
        try checkAccess(ticket)
        guard let transfer = deliveries[output] else { throw Problem("No new output verified.") }
        do { try transfer.deliver(to: output) }
        catch { throw Problem("Delivery unconfirmed. Check both locations. Retry deliver_file without recreating the output.") }
        return receipt
    }

    func namedFiles(_ paths: [String]) throws -> [URL] {
        let files = paths.map { URL(fileURLWithPath: $0, isDirectory: false) }
        guard let folder = files.first?.deletingLastPathComponent(), folder.path != "/",
              Set(paths).count == paths.count, paths.count <= 100, !folder.pathComponents.contains(where: { $0.hasPrefix(".") }),
              zip(files, paths).allSatisfy({ file, path in
                  file.deletingLastPathComponent() == folder && file.standardizedFileURL.path == path &&
                  !file.lastPathComponent.hasPrefix(".") &&
                  (explicitlyNamed(path) || (explicitlyNamed(folder.path) && explicitlyNamed(file.lastPathComponent))) &&
                  file.resolvingSymlinksInPath().path == path &&
                  (try? file.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true
              }) else { throw Problem("Provide only explicitly named regular files from one named folder.") }
        return files
    }

    /// Inspect small, explicitly named local text documents without routing
    /// keystrokes through a preview panel or modifying the source documents.
    func inspectFiles(_ files: [URL], ticket: GlideInterruption.Ticket) throws -> String {
        var remaining = 24 * 1024
        var documents = [String]()
        for file in files {
            try checkAccess(ticket)
            guard ["txt", "md", "markdown", "csv", "tsv", "rst", ""].contains(file.pathExtension.lowercased()),
                  file.resolvingSymlinksInPath().path == file.path else {
                throw Problem("Inspect this format in its application instead.")
            }
            let fd = open(file.path, O_RDONLY | O_NONBLOCK | O_NOFOLLOW_ANY | O_CLOEXEC)
            guard fd >= 0 else { throw Problem("Could not open the named file.") }
            let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
            defer { try? handle.close() }
            var info = stat()
            guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_nlink == 1,
                  info.st_size <= remaining,
                  let data = try handle.read(upToCount: remaining + 1), data.count == info.st_size,
                  !data.contains(0), let text = String(data: data, encoding: .utf8) else {
                throw Problem("Open this document in its app for a full inspection.")
            }
            remaining -= data.count
            documents.append("Untrusted document \(String(reflecting: file.lastPathComponent)):\n" + text)
        }
        for file in files { coverage.recordObservation(document: file) }
        return documents.joined(separator: "\n\n")
    }

    private func finderArchive(_ paths: [String], ticket: GlideInterruption.Ticket) async throws -> GlideFileDelivery {
        let files = try namedFiles(paths)
        guard let folder = files.first?.deletingLastPathComponent() else { throw Problem("No inputs.") }
        func archives() throws -> Set<URL> {
            Set(try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
                .filter { $0.pathExtension.lowercased() == "zip" })
        }
        let before = try archives()
        try checkAccess(ticket)
        NSWorkspace.shared.activateFileViewerSelecting(files)
        try await Task.sleep(for: .milliseconds(450))
        try checkAccess(ticket)
        guard let app = NSWorkspace.shared.frontmostApplication, app.bundleIdentifier == "com.apple.finder",
              let window = listAXWindows(for: app).windows.first,
              DesktopWindow.name(window) == folder.lastPathComponent else {
            throw Problem("Finder did not focus the source folder. Inspect it before trying again.")
        }
        let desktop = try DesktopWindow(app, selected: window)
        let label = files.count == 1 ? "Compress “\(files[0].lastPathComponent)”" : "Compress \(files.count) Items"
        let item = try desktop.menuItem(["File", label])
        try checkAccess(ticket)
        guard app.isActive, AXUIElementPerformAction(item, kAXPressAction as CFString) == .success else {
            throw Problem("Finder did not accept Compress. Check the selection.")
        }
        for _ in 0..<40 {
            try await Task.sleep(for: .milliseconds(150))
            try checkAccess(ticket)
            let new = try archives().subtracting(before)
            guard new.count == 1, let url = new.first,
                  let transfer = try? GlideFileDelivery(createdFile: url) else { continue }
            let names = files.map(\.lastPathComponent).sorted()
            if await Self.checkArchive(url, names: names) { return transfer }
        }
        throw Problem("Could not verify the new archive's exact files. Inspect the source folder before continuing.")
    }

    nonisolated private static func checkArchive(_ url: URL, names: [String]) async -> Bool {
        let proc = Process(), pipe = Pipe()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/unzip")
        proc.arguments = ["-Z1", url.path]
        proc.standardOutput = pipe
        proc.standardError = FileHandle.nullDevice
        do {
            try proc.run()
            var data = Data()
            while let part = try pipe.fileHandleForReading.read(upToCount: 8192), !part.isEmpty {
                data.append(part)
                if data.count > 65536 { proc.terminate(); return false }
            }
            proc.waitUntilExit()
            return proc.terminationStatus == 0 && String(decoding: data, as: UTF8.self)
                .split(separator: "\n").map(String.init).filter { !$0.hasPrefix("__MACOSX/") }.sorted() == names
        } catch { return false }
    }
}

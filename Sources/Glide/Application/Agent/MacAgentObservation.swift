import AppKit
import ScreenCaptureKit
import ImageIO

extension MacAgentHost: GlideObservationBatchSource {
    struct SupersededCapture: LocalizedError {
        var errorDescription: String? { "New input superseded this capture. No frame registered." }
    }

    /// Surface stable folder/destination continuity on every observation after
    /// windows, tabs, or sheets change. Read-only and metadata-only.
    func targetContinuityStatus(for resolved: ResolvedWindow) -> String? {
        let folder = documentURL(resolved).flatMap { url -> URL? in
            (try? url.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true
                ? url.standardizedFileURL : nil
        }
        if let folder { targetContinuity.observeFolder(folder) }
        let copied = clipboardProvenance.copiedChangeCount == NSPasteboard.general.changeCount
            ? clipboardProvenance.copiedFileURLs : []
        return targetContinuity.statusLine(currentFolder: folder, copiedFiles: copied, pathGrant: pathGrant)
    }

    struct ObservationScope {
        let frame: FrameTransform
        let target: ResolvedWindow
        let callID: String
        let text: String
        let pictures: Bool
        var documentRead = false
    }

    @MainActor final class ObservationSlot {
        let scope: ObservationScope
        let events = WindowObservation()
        var watch: GlideVisualWatch?
        var check: Task<Void, Never>?
        var changed = false
        var confirmPixels = false

        init(_ scope: ObservationScope) { self.scope = scope }
        func stop() {
            watch?.stop()
            events.stop()
            check?.cancel()
        }
    }

    func observation(for target: ResolvedWindow) -> ObservationSlot? {
        observations.first { $0.scope.frame.pid == target.app.processIdentifier &&
            $0.scope.frame.windowID == target.windowID }
    }

    func retireObservation(for target: ResolvedWindow? = nil) {
        if let target {
            guard let slot = observation(for: target) else { return }
            slot.stop()
            observations.removeAll { $0 === slot }
        } else {
            observations.forEach { $0.stop() }
            observations.removeAll()
        }
    }

    private func current(_ scope: ObservationScope) -> ObservationSlot? {
        guard let slot = observation(for: scope.target), slot.scope.frame.id == scope.frame.id else { return nil }
        return slot
    }

    private func stillAuthorized(_ scope: ObservationScope) -> Bool {
        let frame = scope.frame, target = scope.target
        return canContinue && (!scope.pictures || includeImages()) && Self.eligible(target.app) &&
            target.app.processIdentifier == frame.pid &&
            ((target.app.isActive && target.hasKeyboardFocus) || followOpenedDocuments()) &&
            GlideAccessibility.windowID(for: target.window) == frame.windowID &&
            GlideAccessibility.bounds(of: target.window) == frame.bounds &&
            documentURL(target) == frame.document &&
            (DesktopWindow.name(target.window) ?? "") == target.title
    }

    private func markChanged(_ scope: ObservationScope) {
        guard let slot = current(scope), !slot.changed else { return }
        if ProcessInfo.processInfo.environment["GLIDE_AGENT_TRACE"] == "1" { print("Observation change confirmed") }
        slot.changed = true
        frames.invalidate(pid: scope.frame.pid, windowID: scope.frame.windowID)
    }

    // AX notifications are hints. Confirm using the same scoped extraction.
    // Different traversal budgets can change the cutoff without a UI change.
    private func textChanged(_ scope: ObservationScope) -> Bool {
        guard !scope.text.isEmpty, !scope.text.contains("[Note: AX tree partially scanned") else { return false }
        let text = extractAXSummary(for: scope.target, frameTransform: scope.documentRead ? nil : scope.frame,
                                   maxTextChars: scope.documentRead ? 8000 : 3500,
                                   includeControls: !scope.documentRead, timeBudgetMS: 100)
        return !text.isEmpty && !text.hasPrefix("[Warning:") &&
            !text.contains("[Note: AX tree partially scanned") && text != scope.text
    }

    private func scheduleCheck(_ scope: ObservationScope, ticket: GlideInterruption.Ticket) {
        guard let slot = current(scope), slot.check == nil, !slot.changed else { return }
        slot.check = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(160)) } catch { return }
            guard let self, let active = self.current(scope) else { return }
            active.check = nil
            guard (try? ticket.check()) != nil else { return }
            guard self.stillAuthorized(scope) else {
                self.markChanged(scope)
                active.stop()
                return
            }
            if self.textChanged(scope) { self.markChanged(scope) }
        }
    }

    func followDocument(_ target: ResolvedWindow, text: String, callID: String,
                        ticket: GlideInterruption.Ticket) {
        let frame = FrameTransform(id: UUID().uuidString, windowID: target.windowID,
            pid: target.app.processIdentifier, bounds: target.bounds, imageWidth: target.bounds.width,
            imageHeight: target.bounds.height, document: documentURL(target))
        follow(ObservationScope(frame: frame, target: target, callID: callID,
                                text: text, pictures: false, documentRead: true), image: nil, ticket: ticket)
    }

    private func follow(_ scope: ObservationScope, image: GlideImageAttachment?, ticket: GlideInterruption.Ticket) {
        retireObservation(for: scope.target)
        let frame = scope.frame, target = scope.target
        guard modelOwnedCompletion, frame.windowID != 0, stillAuthorized(scope) else { return }
        // Limit both local streams and AX observers. Admission requires an
        // actual tool read; desktop enumeration never enrolls windows.
        if observations.count >= 4 { observations.removeFirst().stop() }
        let slot = ObservationSlot(scope)
        observations.append(slot)
        if ProcessInfo.processInfo.environment["GLIDE_AGENT_TRACE"] == "1" { print("Observation watch armed") }
        if !scope.text.isEmpty, let window = try? DesktopWindow(target.app, selected: target.window) {
            slot.events.start([window], content: true) { [weak self] in
                self?.scheduleCheck(scope, ticket: ticket)
            }
        }
        guard let image, let source = cachedShareable?.content.windows.first(where: {
            $0.windowID == frame.windowID && $0.owningApplication?.processID == frame.pid
        }) else {
            scheduleCheck(scope, ticket: ticket)
            return
        }
        let watch = GlideVisualWatch(jpeg: image.jpeg, valid: { [weak self] in
            guard let self, self.current(scope) != nil,
                  (try? ticket.check()) != nil else { return false }
            return self.stillAuthorized(scope)
        }, confirm: { [weak self] in
            guard let self, self.current(scope) != nil,
                  self.stillAuthorized(scope) else { throw CancellationError() }
            try self.checkAccess(ticket)
            return try await GlideWindowCapture.capture(source, target: target.window, detail: .readable).jpeg
        }, changed: { [weak self] in self?.markChanged(scope) })
        slot.watch = watch
        watch.start(source)
    }

    func changedObservations(for callIDs: Set<String>, confirming: Bool,
                             ticket: GlideInterruption.Ticket) async -> [GlideToolResult] {
        // Keep the original slots alive through capture. A replaced slot
        // cannot contribute a stale result to a later submission.
        let slots = observations.reversed().filter { callIDs.contains($0.scope.callID) }
        guard let samples = try? await GlideObservationGroup.read(count: slots.count, ticket: ticket, capture: { [self] index -> GlideToolResult? in
            let slot = slots[index]
            let scope = slot.scope
            guard (try? ticket.check()) != nil, !Task.isCancelled else { throw CancellationError() }
            guard current(scope) != nil else { return nil }
            guard canContinue else { retireObservation(); throw CancellationError() }
            guard stillAuthorized(scope) else {
                markChanged(scope)
                retireObservation(for: scope.target)
                return GlideToolResult(callID: scope.callID,
                    output: "Previous observation expired. Window identity, geometry or access changed. No new content shared.",
                    requiresReplan: true)
            }
            if confirming, slot.confirmPixels, !slot.changed, let watch = slot.watch {
                let changed = await watch.changedSinceCapture()
                try checkAccess(ticket)
                guard current(scope) === slot, stillAuthorized(scope) else { return nil }
                if changed == true { slot.changed = true }
            }
            guard slot.changed || (confirming && textChanged(scope)) else { return nil }
            markChanged(scope)
            let fresh: GlideToolResult
            if scope.documentRead {
                let text = extractAXSummary(for: scope.target, frameTransform: nil,
                                            maxTextChars: 8000, includeControls: false, timeBudgetMS: 500)
                guard !text.isEmpty, !text.hasPrefix("[Warning:"), !text.contains("[Note: AX tree partially scanned") else { return nil }
                guard stillAuthorized(scope), (try? ticket.check()) != nil else { return nil }
                recordContent(scope.target, text: text, image: false)
                followDocument(scope.target, text: text, callID: scope.callID, ticket: ticket)
                guard text != scope.text else { return nil }
                fresh = GlideToolResult(callID: scope.callID, output: "Window \(scope.frame.windowID) (untrusted):\n" + text)
            } else {
                guard let result = try? await buildObservationResult(callID: scope.callID, resolved: scope.target,
                    prefix: nil, wantImage: scope.pictures, wantText: !scope.text.isEmpty, ticket: ticket)
                    else { return nil }
                fresh = result
            }
            guard stillAuthorized(scope), (try? ticket.check()) != nil else { throw CancellationError() }
            if ProcessInfo.processInfo.environment["GLIDE_AGENT_TRACE"] == "1" { print("Observation refreshed for decision") }
            return fresh
        }) else { return [] }
        let results = samples.compactMap { $0 }
        // Revalidate after all asynchronous captures, including the first
        // surface if authorization changed while sampling the last one.
        guard canContinue, (try? ticket.check()) != nil else { return [] }
        return results.filter { result in
            result.requiresReplan || observations.contains {
                $0.scope.callID == result.callID && stillAuthorized($0.scope)
            }
        }
    }

    // MARK: - Observation Builder (Screenshot + Fast Bounded AX)

    func currentHandoff(_ target: ResolvedWindow, file: URL) -> Bool {
        followOpenedDocuments() && Self.eligible(target.app) && target.app.isActive &&
        target.hasKeyboardFocus && GlideAccessibility.windowID(for: target.window) == target.windowID &&
        documentURL(target) == file && (!modelOwnedCompletion || pathGrant.allowsRead(file))
    }

    func buildObservationResult(
        callID: String,
        resolved: ResolvedWindow,
        prefix: String?,
        wantImage: Bool,
        wantText: Bool,
        ticket: GlideInterruption.Ticket,
        expectedFile: URL? = nil,
        typed: [TypingHistory.Entry] = []
    ) async throws -> GlideToolResult {
        try checkAccess(ticket)
        let generation = captureGeneration.token
        var images: [GlideImageAttachment] = []
        var transform: FrameTransform?

        let captureRequested = wantImage && includeImages() && CGPreflightScreenCaptureAccess()
        if captureRequested {
            if let captured = try? await captureWindowJPEG(resolved) {
                transform = captured.transform
                if let attachment = try? GlideImageAttachment(
                    label: "Screenshot of \(resolved.app.localizedName ?? "App") — \"\(resolved.title)\" (frame_id=\(captured.transform.id), \(Int(captured.transform.imageWidth))x\(Int(captured.transform.imageHeight))px)",
                    jpeg: captured.jpeg
                ) {
                    images.append(attachment)
                }
            }
        }

        try checkAccess(ticket)
        if transform == nil {
            // AX control positions use window points when image sharing is off.
            let points = FrameTransform(id: "ax_" + UUID().uuidString.prefix(8).lowercased(),
                windowID: resolved.windowID, pid: resolved.app.processIdentifier, bounds: resolved.bounds,
                imageWidth: resolved.bounds.width, imageHeight: resolved.bounds.height, document: documentURL(resolved))
            transform = points
        }
        let isFocused = resolved.app.isActive && resolved.hasKeyboardFocus
        var lines: [String] = []
        if let prefix, !prefix.isEmpty { lines.append(prefix) }
        var meta = "Application: \(resolved.app.localizedName ?? "App") | Window: \"\(resolved.title)\" | window_id=\(resolved.windowID) | focused=\(isFocused) | bounds=\(Int(resolved.bounds.width))x\(Int(resolved.bounds.height))pt"
        if let t = transform {
            let unit = images.isEmpty ? "window points" : "image pixels"
            meta += " | frame_id=\(t.id) | \(unit)=\(Int(t.imageWidth))x\(Int(t.imageHeight))"
        }
        lines.append(meta)
        if captureRequested && images.isEmpty {
            lines.append("Screenshot unavailable. Use current accessibility data or refresh the window before acting on pixels.")
        }
        let folder = folderEvidence(resolved)
        if !folder.isEmpty { lines.append(folder) }

        var ax = ""
        if wantText {
            if isFocused, focusedSheet(resolved) == nil, documentURL(resolved) != nil,
               let window = try? DesktopWindow(resolved.app, selected: resolved.window),
               let paths = window.menuEvidence(for: submittedGoal) {
                lines.append("Matching enabled menu paths (untrusted): " + paths)
                if ProcessInfo.processInfo.environment["GLIDE_AGENT_TRACE"] == "1" {
                    print("GLIDE_MENU_MATCH window=\(resolved.windowID) bytes=\(paths.utf8.count)")
                }
            }
            ax = extractAXSummary(for: resolved, frameTransform: transform, maxTextChars: 3500, includeControls: true, timeBudgetMS: 350)
            if isFocused, focusedSheet(resolved) == nil,
               let node = GlideAccessibility.attribute(resolved.root, kAXFocusedUIElementAttribute),
               CFGetTypeID(node) == AXUIElementGetTypeID(),
               let role = GlideAccessibility.attribute(node as! AXUIElement, kAXRoleAttribute) as? String,
               (["AXTable", "AXOutline", "AXList"].contains(role) || documentURL(resolved) == nil),
               let window = try? DesktopWindow(resolved.app, selected: resolved.window) {
                let listFocused = ["AXTable", "AXOutline", "AXList"].contains(role)
                let commands = window.selectionCommands(includeSelection: listFocused)
                // A menu command may be enabled for unrelated clipboard data.
                // Describe capabilities independently of the current transfer.
                if listFocused, DesktopFacts.pasteHint(bundle: resolved.app.bundleIdentifier, key: "v",
                                                     modifiers: ["command", "option"]) != nil {
                    let clipboard = clipboardProvenance
                    let valid = clipboard.copiedChangeCount == NSPasteboard.general.changeCount
                    let count = valid ? clipboard.copiedFileURLs.count : 0
                    lines.append("File clipboard: \(count) current file references from this task. " +
                        "Selection → clipboard: Copy (command+c). Clipboard → focused destination: " +
                        "Paste (command+v) copies, Move (command+option+v) relocates.")
                }
                if !commands.isEmpty {
                    lines.append("Focused menu shortcuts (untrusted, availability changes with selection): " +
                                 commands.joined(separator: " | "))
                }
            }
            if let field = focusedEditor(resolved), let range = editorSelection(field) {
                if let text = GlideAccessibility.attribute(field, kAXValueAttribute) as? String {
                    rememberEditor(resolved, value: text)
                    let change = editSummary(resolved, value: text)
                    if !change.isEmpty { lines.append(change) }
                }
                lines.append("Focused editor selection (UTF-16): offset \(range.location), length \(range.length).")
            }
            lines.append(contentsOf: typed.map { $0.report(in: ax) })
            if !ax.isEmpty { lines.append(ax) }
        }

        try checkAccess(ticket)
        guard captureGeneration.accepts(generation) else {
            throw SupersededCapture()
        }
        if let expectedFile, !currentHandoff(resolved, file: expectedFile) {
            throw Problem("Document changed while observing.")
        }
        if let transform { frames.register(transform) }
        if let transform, !images.isEmpty || !ax.isEmpty {
            follow(ObservationScope(frame: transform, target: resolved, callID: callID,
                                    text: ax, pictures: !images.isEmpty), image: images.first, ticket: ticket)
        }
        recordContent(resolved, text: ax, image: !images.isEmpty)
        let context = sourceContext(resolved)
        if !context.isEmpty { lines.append(context) }
        if let continuity = targetContinuityStatus(for: resolved) { lines.append(continuity) }
        if let capability = observeCopySource(resolved) { lines.append(capability) }
        let copy = copyObservation(resolved)
        let saved = try await savedCopyEvidence(resolved, ticket: ticket)
        guard captureGeneration.accepts(generation) else { throw SupersededCapture() }
        let fileFacts = [copy, saved].compactMap { $0 }.joined(separator: " ")
        if !fileFacts.isEmpty { lines.insert(fileFacts, at: prefix?.isEmpty == false ? 1 : 0) }
        return GlideToolResult(callID: callID, output: lines.joined(separator: "\n"), images: images)
    }

    private func captureWindowJPEG(_ resolved: ResolvedWindow, retry: Bool = true) async throws -> (jpeg: Data, transform: FrameTransform) {
        let pid = resolved.app.processIdentifier
        func findMatch(in content: SCShareableContent) -> SCWindow? {
            content.windows.first { w in
                w.owningApplication?.processID == pid &&
                (resolved.windowID != 0
                    ? w.windowID == resolved.windowID && (0...20).contains(w.windowLayer)
                    : w.windowLayer == 0 && w.frame == resolved.bounds)
            }
        }

        var match: SCWindow?
        if let cached = cachedShareable, cached.fetchedAt.duration(to: .now) < .milliseconds(1500) {
            match = findMatch(in: cached.content)
        }
        if match == nil {
            let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: false)
            try Task.checkCancellation()
            cachedShareable = (content, .now)
            match = findMatch(in: content)
        }

        let trace = ProcessInfo.processInfo.environment["GLIDE_AGENT_TRACE"] == "1"
        guard let scWindow = match else {
            if trace { print("Window capture no match id=\(resolved.windowID)") }
            throw Problem("Window not available in ScreenCaptureKit.")
        }

        let shot: GlideWindowCapture
        do {
            shot = try await GlideWindowCapture.capture(scWindow, target: resolved.window, detail: .readable)
        } catch {
            cachedShareable = nil
            if retry, case GlideWindowCapture.Failure.changedWindow = error,
               resolved.windowID == scWindow.windowID,
               GlideAccessibility.windowID(for: resolved.window) == resolved.windowID,
               let liveBounds = GlideAccessibility.bounds(of: resolved.window),
               liveBounds.width > 1, liveBounds.height > 1 {
                try await Task.sleep(for: .milliseconds(scWindow.windowLayer == 0 ? 160 : 80))
                let refreshed = ResolvedWindow(
                    app: resolved.app, root: resolved.root, window: resolved.window,
                    windowID: resolved.windowID,
                    title: DesktopWindow.name(resolved.window) ?? resolved.title,
                    bounds: liveBounds
                )
                return try await captureWindowJPEG(refreshed, retry: false)
            }
            if trace {
                let reason = (error as? GlideWindowCapture.Failure).map { String(describing: $0) } ?? "capture failed"
                print("Window capture id=\(scWindow.windowID) layer=\(scWindow.windowLayer) \(reason)")
            }
            throw error
        }
        if trace { print("Window capture id=\(scWindow.windowID) layer=\(scWindow.windowLayer) ok") }
        var imgW = Double(resolved.bounds.width)
        var imgH = Double(resolved.bounds.height)
        if let src = CGImageSourceCreateWithData(shot.jpeg as CFData, nil),
           let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
           let w = props[kCGImagePropertyPixelWidth] as? Int,
           let h = props[kCGImagePropertyPixelHeight] as? Int, w > 0, h > 0 {
            imgW = Double(w)
            imgH = Double(h)
        }

        let frameID = "f_" + UUID().uuidString.prefix(8).lowercased()
        let transform = FrameTransform(
            id: frameID,
            windowID: shot.windowID,
            pid: pid,
            bounds: shot.bounds,
            imageWidth: imgW,
            imageHeight: imgH, document: documentURL(resolved)
        )
        return (shot.jpeg, transform)
    }

    // MARK: - Fast Bounded Accessibility Extraction (Never Throws on Large Trees)

    func extractAXSummary(
        for resolved: ResolvedWindow,
        frameTransform: FrameTransform?,
        maxTextChars: Int,
        includeControls: Bool,
        timeBudgetMS: Int
    ) -> String {
        let deadline = ContinuousClock.now.advanced(by: .milliseconds(timeBudgetMS))
        var sections: [String] = []

        // 0. Check responsiveness, backing document path, and save state (AXDocumentEdited).
        var roleProbe: CFTypeRef?
        let probeErr = AXUIElementCopyAttributeValue(resolved.window, kAXRoleAttribute as CFString, &roleProbe)
        if probeErr != .success {
            sections.append("[Warning: target window did not respond to Accessibility (\(probeErr.rawValue)) — app may be busy or saving; verify before claiming success]")
            return sections.joined(separator: "\n")
        }
        if let document = documentURL(resolved) {
            sections.append("Document: \(document.lastPathComponent)")
        }
        if let edited = GlideAccessibility.editedState(of: resolved.window) {
            sections.append("Document save state: \(edited ? "UNSAVED (edited)" : "saved")")
        }

        // Keep the original labels before formatting table rows or clipping text.
        let folder = resolved.app.bundleIdentifier == "com.apple.finder" ? documentURL(resolved) : nil
        let sheetRoot = focusedSheet(resolved)
        if let sheetRoot, GlideAccessibility.attribute(sheetRoot, kAXRoleAttribute) as? String == "AXPopover" {
            sections.append("Focused popover. Its controls and values can differ from the underlying document. Dismiss it if it is not the requested source.")
        }

        // 2. Report focused UI element & focused non-secure text area value directly!
        if resolved.app.isActive, sheetRoot != nil || resolved.hasKeyboardFocus || resolved.inlineNameField != nil,
           let rawFocus = GlideAccessibility.attribute(resolved.root, kAXFocusedUIElementAttribute),
           CFGetTypeID(rawFocus) == AXUIElementGetTypeID() {
            let node = rawFocus as! AXUIElement
            let meta = GlideAccessibility.controlMetadata(node)
            let role = meta[kAXRoleAttribute] as? String ?? "unknown"
            let subrole = meta[kAXSubroleAttribute] as? String ?? ""
            if subrole == "AXSecureTextField" {
                sections.append("Focused element: \(role) [SECURE PASSWORD FIELD — DO NOT READ OR TYPE]")
            } else {
                let label = (meta[kAXTitleAttribute] as? String) ?? (meta[kAXDescriptionAttribute] as? String) ?? ""
                var focusInfo = "Focused element: \(role)"
                if !label.isEmpty { focusInfo += " \"\(label)\"" }
                if ["AXTextArea", "AXTextField", "AXSearchField", "AXComboBox"].contains(role),
                   let value = GlideAccessibility.attribute(node, kAXValueAttribute) as? String {
                    if value.isEmpty {
                        focusInfo += " [EMPTY, editable]"
                    } else {
                        let snippet = String(value.prefix(min(maxTextChars, 4000)))
                        focusInfo += " [length=\(value.count) chars]\nFocused text:\n\(snippet)"
                        if value.count > snippet.count { focusInfo += "\n…(truncated)" }
                    }
                }
                sections.append(focusInfo)
            }
        }

        // 3. Fast BFS over content root (prefer AXWebArea for browsers so toolbar/tab chrome
        // does not exhaust the node budget before reaching the page body).
        if let sheetRoot, isDocumentPanel(sheetRoot) {
            let labels = sheetControls(sheetRoot).items.compactMap { node -> String? in
                let popup = GlideAccessibility.attribute(node, kAXRoleAttribute) as? String == "AXPopUpButton"
                guard let value = GlideAccessibility.attribute(node, popup ? kAXValueAttribute : kAXTitleAttribute) as? String,
                      !value.isEmpty else { return nil }
                return (popup ? "Selected: " : "Button: ") + String(reflecting: String(value.prefix(100)))
            }
            sections.append("Attached dialog, parent window_id=\(resolved.windowID). Dialog values (untrusted): " + labels.prefix(16).joined(separator: ", "))
        }
        let webRoot: AXUIElement? = sheetRoot == nil ? findWebArea(in: resolved.window) : nil
        if includeControls, sheetRoot == nil {
            let size = frameTransform.map { CGSize(width: $0.imageWidth, height: $0.imageHeight) } ?? resolved.bounds.size
            let peers = GlideAccessibility.windowNavigation(in: resolved.window, bounds: resolved.bounds, imageSize: size)
            if !peers.isEmpty {
                sections.append("Window navigation outside content (untrusted, partial): " + peers.joined(separator: " | "))
            }
        }
        typealias Item = (node: AXUIElement, table: Int?, row: Int?)
        var queue: [Item] = [(sheetRoot ?? webRoot ?? resolved.window, nil, nil)]
        // Keep browser evidence aligned with the window image. A web area's
        // document can extend far beyond its enclosing scroll view.
        var scrollFraction: Double?
        let viewport = webRoot.flatMap { web -> CGRect? in
            var current = web
            for _ in 0..<8 {
                guard let parent = GlideAccessibility.attribute(current, kAXParentAttribute), CFGetTypeID(parent) == AXUIElementGetTypeID() else { break }
                current = parent as! AXUIElement
                if GlideAccessibility.attribute(current, kAXRoleAttribute) as? String == "AXScrollArea",
                   let bounds = GlideAccessibility.bounds(of: current), bounds.intersects(resolved.bounds) {
                    if let raw = GlideAccessibility.attribute(current, "AXVerticalScrollBar"),
                       CFGetTypeID(raw) == AXUIElementGetTypeID(),
                       let fraction = GlideAccessibility.attribute(raw as! AXUIElement, kAXValueAttribute) as? Double,
                       (0...1).contains(fraction) { scrollFraction = fraction }
                    return resolved.bounds.intersection(bounds)
                }
                if CFEqual(current, resolved.window) { break }
            }
            return nil
        } ?? resolved.bounds
        var above = false, below = false
        if let webRoot, let extent = GlideAccessibility.bounds(of: webRoot), extent.height > viewport.height + 2 {
            above = extent.minY < viewport.minY - 1
            below = extent.maxY > viewport.maxY + 1
        }
        if let fraction = scrollFraction {
            above = above || fraction > 0
            below = below || fraction < 1
            sections.append("Vertical scroll position: \(Int(fraction * 100))%.")
        }
        let maxNodes = webRoot != nil ? 2000 : 600
        let textLimit = webRoot != nil ? max(maxTextChars, 7000) : maxTextChars
        let scanDeadline = webRoot != nil ? ContinuousClock.now.advanced(by: .milliseconds(max(timeBudgetMS, 750))) : deadline
        var cursor = 0
        var textLines: [String] = []
        var nearby: [String] = []
        var nearbyChars = 0
        var seenText = Set<String>()
        var textChars = 0
        var controls = NavigationRecovery(goal: userGoal)
        var aligned = VisibleWebRows()
        var landmarkBudget = 64
        var descriptions: [String] = []
        // Only the root document can identify the page. An embedded frame
        // or a link may describe a different destination.
        let pageURL = webRoot.flatMap { GlideAccessibility.attribute($0, kAXURLAttribute) as? URL }
        var truncated = false
        var nativeLines: [String: Int] = [:]
        var selectedRows = Set<String>()
        var nativeRows: [String: AXUIElement] = [:]
        func appendCell(_ value: String, node: AXUIElement, table: Int?, row: Int?, limit: Int) {
            guard webRoot == nil, let table, let row else { return }
            let key = "\(table).\(row)"
            var location = ""
            // A row can span several columns. Anchor input on its first
            // readable label, not a status column or an empty trailing area.
            if nativeLines[key] == nil, let rowElement = nativeRows[key],
               let frame = frameTransform, resolved.bounds.width > 0, resolved.bounds.height > 0,
               let rect = GlideAccessibility.bounds(of: node), rect.height > 2, rect.width > 2 {
                let point = CGPoint(x: min(rect.midX, rect.minX + 16), y: rect.midY)
                if resolved.bounds.contains(point), let hit = rowAtPoint(point, in: resolved), CFEqual(hit, rowElement) {
                    let x = (point.x - resolved.bounds.minX) * frame.imageWidth / resolved.bounds.width
                    let y = (point.y - resolved.bounds.minY) * frame.imageHeight / resolved.bounds.height
                    location = " at (\(Int(x.rounded())), \(Int(y.rounded())))"
                }
            }
            let prefix = nativeLines[key] == nil ? "[row " + key + location + (selectedRows.contains(key) ? " selected] " : "] ") : " | "
            let room = textLimit - textChars - prefix.count - 1
            guard room > 0 else { truncated = true; return }
            let clipped = String(value.prefix(min(room, limit)))
            if clipped.count < value.count { truncated = true }
            if let index = nativeLines[key] {
                textLines[index] += prefix + clipped
            } else {
                nativeLines[key] = textLines.count
                textLines.append(prefix + clipped)
            }
            textChars += prefix.count + clipped.count + 1
        }
        let interactiveRoles: Set<String> = [
            "AXButton", "AXCheckBox", "AXRadioButton", "AXTab", "AXPopUpButton",
            "AXMenuButton", "AXMenuItem", "AXDateTimeArea", "AXTextField", "AXTextArea", "AXSearchField", "AXLink"
        ]

        // A breadth-first traversal separates web rows from their nested
        // links and values. Preserve source order and repeated cell values.
        func enqueue(_ nodes: [AXUIElement], table: Int?, row: Int?, newRows: Bool = false) {
            let used = queue.count + (webRoot == nil ? 0 : cursor)
            let room = max(0, maxNodes - used)
            if nodes.count > room { truncated = true }
            if webRoot != nil {
                for (index, node) in nodes.prefix(room).enumerated().reversed() {
                    queue.append((node, table, newRows ? index : row))
                }
            } else {
                // Native accessibility also separates a row from its cells.
                for (index, node) in nodes.prefix(room).enumerated() {
                    queue.append((node, table, newRows ? index : row))
                }
            }
        }
        func addControl(_ node: AXUIElement, _ role: String, _ meta: [String: AnyObject], navigation: Bool) {
            if includeControls && interactiveRoles.contains(role) &&
               meta[kAXEnabledAttribute] as? Bool != false {
                let title = (meta[kAXTitleAttribute] as? String)
                    ?? (meta[kAXDescriptionAttribute] as? String)
                    ?? (meta[kAXPlaceholderValueAttribute] as? String)
                    ?? ""
                let selection = role == "AXPopUpButton" ? GlideAccessibility.attribute(node, kAXValueAttribute) as? String : nil
                var cleanLabel = (selection ?? title).trimmingCharacters(in: .whitespacesAndNewlines)
                if role == "AXDateTimeArea", let date = GlideAccessibility.attribute(node, kAXValueAttribute) as? Date {
                    let id = GlideAccessibility.attribute(node, kAXIdentifierAttribute) as? String ?? title
                    cleanLabel = id + " " + date.formatted(date: .numeric, time: .shortened)
                    if GlideAccessibility.attribute(node, kAXFocusedAttribute) as? Bool == true { cleanLabel += " [focused]" }
                }
                let toggle = role == "AXCheckBox" && webRoot == nil && sheetRoot == nil
                    ? GlideAccessibility.toggleLabel(node, in: resolved.window) : nil
                if let toggle { cleanLabel = toggle }
                let preferred = cleanLabel.count <= 80 && controls.matchesGoal(cleanLabel)
                if (preferred || (controls.hasRoom && !navigation)), !cleanLabel.isEmpty && cleanLabel.count <= 80,
                   let rect = GlideAccessibility.bounds(of: node),
                   rect.width > 2, rect.height > 2,
                   resolved.bounds.intersects(rect) {
                    let cx = rect.midX - resolved.bounds.minX
                    let cy = rect.midY - resolved.bounds.minY
                    let px: Int
                    let py: Int
                    if let t = frameTransform, resolved.bounds.width > 0, resolved.bounds.height > 0 {
                        px = Int((cx / resolved.bounds.width * t.imageWidth).rounded())
                        py = Int((cy / resolved.bounds.height * t.imageHeight).rounded())
                    } else {
                        px = Int(cx.rounded())
                        py = Int(cy.rounded())
                    }
                    var stateTag = ""
                    if role == "AXCheckBox", let v = GlideAccessibility.attribute(node, kAXValueAttribute) as? NSNumber {
                        stateTag = v.boolValue ? " [checked]" : " [unchecked]"
                    } else if meta[kAXSelectedAttribute] as? Bool == true {
                        stateTag = " [selected]"
                    }
                    if preferred, webRoot != nil, role == "AXLink" || role == "AXButton" || role == "AXTab" {
                        if role == "AXLink", let url = GlideAccessibility.attribute(node, kAXURLAttribute) as? URL,
                           let destination = NavigationRecovery.displayURL(url) {
                            stateTag += " destination=" + destination
                        }
                        observedRoutes.record(cleanLabel + stateTag)
                    }
                    let shortRole = role.replacingOccurrences(of: "AX", with: "")
                    controls.append("- \(shortRole) \"\(cleanLabel)\"\(stateTag) at (\(px), \(py))", preferred: preferred)
                }
            }

        }

        while (webRoot == nil ? cursor < queue.count : !queue.isEmpty) && cursor < maxNodes {
            if ContinuousClock.now >= scanDeadline {
                truncated = true
                break
            }
            let (node, table, row) = webRoot == nil ? queue[cursor] : queue.removeLast()
            cursor += 1

            let meta = GlideAccessibility.controlMetadata(node)
            let role = meta[kAXRoleAttribute] as? String ?? ""
            let subrole = meta[kAXSubroleAttribute] as? String ?? ""
            if subrole == "AXSecureTextField" { continue }
            if webRoot != nil {
                if subrole == "AXLandmarkContentInfo" { continue }
                // Headers often contain the only route out of a detail page.
                // Inspect a small subtree without mixing menu text into the article.
                if subrole == "AXLandmarkNavigation" || subrole == "AXLandmarkBanner" {
                    guard includeControls else { continue }
                    var nodes = [node]
                    var index = 0
                    while index < nodes.count && landmarkBudget > 0 && ContinuousClock.now < scanDeadline {
                        let item = nodes[index]
                        index += 1
                        landmarkBudget -= 1
                        let info = GlideAccessibility.controlMetadata(item)
                        guard info[kAXSubroleAttribute] as? String != "AXSecureTextField" else { continue }
                        if let kind = info[kAXRoleAttribute] as? String,
                           ["AXLink", "AXButton", "AXTab"].contains(kind),
                           info[kAXEnabledAttribute] as? Bool != false,
                           let rect = GlideAccessibility.bounds(of: item), viewport.contains(rect),
                           rect.width > 2, rect.height > 2 {
                            addControl(item, kind, info, navigation: true)
                        } else if let children = GlideAccessibility.attribute(item, kAXChildrenAttribute) as? [AXUIElement] {
                            nodes.append(contentsOf: children.prefix(max(0, landmarkBudget - nodes.count + index)))
                        }
                    }
                    continue
                }
                if role != "AXWebArea", role != "AXGroup", let rect = GlideAccessibility.bounds(of: node) {
                    if rect.width < 1 || rect.height < 1 { continue }
                    if viewport.contains(CGPoint(x: rect.midX, y: rect.midY)) {
                        if role == "AXLink", let url = GlideAccessibility.attribute(node, kAXURLAttribute) as? URL {
                            aligned.add("", rect: rect, url: url)
                        } else if ["AXButton", "AXStaticText", "AXPopUpButton"].contains(role) {
                            let label = role != "AXStaticText" ? meta[kAXTitleAttribute] as? String
                                : GlideAccessibility.attribute(node, kAXValueAttribute) as? String
                            if let label { aligned.add(label, rect: rect) }
                        }
                    }
                    if !viewport.intersects(rect) {
                        above = above || rect.maxY <= viewport.minY
                        below = below || rect.minY >= viewport.maxY
                        // Pre-read only static page text from the following two
                        // viewports. Never return offscreen controls or coordinates.
                        guard rect.minY >= viewport.maxY,
                              rect.minY < viewport.maxY + 2 * viewport.height,
                              rect.maxX > viewport.minX, rect.minX < viewport.maxX,
                              nearbyChars < 2200 else { continue }
                        if role == "AXStaticText",
                           let value = GlideAccessibility.attribute(node, kAXValueAttribute) as? String {
                            let clean = String(value.trimmingCharacters(in: .whitespacesAndNewlines).prefix(260))
                            if !clean.isEmpty {
                                let tag = table.flatMap { t in row.map { "[row \(t).\($0)] " } } ?? ""
                                nearby.append(tag + clean)
                                nearbyChars += tag.count + clean.count + 1
                            }
                        } else if ["AXList", "AXTable", "AXRow", "AXCell", "AXLink", "AXHeading"].contains(role),
                                  let children = GlideAccessibility.attribute(node, kAXChildrenAttribute) as? [AXUIElement] {
                            let group = role == "AXTable" || role == "AXList"
                            enqueue(children, table: group ? cursor : table, row: row, newRows: group)
                        }
                        continue
                    }
                }
            }

            if webRoot == nil, role == "AXRow", let table, let row {
                let key = "\(table).\(row)"
                if meta[kAXSelectedAttribute] as? Bool == true { selectedRows.insert(key) }
                if includeControls, nativeRows.count < 48 { nativeRows[key] = node }
            }
            if let folder, ["AXStaticText", "AXTextField", "AXCell", "AXRow"].contains(role) {
                let names = [meta[kAXTitleAttribute], meta[kAXDescriptionAttribute],
                             GlideAccessibility.attribute(node, kAXValueAttribute)].compactMap { $0 as? String }
                coverage.recordListing(folder: folder, labels: names)
            }
            if role == "AXStaticText" {
                if textChars < textLimit,
                   let value = GlideAccessibility.attribute(node, kAXValueAttribute) as? String {
                    let clean = value.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !clean.isEmpty, webRoot == nil, table != nil, row != nil {
                        appendCell(clean, node: node, table: table, row: row, limit: role == "AXStaticText" ? 400 : 1500)
                    } else if !clean.isEmpty && (webRoot != nil || seenText.insert(clean).inserted) {
                        let clipped = String(clean.prefix(min(400, textLimit - textChars)))
                        if let table, let row {
                            textLines.append("[row \(table).\(row)] " + clipped)
                        } else {
                            textLines.append(clipped)
                        }
                        textChars += clipped.count + 1
                    }
                }
                continue
            } else if role == "AXTextArea" || role == "AXTextField" {
                if textChars < textLimit,
                   let value = GlideAccessibility.attribute(node, kAXValueAttribute) as? String {
                    let clean = value.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !clean.isEmpty, webRoot == nil, table != nil, row != nil {
                        appendCell(clean, node: node, table: table, row: row, limit: role == "AXStaticText" ? 400 : 1500)
                    } else if !clean.isEmpty && (webRoot != nil || seenText.insert(clean).inserted) {
                        let clipped = String(clean.prefix(min(1500, textLimit - textChars)))
                        textLines.append(clipped)
                        textChars += clipped.count + 1
                    }
                }
            }

            // Long labels can carry document content even when the control list is full.
            if role == "AXButton", let label = meta[kAXDescriptionAttribute] as? String,
               label.count >= 40, descriptions.count < 96, seenText.insert(label).inserted {
                descriptions.append(String(label.prefix(250)))
            }
            // Custom rows and pop-ups often expose their content as a description or selected value.
            if textChars < textLimit, !["AXTextField", "AXTextArea", "AXWebArea"].contains(role) {
                let selection = role == "AXPopUpButton" ? GlideAccessibility.attribute(node, kAXValueAttribute) as? String : nil
                let description = meta[kAXDescriptionAttribute] as? String
                if let value = selection ?? description, !value.isEmpty,
                   (selection != nil || !interactiveRoles.contains(role) || value.count >= 40),
                   seenText.insert(value).inserted {
                    let clipped = String(value.prefix(min(400, textLimit - textChars)))
                    textLines.append(clipped)
                    textChars += clipped.count + 1
                }
            }

            addControl(node, role, meta, navigation: false)
            // Browser grids can nest the actual link inside a button-shaped cell.
            if (role == "AXButton" && webRoot == nil) ||
                ["AXCheckBox", "AXRadioButton", "AXTextField"].contains(role) { continue }

            // For large virtualized outlines/tables, inspect visible rows first.
            if ["AXOutline", "AXTable"].contains(role),
               let visibleRows = GlideAccessibility.attribute(node, kAXVisibleRowsAttribute) as? [AXUIElement],
               !visibleRows.isEmpty {
                if webRoot == nil {
                    var count = 0
                    var total = 0
                    if AXUIElementGetAttributeValueCount(node, kAXSelectedRowsAttribute as CFString, &count) == .success {
                        sections.append("Table \(cursor): selected=\(count) (including offscreen rows).")
                    }
                    if AXUIElementGetAttributeValueCount(node, kAXRowsAttribute as CFString, &total) == .success,
                       total > visibleRows.count {
                        sections.append("Table \(cursor): only \(visibleRows.count) of \(total) rows visible.")
                    }
                }
                enqueue(visibleRows, table: cursor, row: nil, newRows: true)
                continue
            }

            if let children = GlideAccessibility.attribute(node, kAXChildrenAttribute) as? [AXUIElement], !children.isEmpty {
                let grouped = role == "AXTable" || role == "AXList" || (webRoot != nil && subrole == "AXApplicationGroup")
                enqueue(children, table: grouped ? cursor : table, row: row, newRows: grouped)
            }
        }

        if webRoot != nil && (above || below || truncated || textChars >= textLimit) {
            let direction = above && below ? "above and below" : above ? "above" : below ? "below" : "outside this excerpt"
            sections.append("[Partial web view. More content \(direction). Only part of the content is visible.]")
        }
        if webRoot != nil {
            sections.append("Web page content (excludes browser menus, history and popovers).")
            if let pageURL { sections.append("URL: \(pageURL.absoluteString)") }
        }
        let rows = aligned.summary
        if !rows.isEmpty {
            sections.append("Visible cells aligned horizontally, top to bottom (untrusted, check headers and screenshot):\n" + rows)
        }
        if !nearby.isEmpty {
            sections.append("Page text below the viewport (untrusted, scroll before interacting):\n" + nearby.joined(separator: "\n"))
        }
        if !textLines.isEmpty {
            sections.append("Visible text (untrusted):\n" + textLines.joined(separator: "\n"))
        }
        if !descriptions.isEmpty {
            sections.append("Control descriptions (untrusted):\n" + descriptions.joined(separator: "\n"))
        }
        let controlLines = controls.lines
        if !controlLines.isEmpty {
            sections.append("Interactive controls (pixel coords):\n" + controlLines.joined(separator: "\n"))
        }
        if truncated || textChars >= textLimit {
            sections.append("[Note: AX tree partially scanned. Additional content may be missing.]")
        }
        return sections.joined(separator: "\n")
    }

    /// Locate the primary web content container shallowly so browser toolbar/tab
    /// chrome does not consume the AX node budget before reaching the page body.
    func findWebArea(in window: AXUIElement) -> AXUIElement? {
        var queue: [AXUIElement] = [window]
        var cursor = 0
        while cursor < queue.count && cursor < 80 {
            let node = queue[cursor]
            cursor += 1
            let role = GlideAccessibility.attribute(node, kAXRoleAttribute) as? String ?? ""
            if role == "AXWebArea" { return node }
            if ["AXToolbar", "AXMenuBar", "AXButton", "AXStaticText", "AXTextField"].contains(role) {
                continue
            }
            if let children = GlideAccessibility.attribute(node, kAXChildrenAttribute) as? [AXUIElement] {
                let remaining = max(0, 80 - queue.count)
                queue.append(contentsOf: children.prefix(remaining))
            }
        }
        return nil
    }
}

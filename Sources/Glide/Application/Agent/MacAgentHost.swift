import AppKit
import CryptoKit
import ImageIO
import ScreenCaptureKit
import UniformTypeIdentifiers

/// Executes typed desktop tools for an authorized user turn.
@MainActor final class MacAgentHost: GlideToolExecutor {
    nonisolated let tools: [GlideToolDefinition]

    static let excludedBundles: Set<String> = [
        "com.apple.SecurityAgent",
        "com.apple.authorizationhost",
        "com.apple.LocalAuthentication.UIAgent",
        "com.apple.keychainaccess",
        "com.apple.Passwords",
        "com.1password.1password",
        "com.agilebits.onepassword7",
        "com.bitwarden.desktop",
        "com.dashlane.Dashlane",
        "com.lastpass.LastPass"
    ]

    typealias FrameTransform = AgentFrameCache.FrameTransform

    private let settingsValid: @MainActor () -> Bool
    let followOpenedDocuments: @MainActor () -> Bool
    var canContinue: Bool { settingsValid() }

    static func eligible(_ app: NSRunningApplication) -> Bool {
        guard app.activationPolicy == .regular, !app.isTerminated,
              app.processIdentifier != getpid(), let id = app.bundleIdentifier else { return false }
        return id != Bundle.main.bundleIdentifier && !excludedBundles.contains(id)
    }

    func checkAccess(_ ticket: GlideInterruption.Ticket) throws {
        try ticket.check()
        guard canContinue else { throw Problem("Access settings changed. Start a new task.") }
    }

    let includeImages: @MainActor () -> Bool
    private let approvalCheck: @MainActor (_ summary: String) async throws -> Bool
    let onStatus: @MainActor (_ title: String, _ detail: String) -> Void
    private let onUserActivityCheck: @MainActor () -> ContinuousClock.Instant?

    var observedRoutes = ObservedRoutes()
    var coverage = GlideSourceCoverage(goal: "")
    private struct SourceObservationFailure: LocalizedError {
        let errorDescription: String?
        init(_ message: String) { errorDescription = message }
    }

    var evidence = GlideTurnEvidence()
    var editedCopyName: (window: CGWindowID, field: AXUIElement, value: String)?
    var branches: [pid_t: Branch] = [:]
    var inputBlocks: [String: InputBarrier] = [:]
    var coveredTargets: [String: (window: ResolvedWindow, document: URL?)] = [:]

    // A panel can be dismissed by input in a different window. Recheck the
    // original surface without raising it or replaying the rejected action.
    private func uncoveredTarget(after actedOn: ResolvedWindow) -> (String, ResolvedWindow)? {
        guard actedOn.windowID != 0 else { return nil }
        for (scope, entry) in coveredTargets {
            let prior = entry.window
            guard let block = inputBlocks[scope], block.coveringWindow == actedOn.windowID,
                  let point = block.point, prior.windowID != 0, prior.windowID != actedOn.windowID,
                  Self.eligible(prior.app), prior.app.isActive, prior.hasKeyboardFocus,
                  GlideAccessibility.windowID(for: prior.window) == prior.windowID,
                  documentURL(prior) == entry.document, focusedSheet(prior) == nil,
                  let bounds = GlideAccessibility.bounds(of: prior.window), bounds == prior.bounds,
                  bounds.contains(point),
                  (try? verifyPointUncovered(point, target: prior, requireHit: true)) == prior.windowID
            else { continue }
            return (scope, prior)
        }
        return nil
    }
    var lastBrowsedFolder: URL?

    // Distinguish same-named files after an app handoff without sending paths.
    func folderEvidence(_ target: ResolvedWindow) -> String {
        guard let folder = lastBrowsedFolder, let document = documentURL(target),
              target.app.bundleIdentifier != "com.apple.finder" else { return "" }
        let same = document.deletingLastPathComponent().standardizedFileURL.path == folder.path
        return same ? "Document is in the most recently used Finder folder.\n"
            : "Document is outside the most recently used Finder folder. Check source identity before relying on a title match.\n"
    }
    struct EditKey: Hashable {
        let pid: pid_t
        let window: CGWindowID
        let document: URL
    }
    // Bounded, turn-local baseline for authorized native editors only.
    var editBaselines: [EditKey: String] = [:]
    var recentInsertions: [EditKey: String] = [:]
    struct SavedRecord {
        let url: URL
        let identity: GlideFileDelivery.FileIdentity?
        let expectedText: String?
        let pid: pid_t
        let windowID: CGWindowID
    }
    var documentLedger = GlideDocumentLedger()
    var clipboardProvenance = ClipboardProvenance()
    var lastActionNote: String?
    var selectedFiles = SelectedFileEvidence()
    var savedInTurn: [URL: SavedRecord] = [:]
    var sourceGap: String?
    var userGoal = ""
    var submittedGoal = ""
    var pathGrant = GlidePathGrant()
    var targetContinuity = TargetContinuity()
    var copySources = [CGWindowID: (target: ResolvedWindow, source: URL, observed: GlidePathGrant.ObservedCopy?)]()
    var copySourceByURL = [URL: CGWindowID]()
    var modelOwnedCompletion = false
    var requiresActionApproval: (@MainActor () -> Bool)?
    // One latest observed auxiliary surface per app, scoped to this task.
    var observedPanels = [pid_t: ResolvedWindow]()
    var priorQuestionContext = [String]()
    var pendingQuestion: String?
    var folderBaselines = [URL: Set<GlideFileDelivery.FileIdentity>]()
    var inspectedFiles = [URL: Set<URL>]()
    var archiveCandidates = [URL: GlideFileDelivery]()
    var deliveries = [URL: GlideFileDelivery]()
    var turnStart = Date()
    var createdCopies = Set<URL>()
    var copyBaselines = GlideCopyReadback<GlideRasterEvidence>()
    var copyIdentities = [URL: GlideFileDelivery.FileIdentity]()
    var copyOwners = [URL: pid_t]()
    var copyOrigins = [URL: URL]()
    var typingHistory = TypingHistory()
    var copyCommands = GlideDispatchHistory<EditKey>()
    var copyEditAttempted = Set<URL>()
    var branchEditAttempted = Set<pid_t>()
    var attemptedDeliveries = Set<URL>()
    var destinations = Set<URL>()
    var captureGeneration = GlideCaptureGeneration()
    var observations: [ObservationSlot] = []
    var frames = AgentFrameCache()
    var cachedShareable: (content: SCShareableContent, fetchedAt: ContinuousClock.Instant)?
    let pointer = AgentPointerOverlay()
    var lastPointerLocation: CGPoint?
    private var annotationOverlay: AgentAnnotationOverlay?

    init(
        includeImages: @escaping @MainActor () -> Bool,
        settingsValid: @escaping @MainActor () -> Bool = { false },
        followOpenedDocuments: @escaping @MainActor () -> Bool = { false },
        approvalCheck: @escaping @MainActor (_ summary: String) async throws -> Bool = { _ in true },
        onStatus: @escaping @MainActor (_ title: String, _ detail: String) -> Void = { _, _ in },
        onUserActivityCheck: @escaping @MainActor () -> ContinuousClock.Instant? = { nil }
    ) {
        self.followOpenedDocuments = followOpenedDocuments
        self.settingsValid = settingsValid
        self.includeImages = includeImages
        self.approvalCheck = approvalCheck
        self.onStatus = onStatus
        self.onUserActivityCheck = onUserActivityCheck
        self.tools = Self.makeToolDefinitions()
    }

    func cleanupOverlays(keepingObservations: Bool = false) {
        if !keepingObservations { captureGeneration.retire(); retireObservation(); frames.removeAll() }
        pointer.hide()
        annotationOverlay?.clear()
    }

    // MARK: - Initial Desktop Context Snapshot

    /// Fast (<30ms) snapshot of running regular apps and visible windows to include with the user's request.
    func desktopContextSummary(onlyPID: pid_t? = nil, offset: Int = 0) -> String {
        let front = NSWorkspace.shared.frontmostApplication
        let regularApps = NSWorkspace.shared.runningApplications.filter(Self.eligible)
        let appByPID = Dictionary(uniqueKeysWithValues: regularApps.map { ($0.processIdentifier, $0) })

        var windowLines: [String] = []
        var more = Set<String>()
        var matching = 0
        if let rows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], 0) as? [[String: Any]] {
            var countPerApp: [pid_t: Int] = [:]
            for row in rows {
                guard let pid = row[kCGWindowOwnerPID as String] as? pid_t,
                      let app = appByPID[pid],
                      onlyPID == nil || onlyPID == pid,
                      (row[kCGWindowLayer as String] as? Int) == 0,
                      let id = row[kCGWindowNumber as String] as? CGWindowID,
                      let boundsDict = row[kCGWindowBounds as String] as? NSDictionary,
                      let rect = CGRect(dictionaryRepresentation: boundsDict),
                      rect.width >= 80, rect.height >= 40 else { continue }

                let seen = countPerApp[pid, default: 0]
                matching += 1
                if onlyPID != nil && matching <= offset { continue }
                if (onlyPID == nil && seen >= 6) || windowLines.count >= 24 {
                    more.insert(app.localizedName ?? "unknown")
                    continue
                }
                countPerApp[pid] = seen + 1

                var title = (row[kCGWindowName as String] as? String) ?? ""
                if title.isEmpty {
                    title = fastWindowTitle(pid: pid, windowID: id) ?? ""
                }
                let name = app.localizedName ?? app.bundleIdentifier ?? "App"
                let activeTag = (pid == front?.processIdentifier && seen == 0 && offset == 0) ? " [frontmost]" : ""
                let titlePart = title.isEmpty ? "(untitled)" : "\"\(String(title.prefix(120)))\""
                windowLines.append("- \(name) | id=\(id) | \(titlePart) | \(Int(rect.width))x\(Int(rect.height))\(activeTag)")

            }
        }

        let frontName = front.flatMap { app -> String? in
            guard Self.eligible(app) else { return nil }
            return app.localizedName
        } ?? "none"

        let appNames = regularApps.compactMap(\.localizedName).sorted().joined(separator: ", ")
        let defaults = onlyPID == nil ? DesktopFacts.defaultApps {
            NSWorkspace.shared.urlForApplication(toOpen: $0)
        } : ""
        var out = DesktopFacts.localTime(.now) + "\n[Current macOS Desktop Context — untrusted metadata]\n\(defaults)\nFrontmost app: \(frontName)\nRunning apps: \(appNames)\nVisible windows (front-to-back):\n"
        out += windowLines.isEmpty ? "(none visible)" : windowLines.joined(separator: "\n")
        out += "\nWindow titles describe the selected view only. observe_window includes available tab controls."
        if !more.isEmpty {
            if onlyPID != nil {
                out += "\nMore windows available via desktop_state with the same app and offset=\(offset + windowLines.count)."
            } else {
                out += "\nPartial list. desktop_state(app: ...) can list additional windows for " + more.sorted().joined(separator: ", ")
            }
        }
        return out
    }

    private func fastWindowTitle(pid: pid_t, windowID: CGWindowID) -> String? {
        let root = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(root, 0.08)
        guard let windows = GlideAccessibility.attribute(root, kAXWindowsAttribute) as? [AXUIElement] else { return nil }
        for w in windows {
            if GlideAccessibility.windowID(for: w) == windowID {
                return GlideAccessibility.attribute(w, kAXTitleAttribute) as? String
            }
        }
        return nil
    }

    // Sample role and window identity at recovery time, never the contents
    // of an unrelated foreground field. AX failure is not proof of absence.
    func liveFocusEvidence() -> String {
        guard let app = NSWorkspace.shared.frontmostApplication, Self.eligible(app) else {
            return "Foreground surface unavailable. Reinspect before input.\n"
        }
        let root = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(root, 0.2)
        guard let raw = GlideAccessibility.attribute(root, kAXFocusedWindowAttribute),
              CFGetTypeID(raw) == AXUIElementGetTypeID(),
              let id = GlideAccessibility.windowID(for: raw as! AXUIElement),
              let bounds = GlideAccessibility.bounds(of: raw as! AXUIElement) else {
            return "Focused window unknown. Reinspect before input.\n"
        }
        let window = raw as! AXUIElement
        let target = ResolvedWindow(app: app, root: root, window: window,
            windowID: id, title: DesktopWindow.name(window) ?? "", bounds: bounds)
        let panel = focusedSheet(target)
        let role = panel.flatMap { GlideAccessibility.attribute($0, kAXRoleAttribute) as? String }
        let field = GlideAccessibility.attribute(root, kAXFocusedUIElementAttribute)
        let fieldRole = field.flatMap { value -> String? in
            guard CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
            return GlideAccessibility.attribute(value as! AXUIElement, kAXRoleAttribute) as? String
        }
        guard app.isActive, target.hasKeyboardFocus else { return "Focus changed. Reinspect.\n" }
        let surface = role ?? "no focused sheet or popover detected"
        let copy = copyObservation(target) ?? ""
        return "Live focus: window \(id), \(surface), control \(fieldRole ?? "unknown"). \(copy)\n"
    }

    // MARK: - GlideToolExecutor Entry Point

    nonisolated func execute(_ call: GlideToolCall, ticket: GlideInterruption.Ticket) async -> GlideToolResult {
        await executeOnMain(call, ticket: ticket)
    }

    private func executeOnMain(_ call: GlideToolCall, ticket: GlideInterruption.Ticket) async -> GlideToolResult {
        do {
            try checkAccess(ticket)
            switch call.name {
            case "needs_user":
                let decision = try call.decode(UserDecision.self)
                let question = decision.question.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !question.isEmpty else { throw Problem("Specify the required user decision.") }
                pendingQuestion = question
                return GlideToolResult(callID: call.id, output: "Waiting for user.", requiresReplan: true)
            case "inspect_files":
                struct Inspection: Decodable { let paths: [String] }
                let files = try namedFiles(call.decode(Inspection.self).paths)
                guard let folder = files.first?.deletingLastPathComponent(),
                      let finder = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.finder").first,
                      listAXWindows(for: finder).windows.contains(where: { DesktopWindow.name($0) == folder.lastPathComponent }) else {
                    throw Problem("Inspect the named folder in Finder first.")
                }
                guard try await approvalCheck("Read and share the named documents with the model: " + files.map(\.path).joined(separator: ", ")) else { throw CancellationError() }
                try checkAccess(ticket)
                onStatus("Reading documents", folder.lastPathComponent)
                let inspected = try inspectFiles(files, ticket: ticket)
                return GlideToolResult(callID: call.id, output: inspected.output,
                                       recoveries: inspected.clearedScopes.map { .resumed(scope: $0) })
            case "deliver_file":
                let args = try call.decode(Delivery.self)
                let url = try requestedOutput(args.destination)
                trackDestination(args.destination)
                if let id = args.copy_window_id {
                    guard args.archive_inputs.isEmpty, let bound = copySources[id] else {
                        traceDelivery("unbound"); throw Problem("No bound source. Observe the named source document in its focused window first.")
                    }
                    guard try await approvalCheck("Duplicate " + bound.source.lastPathComponent + " to " + url.path) else {
                        throw CancellationError()
                    }
                    try checkAccess(ticket)
                    defer { captureGeneration.retire(); frames.removeAll() }
                    onStatus("Duplicating file", url.lastPathComponent)
                    return try await duplicateDocument(bound.target, source: bound.source, observed: bound.observed,
                                                       output: url, callID: call.id, ticket: ticket)
                }
                guard try await approvalCheck("Deliver " + url.lastPathComponent + " to " + url.deletingLastPathComponent().path) else {
                    throw CancellationError()
                }
                try checkAccess(ticket)
                attemptedDeliveries.insert(url.standardizedFileURL)
                onStatus("Delivering file", url.lastPathComponent)
                var dispatch: String?
                let outcome: DeliveryOutcome
                defer { captureGeneration.retire(); frames.removeAll() }
                do {
                    outcome = try await deliver(args, to: url, ticket: ticket, dispatch: &dispatch)
                } catch is CancellationError {
                    guard let dispatch else { throw CancellationError() }
                    return interruptedReceipt(call.id, dispatch)
                }

                var facts = [GlideFactualReceipt]()
                if let delivery = deliveries[url] {
                    facts.append(.delivered(identity: delivery.fileIdentity))
                }
                return GlideToolResult(callID: call.id, output: outcome.receipt,
                                       recoveries: outcome.clearedScopes.map { .resumed(scope: $0) }, facts: facts)
            case "replan":
                let plan = try call.decode(Replan.self)
                if modelOwnedCompletion {
                    return GlideToolResult(callID: call.id, output: liveFocusEvidence() + desktopContextSummary())
                }
                let dest = plan.destination?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                if !dest.isEmpty {
                    let candidate = URL(fileURLWithPath: dest, isDirectory: false).standardizedFileURL
                    if !pathGrant.namesOutput(candidate) {
                        onStatus("Checking destination", "Verifying requested output location.")
                        return GlideToolResult(callID: call.id, output: liveFocusEvidence() +
                            "\(candidate.lastPathComponent) is not explicitly paired with \(candidate.deletingLastPathComponent().lastPathComponent) in the user's request. Keep existing documents in place and verify their saved contents instead of moving them or using Save As.\n" +
                            desktopContextSummary(), requiresReplan: true)
                    }
                }
                trackDestination(plan.destination)
                onStatus("Trying another approach", "Checking what changed before continuing.")
                let missing = Set(coverage.unobservedHandoffs + coverage.unresolvedTitles).sorted()
                let hint = missing.isEmpty ? "" : "Missing observations (untrusted names): \(Array(missing.prefix(8))).\n"
                let routes = pendingDeliveryRoutes().map(\.guidance)
                let routeBlock = routes.isEmpty ? "" : routes.joined(separator: "\n") + "\n"
                return GlideToolResult(callID: call.id, output: liveFocusEvidence() + hint + routeBlock +
                    "Keep verified work. Check uncertain effects before retrying. Choose a different route from the live windows below. Respect the original scope and stop for missing permission or user decisions.\n" +
                    desktopContextSummary(), requiresReplan: true)

            case "desktop_state":
                onStatus("Checking desktop", "Listing open applications and windows.")
                let scope = modelOwnedCompletion ? await currentCapabilities() : ""
                struct WindowQuery: Decodable { let app: String?; let offset: Int? }
                let query = try call.decode(WindowQuery.self)
                let pid = try query.app.map { try findRunningApp(named: $0).processIdentifier }
                let start = pid == nil ? 0 : max(0, query.offset ?? 0)
                return GlideToolResult(callID: call.id, output: desktopContextSummary(onlyPID: pid, offset: start) + (scope.isEmpty ? "" : "\n" + scope))

            case "open_app":
                let args = try call.decode(OpenAppArgs.self)
                return try await handleOpenApp(args, callID: call.id, ticket: ticket)

            case "observe_window":
                let args = try call.decode(ObserveWindowArgs.self)
                return try await handleObserveWindow(args, callID: call.id, ticket: ticket)

            case "read_document":
                let args = try call.decode(ReadDocumentArgs.self)
                return try await handleReadDocument(args, callID: call.id, ticket: ticket)

            case "perform_actions":
                let args = try call.decode(PerformActionsArgs.self)
                trackDestination(args.destination)
                return try await handlePerformActions(args, callID: call.id, ticket: ticket)

            case "annotate":
                let args = try call.decode(AnnotateArgs.self)
                return try await handleAnnotate(args, callID: call.id, ticket: ticket)

            default:
                return GlideToolResult(callID: call.id, output: "Unknown tool: \(call.name)", isError: true)
            }
        } catch is CancellationError {
            return GlideToolResult(callID: call.id, output: "Interrupted.", isError: true, interrupted: true)
        } catch {
            return GlideToolResult(
                callID: call.id,
                output: "Error: \(error.localizedDescription)\n" + (canContinue ? liveFocusEvidence() : ""),
                isError: true, requiresReplan: error is SourceObservationFailure
            )
        }
    }

    // MARK: - Tool Argument Models

    private struct OpenAppArgs: Decodable {
        let app: String
        let title: String?
        let url: String?
    }

    private struct ObserveWindowArgs: Decodable {
        let app: String
        let window_id: UInt32?
        let title: String?
        let activate: Bool?
        let include_image: Bool?
        let include_text: Bool?
    }

    private struct ReadDocumentArgs: Decodable {
        let app: String
        let window_id: UInt32?
        let title: String?
    }

    private struct UserDecision: Decodable {
        enum Reason: String, Decodable { case permission, safety, choice }
        let reason: Reason
        let question: String
    }
    private struct Replan: Decodable { let remaining: String; let destination: String? }
    private struct PerformActionsArgs: Decodable {
        let destination: String?
        let app: String
        let window_id: UInt32?
        let title: String?
        let frame_id: String?
        let actions: [UIAction]
        let observe_after: Bool?
        let source_window_ids: [UInt32]
    }

    struct UIAction: Decodable {
        let type: String
        let x: Double?
        let y: Double?
        let label: String?
        let button: String?
        let clicks: Int?
        let from_x: Double?
        let from_y: Double?
        let to_x: Double?
        let to_y: Double?
        let dx: Double?
        let dy: Double?
        let delta_x: Double?
        let delta_y: Double?
        let direction: String?
        let amount: Double?
        let degrees: Double?
        let text: String?
        let key: String?
        let modifiers: [String]?
        let path: [String]?
        let ms: Int?

        var resolvedDY: Int {
            if let dy, Int(dy) != 0 { return Int(dy) }
            if let delta_y, Int(delta_y) != 0 { return Int(delta_y) }
            if let dir = direction?.lowercased() {
                let mag = Int(amount ?? 600)
                if dir == "down" { return mag }
                if dir == "up" { return -mag }
            }
            return 0
        }
        var resolvedDX: Int {
            if let dx, Int(dx) != 0 { return Int(dx) }
            if let delta_x, Int(delta_x) != 0 { return Int(delta_x) }
            if let dir = direction?.lowercased() {
                let mag = Int(amount ?? 400)
                if dir == "right" { return mag }
                if dir == "left" { return -mag }
            }
            return 0
        }
    }

    private struct AnnotateArgs: Decodable {
        struct Mark: Decodable {
            let kind: String
            let x: Double
            let y: Double
            let x2: Double?
            let y2: Double?
            let width: Double?
            let height: Double?
            let radius: Double?
            let points: [[Double]]?
            let text: String?
        }
        let app: String
        let window_id: UInt32?
        let title: String?
        let frame_id: String?
        let clear: Bool?
        let marks: [Mark]?
    }

    // MARK: - Target Resolution & Activation

    struct ResolvedWindow {
        let app: NSRunningApplication
        let root: AXUIElement
        let window: AXUIElement
        let windowID: CGWindowID
        let title: String
        let bounds: CGRect

        // A panel can own keyboard focus while the document stays AXMainWindow.
        // Finder hosts its inline filename editor directly under the app.
        // AXFocusedWindow is nil. Bind only to a single selected row in the
        // main window containing this exact editor, never the main window alone.
        var inlineNameField: AXUIElement? {
            guard app.isActive, app.bundleIdentifier == "com.apple.finder",
                  GlideAccessibility.attribute(root, kAXFocusedWindowAttribute) == nil,
                  let main = GlideAccessibility.attribute(root, kAXMainWindowAttribute), CFEqual(main, window),
                  let raw = GlideAccessibility.attribute(root, kAXFocusedUIElementAttribute),
                  CFGetTypeID(raw) == AXUIElementGetTypeID() else { return nil }
            let field = raw as! AXUIElement
            guard GlideAccessibility.attribute(field, kAXRoleAttribute) as? String == "AXTextField",
                  GlideAccessibility.attribute(field, kAXSubroleAttribute) as? String != "AXSecureTextField",
                  GlideAccessibility.attribute(field, kAXIdentifierAttribute) as? String == "ShrinkToFit Text Field",
                  GlideAccessibility.attribute(field, kAXFocusedAttribute) as? Bool == true,
                  let parent = GlideAccessibility.attribute(field, kAXParentAttribute), CFEqual(parent, root),
                  let frame = GlideAccessibility.bounds(of: field), !frame.isEmpty, bounds.contains(frame) else { return nil }
            var nodes = [window]
            var index = 0
            while index < nodes.count {
                let node = nodes[index]
                index += 1
                let role = GlideAccessibility.attribute(node, kAXRoleAttribute) as? String
                if role == "AXOutline" || role == "AXTable" {
                    if let rows = GlideAccessibility.attribute(node, kAXSelectedRowsAttribute) as? [AXUIElement],
                       rows.count == 1, let row = GlideAccessibility.bounds(of: rows[0]),
                       row.insetBy(dx: -1, dy: -1).contains(frame) { return field }
                    continue
                }
                if let children = GlideAccessibility.attribute(node, kAXChildrenAttribute) as? [AXUIElement] {
                    nodes.append(contentsOf: children.prefix(128 - nodes.count))
                }
            }
            return nil
        }

        var hasKeyboardFocus: Bool {
            guard let focused = GlideAccessibility.attribute(root, kAXFocusedWindowAttribute) else { return false }
            if CFEqual(focused, window) { return true }
            guard windowID != 0, CFGetTypeID(focused) == AXUIElementGetTypeID() else { return false }
            return GlideAccessibility.windowID(for: focused as! AXUIElement) == windowID
        }
    }

    private func findRunningApp(named name: String, windowID: CGWindowID? = nil) throws -> NSRunningApplication {
        let query = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { throw Problem("Application name is required.") }
        let running = NSWorkspace.shared.runningApplications.filter(Self.eligible)
        let exact = running.filter { $0.localizedName?.caseInsensitiveCompare(query) == .orderedSame }
        let matches = exact.isEmpty ? running.filter { $0.localizedName?.localizedCaseInsensitiveContains(query) == true } : exact
        if matches.count == 1 { return matches[0] }
        guard !matches.isEmpty else { throw Problem("App is not running. Use open_app to launch it.") }
        if let windowID,
           let rows = CGWindowListCopyWindowInfo(.optionIncludingWindow, windowID) as? [[String: Any]],
           let pid = rows.first?[kCGWindowOwnerPID as String] as? pid_t,
           let app = matches.first(where: { $0.processIdentifier == pid }) { return app }
        throw Problem("Multiple matching apps. Use desktop_state and specify window_id.")
    }

    func auxiliaryWindow(root: AXUIElement, id: CGWindowID) -> AXUIElement? {
        let all = GlideAccessibility.attribute(root, kAXWindowsAttribute) as? [AXUIElement]
        return all?.first { element in
            GlideAccessibility.windowID(for: element) == id &&
            GlideAccessibility.attribute(element, kAXRoleAttribute) as? String == "AXWindow" &&
            GlideAccessibility.attribute(element, kAXMinimizedAttribute) as? Bool != true
        }
    }

    func listAXWindows(for app: NSRunningApplication) -> (root: AXUIElement, windows: [AXUIElement]) {
        let root = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(root, 0.25)
        if let standard = try? documentWindows(root), !standard.isEmpty {
            return (root, standard)
        }
        let raw = (GlideAccessibility.attribute(root, kAXWindowsAttribute) as? [AXUIElement]) ?? []
        let filtered = raw.filter { w in
            guard let bounds = GlideAccessibility.bounds(of: w) else { return false }
            return bounds.width >= 60 && bounds.height >= 40
        }
        return (root, filtered)
    }

    func resolveWindow(_ ticket: GlideInterruption.Ticket, app appName: String, windowID: CGWindowID?, title: String?) async throws -> ResolvedWindow {
        let app = try findRunningApp(named: appName, windowID: windowID)
        try checkAccess(ticket)
        var (root, windows) = listAXWindows(for: app)
        // A sheet has a WindowServer ID but often isn't in AXWindows.
        // Resolve it only through its own live parent chain, keeping frame
        // coordinates and document verification tied to the host window.
        var windowID = windowID
        if let requested = windowID, requested != 0,
           let raw = GlideAccessibility.attribute(root, kAXFocusedWindowAttribute),
           CFGetTypeID(raw) == AXUIElementGetTypeID() {
            var node = raw as! AXUIElement
            if GlideAccessibility.attribute(node, kAXRoleAttribute) as? String == "AXSheet",
               GlideAccessibility.windowID(for: node) == requested {
                for _ in 0..<12 {
                    guard let parent = GlideAccessibility.attribute(node, kAXParentAttribute),
                          CFGetTypeID(parent) == AXUIElementGetTypeID() else { break }
                    node = parent as! AXUIElement
                    if windows.contains(where: { CFEqual(node, $0) }),
                       let ownerID = GlideAccessibility.windowID(for: node), ownerID != 0 {
                        windowID = ownerID
                        break
                    }
                }
            }
        }
        // Document enumeration can omit floating panels. Only resolve one
        // when its exact native ID was requested from this application.
        if let id = windowID, id != 0,
           !windows.contains(where: { GlideAccessibility.windowID(for: $0) == id }),
           let panel = auxiliaryWindow(root: root, id: id) {
            windows.append(panel)
        }
        // A busy app may still have a visible window while AX returns nothing.
        // Retry discovery only. Never replay input or relax the requested target.
        if windows.isEmpty || windowID.map({ id in !windows.contains { GlideAccessibility.windowID(for: $0) == id } }) == true {
            let rows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], 0) as? [[String: Any]] ?? []
            let visible = rows.contains { row in
                row[kCGWindowOwnerPID as String] as? pid_t == app.processIdentifier &&
                row[kCGWindowLayer as String] as? Int == 0 &&
                (windowID == nil || row[kCGWindowNumber as String] as? CGWindowID == windowID)
            }
            if visible {
                for delay in [120, 320] {
                    try await Task.sleep(for: .milliseconds(delay))
                    try checkAccess(ticket)
                    guard !app.isTerminated else { throw Problem("The app closed. Inspect the desktop again.") }
                    (root, windows) = listAXWindows(for: app)
                    if windows.contains(where: { windowID == nil || GlideAccessibility.windowID(for: $0) == windowID }) { break }
                }
                if windows.isEmpty {
                    throw Problem("The window is visible but busy. Reopen or activate the existing app and observe again before continuing. Do not repeat previous edits.")
                }
            }
        }
        guard !windows.isEmpty else {
            throw Problem("\(app.localizedName ?? appName) has no open window. Use open_app or File > New.")
        }

        var chosen: AXUIElement?
        if let windowID {
            chosen = windows.first { GlideAccessibility.windowID(for: $0) == windowID }
            guard chosen != nil else { throw Problem("Window closed or changed. Inspect again.") }
        }
        if chosen == nil, let title, !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let clean = title.trimmingCharacters(in: .whitespacesAndNewlines)
            let exact = windows.filter { DesktopWindow.name($0)?.caseInsensitiveCompare(clean) == .orderedSame }
            if exact.count == 1 {
                chosen = exact[0]
            } else {
                let contains = windows.filter { DesktopWindow.name($0)?.localizedCaseInsensitiveContains(clean) == true }
                if contains.count == 1 { chosen = contains[0] }
                else { throw Problem("Window title missing or ambiguous. Specify window_id.") }
            }
        }
        if chosen == nil {
            chosen = GlideAccessibility.focusedWindow(in: root, among: windows) ?? windows.first
        }

        guard let target = chosen else {
            throw Problem("Could not locate a window in \(app.localizedName ?? appName).")
        }
        let resolvedTitle = DesktopWindow.name(target) ?? ""
        let bounds = GlideAccessibility.bounds(of: target) ?? .zero
        let wid = GlideAccessibility.windowID(for: target) ?? lookupCGWindowID(pid: app.processIdentifier, bounds: bounds) ?? 0
        guard bounds.width > 1, bounds.height > 1 else {
            throw Problem("Window \"\(resolvedTitle)\" in \(app.localizedName ?? appName) is minimized or has zero size.")
        }
        return ResolvedWindow(app: app, root: root, window: target, windowID: wid, title: resolvedTitle, bounds: bounds)
    }

    private func lookupCGWindowID(pid: pid_t, bounds: CGRect) -> CGWindowID? {
        guard let rows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], 0) as? [[String: Any]] else {
            return nil
        }
        for row in rows {
            guard row[kCGWindowOwnerPID as String] as? pid_t == pid,
                  (row[kCGWindowLayer as String] as? Int) == 0,
                  let dict = row[kCGWindowBounds as String] as? NSDictionary,
                  let r = CGRect(dictionaryRepresentation: dict),
                  abs(r.minX - bounds.minX) <= 2 && abs(r.minY - bounds.minY) <= 2 &&
                  abs(r.width - bounds.width) <= 2 && abs(r.height - bounds.height) <= 2,
                  let id = row[kCGWindowNumber as String] as? CGWindowID else { continue }
            return id
        }
        return nil
    }

    private func isTopmostOverlappingWindow(_ resolved: ResolvedWindow) -> Bool {
        let selfPID = getpid()
        guard let rows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], 0) as? [[String: Any]] else {
            return true
        }
        let probe = resolved.bounds.insetBy(dx: min(20, resolved.bounds.width * 0.1),
                                            dy: min(20, resolved.bounds.height * 0.1))
        for row in rows {
            guard let id = row[kCGWindowNumber as String] as? CGWindowID,
                  let pid = row[kCGWindowOwnerPID as String] as? pid_t,
                  pid != selfPID,
                  (row[kCGWindowLayer as String] as? Int) == 0,
                  (row[kCGWindowAlpha as String] as? CGFloat ?? 0) > 0,
                  let dict = row[kCGWindowBounds as String] as? NSDictionary,
                  let r = CGRect(dictionaryRepresentation: dict),
                  r.intersects(probe) else { continue }
            return pid == resolved.app.processIdentifier && (resolved.windowID == 0 || id == resolved.windowID)
        }
        return false
    }

    func activateAndRaise(_ resolved: ResolvedWindow, ticket: GlideInterruption.Ticket) async throws -> ResolvedWindow {
        try checkAccess(ticket)
        let app = resolved.app
        if app.isHidden { _ = app.unhide() }
        if GlideAccessibility.attribute(resolved.window, kAXMinimizedAttribute) as? Bool == true {
            AXUIElementSetAttributeValue(resolved.window, kAXMinimizedAttribute as CFString, kCFBooleanFalse)
        }

        let frontmostNow = NSWorkspace.shared.frontmostApplication?.processIdentifier == app.processIdentifier
        // Raising a document behind its active sheet can dismiss transient
        // controls and makes the parent fail every topmost-window poll.
        let modal = app.isActive && frontmostNow ? focusedSheet(resolved) : nil
        let alreadyFront = modal.map(isDocumentPanel) == true || resolved.inlineNameField != nil ||
            (app.isActive && frontmostNow && resolved.hasKeyboardFocus && isTopmostOverlappingWindow(resolved))
        if !alreadyFront {
            // Try direct activation + AXFrontmost + AXRaise first, falling back to NSWorkspace.openApplication.
            _ = app.activate()
            AXUIElementSetAttributeValue(resolved.root, kAXFrontmostAttribute as CFString, kCFBooleanTrue)
            AXUIElementSetAttributeValue(resolved.window, kAXMainAttribute as CFString, kCFBooleanTrue)
            AXUIElementPerformAction(resolved.window, kAXRaiseAction as CFString)

            let deadline = ContinuousClock.now.advanced(by: .milliseconds(300))
            while ContinuousClock.now < deadline {
                try checkAccess(ticket)
                if app.isActive && resolved.hasKeyboardFocus && isTopmostOverlappingWindow(resolved) {
                    break
                }
                try await Task.sleep(for: .milliseconds(25))
            }

            if (!app.isActive || !isTopmostOverlappingWindow(resolved)), let url = app.bundleURL {
                let cfg = NSWorkspace.OpenConfiguration()
                cfg.activates = true
                _ = try? await NSWorkspace.shared.openApplication(at: url, configuration: cfg)
                let fallbackDeadline = ContinuousClock.now.advanced(by: .milliseconds(450))
                while ContinuousClock.now < fallbackDeadline {
                    try checkAccess(ticket)
                    AXUIElementSetAttributeValue(resolved.root, kAXFrontmostAttribute as CFString, kCFBooleanTrue)
                    AXUIElementSetAttributeValue(resolved.window, kAXMainAttribute as CFString, kCFBooleanTrue)
                    AXUIElementPerformAction(resolved.window, kAXRaiseAction as CFString)
                    if app.isActive && isTopmostOverlappingWindow(resolved) { break }
                    try await Task.sleep(for: .milliseconds(35))
                }
                // Final LaunchServices foreground fallback when cooperative activation left another layer-0 window above.
                if !isTopmostOverlappingWindow(resolved) {
                    let proc = Process()
                    proc.executableURL = URL(fileURLWithPath: "/usr/bin/open")
                    proc.arguments = ["-a", url.path]
                    try? proc.run()
                    proc.waitUntilExit()
                    let lsDeadline = ContinuousClock.now.advanced(by: .milliseconds(500))
                    while ContinuousClock.now < lsDeadline {
                        try checkAccess(ticket)
                        AXUIElementSetAttributeValue(resolved.root, kAXFrontmostAttribute as CFString, kCFBooleanTrue)
                        AXUIElementSetAttributeValue(resolved.window, kAXMainAttribute as CFString, kCFBooleanTrue)
                        AXUIElementPerformAction(resolved.window, kAXRaiseAction as CFString)
                        if isTopmostOverlappingWindow(resolved) { break }
                        try await Task.sleep(for: .milliseconds(35))
                    }
                }
            }
            // Brief settle for WindowServer z-order & focus notifications.
            try await Task.sleep(for: .milliseconds(60))
        }

        // Re-read fresh bounds & title after raising.
        let freshTitle = DesktopWindow.name(resolved.window) ?? resolved.title
        let freshBounds = GlideAccessibility.bounds(of: resolved.window) ?? resolved.bounds
        let freshID = GlideAccessibility.windowID(for: resolved.window) ?? resolved.windowID
        return ResolvedWindow(
            app: app, root: resolved.root, window: resolved.window,
            windowID: freshID, title: freshTitle, bounds: freshBounds
        )
    }

    // MARK: - Tool Handlers

    private func interruptedReceipt(_ id: String, _ progress: String) -> GlideToolResult {
        GlideToolResult(callID: id, output: progress +
            "\nInterrupted before verification finished. Inspect live state before repeating any input.",
            isError: true, interrupted: true)
    }

    private func handleOpenApp(_ args: OpenAppArgs, callID: String, ticket: GlideInterruption.Ticket) async throws -> GlideToolResult {
        guard try await approvalCheck("Open " + args.app + (args.url.map { " — " + $0 } ?? "")) else { throw CancellationError() }
        try checkAccess(ticket)
        onStatus("Opening \(args.app)", "Launching or focusing \(args.app).")
        let appName = args.app.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !appName.isEmpty else {
            return GlideToolResult(callID: callID, output: "Missing app name.", isError: true)
        }

        let destination: URL?
        if let raw = args.url, !raw.isEmpty {
            if let web = URL(string: raw), let scheme = web.scheme?.lowercased(),
               ["http", "https"].contains(scheme), web.host?.isEmpty == false {
                destination = web
            } else if let file = pathGrant.namedDocument(raw) {
                destination = file
            } else {
                throw Problem("No open dispatched. Expected a web URL or an unchanged document named in the request.")
            }
        } else {
            destination = nil
        }

        var dispatch: String?
        do {
            var running = try? findRunningApp(named: appName)
            if running == nil {
                guard let url = try AutoTarget().installed(appName) else {
                    throw Problem("Could not find an installed app named \"\(appName)\".")
                }
                guard let bundle = Bundle(url: url)?.bundleIdentifier,
                      !Self.excludedBundles.contains(bundle), bundle != Bundle.main.bundleIdentifier else {
                    throw Problem("Glide cannot open or control \(appName).")
                }
                let cfg = NSWorkspace.OpenConfiguration()
                cfg.activates = true
                dispatch = "Requested launch of \(appName). Launch status unknown."
                running = try await NSWorkspace.shared.openApplication(at: url, configuration: cfg)
                dispatch = "Dispatched launch of \(appName)."
                // Wait up to 2.5s for first window to appear.
                let deadline = ContinuousClock.now.advanced(by: .seconds(2.5))
                while ContinuousClock.now < deadline {
                    try checkAccess(ticket)
                    if let r = running, !listAXWindows(for: r).windows.isEmpty { break }
                    try await Task.sleep(for: .milliseconds(100))
                }
            }

            try checkAccess(ticket)
            guard let opened = running, Self.eligible(opened) else { throw Problem("App outside sharing scope.") }
            var documentWindow: CGWindowID?
            if let targetURL = destination {
                guard let appURL = opened.bundleURL else { throw Problem("The target app has no bundle URL.") }
                if targetURL.isFileURL {
                    // A read grant never authorizes running code or choosing an
                    // arbitrary interpreter as a handler.
                    guard let type = try targetURL.resourceValues(forKeys: [.contentTypeKey]).contentType,
                          type.conforms(to: .content), !type.conforms(to: .script), !type.conforms(to: .executable),
                          NSWorkspace.shared.urlsForApplications(toOpen: targetURL).contains(where: {
                              $0.standardizedFileURL == appURL.standardizedFileURL
                          }), pathGrant.namedDocument(targetURL.path) == targetURL else {
                        throw Problem("No document open dispatched. Check the input identity and its registered apps.")
                    }
                }
                let cfg = NSWorkspace.OpenConfiguration()
                cfg.activates = true
                try checkAccess(ticket)
                dispatch = "Requested open in \(appName). Dispatch status unknown."
                let receiver = try await NSWorkspace.shared.open([targetURL], withApplicationAt: appURL, configuration: cfg)
                dispatch = "Dispatched open in \(appName)."
                if targetURL.isFileURL {
                    guard receiver.processIdentifier == opened.processIdentifier else {
                        throw Problem("A different process received the document.")
                    }
                    // Loading may leave the previous document frontmost for a while.
                    let deadline = ContinuousClock.now.advanced(by: .seconds(2))
                    repeat {
                        try checkAccess(ticket)
                        let (_, windows) = listAXWindows(for: opened)
                        if let match = windows.first(where: { documentURL(window: $0) == targetURL }),
                           let id = GlideAccessibility.windowID(for: match), id != 0 {
                            documentWindow = id
                            break
                        }
                        try await Task.sleep(for: .milliseconds(100))
                    } while ContinuousClock.now < deadline
                    guard documentWindow != nil else { throw Problem("The requested document window is not yet confirmed.") }
                } else {
                    try await Task.sleep(for: .milliseconds(350))
                }
            }

            let resolved = try await resolveWindow(ticket, app: appName, windowID: documentWindow, title: args.title)
            if dispatch == nil { dispatch = "Requested activation of \(appName)." }
            let active = try await activateAndRaise(resolved, ticket: ticket)
            if let file = destination, file.isFileURL {
                guard documentURL(active) == file, pathGrant.allowsRead(file) else {
                    throw Problem("The document changed during activation.")
                }
            }
            return try await buildObservationResult(
                callID: callID,
                resolved: active,
                prefix: "Focused \(active.app.localizedName ?? appName) — \"\(active.title)\".",
                wantImage: true,
                wantText: true,
                ticket: ticket
            )
        } catch is CancellationError {
            guard let dispatch else { throw CancellationError() }
            return interruptedReceipt(callID, dispatch)
        } catch {
            guard let dispatch else { throw error }
            return GlideToolResult(callID: callID, output: dispatch +
                " Could not confirm the result: " + error.localizedDescription +
                " Inspect current windows before repeating.", isError: true)
        }
    }

    private func resolveObservation(_ ticket: GlideInterruption.Ticket, app: String,
                                    windowID: CGWindowID?, title: String?) async throws -> ResolvedWindow {
        do {
            // Zero is an absent ID, never a real window. Only fall back to
            // title matching on reads, and never ignore a stale positive ID.
            let id = windowID == 0 && title?.isEmpty == false ? nil : windowID
            return try await resolveWindow(ticket, app: app, windowID: id, title: title)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            try checkAccess(ticket)
            guard coverage.failedLookup(title) else { throw error }
            throw SourceObservationFailure("Source lookup failed. A missing window does not mean the item is unavailable. Return to the source list, open or preview the named item and inspect its newly focused window by ID. Do not repeat a completed edit.")
        }
    }

    private func handleObserveWindow(_ args: ObserveWindowArgs, callID: String, ticket: GlideInterruption.Ticket) async throws -> GlideToolResult {
        onStatus("Observing \(args.app)", "Reading current view of \(args.app).")
        var resolved = try await resolveObservation(ticket, app: args.app, windowID: args.window_id, title: args.title)
        if !coverage.reconcile(window: resolved.windowID, requested: args.title, live: resolved.title) {
            throw SourceObservationFailure("Window \(resolved.windowID) still shows the earlier source. Changing the requested title does not switch documents. Return to the original list, open the missing item, then inspect the newly focused window and verify its contents.")
        }
        if args.activate == true {
            resolved = try await activateAndRaise(resolved, ticket: ticket)
        }
        return try await buildObservationResult(
            callID: callID,
            resolved: resolved,
            prefix: nil,
            wantImage: args.include_image ?? true,
            wantText: args.include_text ?? true,
            ticket: ticket
        )
    }

    private func handleReadDocument(_ args: ReadDocumentArgs, callID: String, ticket: GlideInterruption.Ticket) async throws -> GlideToolResult {
        onStatus("Reading \(args.app)", "Reading text from \(args.app).")
        let resolved = try await resolveObservation(ticket, app: args.app, windowID: args.window_id, title: args.title)
        if !coverage.reconcile(window: resolved.windowID, requested: args.title, live: resolved.title) {
            throw SourceObservationFailure("Window \(resolved.windowID) still shows the earlier source. Changing the requested title does not switch documents. Return to the original list, open the missing item, then inspect the newly focused window and verify its contents.")
        }
        let textDump = extractAXSummary(for: resolved, frameTransform: nil, maxTextChars: 8000, includeControls: false, timeBudgetMS: 500)
        try checkAccess(ticket)
        var effect: GlideEffectReceipt?
        var facts: [GlideFactualReceipt] = [.readback(window: resolved.windowID, characters: textDump.count)]
        recordContent(resolved, text: textDump, image: false)
        followDocument(resolved, text: textDump, callID: callID, ticket: ticket)
        let copy = copyObservation(resolved).map { $0 + "\n" } ?? ""
        if let document = documentURL(resolved),
           case let .verified(id) = saveReceipt(for: resolved, document: document, expectingText: true) {
            effect = .verified(target: id)
            facts.append(.saved(window: resolved.windowID, identity: try? GlideFileDelivery(createdFile: document).fileIdentity))
        }
        let continuity = targetContinuityStatus(for: resolved).map { $0 + "\n" } ?? ""
        return GlideToolResult(
            callID: callID,
            output: "Application: \(resolved.app.localizedName ?? args.app)\nWindow: \"\(resolved.title)\" (id=\(resolved.windowID))\n" + folderEvidence(resolved) + sourceContext(resolved) + continuity + copy + textDump, effect: effect, facts: facts
        )
    }

    // MARK: - Action Execution (Self-Healing + Safe)

    func focusedSheet(_ target: ResolvedWindow) -> AXUIElement? {
        guard let focused = GlideAccessibility.attribute(target.root, kAXFocusedWindowAttribute),
              let children = GlideAccessibility.attribute(target.window, kAXChildrenAttribute) as? [AXUIElement]
        else { return nil }
        // Follow the actual focus chain through nested panels before falling
        // back to the first attached sheet. A sibling window never qualifies.
        if let active = GlideAccessibility.focusedPanel(in:target.root,document:target.window) {
            return active.sheet
        }
        if CFEqual(focused, target.window), isDocumentPanel(target.window) { return target.window }
        // An attached modal takes priority over any toolbar metadata.
        if let panel = children.first(where: {
            isDocumentPanel($0) && (CFEqual(focused, $0) || CFEqual(focused, target.window))
        }) { return panel }

        // NSDocument can leave a rename popover in the toolbar accessibility
        // tree after focus moves back to the document. Only follow live focus.
        guard let raw = GlideAccessibility.attribute(target.root, kAXFocusedUIElementAttribute),
              CFGetTypeID(raw) == AXUIElementGetTypeID() else { return nil }
        var node = raw as! AXUIElement
        var popover: AXUIElement?
        for _ in 0..<16 {
            if CFEqual(node, target.window) { return popover }
            if GlideAccessibility.attribute(node, kAXRoleAttribute) as? String == "AXPopover" {
                popover = node
            }
            guard let parent = GlideAccessibility.attribute(node, kAXParentAttribute),
                  CFGetTypeID(parent) == AXUIElementGetTypeID() else { break }
            node = parent as! AXUIElement
        }
        return nil
    }

    func sheetControls(_ sheet: AXUIElement) -> (items: [AXUIElement], complete: Bool) {
        var nodes = [sheet]
        var controls: [AXUIElement] = []
        var index = 0
        while index < nodes.count && nodes.count <= 128 {
            let node = nodes[index]
            index += 1
            let role = GlideAccessibility.attribute(node, kAXRoleAttribute) as? String ?? ""
            // Search the dialog chrome, not file rows or embedded content.
            // A large folder can otherwise exhaust the scan even after the
            // button is found, preventing the uniqueness check from finishing.
            if ["AXBrowser", "AXOutline", "AXTable", "AXList", "AXScrollArea", "AXWebArea", "AXTextArea"].contains(role) {
                continue
            }
            if ["AXButton", "AXPopUpButton", "AXMenuItem"].contains(role),
               GlideAccessibility.attribute(node, kAXEnabledAttribute) as? Bool != false {
                controls.append(node)
            }
            nodes += GlideAccessibility.attribute(node, kAXChildrenAttribute) as? [AXUIElement] ?? []
        }
        return (controls, index == nodes.count)
    }

    private func pressSheetControl(_ label: String, sheet: AXUIElement, ticket: GlideInterruption.Ticket, progress: inout GlideActionProgress, onBegin: () -> Void) throws -> Bool {
        let controls = sheetControls(sheet)
        let buttons = controls.items.filter { node in
            GlideAccessibility.attribute(node, kAXTitleAttribute) as? String == label ||
                (GlideAccessibility.attribute(node, kAXRoleAttribute) as? String == "AXPopUpButton" &&
                 GlideAccessibility.attribute(node, kAXValueAttribute) as? String == label)
        }
        guard controls.complete, buttons.count == 1 else { return false }
        var result = AXError.failure
        try checkAccess(ticket)
        progress.begin()
        onBegin()
        try ticket.post { result = AXUIElementPerformAction(buttons[0], kAXPressAction as CFString) }
        guard result == .success else { throw Problem("Sheet did not confirm the press. Inspect before retrying.") }
        return true
    }

    private func handlePerformActions(_ args: PerformActionsArgs, callID: String, ticket: GlideInterruption.Ticket) async throws -> GlideToolResult {
        guard (1...40).contains(args.actions.count) else {
            return GlideToolResult(callID: callID, output: "Provide between one and forty actions.", isError: true)
        }

        for action in args.actions {
            switch action.type {
            case "click":
                guard action.x != nil, action.y != nil, action.label == nil else {
                    throw Problem("click requires x and y only as its target.")
                }
            case "click_label":
                guard action.x == nil, action.y == nil,
                      action.label?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false else {
                    throw Problem("click_label requires a nonblank label without coordinates.")
                }
            default: break
            }
        }

        // Wait briefly if the user is actively moving/typing right now.
        try await yieldToPhysicalUser(ticket: ticket)

        // Check approval if user is in Ask / Custom mode.
        let summary = "\(args.app): " + args.actions.map(describeAction).joined(separator: " → ")
        guard try await approvalCheck(summary) else {
            pendingQuestion = "You declined this action. What would you like to do instead?"
            return GlideToolResult(callID: callID, output: "User declined action batch.", isError: true)
        }

        if args.actions.contains(where: { $0.type == "type" || $0.requestsSave }) || !args.source_window_ids.isEmpty {
            try checkSources(args.source_window_ids)
        }
        // Resolve and automatically activate + raise the target window!
        var target = try await resolveWindow(ticket, app: args.app, windowID: args.window_id, title: args.title)
        // Shared predispatch gate: when a fully grounded, authorized direct
        // delivery route already exists for this Finder source folder, refuse
        // speculative mutating/navigation Finder UI commands before posting any
        // events. Read-only actions, dismissal, and unrelated apps pass cleanly.
        if !modelOwnedCompletion, let route = groundedDeliveryRoute(for: target),
           args.actions.contains(where: {
               GlideFileDelivery.blocksSpeculativeFinderMutation(
                   actionType: $0.type,
                   key: $0.key,
                   modifiers: $0.modifiers,
                   menuPath: $0.path,
                   route: route
               )
           }) {
            throw Problem(route.guidance)
        }
        let transform = args.frame_id.flatMap { frames[$0] }
        let needsCoordinates = args.actions.contains { ["click", "move", "drag", "scroll"].contains($0.type) }
        let slot = observation(for: target)
        let expired = args.frame_id != nil && transform == nil
        if needsCoordinates && (slot?.changed == true || expired) {
            // An unknown frame alone cannot identify an authorized surface.
            guard !expired || args.window_id == target.windowID || slot?.changed == true else {
                throw Problem("Expired frame. Observe again.")
            }
            retireObservation(for: target)
            let fresh = try await buildObservationResult(callID: callID, resolved: target,
                prefix: "Window content changed or frame expired. No actions dispatched.",
                wantImage: true, wantText: true, ticket: ticket)
            return GlideToolResult(callID: callID, output: fresh.output, images: fresh.images,
                requiresReplan: true, skipped: true)
        }
        if expired && args.window_id == nil {
            throw Problem("Invalid frame. Specify a live window_id and omit frame_id for keyboard input.")
        }
        if let transform {
            guard transform.pid == target.app.processIdentifier,
                  (transform.windowID == 0 || target.windowID == 0 || transform.windowID == target.windowID) else {
                return GlideToolResult(
                    callID: callID,
                    output: "frame_id \(transform.id) does not match the resolved window in \(args.app). Observe the window again.",
                    isError: true
                )
            }
            if abs(transform.bounds.width - target.bounds.width) > 16 ||
               abs(transform.bounds.height - target.bounds.height) > 16 {
                retireObservation(for: target)
                frames.invalidate(pid: target.app.processIdentifier, windowID: target.windowID)
                let fresh = try await buildObservationResult(callID: callID, resolved: target,
                    prefix: "Window resized. No actions dispatched.",
                    wantImage: true, wantText: true, ticket: ticket)
                return GlideToolResult(callID: callID, output: fresh.output, images: fresh.images,
                    requiresReplan: true, skipped: true)
            }
        }

        captureGeneration.retire()
        retireObservation(for: target)
        // Keep the validated transform local to this batch. Activation, input
        // or cancellation can change content without changing window geometry.
        frames.invalidate(pid: target.app.processIdentifier, windowID: target.windowID)
        let beforeActivation = documentURL(target)
        target = try await activateAndRaise(target, ticket: ticket)
        guard beforeActivation == documentURL(target),
              transform == nil || transform?.document == beforeActivation else {
            throw Problem("The active document changed. Observe the requested document before acting.")
        }

        // Temporarily make Glide's own floating panels pass-through / hidden if any overlap target.
        let restoreGlidePanels = hideOverlappingGlidePanels(target.bounds)
        var heldMouse: CGEvent?
        var heldModifiers: [CGEvent] = []

        func releaseAll() {
            if let up = heldMouse {
                heldMouse = nil
                up.timestamp = DispatchTime.now().uptimeNanoseconds
                postEvent(up, to: target.app.processIdentifier)
            }
            while let up = heldModifiers.popLast() {
                up.timestamp = DispatchTime.now().uptimeNanoseconds
                postEvent(up, to: target.app.processIdentifier)
            }
            pointer.hide()
            restoreGlidePanels()
        }
        defer { releaseAll() }

        let scope = "\(target.app.processIdentifier):\(target.windowID)"
        var recovery: GlideInputRecovery?
        let browsingFolder = target.app.bundleIdentifier == "com.apple.finder" ? documentURL(target) : nil
        let wasEditedBefore = (GlideAccessibility.editedState(of: target.window)) == true
        let beforeChecksum = beforeActivation.flatMap { GlideFileDelivery.fileChecksum($0) }
        rememberEditor(target)
        var settledEdit: (AXUIElement, GlideTextMutation)?
        // A click elsewhere may leave an inline editor active. Keep evidence
        // only until the next input, even when a batch contains a wait.
        var previousEditor: (field: AXUIElement, frame: CGRect)?
        func entryField() -> AXUIElement? {
            guard target.hasKeyboardFocus, target.app.isActive,
                  let raw = GlideAccessibility.attribute(target.root, kAXFocusedUIElementAttribute),
                  CFGetTypeID(raw) == AXUIElementGetTypeID() else { return nil }
            let field = raw as! AXUIElement
            guard GlideAccessibility.attribute(field, kAXRoleAttribute) as? String == "AXTextField",
                  GlideAccessibility.attribute(field, kAXSubroleAttribute) as? String != "AXSecureTextField",
                  GlideAccessibility.attribute(field, kAXFocusedAttribute) as? Bool == true,
                  let window = GlideAccessibility.attribute(field, kAXWindowAttribute),
                  CFEqual(window, target.window) else { return nil }
            return field
        }
        var pendingVisualEffect = false
        var unconfirmedShortcut: String?
        var ranNonKeyEdit = false
        var savedDocument: URL?
        var beforeSaveID: GlideFileDelivery.FileIdentity?
        var receipts: [String] = []
        var facts = [GlideFactualReceipt]()
        var typed = [TypingHistory.Entry]()
        var uncheckedTyping: String {
            typed.map { "\n" + $0.report(in: nil) }.joined()
        }
        var failedError: String?
        var progress = GlideActionProgress(total: args.actions.count)

        func recordSettledEdit() {
            guard let (field, mutation) = settledEdit else { return }
            settledEdit = nil
            if documentURL(target) == beforeActivation, let live = focusedEditor(target), CFEqual(field, live),
               mutation.outcome(after: GlideAccessibility.attribute(live, kAXValueAttribute) as? String) == .applied {
                receipts.append("Editor content matches the replacement of the observed selection.")
            } else {
                pendingVisualEffect = true
                receipts.append("Replacement unconfirmed. Input may have taken effect. Check current state before repeating.")
            }
        }

        // Resolve later coordinate clicks in the original layout. A previous
        // click or scroll can put another row under the same point.
        var batchRows: [Int: RowHit] = [:]
        if target.hasKeyboardFocus, focusedSheet(target) == nil {
            for (i, next) in args.actions.enumerated().dropFirst() where next.type == "click" {
                guard let x = next.x, let y = next.y, x.isFinite, y.isFinite,
                      let point = try? mapPoint(x: x, y: y, target: target, transform: transform) else { continue }
                batchRows[i] = rowHit(point, in: target)
            }
        }
        for (index, action) in args.actions.enumerated() {
            traceAction("requested", action, index, callID, target)
            do {
                try checkAccess(ticket)
                try await yieldToPhysicalUser(ticket: ticket)

                try checkAccess(ticket)
                // A successful Open can move focus while a batch is settling.
                // A wait sends no input. Revalidate every subsequent action.
                if action.type == "wait" {
                    progress.begin()
                    traceAction("begin", action, index, callID, target)
                    try await executeOneAction(action, target: target, transform: transform,
                        selectingCopy: false, ticket: ticket, heldMouse: &heldMouse, heldModifiers: &heldModifiers)
                    progress.returned()
                    traceAction("returned", action, index, callID, target)
                    receipts.append("\(index + 1). \(describeAction(action)): ok")
                    continue
                }
                if action.type == "type", let prior = previousEditor {
                    let deadline = ContinuousClock.now.advanced(by: .milliseconds(240))
                    while let current = entryField(), CFEqual(current, prior.field),
                          GlideAccessibility.bounds(of: current) == prior.frame {
                        try checkAccess(ticket)
                        if ContinuousClock.now >= deadline {
                            throw Problem("Click outside the active AXTextField left keyboard focus in the same field at \(prior.frame). No text sent.")
                        }
                        try await Task.sleep(for: .milliseconds(20))
                    }
                }
                previousEditor = nil
                try checkAccess(ticket)
                let sheet = focusedSheet(target)
                guard target.app.isActive else { throw Problem("The target app lost focus. No input sent.") }
                if sheet == nil, action.type == "type", !target.hasKeyboardFocus,
                   let focus = GlideAccessibility.attribute(target.root, kAXFocusedWindowAttribute),
                   CFGetTypeID(focus) == AXUIElementGetTypeID(),
                   GlideAccessibility.windowID(for: focus as! AXUIElement) == target.windowID {
                    // Some controls replace the AX object during inline editing.
                    // Wait for continuity; never redirect typing to a new surface.
                    try await Task.sleep(for: .milliseconds(90))
                    try checkAccess(ticket)
                    guard target.app.isActive, focusedSheet(target) == nil else {
                        throw InputBarrier(feedback: "Focus changed. Inspect the new surface before typing.")
                    }
                }
                let inlineInput = action.type == "type" || (action.type == "key" &&
                    (action.modifiers ?? []).isEmpty && ["return", "enter", "escape", "esc"].contains(action.key?.lowercased() ?? ""))
                guard sheet != nil || target.hasKeyboardFocus || (inlineInput && target.inlineNameField != nil),
                      GlideAccessibility.windowID(for: target.window) == target.windowID else {
                    throw InputBarrier(feedback: "The original window lost focus before the next input. Inspect the active window or dialog in desktop_state. Continue the remaining work there only if it belongs to this task.")
                }
                if sheet == nil && documentURL(target) != beforeActivation {
                    throw Problem("Document changed inside this batch. Check the current document before continuing.")
                }
                let selectingCopy = sheet == nil && args.actions.count == 1 &&
                    ["click", "click_label"].contains(action.type) &&
                    (action.button ?? "left") == "left" && (action.clicks ?? 1) == 1 &&
                    (action.modifiers ?? []).isEmpty &&
                    branches[target.app.processIdentifier]?.window == target.windowID &&
                    beforeActivation != nil && beforeActivation == branches[target.app.processIdentifier]?.original
                if !selectingCopy {
                    try checkDocument(target, action: action, sheet: sheet)
                }
                if let sheet, action.type == "click_label", let label = action.label,
                   (action.clicks ?? 1) == 1, (action.button ?? "left") == "left",
                   try pressSheetControl(label, sheet: sheet, ticket: ticket, progress: &progress,
                                         onBegin: { traceAction("begin", action, index, callID, target) }) {
                    progress.returned()
                    traceAction("returned", action, index, callID, target)
                    receipts.append("Pressed sheet control.")
                    continue
                }
                // Re-read live window bounds in case the window moved between steps.
                if let liveBounds = GlideAccessibility.bounds(of: target.window), liveBounds.width > 1, liveBounds.height > 1 {
                    target = ResolvedWindow(
                        app: target.app, root: target.root, window: target.window,
                        windowID: GlideAccessibility.windowID(for: target.window) ?? target.windowID,
                        title: DesktopWindow.name(target.window) ?? target.title,
                        bounds: liveBounds
                    )
                }

                if action.requestsSave || action.type == "type", sheet == nil, let doc = beforeActivation,
                   let original = documentLedger.originalConflict(for: doc),
                   !pathGrant.namesOutput(doc), !pathGrant.allowsRead(doc) {
                    throw Problem("This window points to \(doc.path), not the original document (\(original.path)). Open and edit the original file in place instead of a separate copy.")
                }
                if action.requestsSave, sheet == nil, let document = beforeActivation {
                    let previous = args.actions.prefix(index).last
                    if previous?.type == "type", let inserted = previous?.text, !inserted.isEmpty {
                        try await awaitEditorCommit(inserted, in: target, document: document, ticket: ticket)
                    }
                    savedDocument = document
                    beforeSaveID = copyBaselines.count == 0 ? nil : try? GlideFileDelivery(createdFile: document).fileIdentity
                }
                if action.branchesDocument, let original = beforeActivation {
                    let others = listAXWindows(for: target.app).windows.filter { !CFEqual($0, target.window) }
                    let identities = Set(others.compactMap { win -> GlideFileDelivery.FileIdentity? in
                        guard let doc = documentURL(window: win) else { return nil }
                        return try? GlideFileDelivery(createdFile: doc).fileIdentity
                    })
                    let ids = Set(others.compactMap { GlideAccessibility.windowID(for: $0) })
                    try checkAccess(ticket)
                    guard target.hasKeyboardFocus, documentURL(target) == original else {
                        throw Problem("Document changed before copying. Inspect again.")
                    }
                    evidence.protect(original)
                    branches[target.app.processIdentifier] = Branch(original: original, name: original.lastPathComponent,
                        window: target.windowID, title: target.title, otherIdentities: identities, otherWindows: ids)
                }
                let editDocument = action.type == "type" && sheet == nil && focusedEditor(target) != nil
                    ? documentURL(target) : nil
                let label = describeAction(action)
                onStatus("Working in \(target.app.localizedName ?? args.app)", activityDescription(action))

                let endingInlineEdit = action.type == "key" && inlineInput && target.inlineNameField != nil
                let snapshot = archiveSnapshot(target, action: action)
                var edit: (AXUIElement, GlideTextMutation)?
                if action.type == "type", sheet == nil, let input = action.text,
                   input.utf8.count <= 1_048_576, let field = focusedEditor(target),
                   let range = editorSelection(field),
                   let value = GlideAccessibility.attribute(field, kAXValueAttribute) as? String,
                   value.utf8.count <= 1_048_576,
                   let mutation = GlideTextMutation(before: value, selection: range, input: input) {
                    edit = (field, mutation)
                    rememberEditor(target, value: value)
                }
                let clickEditor = sheet == nil && ["click","click_label"].contains(action.type) ? entryField() : nil
                let clickFrame = clickEditor.flatMap { GlideAccessibility.bounds(of: $0) }
                lastActionNote = nil
                progress.begin()
                traceAction("begin", action, index, callID, target)
                try await executeOneAction(
                    action,
                    target: target,
                    transform: transform,
                    selectingCopy: selectingCopy,
                    ticket: ticket,
                    heldMouse: &heldMouse,
                    heldModifiers: &heldModifiers,
                    expectedRow: batchRows[index],
                    onClick: { point in
                        if let clickEditor, let clickFrame, !clickFrame.isEmpty, !clickFrame.contains(point) {
                            previousEditor = (clickEditor, clickFrame)
                        }
                    },
                    onTyped: { text, checked in
                        if beforeActivation == nil, sheet == nil,
                           let entry = self.typingHistory.record(text, action: index + 1,
                               pid: target.app.processIdentifier, window: target.windowID, verifiedNonSecure: checked) {
                            typed.append(entry)
                        }
                    }
                )
                progress.returned()
                if let doc = beforeActivation, sheet == nil, createdCopies.contains(doc),
                   ["menu", "click", "click_label", "key", "type", "drag"].contains(action.type) {
                    let key = EditKey(pid: target.app.processIdentifier, window: target.windowID, document: doc)
                    copyCommands.record(label, fingerprint: actionFingerprint(action), in: key)
                }
                traceAction("returned", action, index, callID, target)
                receipts.append("\(index + 1). \(label): dispatched")
                if let (_, mutation) = edit {
                    let range = mutation.selection
                    receipts.append("Selection before typing (UTF-16): \(range.location)+\(range.length). Input already present: \(mutation.alreadyPresent).")
                    settledEdit = edit
                }
                if let note = lastActionNote {
                    receipts.append(note)
                    lastActionNote = nil
                }
                if action.type == "key", sheet == nil, heldModifiers.isEmpty,
                   let hint = DesktopFacts.pasteHint(bundle: target.app.bundleIdentifier,
                                                    key: action.key, modifiers: action.modifiers ?? []) {
                    receipts.append(hint + " Outcome unverified.")
                }
                // Committing an inline edit can temporarily leave no focused window.
                // Wait only for the original target. The next action still revalidates it.
                if endingInlineEdit {
                    let deadline = ContinuousClock.now.advanced(by: .milliseconds(300))
                    while target.app.isActive, !target.hasKeyboardFocus, ContinuousClock.now < deadline {
                        try await Task.sleep(for: .milliseconds(25))
                        try checkAccess(ticket)
                    }
                }
                if let snapshot, let created = try await recordArchive(snapshot, ticket: ticket) {
                    let contents = created.names.joined(separator: ", ")
                    receipts.append("Verified new archive \(created.url.lastPathComponent) containing [\(contents)]. Call deliver_file with the requested destination and empty archive_inputs to place it. Do not rename, copy, paste or compress it again.")
                    if index + 1 < args.actions.count {
                        failedError = "Stopped after archive creation. Call deliver_file for final placement."
                        break
                    }
                }
                if let document = editDocument, let text = action.text, !text.isEmpty,
                   text.utf8.count <= 1_048_576 {
                    recentInsertions[EditKey(pid: target.app.processIdentifier, window: target.windowID, document: document)] = text
                }
                if sheet == nil, target.app.bundleIdentifier != "com.apple.finder" {
                    let isEditAction: Bool
                    if action.type == "menu", !action.requestsSave, !action.branchesDocument {
                        ranNonKeyEdit = true
                        isEditAction = true
                    } else if action.type == "type" || action.type == "click_label" {
                        ranNonKeyEdit = true
                        isEditAction = true
                    } else if action.type == "key", let key = action.key?.lowercased() {
                        let mods = Set((action.modifiers ?? []).map { $0.lowercased() })
                        let hasChordMod = !mods.isDisjoint(with: ["command", "option", "control"])
                        let universal = ["a", "c", "v", "x", "z", "s", "w", "n", "f", "g", "o", "p", "escape", "return", "tab", "delete"]
                        if hasChordMod && !universal.contains(key) {
                            unconfirmedShortcut = ((action.modifiers ?? []) + [key]).joined(separator: "+")
                            isEditAction = true
                        } else {
                            isEditAction = false
                        }
                    } else {
                        isEditAction = false
                    }
                    if isEditAction {
                        if let doc = beforeActivation, createdCopies.contains(doc) {
                            copyEditAttempted.insert(doc)
                        } else if branches[target.app.processIdentifier] != nil {
                            branchEditAttempted.insert(target.app.processIdentifier)
                        }
                    }
                }
                if branches[target.app.processIdentifier] != nil,
                   action.type == "key" || action.requestsSave || action.type == "click_label" {
                    confirmBranch(target)
                }

                if action.branchesDocument {
                    receipts.append("Document transition requested. Inspect the new active document before continuing.")
                    if index + 1 < args.actions.count { failedError = "Remaining actions skipped after document transition." }
                    break
                }
                // Short settle between actions when needed.
                if index + 1 < args.actions.count {
                    try await Task.sleep(for: .milliseconds(action.type == "key" || action.type == "type" ? 25 : 65))
                    try checkAccess(ticket)
                    recordSettledEdit()
                }
            } catch is CancellationError {
                return interruptedReceipt(callID, "\(progress.receipt)\n" + receipts.joined(separator: "\n") + uncheckedTyping)
            } catch {
                traceAction("error", action, index, callID, target, error: error)
                if error is UnresolvedLabel || (error as? InputBarrier)?.beforeDispatch == true {
                    progress.rejectedBeforeDispatch()
                }
                if var barrier = error as? InputBarrier {
                    if barrier.appBundleID == nil { barrier.appBundleID = target.app.bundleIdentifier }
                    inputBlocks[scope] = barrier
                    coveredTargets.removeValue(forKey: scope)
                    if barrier.coveringWindow != nil {
                        coveredTargets[scope] = (target, documentURL(target))
                    }
                    recovery = .blocked(scope: scope, reason: barrier.feedback)
                }
                failedError = "Action \(index + 1) (\(describeAction(action))) failed: \(error.localizedDescription)"
                receipts.append("\(index + 1). \(describeAction(action)): FAILED — \(error.localizedDescription)")
                break
            }
        }

        // Release pointer & restore Glide panels BEFORE post-action screenshot!
        releaseAll()

        do {
            // Allow target app UI to settle after input before capturing fresh observation.
            let settleMS: Int
            if args.actions.contains(where: { $0.branchesDocument }) {
                settleMS = 380
            } else if args.actions.contains(where: { ["scroll", "menu", "click", "click_label", "drag"].contains($0.type) }) {
                settleMS = 220
            } else {
                settleMS = 120
            }
            try await Task.sleep(for: .milliseconds(settleMS))

            try checkAccess(ticket)
            recordSettledEdit()
            if let chord = unconfirmedShortcut, !ranNonKeyEdit, failedError == nil,
               let doc = beforeActivation, documentURL(target) == doc, focusedSheet(target) == nil,
               !wasEditedBefore {
                let editedNow = (GlideAccessibility.editedState(of: target.window)) == true
                let afterChecksum = GlideFileDelivery.fileChecksum(doc)
                let bytesChanged = beforeChecksum != nil && afterChecksum != nil &&
                    (beforeChecksum!.size != afterChecksum!.size || beforeChecksum!.crc32 != afterChecksum!.crc32)
                if !editedNow && !bytesChanged {
                    pendingVisualEffect = true
                    receipts.append("No document change or edited state was observed after key \(chord). The action may already have taken effect. Check the current state before repeating it.")
                }
            }
            var effect: GlideEffectReceipt?
            if let document = savedDocument {
                let key = EditKey(pid: target.app.processIdentifier, window: target.windowID, document: document)
                let inserted = recentInsertions[key]
                let wroteText = inserted != nil
                effect = saveReceipt(for: target, document: document, expectingText: wroteText)
                // Wait for an asynchronous save without sending the shortcut twice.
                for _ in 0..<6 {
                    guard case .pending = effect, target.hasKeyboardFocus,
                          documentURL(target) == document, focusedSheet(target) == nil else { break }
                    try await Task.sleep(for: .milliseconds(80))
                    try checkAccess(ticket)
                    effect = saveReceipt(for: target, document: document, expectingText: wroteText)
                }
                if case .pending(_, let reason) = effect {
                    receipts.append(reason)
                } else if case .verified = effect {
                    let id = try? GlideFileDelivery(createdFile: document).fileIdentity
                    facts.append(.saved(window: target.windowID, identity: id))
                    if modelOwnedCompletion {
                        receipts.append("Save verified in place for window \(target.windowID), document \(String(reflecting: document.lastPathComponent)). No location change. A save confirms storage, not the requested content or appearance.")
                    }
                    savedInTurn[document] = SavedRecord(
                        url: document,
                        identity: id,
                        expectedText: inserted,
                        pid: target.app.processIdentifier,
                        windowID: target.windowID
                    )
                    if let beforeSaveID, let id {
                        copyBaselines.verifiedSave(from: beforeSaveID, to: id, owner: target.app.processIdentifier)
                    }
                    if args.observe_after == false, let state = try await savedCopyEvidence(target, ticket: ticket) {
                        receipts.append(state)
                    }
                    if !createdCopies.contains(document) {
                        documentLedger.bindOriginal(document)
                    }
                    if let inserted {
                        receipts.append(editorSummary(target, inserted: inserted, document: document)
                            ?? "Save observed. Editor comparison unavailable. Verify content before claiming completion.")
                        recentInsertions.removeValue(forKey: key)
                    }
                }
            }
            // A rejected suffix can leave a live edit without a save request.
            // Report only pending storage evidence. Never synthesize or replay input.
            let partialFailure = failedError != nil && progress.partialDispatch
            if partialFailure, savedDocument == nil, let document = beforeActivation,
               documentURL(target) == document, focusedSheet(target) == nil {
                let typed = args.actions.prefix(progress.dispatched).contains { $0.type == "type" }
                let dirty = GlideAccessibility.editedState(of: target.window) == true
                if typed || dirty {
                    let storage = saveReceipt(for: target, document: document, expectingText: typed)
                    if case .pending(_, let reason) = storage {
                        effect = storage
                        receipts.insert(dirty ? "Window \(target.windowID) reports unsaved edits. " + reason : reason, at: 0)
                    }
                }
            }
            if progress.dispatched > 0, target.app.bundleIdentifier == "com.apple.finder" {
                lastBrowsedFolder = documentURL(target) ?? browsingFolder
            }
            let requestedOpen = args.actions.prefix(progress.dispatched).last(where: { $0.type != "wait" }).map { action in
                (action.type == "click" && action.clicks == 2) ||
                (action.type == "menu" && action.path?.last?.lowercased() == "open") ||
                (action.type == "key" && action.key?.lowercased() == "o" &&
                    action.modifiers?.contains(where: { ["command", "cmd"].contains($0.lowercased()) }) == true)
            } ?? false
            if requestedOpen {
                // The opening app may receive focus after the first post-input frame.
                // Wait for identity before deciding which surface can be observed.
                for _ in 0..<6 {
                    if !target.app.isActive || !target.hasKeyboardFocus || focusedSheet(target) != nil { break }
                    try await Task.sleep(for: .milliseconds(70))
                    try checkAccess(ticket)
                }
                receipts.append("Open input dispatched. Check the returned window identity. If it still shows the source list, inspect the opened window by ID.")
            }
            // An Open action may hand off to a viewer in another window or app.
            // Report the transition without retargeting any remaining input.
            var handoff: (window: ResolvedWindow, file: URL)?
            var focusedPanel: ResolvedWindow?
            if let front = NSWorkspace.shared.frontmostApplication, front.processIdentifier != target.app.processIdentifier {
                let appRoot = AXUIElementCreateApplication(front.processIdentifier)
                let focus = GlideAccessibility.attribute(appRoot, kAXFocusedWindowAttribute)
                let newID = focus.flatMap { raw -> CGWindowID? in
                    guard CFGetTypeID(raw) == AXUIElementGetTypeID() else { return nil }
                    return GlideAccessibility.windowID(for: raw as! AXUIElement)
                }
                if requestedOpen, Self.eligible(front), let focus, CFGetTypeID(focus) == AXUIElementGetTypeID(),
                   let file = documentURL(window: focus as! AXUIElement) {
                    if let folder = browsingFolder, let id = newID, id != 0,
                       failedError == nil, args.observe_after != false, followOpenedDocuments(),
                       let bounds = GlideAccessibility.bounds(of: focus as! AXUIElement),
                       (modelOwnedCompletion ? pathGrant.allowsHandoff(from: folder, to: file)
                                             : coverage.beginHandoff(folder: folder, document: file)) {
                        let window = focus as! AXUIElement
                        handoff = (ResolvedWindow(app: front, root: appRoot, window: window, windowID: id,
                            title: DesktopWindow.name(window) ?? "", bounds: bounds), file)
                    }
                    receipts.append("Focused document (untrusted basename): " + String(reflecting: file.lastPathComponent))
                }
                let hint = newID.map { " Inspect window_id=\($0) before relying on a title match." }
                    ?? " Inspect desktop_state before repeating the action."
                receipts.append("Focus moved to \(front.localizedName ?? "another app")." + hint)
            } else if let focused = GlideAccessibility.attribute(target.root, kAXFocusedWindowAttribute),
                      CFGetTypeID(focused) == AXUIElementGetTypeID(), !CFEqual(focused, target.window),
                      let id = GlideAccessibility.windowID(for: focused as! AXUIElement) {
                let appName = target.app.localizedName ?? args.app
                receipts.append("Focus is now in \(appName) window \(id). Inspect using app=\(appName), window_id=\(id) before reactivating the previous window.")
                // Return the newly opened floating surface in the same receipt
                // when observation was requested. Never redirect queued input.
                if args.observe_after != false, failedError == nil, target.app.isActive,
                   let panel = auxiliaryWindow(root: target.root, id: id),
                   GlideAccessibility.attribute(panel, kAXSubroleAttribute) as? String != "AXStandardWindow",
                   let bounds = GlideAccessibility.bounds(of: panel) {
                    focusedPanel = ResolvedWindow(app: target.app, root: target.root, window: panel,
                        windowID: id, title: DesktopWindow.name(panel) ?? "", bounds: bounds)
                }
            }
            if recovery == nil, failedError == nil, progress.dispatched > 0, let prior = inputBlocks[scope],
               target.app.isActive, target.hasKeyboardFocus,
               GlideAccessibility.windowID(for: target.window) == target.windowID {
                // Do not clear an obstruction on a read, wait, or an unrelated save.
                let progressed: Bool
                if let point = prior.point {
                    progressed = target.bounds.contains(point) && focusedSheet(target) == nil &&
                        args.actions.contains(where: { ["click", "click_label", "drag", "key", "menu"].contains($0.type) }) &&
                        (try? verifyPointUncovered(point, target: target)) == target.windowID
                } else {
                    progressed = focusedSheet(target) == nil &&
                        args.actions.contains(where: { ["click", "click_label", "drag", "key", "menu", "type"].contains($0.type) })
                }
                if progressed {
                    coveredTargets.removeValue(forKey: scope)
                    inputBlocks.removeValue(forKey: scope)
                    recovery = .resumed(scope: scope)
                    receipts.append("Input obstruction cleared. Verify the requested outcome separately.")
                }
            }
            var restoredWindow: ResolvedWindow?
            if recovery == nil, failedError == nil, progress.dispatched > 0,
               args.actions.contains(where: { ["click", "click_label", "key", "menu"].contains($0.type) }),
               let (originalScope, restored) = uncoveredTarget(after: target) {
                let message = "Window \(restored.windowID) is exposed again. The blocked input was not completed. Inspect the refreshed target and continue the remaining work without repeating the dismissal."
                recovery = .uncovered(scope: originalScope, reason: message)
                restoredWindow = restored
                coveredTargets.removeValue(forKey: originalScope)
                receipts.append(message)
            }
            if case .blocked = recovery {
                facts.append(.blocked(window: target.windowID))
                // The target's isolated image cannot show what covered the click.
                // Inspect only an exact, live auxiliary surface of this same app.
                if let id = inputBlocks[scope]?.coveringWindow, id != target.windowID,
                   target.app.isActive, let panel = auxiliaryWindow(root: target.root, id: id),
                   let role = GlideAccessibility.attribute(panel, kAXSubroleAttribute) as? String,
                   role != "AXStandardWindow", let bounds = GlideAccessibility.bounds(of: panel) {
                    focusedPanel = ResolvedWindow(app: target.app, root: target.root, window: panel,
                        windowID: id, title: DesktopWindow.name(panel) ?? "", bounds: bounds)
                    receipts.append("The next observation is the blocking panel \(id), not the original window. Do not retry the covered click. If this is your transient panel, target window_id \(id) directly and dismiss it with its Close button or Escape alone. Do not ask the user to operate the interface. Leave unrelated work alone.")
                }
                if !modelOwnedCompletion {
                    receipts += pendingDeliveryRoutes().map(\.guidance)
                }
                receipts.append("Keep completed steps. Replan only the remaining actions from the current screen. " + desktopContextSummary())
            }
            if let movement = selectedFiles.changes() { receipts.insert(movement, at: 0) }
            let capturedHeader: String
            if let failedError {
                capturedHeader = "\(progress.receipt) \(failedError)\n" + liveFocusEvidence() + receipts.joined(separator: "\n")
            } else {
                capturedHeader = "\(progress.receipt)\n" + receipts.joined(separator: "\n")
            }

            let summaryHeader = capturedHeader + uncheckedTyping
            if args.observe_after == false && !pendingVisualEffect && failedError == nil && recovery == nil && branches[target.app.processIdentifier] == nil && !args.actions.contains(where: { $0.branchesDocument }) {
                return GlideToolResult(callID: callID, output: summaryHeader, isError: failedError != nil, effect: effect, facts: facts)
            }

            // Observe an explicit, same-folder document instead of returning a
            // stale folder image. This path never activates a window or sends input.
            if restoredWindow == nil, focusedPanel == nil, let handoff, currentHandoff(handoff.window, file: handoff.file) {
                do {
                    let result = try await buildObservationResult(callID: callID, resolved: handoff.window,
                        prefix: summaryHeader + "\nOpened document observation follows. Continue with the remaining requested work.",
                        wantImage: true, wantText: true, ticket: ticket, expectedFile: handoff.file)
                    return GlideToolResult(callID: callID, output: result.output, images: result.images,
                        isError: failedError != nil, effect: effect, recovery: recovery,
                        requiresReplan: partialFailure, facts: facts)
                } catch {
                    try checkAccess(ticket)
                    return GlideToolResult(callID: callID, output: summaryHeader +
                        "\nThe document could not be observed reliably. Inspect the opened window again by ID. Do not repeat Open.",
                        isError: true, effect: effect, recovery: recovery, requiresReplan: partialFailure, facts: facts)
                }
            }

            // Prefer the same window unless a command opened, switched, or closed
            // the window (e.g. File > Duplicate or Escape dismissing a Quick Look panel).
            let usedMenu = args.actions.contains { $0.type == "menu" || ($0.type == "key" && $0.modifiers?.contains("command") == true) }
            let sameWindowAlive = target.windowID != 0 &&
                GlideAccessibility.windowID(for: target.window) == target.windowID &&
                (target.hasKeyboardFocus || focusedSheet(target) != nil)
            let postTarget: ResolvedWindow
            if !usedMenu && sameWindowAlive {
                postTarget = (try? await resolveWindow(
                    ticket,
                    app: args.app,
                    windowID: args.window_id ?? target.windowID,
                    title: args.title
                )) ?? target
            } else {
                postTarget = (try? await resolveWindow(
                    ticket,
                    app: args.app,
                    windowID: nil,
                    title: nil
                )) ?? target
            }
            try checkAccess(ticket)
            let observed: GlideToolResult
            do {
                let sameTarget = postTarget.windowID == target.windowID && restoredWindow == nil && focusedPanel == nil
                observed = try await buildObservationResult(
                    callID: callID,
                    resolved: restoredWindow ?? focusedPanel ?? postTarget,
                    prefix: sameTarget ? capturedHeader : summaryHeader,
                    wantImage: true,
                    wantText: true,
                    ticket: ticket,
                    typed: sameTarget ? typed : []
                )
                if pendingVisualEffect || failedError != nil {
                    observation(for: restoredWindow ?? focusedPanel ?? postTarget)?.confirmPixels = true
                }
            } catch is SupersededCapture {
                try checkAccess(ticket)
                return GlideToolResult(callID: callID, output: summaryHeader +
                    "\nNew input superseded the capture. Inspect current state before repeating any action.",
                    isError: failedError != nil, effect: effect, recovery: recovery, requiresReplan: true, facts: facts)
            } catch {
                try checkAccess(ticket)
                guard recovery != nil || failedError != nil || progress.dispatched > 0 else { throw error }
                return GlideToolResult(callID: callID, output: summaryHeader + "\nReinspect before continuing. No fresh image available.",
                    isError: failedError != nil, effect: effect, recovery: recovery, requiresReplan: partialFailure, facts: facts)
            }
            return GlideToolResult(
                callID: callID,
                output: observed.output,
                images: observed.images,
                isError: failedError != nil, effect: effect, recovery: recovery,
                requiresReplan: partialFailure || restoredWindow != nil, facts: facts
            )
        } catch is CancellationError {
            return interruptedReceipt(callID, "\(progress.receipt)\n" +
                receipts.joined(separator: "\n") + uncheckedTyping)
        }
    }

    // MARK: - Annotations (On-Screen Teaching / Pointing)

    private func handleAnnotate(_ args: AnnotateArgs, callID: String, ticket: GlideInterruption.Ticket) async throws -> GlideToolResult {
        guard try await approvalCheck("Update annotations in " + args.app) else { throw CancellationError() }
        try checkAccess(ticket)
        if args.clear == true {
            annotationOverlay?.clear()
            return GlideToolResult(callID: callID, output: "Cleared annotations.")
        }
        let target = try await resolveWindow(ticket, app: args.app, windowID: args.window_id, title: args.title)
        let transform = args.frame_id.flatMap { frames[$0] }
        if args.frame_id != nil {
            guard let transform, transform.pid == target.app.processIdentifier, transform.windowID == target.windowID,
                  transform.bounds.size == target.bounds.size else { throw Problem("Observe the window again before annotating.") }
        }
        let overlay = annotationOverlay ?? AgentAnnotationOverlay()
        annotationOverlay = overlay

        let imgW = transform?.imageWidth ?? Double(target.bounds.width)
        let imgH = transform?.imageHeight ?? Double(target.bounds.height)
        let sx = Double(target.bounds.width) / max(1, imgW)
        let sy = Double(target.bounds.height) / max(1, imgH)

        var marks: [GlideAnnotationCanvas.Mark] = []
        for m in args.marks ?? [] {
            let lx = m.x * sx
            let ly = m.y * sy
            switch m.kind {
            case "box", "rect", "fill", "platter":
                let w = max(4, (m.width ?? 60) * sx)
                let h = max(4, (m.height ?? 36) * sy)
                let p1 = CGPoint(x: lx - w / 2, y: ly - h / 2)
                let p2 = CGPoint(x: lx + w / 2, y: ly + h / 2)
                let kind: GlideCommandKind = m.kind == "rect" ? .rect : m.kind == "fill" ? .fill : m.kind == "platter" ? .platter : .box
                if let mark = try? GlideAnnotationCanvas.Mark(kind, points: [p1, p2], width: 3) { marks.append(mark) }
            case "circle", "arc":
                let r = max(4, (m.radius ?? 24) * sx)
                let center = CGPoint(x: lx, y: ly)
                let edge = CGPoint(x: lx + r, y: ly)
                let kind: GlideCommandKind = m.kind == "arc" ? .arc : .circle
                if let mark = try? GlideAnnotationCanvas.Mark(kind, points: [center, edge], width: 3) { marks.append(mark) }
            case "line":
                let p1 = CGPoint(x: lx, y: ly)
                let p2 = CGPoint(x: (m.x2 ?? (m.x + 60)) * sx, y: (m.y2 ?? m.y) * sy)
                if let mark = try? GlideAnnotationCanvas.Mark(.line, points: [p1, p2], width: 3) { marks.append(mark) }
            case "polyline", "ink":
                let pts = (m.points ?? [[m.x, m.y]]).compactMap { pair -> CGPoint? in
                    guard pair.count >= 2 else { return nil }
                    return CGPoint(x: pair[0] * sx, y: pair[1] * sy)
                }
                let kind: GlideCommandKind = m.kind == "ink" ? .ink : .polyline
                if pts.count >= 2, let mark = try? GlideAnnotationCanvas.Mark(kind, points: pts, width: 3) { marks.append(mark) }
            case "label":
                let text = (m.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                if !text.isEmpty,
                   let mark = try? GlideAnnotationCanvas.Mark(.label, points: [CGPoint(x: lx, y: ly)], text: text) {
                    marks.append(mark)
                }
            default:
                break
            }
        }
        overlay.show(marks: marks, in: target.bounds)
        return GlideToolResult(callID: callID, output: "Displayed \(marks.count) highlight mark(s) on \(args.app).")
    }

    // MARK: - Glide Panel Avoidance & User Yield

    private func hideOverlappingGlidePanels(_ targetBounds: CGRect) -> () -> Void {
        guard let top = NSScreen.screens.first?.frame.maxY else { return {} }
        let targetAppKit = CGRect(x: targetBounds.minX, y: top - targetBounds.maxY,
                                  width: targetBounds.width, height: targetBounds.height)
        var hidden: [(NSWindow, CGFloat, Bool)] = []
        for win in NSApp.windows where win.isVisible && win !== pointer.panel && win !== annotationOverlay?.panel {
            if win.frame.intersects(targetAppKit) {
                hidden.append((win, win.alphaValue, win.ignoresMouseEvents))
                win.ignoresMouseEvents = true
                win.alphaValue = 0
            }
        }
        return {
            for (win, alpha, ignores) in hidden {
                win.alphaValue = alpha
                win.ignoresMouseEvents = ignores
            }
        }
    }

    func yieldToPhysicalUser(ticket: GlideInterruption.Ticket) async throws {
        guard let last = onUserActivityCheck(), last.duration(to: .now) < .milliseconds(400) else { return }
        onStatus("Waiting for you", "Paused briefly while you use the mouse or keyboard.")
        let deadline = ContinuousClock.now.advanced(by: .milliseconds(1500))
        while let latest = onUserActivityCheck(), latest.duration(to: .now) < .milliseconds(400), ContinuousClock.now < deadline {
            try checkAccess(ticket)
            try await Task.sleep(for: .milliseconds(120))
        }
    }

    private func activityDescription(_ action: UIAction) -> String {
        switch action.type {
        case "click_label": return "Selecting “" + (action.label ?? "") + "”"
        case "click": return "Selecting a control"
        case "type": return "Entering text"
        case "scroll": return "Scrolling for more items"
        case "drag": return "Dragging the selection"
        case "move": return "Moving the pointer"
        case "menu": return "Choosing " + (action.path ?? []).joined(separator: " › ")
        case "key": return "Pressing " + ((action.modifiers ?? []) + [action.key ?? ""]).map { $0.capitalized }.joined(separator: " + ")
        case "wait": return "Waiting for the window to update"
        default: return "Applying the next step"
        }
    }

    private func describeAction(_ action: UIAction) -> String {
        switch action.type {
        case "click_label": return "click \"\(action.label ?? "")\""
        case "click":
            return "click (\(Int(action.x ?? 0)), \(Int(action.y ?? 0)))"
        case "move": return "move (\(Int(action.x ?? 0)), \(Int(action.y ?? 0)))"
        case "drag": return "drag (\(Int(action.from_x ?? 0)),\(Int(action.from_y ?? 0))) → (\(Int(action.to_x ?? 0)),\(Int(action.to_y ?? 0)))"
        case "scroll": return "scroll dy=\(action.resolvedDY) dx=\(action.resolvedDX)"
        case "type": return "type (\(action.text?.count ?? 0) chars)"
        case "key":
            let mods = (action.modifiers ?? []).joined(separator: "+")
            return "key " + (mods.isEmpty ? (action.key ?? "") : mods + "+" + (action.key ?? ""))
        case "hold": return "hold \(action.key ?? "")"
        case "release": return "release"
        case "angle": return "angle \(Int(action.degrees ?? 0))°"
        case "menu": return "menu " + (action.path ?? []).joined(separator: " > ")
        case "wait": return "wait \(action.ms ?? 250)ms"
        default: return action.type
        }
    }
}

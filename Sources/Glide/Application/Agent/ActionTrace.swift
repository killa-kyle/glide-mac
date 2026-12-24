import AppKit

// Only a fixed category leaves the process. Unknown failures stay unknown.
enum ActionFailure: String {
    case focus, access, documentChanged, sheet, labelMissingOrAmbiguous
    case invalidCoordinate, panelHit, covered, pointer, eventCreation, other

    static func classify(_ message: String, unresolved: Bool, covered: Bool) -> Self {
        if unresolved { return .labelMissingOrAmbiguous }
        if covered { return .covered }
        let reasons: [(Self, [String])] = [
            (.access, ["Access settings changed", "Enable Accessibility", "Refused: focused element is a secure"]),
            (.focus, ["Focus changed", "The target app lost focus", "The original window lost focus", "Dialog focus changed"]),
            (.documentChanged, ["Document changed", "This window points to"]),
            (.sheet, ["The dialog changed", "The copy name field", "Folder navigation was requested"]),
            (.invalidCoordinate, ["Invalid frame dimensions", "Invalid click target"]),
            (.panelHit, ["Panel Close", "Button press was not confirmed"]),
            (.pointer, ["The click target changed", "The pointer"]),
            (.eventCreation, ["Failed to create", "Failed to synthesize"])
        ]
        return reasons.first { $0.1.contains(where: message.hasPrefix) }?.0 ?? .other
    }
}

struct TypingHistory {
    struct Entry {
        let action: Int
        let text: String
        let count: Int

        func report(in capture: String?) -> String {
            let state: String
            if let capture {
                state = capture.contains(text) ? "visible in this capture" :
                    "sent, but not visible in this capture. The capture may be partial, so check before retyping"
            } else {
                state = "sent, not checked in a capture. Observe before retyping"
            }
            let repeated = count > 1 ? " Same text sent to this window \(count) times this turn." : ""
            return "Action \(action) text: \(state)." + repeated
        }
    }

    private var counts = [pid_t: [CGWindowID: [String: Int]]]()
    mutating func record(_ text: String, action: Int, pid: pid_t, window: CGWindowID, verifiedNonSecure: Bool) -> Entry? {
        guard verifiedNonSecure, window != 0, !text.isEmpty else { return nil }
        counts[pid, default: [:]][window, default: [:]][text, default: 0] += 1
        return Entry(action: action, text: text, count: counts[pid]?[window]?[text] ?? 1)
    }
}

#if !RECEIPT_CHECK
extension MacAgentHost {
    // Session-local fingerprints correlate retries without logging text, keys or paths.
    func traceAction(_ stage: String, _ action: UIAction, _ index: Int, _ callID: String, _ target: ResolvedWindow, error: Error? = nil) {
        guard ProcessInfo.processInfo.environment["GLIDE_AGENT_TRACE"] == "1" else { return }
        let actionID = actionFingerprint(action)
        var selected = "unknown"
        if let field = focusedEditor(target), let range = editorSelection(field) {
            selected = "\(range.location)+\(range.length)"
        }
        let url = documentURL(target)
        let doc = url?.hashValue
        if let url, copyBaselines.count > 0, createdCopies.contains(url),
           let id = try? GlideFileDelivery(createdFile: url).fileIdentity {
            let known = copyBaselines.value(for: id, owner: target.app.processIdentifier) != nil
            print("GLIDE_COPY stage=\(stage) window=\(target.windowID) file=\(id.hashValue) known=\(known)")
        }
        let suffix = error.map {
            let code = ActionFailure.classify($0.localizedDescription, unresolved: $0 is UnresolvedLabel,
                                              covered: ($0 as? InputBarrier)?.coveringWindow != nil)
            return " reason=" + code.rawValue
        } ?? ""
        print("GLIDE_ACTION t=\(DispatchTime.now().uptimeNanoseconds) id=\(callID.hashValue).\(index) stage=\(stage) window=\(target.windowID) doc=\(doc ?? 0) kind=\(action.type) args=\(actionID) range=\(selected)\(suffix)")
    }

    func actionFingerprint(_ action: UIAction) -> Int {
        var fingerprint = Hasher()
        fingerprint.combine(action.type)
        fingerprint.combine(action.clicks)
        fingerprint.combine(action.text)
        fingerprint.combine(action.key)
        fingerprint.combine(action.modifiers)
        fingerprint.combine(action.path)
        fingerprint.combine(action.label)
        fingerprint.combine(action.x)
        fingerprint.combine(action.y)
        return fingerprint.finalize()
    }
}

#endif

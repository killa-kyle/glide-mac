import AppKit

extension MacAgentHost {
    // Session-local fingerprints correlate retries without logging text, keys or paths.
    func traceAction(_ stage: String, _ action: UIAction, _ index: Int, _ callID: String, _ target: ResolvedWindow) {
        guard ProcessInfo.processInfo.environment["GLIDE_AGENT_TRACE"] == "1" else { return }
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
        var selected = "unknown"
        if let field = focusedEditor(target), let range = editorSelection(field) {
            selected = "\(range.location)+\(range.length)"
        }
        let doc = documentURL(target)?.hashValue
        print("GLIDE_ACTION t=\(DispatchTime.now().uptimeNanoseconds) id=\(callID.hashValue).\(index) stage=\(stage) window=\(target.windowID) doc=\(doc ?? 0) kind=\(action.type) args=\(fingerprint.finalize()) range=\(selected)")
    }
}

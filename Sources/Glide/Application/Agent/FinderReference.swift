import Foundation

/// A short-lived user description. Never persist result names, paths, or approvals.
struct FinderReference {
    private let subject:String
    private let policy:ApprovalMode
    private var expires:ContinuousClock.Instant

    init?(_ target:FinderReveal,policy:ApprovalMode) {
        guard !target.exact,let search = try? FinderSearch(target.name) else {return nil}
        self.policy = policy
        subject = search.subject
        expires = .now.advanced(by:.seconds(60))
    }

    func renewed() -> Self {
        var copy = self
        copy.expires = .now.advanced(by:.seconds(60))
        return copy
    }

    @MainActor func valid(for prefs:TaskPreferences,now:ContinuousClock.Instant = .now) -> Bool {
        now < expires && prefs.autoTarget && prefs.symbolicHotKeys && policy == prefs.mode
    }

    func revised(_ words:String) -> String? {
        let phrase = Conversation.phrase(words)
        let pattern = #"^(?:(?:actually|instead|no|i meant|now|please)[, ]+)?(?:(?:show|find|reveal)(?: me)? )?(?:the |my )?(latest|newest|oldest|earliest|most recently (?:modified|edited|updated))(?: one| file)?(?: in finder)?(?: instead)?$"#
        guard let order = TaskGrounding.match(phrase,pattern)?.first else {return nil}
        return "Show my "+order+" "+subject+" in Finder"
    }
}

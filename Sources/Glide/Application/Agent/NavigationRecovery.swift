import Foundation

/// Rank visible controls without expanding the observation or granting any action.
struct NavigationRecovery {
    private let terms: Set<String>
    private var matches: [String] = []
    private var others: [String] = []
    private static func words(_ text: String) -> Set<String> {
        Set(text.lowercased().split { !$0.isLetter && !$0.isNumber }.filter { $0.count >= 4 }.map(String.init))
    }
    init(goal: String) { terms = Self.words(goal) }
    func matchesGoal(_ label: String) -> Bool {
        !terms.isDisjoint(with: Self.words(label))
    }
    var hasRoom: Bool { others.count + matches.count < 40 }
    mutating func append(_ line: String, preferred: Bool) {
        if preferred && matches.count < 8 { matches.append(line) }
        else if hasRoom { others.append(line) }
    }
    var lines: [String] { matches + others.prefix(40 - matches.count) }

    // Backstop for a provider that used plain text instead of requesting a replan.
    // A verified empty result or a restriction on access is not a navigation fault.
    static func stalled(_ reply: String, goal: String) -> Bool {
        let request = goal.lowercased()
        guard !["visible only", "only visible", "only what", "without navigating", "do not navigate", "don’t navigate", "don't navigate", "without clicking", "do not click", "on screen only"].contains(where: request.contains) else { return false }
        let text = reply.lowercased().replacingOccurrences(of: "’", with: "'")
        let limits = ["permission", "sign in", "log in", "access denied", "not authorized",
                      "don't have access", "not allowed", "you declined", "you asked me to stop"]
        guard !limits.contains(where: text.contains) else { return false }
        return text.range(of: #"\bi (?:couldn't|can't|could not|cannot|wasn't able to|was unable to) (?:reliably )?(?:locate|find|reach|navigate to|open|see)\b"#, options: .regularExpression) != nil
    }
}

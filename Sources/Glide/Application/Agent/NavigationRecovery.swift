import CoreGraphics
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
        // Reconsider an admitted limitation irrespective of the operation or app.
        return text.range(of: #"\bi (?:couldn't|can't|could not|cannot|wasn't able to|was unable to|haven't been able to)\b"#, options: .regularExpression) != nil
    }
}

/// Present horizontal alignment as visual evidence, never as a semantic row ID.
/// Only combine visible cells from the current capture. Keep source order elsewhere.
struct VisibleWebRows {
    private struct Cell {
        let x: CGFloat
        let y: CGFloat
        let label: String
        let link: Bool
    }
    private var cells = [Cell]()

    mutating func add(_ text: String, rect: CGRect, url: URL? = nil) {
        guard cells.count < 180, rect.height > 1, rect.height <= 80 else { return }
        var label = String(text.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ").prefix(160))
        if let url {
            guard let parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
                  ["http", "https"].contains(parts.scheme?.lowercased() ?? ""),
                  parts.host != nil, parts.user == nil, parts.password == nil,
                  parts.query == nil, parts.fragment == nil, url.absoluteString.count <= 320 else { return }
            label = url.absoluteString
        }
        guard !label.isEmpty else { return }
        cells.append(Cell(x: rect.minX, y: rect.midY, label: label, link: url != nil))
    }

    var summary: String {
        let ordered = cells.sorted { $0.y < $1.y }
        var rows = [[Cell]]()
        for cell in ordered {
            if let first = rows.last?.first, cell.y - first.y <= 4 {
                rows[rows.count - 1].append(cell)
            } else { rows.append([cell]) }
        }
        var lines = [String]()
        var budget = 3000
        for row in rows {
            guard let left = row.map(\.x).min(), let right = row.map(\.x).max(),
                  right - left >= 80, row.count >= 3 || row.contains(where: \.link) else { continue }
            var seen = Set<String>()
            let labels = row.sorted { $0.x < $1.x }.compactMap { cell in
                seen.insert(cell.label).inserted ? cell.label : nil
            }
            guard labels.count > 1 else { continue }
            let line = labels.joined(separator: " | ")
            if line.count > budget { continue }
            lines.append(line)
            budget -= line.count + 1
        }
        return lines.joined(separator: "\n")
    }
}

import Foundation

@main enum NavigationRecoveryCheck {
    static func main() {
        let goal = "List the latest bookmarks"
        var controls = NavigationRecovery(goal: goal)
        for i in 1...40 { controls.append("Other \(i)", preferred: false) }
        let parent = "Notes, Bookmarks"
        controls.append(parent, preferred: controls.matchesGoal(parent))
        precondition(controls.lines.count == 40 && controls.lines.first == parent)
        precondition(NavigationRecovery(goal: "Read shipping invoices").matchesGoal("Invoices / Paid"))
        precondition(!controls.matchesGoal("Bookmarkshop"))
        var routes = ObservedRoutes()
        precondition(routes.context == nil)
        routes.record(parent)
        routes.record(parent)
        precondition(routes.context?.components(separatedBy: parent).count == 2)
        precondition(NavigationRecovery.displayURL(URL(string: "https://example.org/p/123")!) == "https://example.org/p/123")
        for value in ["https://example.org/?secret", "https://example.org/#fragment", "https://user@example.org/", "file:///tmp/doc"] {
            precondition(NavigationRecovery.displayURL(URL(string: value)!) == nil)
        }
        var rows = VisibleWebRows()
        func cell(_ x: Int, _ y: Int) -> CGRect { CGRect(x: x, y: y, width: 80, height: 18) }
        rows.add("B", rect: cell(0, 50))
        rows.add("Mon", rect: cell(120, 10))
        rows.add("Tue", rect: cell(120, 51))
        rows.add("A", rect: cell(0, 11))
        rows.add("", rect: cell(210, 9), url: URL(string: "https://example.org/full"))
        rows.add("", rect: cell(210, 50), url: URL(string: "https://example.org/?private=1"))
        rows.add("B", rect: cell(2, 49))
        rows.add("Group", rect: cell(242, 50))
        precondition(rows.summary == "A | Mon | https://example.org/full\nB | Tue | Group")
        print("Navigation and visual row checks passed")
    }
}

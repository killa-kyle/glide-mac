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
        let reply = "I couldn’t locate the latest items from the visible page."
        precondition(NavigationRecovery.stalled("I can’t tell from the listing alone.", goal: "What is it about?"))
        precondition(NavigationRecovery.stalled(reply, goal: goal))
        precondition(!NavigationRecovery.stalled(reply, goal: "Only what is visible"))
        precondition(!NavigationRecovery.stalled("I can't open it without permission", goal: goal))
        precondition(!NavigationRecovery.stalled("No matching items in the list.", goal: goal))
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

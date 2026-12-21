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
        precondition(NavigationRecovery.stalled(reply, goal: goal))
        precondition(!NavigationRecovery.stalled(reply, goal: "Only what is visible"))
        precondition(!NavigationRecovery.stalled("I can't open it without permission", goal: goal))
        precondition(!NavigationRecovery.stalled("No matching items in the list.", goal: goal))
        print("Navigation checks passed")
    }
}

import Foundation

@main struct ConversationIntentCheck {
    static func main() {
        func plan(_ goal: String, _ header: String = "Sam, Example City, ST", _ title: String = "Sam Example") -> ConversationIntent? {
            ConversationIntent(goal: goal, header: header, windowTitle: title)
        }
        precondition(plan("Text Sam that I'll check")?.body == "I'll check")
        precondition(plan("text sam that I’ll check")?.header == "Sam Example")
        precondition(plan("Message Sam: “I’ll check.”")?.body == "I’ll check.")
        precondition(plan("Text Sam \"OK\"", "Sam", "Sam")?.body == "OK")
        precondition(plan("Text Sam that hello", "Sam, Alex", "Sam") == nil)
        precondition(plan("Text Sam that hello", "Sam", "Sam and Alex") == nil)
        precondition(plan("Text Sam that hello", "Sam", "Sammy") == nil)
        precondition(plan("Text Sam that hello", "Sam", "Jamie") == nil)
        for goal in ["Text Sam \"Hi\" tomorrow", "Text Sam that hi but don't send",
                     "Text Sam that hi draft only", "Text Sam that hi\nnext", "Text Samuel: hi",
                     "What did Sam say?", "Text Sam that ", "Text Sam: " + String(repeating: "A", count: 801)] {
            precondition(plan(goal) == nil, goal)
        }
        precondition(plan("Text Sam: " + String(repeating: "A", count: 800)) != nil)
        print("Conversation review checks passed")
    }
}

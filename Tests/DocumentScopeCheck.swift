import Foundation

@main enum DocumentScopeCheck {
    static func main() {
        precondition(TaskGrounding.balancedQuotes("Type “a draft”"))
        precondition(!TaskGrounding.balancedQuotes("Type “unfinished"))
        precondition(TaskGrounding.readOnly("Don't touch any other file."))
        print("Local command checks passed.")
    }
}

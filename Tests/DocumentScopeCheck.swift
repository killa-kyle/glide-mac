import Foundation

@main enum DocumentScopeCheck {
    static func main() {
        let allows = TaskGrounding.limitsEditToOneDocument
        precondition(allows("Update the address. Don’t change other documents."))
        precondition(allows("Replace the deadline and save it. Don't touch any other file."))
        precondition(!allows("Read the note. Don't touch any other file."))
        precondition(!allows("Read “update this”. Never edit other files."))
        precondition(!allows("Do not edit the contract. Don't touch any other file."))
        precondition(!allows("Modify the note. Read-only. Never edit other documents."))
        precondition(!allows("Change the note. Don't edit any files."))
        precondition(TaskGrounding.readOnly("Don't touch any other file."))
        print("Document exclusions remain scoped.")
    }
}

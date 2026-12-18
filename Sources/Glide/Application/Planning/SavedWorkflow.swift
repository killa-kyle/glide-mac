import Foundation

struct SavedWorkflow:Codable {
    let apps:[String]
    let instruction:String
}

enum WorkflowCommand {
    case message(String)
    case run(TaskChain)
    // Workflow commands are local, even for malformed or unknown names.
    @MainActor static func resolve(_ request:String,preferences:TaskPreferences,last:SavedWorkflow?,spoken:Bool,apps:[String]? = nil) throws -> WorkflowCommand? {
        let phrase = Conversation.phrase(request)
        let scope = (apps ?? preferences.trusted).sorted()
        var saved = preferences.workflows
        if phrase == "list workflows" || phrase == "list my workflows" {
            let names = saved.keys.filter {saved[$0]?.apps == scope}.sorted()
            return .message(names.isEmpty ? "No workflows saved for these apps." : "Workflows · "+names.joined(separator:", "))
        }
        guard phrase.range(of:#"^(?:please )?(?:run|save|delete|list) (?:my )?workflows?\b"#,options:.regularExpression) != nil else {return nil}
        guard let pair = TaskGrounding.match(phrase,#"^(?:please )?(run|save|delete) workflow (?:as )?([\p{L}\d][\p{L}\d _-]{0,47})$"#) else {
            throw Problem("Try “Run workflow expenses” or “List workflows”.")
        }
        let name = pair[1]
        if pair[0] == "save" {
            guard !spoken else {throw Problem("Type Save workflow followed by its name to store the instructions on this Mac.")}
            guard saved[name] == nil else {throw Problem("That name is already taken. Choose another.")}
            guard let last, last.apps == scope else {throw Problem("Finish a verified chain in these apps first.")}
            saved[name] = last
            preferences.workflows = saved
            return .message("Saved workflow · "+name)
        }
        guard let match = saved[name], match.apps == scope else {throw Problem("No matching workflow for these trusted apps.")}
        if pair[0] == "delete" {
            guard !spoken else {throw Problem("Type Delete workflow followed by its name to remove it.")}
            saved[name] = nil
            preferences.workflows = saved
            return .message("Removed workflow · "+name)
        }
        guard let parsed = try TaskChain.parse(match.instruction) else {throw Problem("Invalid workflow.")}
        return .run(parsed)
    }
}

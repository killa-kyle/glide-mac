import AppKit

/// Run on an indexed volume with a temporary folder and a closed text document.
/// Supply the absolute folder, expected filename, and identifying words.
@main enum DocumentSearchCheck {
    @MainActor static func main() async throws {
        let args = CommandLine.arguments
        precondition(args.count == 4)
        let folder = URL(fileURLWithPath:args[1],isDirectory:true)
        let expected = folder.appendingPathComponent(args[2])
        let editor = URL(fileURLWithPath:"/System/Applications/TextEdit.app")
        let goal = "Find the document about "+args[3]+" in "+folder.path
        let query = "find: "+args[3]+" | "+folder.path
        let found = try await DocumentSearch.resolve(query,goal:goal,app:editor)
        precondition(found.matches(expected))
        let original = try String(contentsOf:expected,encoding:.utf8)
        precondition(found.savedTextMatches(original))
        precondition(!found.savedTextMatches(original + " "))
        precondition(!found.savedTextMatches(String(original.reversed())))
        precondition(!found.matches(folder.appendingPathComponent("other.txt")))
        for invalid in ["find: unrelatedword", "find: "+args[3]+" | /", "find: "] {
            do {
                _ = try await DocumentSearch.resolve(invalid,goal:goal,app:editor)
                fatalError("Accepted invalid selector")
            } catch is Problem {}
        }
        print("Verified indexed document identity and invalid selectors.")
    }
}

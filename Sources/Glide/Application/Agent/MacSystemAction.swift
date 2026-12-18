import AppKit

enum MacSystemAction {
    case shortcut(SystemShortcut)
    case reveal(FinderReveal)

    static func parse(_ request:String) throws -> Self? {
        if let target = try FinderReveal.parse(request.trimmingCharacters(in:.whitespacesAndNewlines)) {
            return .reveal(target)
        }
        return try SystemShortcut.parse(request).map(Self.shortcut)
    }

    var review:String {
        switch self {
        case .shortcut(let shortcut): return shortcut.review
        case .reveal(let target): return "Find “"+target.name+"” with Spotlight and select it in Finder."
        }
    }
    var button:String {
        switch self {
        case .shortcut: return "Use shortcut"
        case .reveal: return "Show in Finder"
        }
    }
    var progress:String {
        switch self {
        case .shortcut(let shortcut): return "Using "+shortcut.key.name+"…"
        case .reveal: return "Searching this Mac…"
        }
    }
    func binding() throws -> SymbolicKey.Binding? {
        if case .shortcut(let shortcut) = self {return try shortcut.binding()}
        return nil
    }

    @MainActor func run(expected:SymbolicKey.Binding?,allowed:()->Bool) async throws -> String {
        guard allowed() else {throw Problem("Settings changed. Start again.")}
        switch self {
        case .shortcut(let shortcut):
            guard let expected else {throw Problem("Missing shortcut binding.")}
            return try await shortcut.run(expected:expected)
        case .reveal(let target):
            guard AXIsProcessTrusted() else {throw Problem("Enable Accessibility for Glide first.")}
            return try await target.run(allowed:allowed)
        }
    }
}

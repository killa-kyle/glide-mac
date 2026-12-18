import Foundation

/// Captions describe attempted actions. Never echo a typed literal, individual
/// character key, clipboard contents, or a raw command from the model.
enum GlideActivity {
    static func action(_ command:String) -> String {
        let parts = command.split(separator:" ",maxSplits:1)
        let argument = parts.count == 2 ? String(parts[1]) : ""
        switch parts.first?.lowercased() {
        case "type","fill": return "Typing"
        case "press","hit":
            if ["return","escape","tab","delete","space","up","down","left","right"].contains(argument) ||
                (argument.contains("+") && argument.count < 28 && KeyStroke(argument) != nil) {
                return "Pressing "+argument.replacingOccurrences(of:"command+",with:"⌘").capitalized
            }
            return "Pressing a key"
        case "scroll":
            let direction = String(argument.prefix(while:{$0 != " "}))
            return ["up","down","left","right"].contains(direction) ? "Scrolling "+direction : "Scrolling"
        case "click": return "Clicking "+String(argument.prefix(56))
        case "double": return "Double-clicking"
        case "drag": return "Dragging"
        case "move","hover": return "Moving the pointer"
        case "choose": return "Choosing a menu item"
        case "wait": return "Waiting for the view to settle"
        default: return "Sending input"
        }
    }
}

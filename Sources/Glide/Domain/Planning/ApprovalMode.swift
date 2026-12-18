import Foundation

enum ApprovalMode:String,CaseIterable {
    case ask = "Ask for approval", balanced = "Approve for me", full = "Full access", custom = "Custom"
    var symbol:String {
        switch self {
        case .ask: return "hand.raised"
        case .balanced: return "checkmark.shield"
        case .full: return "exclamationmark.shield"
        case .custom: return "slider.horizontal.3"
        }
    }
    var subtitle:String {
        switch self {
        case .ask:return "Review each click and edit before it happens."
        case .balanced:return "Allow simple navigation and empty fields. Ask about other actions."
        case .full:return "All supported actions in trusted apps, including sends and deletes. Elevated risk."
        case .custom:return "Choose which types of actions can run automatically."
        }
    }
    func automatic(_ verb:String,_ label:String,allowed:Set<String>) -> Bool {
        if self == .ask {return false}
        if self == .full {return true}
        let value = label.lowercased()
        if value.range(of:#"send|submit|pay|buy|confirm|order|publish|share|delete|erase|remove|password|token|secret|account|bank|card|permission|install|security|execute|terminal|command|invite|sign|login|log in|recipient|e-?mail|address|phone|upload|download|transfer|approve|authorize|agree|accept|reset|save|post"#,options:.regularExpression) != nil {return false}
        if self == .custom {return allowed.contains(verb)}
        return verb == "fill" || (verb == "press" && ["next","back","previous","details","search","view","overview","home","expand","show more"].contains(value))
    }
}

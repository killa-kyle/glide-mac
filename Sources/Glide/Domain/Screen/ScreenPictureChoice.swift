import CoreGraphics
import Foundation

/// macOS owns this permission. Glide requests it only after someone chooses pictures.
struct ScreenRecordingAccess {
    var permitted:()->Bool = {CGPreflightScreenCaptureAccess()}
    /// macOS shows its prompt the first time and adds Glide to the list in System Settings.
    var ask:()->Void = {_ = CGRequestScreenCaptureAccess()}

    /// True only when macOS confirms access. Choosing pictures alone is not enough.
    func request() -> Bool {
        if permitted() {return true}
        ask()
        return permitted()
    }
}

/// The saved answer to "may Glide send screen pictures to ChatGPT?"
/// No saved value means the person was never asked, which is not the same as off.
struct ScreenPictureChoice {
    enum Answer {case notAsked,on,off}
    static let key = "ChatGPT.windowImages"
    var defaults = UserDefaults.standard
    var access = ScreenRecordingAccess()

    var answer:Answer {
        guard defaults.object(forKey:Self.key) != nil else {return .notAsked}
        return defaults.bool(forKey:Self.key) ? .on : .off
    }
    var allowed:Bool {answer == .on}
    func save(_ on:Bool) {defaults.set(on,forKey:Self.key)}
    /// Signing out or changing accounts clears the answer. The next account decides for itself.
    func forget() {defaults.removeObject(forKey:Self.key)}
}

/// Why the assistant has no pictures for the current task.
enum ScreenPictureGap:Equatable {
    case off,permission
    static let name = "Screen pictures"

    static func current(on:Bool,permitted:Bool) -> Self? {
        on ? (permitted ? nil : .permission) : .off
    }
    var guidance:String {
        let (reason,fix) = self == .off
            ? ("Screen pictures are off.","turning on “\(Self.name)” in Glide Settings")
            : ("Screen Recording permission is missing.","allowing Screen Recording under “\(Self.name)” in Glide Settings")
        return reason + " You can read app text but cannot see the screen. If the request depends on something only visible in a picture, never guess. Finish what text supports, then say briefly what you could not see and that \(fix) would help. Otherwise do not mention this."
    }
    /// The assistant is asked to use the setting's name when it needs sight.
    /// A match only offers a button. It never changes the setting.
    static func mentioned(in reply:String) -> Bool {
        reply.range(of:name,options:.caseInsensitive) != nil
    }
}

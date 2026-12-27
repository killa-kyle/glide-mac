import Foundation

@main enum ScreenPictureChoiceCheck {
    static func main() {
        let suite = "test.glide."+UUID().uuidString
        let defaults = UserDefaults(suiteName:suite)!
        defer {defaults.removePersistentDomain(forName:suite)}
        var granted = false
        var requests = 0
        let access = ScreenRecordingAccess(permitted:{granted},ask:{requests += 1})
        let choice = ScreenPictureChoice(defaults:defaults,access:access)

        // Never asked is not the same as off, and never sends pictures.
        precondition(choice.answer == .notAsked && !choice.allowed)
        precondition(defaults.object(forKey:"ChatGPT.windowImages") == nil,"Reading must not record an answer")

        choice.save(true)
        precondition(choice.answer == .on && choice.allowed)
        precondition(ScreenPictureChoice(defaults:defaults).answer == .on,"The answer must survive a relaunch")
        choice.save(false)
        precondition(choice.answer == .off && !choice.allowed)
        precondition(ScreenPictureChoice(defaults:defaults).answer == .off,"An explicit no must not be asked again")

        // Sign-out or another account clears either answer.
        for previous in [true,false] {
            choice.save(previous)
            choice.forget()
            precondition(choice.answer == .notAsked && !choice.allowed)
        }

        // On without permission is never shown as working, and reading never requests it.
        choice.save(true)
        precondition(ScreenPictureGap.current(on:choice.allowed,permitted:access.permitted()) == .permission)
        precondition(requests == 0)

        // Asking is not the same as being allowed.
        precondition(!access.request() && requests == 1)
        granted = true
        precondition(access.request() && requests == 1,"Never ask again once allowed")
        let immediate = ScreenRecordingAccess(permitted:{granted},ask:{granted = true})
        granted = false
        precondition(immediate.request())

        precondition(ScreenPictureGap.current(on:false,permitted:false) == .off)
        precondition(ScreenPictureGap.current(on:false,permitted:true) == .off)
        precondition(ScreenPictureGap.current(on:true,permitted:false) == .permission)
        precondition(ScreenPictureGap.current(on:true,permitted:true) == nil)
        for gap in [ScreenPictureGap.off,.permission] {
            precondition(ScreenPictureGap.mentioned(in:gap.guidance),"Guidance must name the setting")
        }
        precondition(ScreenPictureGap.mentioned(in:"I can’t see the chart. Turn on “screen pictures” in Glide Settings."))
        precondition(!ScreenPictureGap.mentioned(in:"The total is $565."))
        print("Screen picture choice checks passed")
    }
}

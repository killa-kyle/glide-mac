import Foundation

// GlideActivity only needs to know whether a shortcut parses. That is GlideKit's job.
struct KeyStroke {init?(_ text:String) {}}

@main enum TaskFeedbackCheck {
    static func main() {
        acknowledgement()
        wording()
        warmUp()
        latency()
        captions()
        print("Task feedback checks passed")
    }

    static func acknowledgement() {
        let start = ContinuousClock.now
        func after(_ ms:Int) -> ContinuousClock.Instant {start.advanced(by:.milliseconds(ms))}
        var feedback = TaskFeedback()
        precondition(feedback.stage == .idle && feedback.release(at:after(900)) == nil)
        precondition(feedback.begin("open my calendar",steering:false,at:start) == "On it · open my calendar")
        precondition(feedback.stage == .acknowledged && feedback.release(at:after(900)) == nil,"Nothing to show yet")

        // Early progress waits only until the acknowledgement was readable. The newest wins.
        precondition(feedback.progress("Reading Mail",at:after(50)) == after(400))
        precondition(feedback.progress("Clicking in Mail",at:after(90)) == after(400))
        precondition(feedback.latest == "Clicking in Mail")
        precondition(feedback.release(at:after(200)) == nil)
        precondition(feedback.release(at:after(400)) == "Clicking in Mail" && feedback.stage == .working)
        precondition(feedback.release(at:after(500)) == nil,"A caption is released once")
        precondition(feedback.progress("Checking the result",at:after(410)) == nil,"Later progress shows at once")

        // Slow progress replaces the acknowledgement directly.
        _ = feedback.begin("open my calendar",steering:false,at:start)
        precondition(feedback.latest.isEmpty && feedback.progress("Reading Mail",at:after(400)) == nil)
        precondition(feedback.stage == .working)

        // Ending or replacing a task drops a waiting caption.
        _ = feedback.begin("open my calendar",steering:false,at:start)
        _ = feedback.progress("Reading Mail",at:after(10))
        feedback.end()
        precondition(feedback.stage == .idle && feedback.release(at:after(900)) == nil)
        _ = feedback.begin("open my calendar",steering:false,at:start)
        _ = feedback.progress("Reading Mail",at:after(10))
        precondition(feedback.begin("the other one",steering:true,at:after(20)) == "Updating task")
        precondition(feedback.release(at:after(900)) == nil,"The earlier request's caption must not return")
    }

    static func wording() {
        func text(_ request:String) -> String {TaskFeedback.acknowledgement(for:request)}
        precondition(text("Please open my calendar.") == "On it · open my calendar")
        precondition(text("Hey Glide, can you find the train times?") == "On it · find the train times")
        precondition(text("Pleased to meet you") == "On it · Pleased to meet you")
        precondition(text("find the cheapest flight to Lisbon next Friday") == "On it · find the cheapest flight…")
        for private_ in ["my password is swordfish","type “hello Sam”","say \"hello\"","email sam@example.com",
                         "open https://example.com/a","call 555 010 9999","enter 48213","use this API key","first\nsecond",
                         "?!","please",String(repeating:"x",count:60)] {
            precondition(text(private_) == TaskFeedback.neutral,private_)
        }
    }

    static func warmUp() {
        let session = UUID().uuidString
        func available(_ assistant:Bool,_ session:String?,openAI:Bool = false,key:String = "",model:String = "") -> Bool {
            ConnectionWarmUp.available(assistant:assistant,session:session,openAI:openAI,key:key,model:model)
        }
        precondition(available(true,session))
        precondition(!available(true,""),"Signed out")
        precondition(!available(true,"expired",openAI:true,key:"k",model:"m"),"An invalid sign-in never falls back to a key")
        precondition(!available(false,session),"On-device or scoped route")
        precondition(!available(true,nil),"No cloud model chosen")
        precondition(!available(true,nil,openAI:true,model:"m") && !available(true,nil,openAI:true,key:"k"))
        precondition(available(true,nil,openAI:true,key:"k",model:"m"))

        var warm = ConnectionWarmUp()
        precondition(!warm.claim(available:false,idle:true))
        precondition(!warm.claim(available:true,idle:false),"Never during a task")
        precondition(warm.claim(available:true,idle:true),"A refused attempt must not use up the idle period")
        precondition(!warm.claim(available:true,idle:true),"Once per idle period")
        warm.rearm()
        precondition(warm.claim(available:true,idle:true))
    }

    static func latency() {
        var lines:[String] = []
        let start = ContinuousClock.now
        var trace = TaskLatency(write:{lines.append($0)})
        trace.mark(.submitToFirstFeedback,at:start)
        precondition(lines.isEmpty,"No task, no timing")
        trace.heardWord(at:start)
        trace.begin(spoken:true,at:start.advanced(by:.milliseconds(900)))
        trace.mark(.submitToFirstFeedback,at:start.advanced(by:.milliseconds(950)))
        trace.mark(.submitToFirstFeedback,at:start.advanced(by:.milliseconds(990)))
        precondition(lines == [
            #"GLIDE_LATENCY {"stage":"endOfSpeechToSubmit","input":"spoken","ms":900.0}"#,
            #"GLIDE_LATENCY {"stage":"submitToFirstFeedback","input":"spoken","ms":50.0}"#])
        trace.end()
        trace.mark(.submitToFirstAction)
        trace.begin(spoken:false)
        precondition(lines.count == 2,"Speech timing must not leak into a typed task")
        var off = TaskLatency(write:nil)
        off.begin(spoken:false)
        off.mark(.submitToFirstFeedback)
    }

    static func captions() {
        precondition(GlideActivity.title("Observing Mail","Reading current view of Mail.") == "Reading Mail")
        precondition(GlideActivity.title("Working in Mail","Entering text") == "Typing in Mail")
        precondition(GlideActivity.title("Working in Mail","Waiting for the window to update") == "Waiting for Mail")
        // The detail can name a control or key. The caption never does.
        for detail in ["Selecting “Private label”","Choosing File › Private label","Pressing Private label"] {
            let title = GlideActivity.title("Working in Mail",detail)
            precondition(title.hasSuffix(" in Mail") && !title.contains("Private"),title)
        }
        precondition(GlideActivity.title("Working in Mail","Something new") == "Working in Mail")
        precondition(GlideActivity.title("Waiting for you","Paused") == "Waiting for you")
    }
}

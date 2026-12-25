// Exercise the real AppKit panel without starting MCP, networking or a microphone.
import SwiftUI

final class TurnSignal { func signal() {} }
public final class GlideVoiceSession: ObservableObject {
  var speechStarted: (() -> Void)?, speechEnded: (() -> Void)?, clarification: ((String) -> Void)?,
    receive: ((String) -> Void)?, failed: ((String) -> Void)?
  var enabled = false, phase = "", speaking = false, meter = 0, caption = ""
  func start() { enabled = true }
  func stop() { enabled = false }
}
struct VoiceWaveform: View {
  let meter: Int
  var body: some View { EmptyView() }
}
struct ReplyOverlay {
  func hide() {}
  func show(_ t: String, from: NSPanel) {}
}
enum ReplyMarkdown { static func text(_ t: String) -> String { t } }
enum TaskSession { enum Reply { static func fits(_ t: String) -> Bool { true } } }
enum SubmissionFence { static func fits(_ t: String) -> Bool { true } }
enum Conversation { static func phrase(_ t: String) -> String { t } }
@main struct Test {
  @MainActor static func main() {
    NSApplication.shared.setActivationPolicy(.accessory)
    NSApplication.shared.finishLaunching()
    let b = HarnessBar()
    func visible() -> Bool {
      RunLoop.current.run(until: Date().addingTimeInterval(0.1))
      let w = NSApp.windows.first { $0.title == "Glide · Agent" }
      return w?.isVisible == true
    }
    var paused = false
    b.onUserClose = { paused = true }
    b.beginCall()
    b.sessionActive = true
    b.display("Working…")
    precondition(visible())
    precondition(b.betweenTurns(trusted: true) && !visible() && !paused && b.sessionActive)
    b.beginCall()
    b.display("Reading controls…")
    precondition(visible() && !paused)
    precondition(!b.betweenTurns(trusted: false) && visible())
    b.voice.start()
    precondition(!b.betweenTurns(trusted: true) && visible())
    b.voice.stop()
    b.draft = "sample"
    precondition(!b.betweenTurns(trusted: true) && visible())
    b.close()
    precondition(paused && !visible())
    print("PASS visible, idle, redisplay, temporary access, voice, draft, stop")
  }
}

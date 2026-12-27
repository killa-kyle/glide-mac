import SwiftUI

/// SwiftUI owns the scenes. AppDelegate selects the launch path and owns the composer.
@main struct Glide: App {
    @Environment(\.openWindow) private var openWindow
    @NSApplicationDelegateAdaptor(AppDelegate.self) var delegate
    var body: some Scene {
        Window("Glide",id:"main") {
            Panel(agent:delegate.agent)
        }.windowResizability(.contentSize).windowStyle(.hiddenTitleBar)
        .defaultLaunchBehavior(.suppressed).restorationBehavior(.disabled)
        .commands {
            UpdateCommand(agent: delegate.agent)
            CommandMenu("Session") {
                VoiceCommands(agent:delegate.agent,delegate:delegate)
                Divider()
                Button("Debug Log…") {openWindow(id:"debug-log")}
            }
            CommandGroup(after:.windowArrangement) {
                Button("Glide Controls…"){openWindow(id:"main")}.keyboardShortcut("d",modifiers:[.command,.shift])
                Button("Control Computer"){delegate.showComposer()}.keyboardShortcut("g",modifiers:[.shift,.command])
            }
        }
        Window("Glide Debug Log",id:"debug-log") {
            DebugLogView(log:delegate.agent.debugLog)
        }.defaultSize(width:660,height:420).defaultLaunchBehavior(.suppressed)
         .restorationBehavior(.disabled)
        Settings { TaskSettings(agent:delegate.agent) }
    }
}

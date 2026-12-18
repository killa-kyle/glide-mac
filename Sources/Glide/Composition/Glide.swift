import SwiftUI
import ScreenCaptureKit

@main struct Glide: App {
    @Environment(\.openWindow) private var openWindow
    @NSApplicationDelegateAdaptor(Delegate.self) var delegate
    var body: some Scene {
        Window("Glide",id:"main") {
            Panel(agent:delegate.agent)
        }.windowResizability(.contentSize).windowStyle(.hiddenTitleBar)
        .defaultLaunchBehavior(.suppressed)
        .commands {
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
        Settings { TaskSettings() }
    }
}

@MainActor final class Delegate: NSObject, NSApplicationDelegate, ObservableObject {
    let agent = TaskSession(archive:.local())
    private var welcome:NSWindow?
    private var connected = false
    private var composer:ComposerPanel?
    @Published private(set) var composerVisible = false
    func toggleComposer() {
        if composer?.isVisible == true {
            composer?.stopAndHide()
        } else {showComposer()}
    }
    func showComposer() {
        guard connected else {showWelcome();return}
        if composer == nil {
            composer = ComposerPanel(agent:agent)
            composer?.onHide = { [weak self] in self?.composerVisible = false }
        }
        composer?.makeKeyAndOrderFront(nil)
        composerVisible = true
    }
    private func installReopenHandler() {
        NSAppleEventManager.shared().setEventHandler(self,andSelector:#selector(reopen(_:reply:)),
            forEventClass:AEEventClass(kCoreEventClass),andEventID:AEEventID(kAEReopenApplication))
    }
    @objc private func reopen(_ event:NSAppleEventDescriptor,reply:NSAppleEventDescriptor) {
        toggleComposer()
    }
    func applicationDidFinishLaunching(_ notification: Notification) {
        installReopenHandler()
        NSApp.activate(ignoringOtherApps:true)
        if UserDefaults.standard.bool(forKey:"ChatGPT.selected") {
            Task { @MainActor [weak self] in
                guard let self else {return}
                let saved = try? await ChatGPTSignIn.restore()
                guard !connected else {return}
                if let saved {enter(saved)} else {showWelcome()}
            }
        } else if UserDefaults.standard.bool(forKey:"UseLocal") {
            enter(nil)
        } else {showWelcome()}
    }

    private func enter(_ token:String?) {
        connected = true
        if let token {
            agent.route = .chatGPT
            agent.route.planSession = token
        } else {agent.route = TaskRoute(desktopEngine:true)}
        UserDefaults.standard.set(token != nil,forKey:"ChatGPT.selected")
        UserDefaults.standard.set(token == nil,forKey:"UseLocal")
        welcome?.close()
        welcome = nil
        NSApp.activate(ignoringOtherApps:true)
        showComposer()
    }

    private func showWelcome() {
        if let welcome {welcome.makeKeyAndOrderFront(nil);return}
        let view = Welcome { [weak self] token in self?.enter(token) }
        let window = NSWindow(contentViewController:NSHostingController(rootView:view))
        window.isReleasedWhenClosed = false
        window.styleMask = [.titled,.closable,.fullSizeContentView]
        window.title = "Glide"
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.center()
        welcome = window
        window.makeKeyAndOrderFront(nil)
    }
    func applicationWillTerminate(_ notification:Notification) {agent.stop()}
    func applicationShouldTerminateAfterLastWindowClosed(_ sender:NSApplication) -> Bool { false }
}

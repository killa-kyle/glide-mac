import SwiftUI

/// Owns one process. The stdio server runs only when a host launches
/// the executable with --mcp. The Dock always controls the desktop composer.
@MainActor final class AppDelegate: NSObject, NSApplicationDelegate, ObservableObject {
    let agent = TaskSession(archive:CommandLine.arguments.contains("--mcp") ? nil : .local())
    private var welcome:NSWindow?
    private var connected = false
    private var composer:ComposerPanel?
    private let flight = ParachuteFlight()
    @Published private(set) var composerVisible = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        #if GLIDE_VOICE_CHECKS
        if CommandLine.arguments.contains("--voice-device-check") || CommandLine.arguments.contains("--voice-interrupt-check") {
            Task {
                do {
                    if CommandLine.arguments.contains("--voice-device-check") { try await checkLiveMicrophone() }
                    else { try await checkSpeechRun() }
                    exit(0)
                } catch {
                    print(error.localizedDescription)
                    exit(1)
                }
            }
            return
        }
        #endif
        if CommandLine.arguments.contains("--mcp") {
            launchMCP()
            return
        }
        AppRegistration.refresh()
        launchDesktop()
    }

    // MARK: - Desktop startup

    private func launchDesktop() {
        installReopenHandler()
        NSApp.activate(ignoringOtherApps:true)
        if UserDefaults.standard.bool(forKey:"ChatGPT.selected") {
            Task { @MainActor [weak self] in
                guard let self else {return}
                let saved = try? await ChatGPTSignIn.restore()
                guard !connected else {return}
                if let saved {
                    var route = TaskRoute.chatGPT
                    route.planSession = saved
                    enter(route)
                } else {showWelcome()}
            }
        } else if UserDefaults.standard.bool(forKey:"UseLocal") {
            enter(TaskRoute(desktopEngine:true))
        } else {showWelcome()}
    }

    private func enter(_ route: TaskRoute) {
        guard !connected else { return }
        connected = true
        agent.route = route
        if route.planSession != nil { agent.route.pictures = agent.screenPictures.allowed }
        UserDefaults.standard.set(route.planSession != nil, forKey: "ChatGPT.selected")
        UserDefaults.standard.set(route.apple, forKey: "UseLocal")
        welcome?.close()
        welcome = nil
        NSApp.activate(ignoringOtherApps:true)
        AccessibilitySetup.shared.present { [weak self] in
            guard let self else {return}
            ScreenPictureSetup.shared.askIfNeeded(agent) { [weak self] in self?.showComposer() }
        }
    }

    private func showWelcome() {
        if let welcome {welcome.makeKeyAndOrderFront(nil);return}
        let view = Welcome { [weak self] route in self?.enter(route) }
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
    // MARK: - Host startup

    private func launchMCP() {
        NSApp.setActivationPolicy(.accessory)
        Task { @MainActor in
            let driver = GlideMacDriver(voice: GlideVoiceSession(readReplies: { UserDefaults.standard.bool(forKey:"ReadReplies") }))
            await GlideRuntimeTrace.$sink.withValue(GlideTraceOutput.sink) {
                await GlideServer(driver:driver).serve()
            }
            NSApp.terminate(nil)
        }
    }

    // MARK: - Composer and Dock lifecycle

    func toggleComposer() {
        if composer?.isVisible == true {
            composer?.stopAndHide()
        } else {showComposer()}
    }
    func showComposer() {
        guard connected else {showWelcome();return}
        if composer == nil {
            composer = ComposerPanel(agent:agent)
            composer?.onHide = { [weak self] in self?.flight.cancel();self?.composerVisible = false }
        }
        composer?.present()
        composerVisible = true
    }
    private func installReopenHandler() {
        NSAppleEventManager.shared().setEventHandler(self,andSelector:#selector(reopen(_:reply:)),
            forEventClass:AEEventClass(kCoreEventClass),andEventID:AEEventID(kAEReopenApplication))
    }
    @objc private func reopen(_ event:NSAppleEventDescriptor,reply:NSAppleEventDescriptor) {
        let origin = NSEvent.mouseLocation
        let opening = composer?.isVisible != true
        toggleComposer()
        if opening, let composer, composer.isVisible {
            flight.start(from:origin,to:composer)
        }
    }

    func applicationWillTerminate(_ notification:Notification) {agent.stop()}
    func applicationShouldTerminateAfterLastWindowClosed(_ sender:NSApplication) -> Bool { false }
}

/// Keep the MCP protocol on stdout. Only an explicit diagnostic launch emits metrics.
enum GlideTraceOutput {
    static let sink: GlideRuntimeTrace.Sink? = {
        guard CommandLine.arguments.contains("--glide-benchmark-usage") ||
              CommandLine.arguments.contains("--glide-runtime-trace") else { return nil }
        return { event in
            guard let data = try? JSONEncoder().encode(event) else { return }
            try? FileHandle.standardError.write(contentsOf: Data("GLIDE_TRACE ".utf8) + data + Data([10]))
        }
    }()
}

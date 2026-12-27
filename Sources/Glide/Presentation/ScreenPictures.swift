import SwiftUI

/// Asks once per account. Quitting without an answer leaves pictures off and asks again next time.
@MainActor final class ScreenPictureSetup {
    static let shared = ScreenPictureSetup()
    private var panel:NSPanel?
    private var completion:(()->Void)?

    func askIfNeeded(_ agent:TaskSession,then resume:@escaping ()->Void = {}) {
        guard agent.connectedToChatGPT, agent.screenPictures.answer == .notAsked else {resume();return}
        present(agent,then:resume)
    }

    func present(_ agent:TaskSession,then resume:@escaping ()->Void = {}) {
        let previous = completion
        completion = {previous?();resume()}
        if let panel {panel.makeKeyAndOrderFront(nil);return}
        let view = ScreenPictureGuide(agent:agent,destination:agent.pictureDestination) { [weak self] in self?.close() }
        let window = NSPanel(contentViewController:NSHostingController(rootView:view))
        window.styleMask = [.titled,.fullSizeContentView]
        window.title = "Screen pictures"
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.isReleasedWhenClosed = false
        window.hidesOnDeactivate = false
        window.level = .floating
        window.center()
        panel = window
        window.makeKeyAndOrderFront(nil)
    }

    /// Also called when the connection changes, so an answer never applies to another account.
    func close() {
        let resume = completion
        completion = nil
        panel?.close()
        panel = nil
        resume?()
    }
}

private struct ScreenPictureGuide:View {
    let agent:TaskSession
    let destination:String
    let done:()->Void
    @State private var chosen:Bool

    init(agent:TaskSession,destination:String,done:@escaping ()->Void) {
        self.agent = agent
        self.destination = destination
        self.done = done
        _chosen = State(initialValue:agent.route.pictures)
    }

    private func turnOn() {
        agent.setScreenPictures(true)
        if agent.screenPictures.access.request() {done()} else {chosen = true}
    }

    var body:some View {
        VStack(spacing:16) {
            Image(systemName:chosen ? "lock.shield" : "macwindow.badge.plus")
                .font(.system(size:34)).foregroundStyle(.blue).accessibilityHidden(true)
            if chosen {permission} else {question}
        }.fixedSize(horizontal:false,vertical:true).padding(28).frame(width:408)
    }

    @ViewBuilder private var question:some View {
        Text("Let Glide see your screen?").font(.system(size:23,weight:.semibold))
        Text("Glide works much better when it can see what you see. While it works on a task, it sends pictures of your screen to \(destination).")
            .foregroundStyle(.secondary).multilineTextAlignment(.center)
        VStack(alignment:.leading,spacing:12) {
            SwiftUI.Label("Pictures show the whole screen Glide is working on, including menus and private content in apps it’s allowed to see.",systemImage:"eye")
            SwiftUI.Label("No pictures are sent between tasks.",systemImage:"pause.circle")
            SwiftUI.Label("You can turn this off at any time in Glide Settings.",systemImage:"gearshape")
        }.symbolRenderingMode(.hierarchical).frame(maxWidth:.infinity,alignment:.leading)
        // Neither choice is the default button, so a stray Return cannot opt in.
        HStack(spacing:12) {
            Button {agent.setScreenPictures(false);done()} label:{Text("Not now").frame(maxWidth:.infinity)}
                .buttonStyle(.bordered).keyboardShortcut(.cancelAction)
            Button {turnOn()} label:{Text("Turn on").frame(maxWidth:.infinity)}
                .buttonStyle(.borderedProminent)
        }.controlSize(.large)
        Text("We recommend turning it on. With Not now, Glide uses app text only.")
            .font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center)
    }

    @ViewBuilder private var permission:some View {
        Text("Screen pictures need permission").font(.system(size:23,weight:.semibold))
        Text("Screen pictures are on, but Glide can’t see your screen yet. Turn on Glide under Screen Recording in System Settings.")
            .foregroundStyle(.secondary).multilineTextAlignment(.center)
        ScreenRecordingButton(access:agent.screenPictures.access).controlSize(.large)
        Text("macOS may ask you to quit and reopen Glide. Until then, Glide uses app text only.")
            .font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center)
        Button("Set up later",action:done).buttonStyle(.link).keyboardShortcut(.cancelAction)
            .task {
                while !Task.isCancelled {
                    if agent.screenPictures.access.permitted() {done();return}
                    do {try await Task.sleep(for:.milliseconds(550))} catch {return}
                }
            }
    }
}

private struct ScreenRecordingButton:View {
    let access:ScreenRecordingAccess
    @State private var failed = false
    var body:some View {
        Button("Open Screen Recording") {
            // The request adds Glide to the list, so its switch is there to turn on.
            _ = access.request()
            failed = !NSWorkspace.shared.open(URL(string:"x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")!)
        }.buttonStyle(.borderedProminent)
        if failed {
            Text("Go to System Settings → Privacy & Security → Screen Recording.").foregroundStyle(.secondary)
        }
    }
}

/// The same switch in Settings and in the connection sheet.
struct ScreenPictureSetting:View {
    @ObservedObject var agent:TaskSession
    var body:some View {
        VStack(alignment:.leading,spacing:8) {
            Toggle(ScreenPictureGap.name,isOn:Binding(get:{agent.route.pictures},set:{ on in
                agent.setScreenPictures(on)
                if on {_ = agent.screenPictures.access.request()}
                // An answer given here also settles the setup question.
                ScreenPictureSetup.shared.close()
            }))
            Text("While Glide works on a task, it sends pictures of the whole screen it’s working on to \(agent.pictureDestination), including menus and private content in apps it’s allowed to see. No pictures are sent between tasks. When this is off, Glide uses app text only.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
            ScreenPicturePermissionNotice(agent:agent)
        }
    }
}

/// Visible for as long as pictures are on and macOS has not confirmed permission.
struct ScreenPicturePermissionNotice:View {
    @ObservedObject var agent:TaskSession
    @State private var permitted = false

    var body:some View {
        VStack(alignment:.leading,spacing:8) {
            if agent.canSendPictures && agent.route.pictures && !permitted {
                SwiftUI.Label("Screen pictures are on, but Glide can’t see your screen yet. Allow Screen Recording. macOS may ask you to quit and reopen Glide.",systemImage:"exclamationmark.triangle")
                    .font(.callout).foregroundStyle(.orange).fixedSize(horizontal:false,vertical:true)
                ScreenRecordingButton(access:agent.screenPictures.access)
            }
        }.task {
            while !Task.isCancelled {
                permitted = agent.screenPictures.access.permitted()
                do {try await Task.sleep(for:.seconds(1))} catch {return}
            }
        }
    }
}

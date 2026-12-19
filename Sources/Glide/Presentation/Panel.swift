import SwiftUI

struct Panel: View {
    @ObservedObject var agent:TaskSession
    @Environment(\.openWindow) private var openWindow
    var body: some View {
        VStack(alignment:.leading,spacing:16) {
            HStack(spacing:10) {
                Image(nsImage:NSApp.applicationIconImage).resizable().frame(width:32,height:32)
                Text("Glide").font(.title2.bold())
                Spacer()
                Button {openWindow(id:"debug-log")} label:{
                    SwiftUI.Label("Debug Log",systemImage:"list.bullet.rectangle")
                }.buttonStyle(.borderless)
                SettingsLink {Image(systemName:"gearshape").font(.title3)}
                    .buttonStyle(.borderless).accessibilityLabel("Settings").help("Settings")
            }.padding(.top,9)
            AgentPanel(agent:agent)
        }
        .frame(width:620).padding(20).background(.regularMaterial)
    }
}

struct CursorSpeedPicker:View {
    @AppStorage(CursorSpeed.preference) private var speed = CursorSpeed.balanced
    var body:some View {
        Picker("Cursor speed",selection:$speed) {
            ForEach(CursorSpeed.allCases,id:\.self) {Text($0.rawValue).tag($0)}
        }.pickerStyle(.menu)
    }
}

struct VoiceCommands:View {
    @ObservedObject var agent:TaskSession
    @ObservedObject var delegate:AppDelegate
    var body:some View {
        Button(delegate.composerVisible ? "Hide Composer":"Show Composer"){delegate.toggleComposer()}
            .disabled(agent.active || agent.busy || agent.voice.enabled)
        Button(agent.voice.enabled ? "Stop Voice":"Start Voice"){agent.listen()}.keyboardShortcut("d",modifiers:.command)
        CursorSpeedPicker().disabled(agent.active)
        Button("Interrupt reply"){agent.voice.interrupt()}.keyboardShortcut(".",modifiers:.command)
            .disabled(!agent.voice.speaking)
        Button("Stop Glide"){agent.stop()}.disabled(!agent.active && !agent.voice.enabled && !agent.busy)
        Divider()
        Button("New conversation"){agent.newConversation()}
    }
}

import SwiftUI

struct Panel: View {
    @ObservedObject var agent:TaskSession
    var body: some View {
        AgentPanel(agent:agent)
            .frame(width:510).padding(.horizontal,24).padding(.bottom,22).padding(.top,16)
            .background(.regularMaterial)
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

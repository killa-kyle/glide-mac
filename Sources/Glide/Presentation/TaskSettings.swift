import SwiftUI
import ScreenCaptureKit

struct TaskSettings:View {
    @ObservedObject var agent:TaskSession
    @ObservedObject var prefs = TaskPreferences.shared
    @AppStorage(SignedMCPHost.key) private var trustedHost = ""
    @AppStorage(SignedMCPHost.delegationKey) private var approvalHost = ""
    @State private var warn = false
    var body:some View {
        VStack(alignment:.leading,spacing:16) {
            Text("How should Glide approve actions?").font(.title2.weight(.semibold))
            VStack(spacing:0) {
                ForEach(ApprovalMode.allCases,id:\.self) { mode in
                    Button {
                        if mode == .full {warn = true} else { prefs.mode = mode }
                    } label: {
                        HStack(spacing:14) {
                            Image(systemName:mode.symbol).font(.title2).frame(width:28)
                            VStack(alignment:.leading,spacing:4) {
                                Text(mode.rawValue).font(.headline)
                                Text(mode.subtitle).foregroundStyle(mode == .full ? Color.orange : .secondary).fixedSize(horizontal:false,vertical:true)
                            }
                            Spacer()
                            if prefs.mode == mode {Image(systemName:"checkmark").font(.headline).foregroundStyle(.primary)}
                        }.foregroundStyle(mode == .full ? Color.orange : .primary)
                         .padding(15).contentShape(Rectangle())
                    }.buttonStyle(.plain).accessibilityAddTraits(prefs.mode == mode ? .isSelected : [])
                    if mode != .custom {Divider().padding(.leading,58)}
                }
            }.background(.quaternary,in:RoundedRectangle(cornerRadius:18))
            if prefs.mode == .custom {
                HStack {
                    ForEach(["fill","press","check","uncheck"],id:\.self) { key in
                        Toggle(key.capitalized,isOn:Binding(get:{prefs.allowed.contains(key)},set:{ on in
                            if on {prefs.allowed.insert(key)} else {prefs.allowed.remove(key)}
                        }))
                    }
                }
            }
            if agent.canSendPictures {
                Divider()
                ScreenPictureSetting(agent:agent)
                Divider()
            }
            Toggle("Allow macOS system shortcuts in Auto mode",isOn:$prefs.symbolicHotKeys)
                .help("Trusted agents can navigate and search with Spotlight. Screenshots and changes to system settings still require review.")
            Toggle("Prepare a trusted window when the composer gets focus",isOn:$prefs.warmCapture)
            Text("Starts local screen capture of the last active trusted window for up to five seconds. No audio, uploads or actions on focus.").font(.callout).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
            if !trustedHost.isEmpty {
                Text("Trusted MCP host · "+trustedHost)
                Toggle("Let this host manage MCP approvals",isOn:Binding(
                    get:{ !trustedHost.isEmpty && approvalHost == trustedHost },
                    set:{ approvalHost = $0 ? trustedHost : "" }
                ))
                Text("With Auto-select apps on, all connections from this signed host can read and control eligible apps, including sending and deleting, even when the Glide composer asks first. Glide cannot see individual chat modes.").font(.caption).fixedSize(horizontal:false,vertical:true)
                Button("Forget trusted host") {approvalHost = ""; trustedHost = ""}
            }
            Text("Applies to Agent across launches. Risk checks use labels and can miss consequences. Stop cancels future steps. By default, trusted MCP connections require Auto and Full access.").font(.callout).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
        }.padding(22).frame(width:490)
          .alert("Enable Full access?",isPresented:$warn) {
            Button("Cancel",role:.cancel){}
            Button("Enable full access",role:.destructive){prefs.mode = .full}
          } message:{Text("Glide can send or delete without asking. In Auto mode, the agent can control any regular app except Glide and excluded credential apps. It can share window titles, text and, if you turned them on, screen pictures throughout the conversation. This stays on until you change it.")}
    }
}

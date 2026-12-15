import SwiftUI
struct Problem: LocalizedError {
    let errorDescription: String?
    init(_ description: String) { errorDescription = description }
}
@main struct Glide: App {
    var body: some Scene {
        Window("Glide",id:"main") { Workspace() }
          .windowResizability(.contentSize)
          .windowStyle(.hiddenTitleBar)
    }
}
struct Workspace: View {
    @State var recording = false

    var body: some View {
        VStack(alignment:.leading,spacing:16) {
            HStack {
                Image(nsImage:NSApp.applicationIconImage).resizable().frame(width:44,height:44)
                Text("Glide").font(.largeTitle.bold())
                Spacer()
                if !recording {
                    Button("Permissions") {
                        _ = AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt":true] as CFDictionary)
                    }
                }
            }
            DesktopPanel(recording:$recording)
        }.padding(24).background(.regularMaterial)
    }
}

import SwiftUI
import ApplicationServices

// Local commands. UI text is data and can never introduce new instructions.
@MainActor final class Desktop: ObservableObject {
    @Published var application = ""
    @Published var instructions = ""
    @Published var status = "Choose a running app with one standard window."
    @Published var record = false
    @Published var movie = ""
    @Published var debug = false
    @Published var events = [String]()
    @Published var busy = false
    private var work: Task<Void,Never>?
    private var generation = UUID()
    static let sample = #"Open "Receipt"; Read "Total"; Open "Job log"; Fill "Render cost"; Open "Receipt"; Read "GPU hours"; Open "Job log"; Fill "Hours used"; Check "Logged""#
    private var practice: NSRunningApplication?
    @Published var preparing = false
    func prepare() {
        guard !busy, !preparing else { return }
        preparing = true
        let url = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/Glide Practice.app")
        let config = NSWorkspace.OpenConfiguration()
        config.activates = false
        config.createsNewApplicationInstance = true
        let window = NSApp.keyWindow
        Task {
            defer { preparing = false }
            do {
                let helper = try await NSWorkspace.shared.openApplication(at:url,configuration:config)
                guard helper.bundleURL?.resolvingSymlinksInPath() == url.resolvingSymlinksInPath() else { throw Problem("Unexpected practice app") }
                practice = helper
                if let window, let frame = window.screen?.visibleFrame, frame.width > window.frame.width+500 {
                    window.setFrameTopLeftPoint(NSPoint(x:frame.maxX-475-window.frame.width,y:frame.midY+window.frame.height/2))
                }
                application = "Glide Practice"
                instructions = Self.sample
                record = false
                debug = true
                events = []
                status = "Review the nine steps, then Run steps. Only the sample window will change."
            } catch { status = "Could not open the bundled practice window." }
        }
    }
    func stop() {
        generation = UUID()
        work?.cancel()
        busy = false
        status = "Stopped"
    }
    func run() {
        stop()
        let token = generation
        let steps = instructions.split(separator:";").map { $0.trimmingCharacters(in:.whitespacesAndNewlines).trimmingCharacters(in:CharacterSet(charactersIn:".")) }
        let sampleTarget = application.caseInsensitiveCompare("Glide Practice") == .orderedSame
        if instructions == Self.sample && !sampleTarget {
            status = "Choose Try sample to run these steps in a fresh practice window."
            return
        }
        let apps = sampleTarget ? [practice].compactMap { $0 }.filter { !$0.isTerminated } : NSWorkspace.shared.runningApplications.filter {
            $0.localizedName?.caseInsensitiveCompare(application) == .orderedSame && $0.processIdentifier != getpid()
        }
        guard AXIsProcessTrusted(), apps.count == 1, let app = apps.first, !steps.isEmpty, steps.count <= 10 else {
            status = "Check Accessibility and the target. For practice, choose Try sample again."
            return
        }
        events.removeAll()
        busy = true
        status = "Starting"
        work = Task { [self] in
            defer { if generation == token { busy = false } }
            var demo: DemoRecorder?
            do {
                if record {
                    record = false
                    demo = try await DemoRecorder.create(app:app)
                    try Task.checkCancellation()
                    demo?.start()
                    status = "Recording · starting in 2 seconds"
                    try await Task.sleep(for:.seconds(2))
                }
                let session = try DesktopWindow(app)
                session.trace = { [weak self] line in
                    guard let self, self.debug, self.generation == token else {return}
                    self.events = Array((self.events+[line]).suffix(6))
                }
                var value = ""
                var readings = [(String,Double)]()
                let actionStart = CACurrentMediaTime()
                for (i,step) in steps.enumerated() {
                    try Task.checkCancellation()
                    status = "Step \(i+1) · \(step)"
                    await Task.yield()
                    let parts = step.components(separatedBy:"\"")
                    let verb = parts[0].trimmingCharacters(in:.whitespaces).lowercased()
                    let label = parts.count == 3 && parts[2].isEmpty ? parts[1] : ""
                    if verb == "open newest dated link" {
                        try session.openNewest()
                    } else if verb == "use lowest" || verb == "use highest" {
                        guard readings.count >= 2 else { throw Problem("Need two readings") }
                        let sorted = readings.sorted { verb == "use lowest" ? $0.1 < $1.1 : $0.1 > $1.1 }
                        guard sorted[0].1 != sorted[1].1 else { throw Problem("Tied readings") }
                        value = sorted[0].0
                        session.trace(verb+"  →  "+value)
                    } else if verb.hasPrefix("wait "), let seconds = Int(verb.dropFirst(5)), (1...20).contains(seconds) {
                        try await Task.sleep(for:.seconds(seconds))
                    } else {
                        guard !label.isEmpty else { throw Problem("Use a quoted label") }
                        switch verb {
                        case "open", "switch to":
                            try await session.press(label,check:false)
                        case "check":
                            try await session.press(label,check:true)
                        case "read":
                            let reading = try session.read(label)
                            value = reading.0
                            readings.append((try session.title(),reading.1))
                        case "fill":
                            try await session.fill(label,value)
                        default: throw Problem("Unknown action: "+verb)
                        }
                    }
                    try await Task.sleep(for:.milliseconds(sampleTarget ? 1150 : 350))
                }
                try Task.checkCancellation()
                status = "Finished · \(Int((CACurrentMediaTime()-actionStart)*1000)) ms · \(value)"
            } catch {
                if generation == token { status = "Stopped · "+error.localizedDescription }
            }
            if let demo {
                try? await Task.sleep(for:.seconds(2))
                movie = await demo.finish()
            }
        }
    }
}

struct DesktopPanel: View {
    @Binding var recording: Bool
    @StateObject private var runner = Desktop()
    @State private var model = false
    @State private var share = false
    var body: some View {
        VStack(alignment:.leading,spacing:16) {
            HStack {
                Text("Desktop").font(.system(size:23,weight:.semibold))
                Spacer()
                if !recording {
                    Button("Share a link…"){share=true}.disabled(runner.busy)
                    Button("Try sample") { runner.prepare() }.disabled(runner.busy || runner.preparing)
                    if !AXIsProcessTrusted() {
                        Button("Enable Accessibility") {
                            _ = AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt":true] as CFDictionary)
                        }
                    }
                }
                Text("●  LOCAL ACTIONS").font(.caption.monospaced()).foregroundStyle(.mint)
            }
            Divider()
            HStack {
                Text("TARGET").font(.caption.monospaced()).foregroundStyle(.secondary)
                Menu("Choose app") {
                    ForEach(NSWorkspace.shared.runningApplications.filter { $0.activationPolicy == .regular && $0.processIdentifier != getpid() && $0.bundleIdentifier != "org.glideapp.practice" },id: \.processIdentifier) { app in
                        if let name = app.localizedName {
                            Button(name) {
                                if runner.instructions == Desktop.sample { runner.instructions = "" }
                                runner.application = name
                            }
                        }
                    }
                }.fixedSize().disabled(runner.busy)
                TextField("Application",text:$runner.application).disabled(runner.busy).textFieldStyle(.plain)
                if !recording {Button("Connect a model…"){model=true}.disabled(runner.busy)}
            }
            VStack(alignment:.leading,spacing:10) {
                Text("STEPS").font(.caption.monospaced()).foregroundStyle(.secondary)
                if recording {
                    ForEach(Array(runner.instructions.split(separator:";").enumerated()),id:\.offset) { i,item in
                        HStack {
                            Text(String(format:"%02d",i+1)).foregroundStyle(.secondary)
                            Text(item.trimmingCharacters(in:.whitespaces))
                        }.font(.system(size:15,design:.monospaced)).foregroundStyle(runner.status.hasPrefix("Step "+String(i+1)+" ") ? Color.mint : .primary)
                    }
                } else {
                    TextField("Steps",text:$runner.instructions,axis:.vertical).lineLimit(1...4).textFieldStyle(.roundedBorder).disabled(runner.busy)
                    Text("Enter steps or connect a model to draft them. Run steps uses macOS Accessibility to press controls and edit fields in the target app. Stop leaves completed changes in place.").font(.callout).foregroundStyle(.secondary)
                }
            }.padding(16).frame(maxWidth:.infinity,alignment:.leading).background(.black.opacity(0.24))
            HStack {
                Toggle("Inspect",isOn:$runner.debug).onChange(of:runner.debug) { _,on in if !on {runner.events=[]} }
                if !recording {
                    Toggle("Record both windows · 30s max · silent",isOn:$runner.record).disabled(runner.busy)
                }
                Spacer()
                Button("Stop steps"){runner.stop()}.disabled(!runner.busy)
                Button("Run steps"){recording=runner.record;runner.run();if !runner.busy {recording=false}}.disabled(runner.busy).buttonStyle(.borderedProminent).tint(.blue)
            }
            if runner.debug {
                VStack(alignment:.leading,spacing:7) {
                    Text("ACCESSIBILITY   /   RECENT MATCHES").font(.caption.monospaced()).foregroundStyle(.secondary)
                    ForEach(Array(runner.events.enumerated()),id:\.offset) { _,line in
                        Text(line).font(.system(size:13,design:.monospaced)).lineLimit(1).truncationMode(.middle)
                    }
                }.frame(maxWidth:.infinity,minHeight:152,alignment:.topLeading)
            }
            Divider()
            Text(runner.status).font(.body.monospaced()).foregroundStyle(.mint).lineLimit(2).textSelection(.enabled)
            if !recording && !runner.movie.isEmpty {Text(runner.movie).font(.caption)}
        }.disabled(runner.preparing).onChange(of:runner.busy) { _,busy in if !busy {recording=false} }
         .sheet(isPresented:$share) { SharePanel() }
         .sheet(isPresented:$model) { ModelPanel(steps:$runner.instructions) }
         .frame(width:620).onDisappear {runner.stop()}
    }
}

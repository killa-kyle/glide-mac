import SwiftUI
import ApplicationServices

/// The system owns permission. Dropping the app alone never completes setup.
@MainActor final class AccessibilitySetup {
    static let shared = AccessibilitySetup()
    private var panel:NSPanel?
    private var completion:(()->Void)?

    func present(then resume:@escaping ()->Void) {
        guard !AXIsProcessTrusted() else {resume();return}
        completion = resume
        if let panel {panel.makeKeyAndOrderFront(nil);return}
        let view = AccessGuide { [weak self] in self?.finish() }
        let window = NSPanel(contentViewController:NSHostingController(rootView:view))
        window.styleMask = [.titled,.fullSizeContentView]
        window.title = "Set up Glide"
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.isReleasedWhenClosed = false
        window.hidesOnDeactivate = false
        window.level = .floating
        window.center()
        panel = window
        window.makeKeyAndOrderFront(nil)
    }

    private func finish() {
        let resume = completion
        completion = nil
        panel?.close()
        panel = nil
        resume?()
    }
}

private struct AccessGuide:View {
    let done:()->Void
    @State private var dragging = false
    @State private var start = Date()
    @State private var opened = false
    @State private var failed = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private func openSettings() {
        AppRegistration.refresh(force: true)
        if let panel = NSApp.windows.first(where:{$0.title == "Set up Glide"}),
           let area = panel.screen?.visibleFrame {
            panel.setFrameOrigin(NSPoint(x:area.minX+18,y:area.midY-panel.frame.height/2))
        }
        failed = !NSWorkspace.shared.open(URL(string:"x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!)
        opened = !failed
    }

    var body:some View {
        VStack(spacing:16) {
            Text("Let Glide control your Mac").font(.system(size:23,weight:.semibold))
            Text("Glide needs Accessibility to click and type in apps for you. You can turn it off at any time.")
                .foregroundStyle(.secondary).multilineTextAlignment(.center)
            ZStack {
                RoundedRectangle(cornerRadius:18).fill(.blue.opacity(0.08))
                if dragging {
                    TimelineView(.animation(paused:reduceMotion)) { clock in
                        let t = reduceMotion ? 0 : clock.date.timeIntervalSince(start) * 2.6
                        Parachutist().frame(width:62,height:72)
                            .rotationEffect(.degrees(7*sin(t)))
                            .offset(x:18*sin(t),y:reduceMotion ? 0 : -16 + 32 * min(1,t/5))
                    }.allowsHitTesting(false)
                }
                AppDrag(dragging:$dragging).frame(width:78,height:78)
                    .opacity(dragging ? 0.01 : 1)
                    .accessibilityLabel("Drag Glide into Accessibility")
            }.frame(height:116).onChange(of:dragging) { _,active in if active {start = Date()} }
            VStack(alignment:.leading,spacing:12) {
                SwiftUI.Label("Open Accessibility in System Settings.",systemImage:"1.circle.fill")
                SwiftUI.Label("If Glide is missing, drag the icon above into the list or use the + button.",systemImage:"2.circle.fill")
                SwiftUI.Label("Turn on Glide and approve the change. We’ll continue automatically.",systemImage:"3.circle.fill")
            }.labelStyle(.titleAndIcon).symbolRenderingMode(.hierarchical)
            if failed {Text("Go to System Settings → Privacy & Security → Accessibility.").foregroundStyle(.secondary)}
            Button(action:openSettings) {
                Text(opened ? "Show Accessibility Again" : "Open Accessibility").frame(maxWidth:.infinity)
            }.buttonStyle(.borderedProminent).controlSize(.large).keyboardShortcut(.defaultAction)
            Button("Set Up Later",action:done).buttonStyle(.link).keyboardShortcut(.cancelAction)
        }.fixedSize(horizontal:false,vertical:true).padding(28).frame(width:388)
        .task {
            while !Task.isCancelled {
                if AXIsProcessTrusted() && !dragging {done();return}
                do {try await Task.sleep(for:.milliseconds(550))} catch {return}
            }
        }
    }
}

private struct AppDrag:NSViewRepresentable {
    @Binding var dragging:Bool
    func makeNSView(context:Context)->Source {
        let view = Source()
        view.image = NSApp.applicationIconImage
        view.imageScaling = .scaleProportionallyUpOrDown
        view.changed = {dragging = $0}
        return view
    }
    func updateNSView(_ view:Source,context:Context) {}

    final class Source:NSImageView,NSDraggingSource {
        var changed:((Bool)->Void)?
        override var intrinsicContentSize:NSSize {NSSize(width:78,height:78)}
        override func acceptsFirstMouse(for event:NSEvent?)->Bool {true}
        override func mouseDown(with event:NSEvent) {}
        override func mouseDragged(with event:NSEvent) {
            let item = NSDraggingItem(pasteboardWriter:Bundle.main.bundleURL as NSURL)
            item.setDraggingFrame(bounds,contents:image)
            changed?(true)
            beginDraggingSession(with:[item],event:event,source:self)
        }
        func draggingSession(_ session:NSDraggingSession,sourceOperationMaskFor context:NSDraggingContext)->NSDragOperation {
            context == .outsideApplication ? .copy : []
        }
        func draggingSession(_ session:NSDraggingSession,endedAt point:NSPoint,operation:NSDragOperation) {
            changed?(false)
        }
    }
}

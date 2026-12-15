import SwiftUI

struct VoicePanel:View {
    @Environment(\.dismiss) private var dismiss
    @State private var input = VoiceInput()
    @State private var work:Task<Void,Never>?
    @State private var words = ""
    @State private var step = -1
    @State private var note = ""
    @State private var replay = false
    let actions = ["Recognize the command on this Mac","Open Glide on GitHub","Verify and copy the browser URL","Open the email form","Fill the subject and message","Verify the draft and stop"]
    private func start(example:Bool) {
        guard work == nil else {return}
        let file = Bundle.main.url(forResource:"command",withExtension:"wav")
        if example && file == nil { note = "Missing sample audio.";return }
        let panel = NSApp.windows.compactMap { $0.attachedSheet }.first ?? NSApp.keyWindow
        replay = example
        words = ""
        step = 0
        note = ""
        let page = FormBrowser()
        if let frame = panel?.screen?.visibleFrame, let parent = panel?.sheetParent, frame.width > 1640 {
            parent.setFrameTopLeftPoint(NSPoint(x:frame.maxX-990-parent.frame.width,y:frame.maxY-36))
        }
        work = Task { @MainActor in
            defer { work = nil }
            do {
                let command = try await input.hear(file:example ? file : nil) { words = $0 }
                guard VoiceInput.accepts(command) else { throw Problem("Command didn’t match. No website opened.") }
                step = 1
                let url = try await page.visit(FormBrowser.repo)
                step = 2
                if example { try await Task.sleep(for:.milliseconds(850)) }
                guard page.web.url == url, page.window.isVisible else {throw Problem("Page changed. Stopped.")}
                let board = NSPasteboard.general
                board.clearContents()
                guard board.setString(url.absoluteString,forType:.string),
                      board.string(forType:.string) == url.absoluteString else {throw Problem("Copy failed")}
                note = url.absoluteString
                if example { try await Task.sleep(for:.milliseconds(1250)) }
                step = 3
                _ = try await page.visit(FormBrowser.form)
                if example { try await Task.sleep(for:.milliseconds(700)) }
                step = 4
                let subject = "Glide for Mac"
                let body = "Here’s the project I mentioned. You can try it on your Mac without an API key.\n\n"+url.absoluteString
                try await page.put(subject,into:"subject")
                if example { try await Task.sleep(for:.milliseconds(950)) }
                try await page.put(body,into:"message")
                step = 5
                if example { try await Task.sleep(for:.milliseconds(650)) }
                try await page.verify(subject,body)
                step = 6
                note = "Draft ready for review. No recipient. Nothing sent."
            } catch {
                if step < 2 { page.window.close() }
                note = Task.isCancelled ? "Stopped. Completed changes remain." : error.localizedDescription
            }
        }
    }
    var body:some View {
        VStack(alignment:.leading,spacing:16) {
            HStack {
                Text("Voice → Email").font(.title.bold())
                Spacer()
                Text(work == nil ? "ON DEVICE" : replay ? "SYNTHETIC VOICE" : "MICROPHONE").font(.caption.monospaced()).foregroundStyle(.mint)
            }
            Text(words.isEmpty ? (work == nil ? "“Open GitHub, copy the link, and draft an email.”" : "Listening…") : words)
                .font(.title2.weight(.medium)).frame(maxWidth:.infinity,minHeight:65,alignment:.leading)
                .padding(14).background(.quaternary,in:RoundedRectangle(cornerRadius:12))
            ForEach(actions.indices,id:\.self) { i in
                HStack(spacing:12) {
                    Image(systemName:step > i ? "checkmark.circle.fill" : step == i ? "arrow.right.circle.fill" : "circle")
                    Text(actions[i])
                }.font(.system(size:16,weight:.medium)).foregroundStyle(step >= i ? Color.mint : .secondary)
            }
            Text(note).font(.callout.monospaced()).frame(minHeight:36).textSelection(.enabled)
            Divider()
            Text("One supported phrase. Apple Speech runs locally. A private WebKit window visits GitHub and Glide’s public form. Copy replaces your clipboard and may sync. You review the draft.").font(.callout).foregroundStyle(.secondary)
            if work == nil {
                HStack {
                    Button("Close"){dismiss()}
                    Spacer()
                    Button("Run sample audio"){start(example:true)}
                    Button("Use microphone"){start(example:false)}.buttonStyle(.borderedProminent)
                }
            } else {
                Button("Stop"){ work?.cancel() }
            }
        }.padding(26).frame(width:535).interactiveDismissDisabled(work != nil)
          .onDisappear {work?.cancel();input.stop()}
    }
}

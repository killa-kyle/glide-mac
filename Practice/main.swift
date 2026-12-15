import AppKit

final class Studio: NSObject, NSApplicationDelegate {
    let window = NSWindow(contentRect:NSRect(x:0,y:0,width:436,height:368),
                          styleMask:[.titled,.closable,.miniaturizable],backing:.buffered,defer:false)
    let board = NSView()
    let bill = NSView()
    let cost = NSTextField()
    let hours = NSTextField()
    let done = NSButton(checkboxWithTitle:"Logged",target:nil,action:nil)
    func text(_ label:String, _ y:CGFloat, _ size:CGFloat, in parent:NSView) {
        let view = NSTextField(labelWithString:label)
        view.font = .systemFont(ofSize:size,weight:size>20 ? .semibold : .regular)
        view.frame = NSRect(x:26,y:y,width:390,height:size+10)
        parent.addSubview(view)
    }
    func applicationDidFinishLaunching(_ notification:Notification) {
        let root = window.contentView!
        window.title = "Glide Practice · North Pier"
        window.isRestorable = false
        text("NORTH PIER    /    RENDER STUDIO     •     SAMPLE",316,13,in:root)
        for (i,name) in ["Receipt","Job log","Reset sample"].enumerated() {
            let button = NSButton(title:name,target:self,action:#selector(selectPage(_:)))
            button.frame = NSRect(x:20+i*132,y:268,width:130,height:34)
            button.tag = i
            root.addSubview(button)
        }
        for page in [bill,board] {
            page.frame = NSRect(x:0,y:0,width:436,height:262)
            root.addSubview(page)
        }
        text("Exterior render  /  084",208,24,in:bill)
        text("GPU hours   6.5",149,19,in:bill)
        text("Subtotal   $49.00",112,19,in:bill)
        text("Tax   $3.91",75,19,in:bill)
        text("Total   $52.91   (sample only)",21,23,in:bill)
        text("Job log  /  084",208,24,in:board)
        for (i,field) in [cost,hours].enumerated() {
            let label = ["Render cost","Hours used"][i]
            let y = CGFloat(150-56*i)
            text(label,y,16,in:board)
            field.frame = NSRect(x:190,y:y,width:210,height:30)
            field.font = .monospacedSystemFont(ofSize:17,weight:.regular)
            field.setAccessibilityLabel(label)
            board.addSubview(field)
        }
        done.frame = NSRect(x:25,y:42,width:190,height:32)
        board.addSubview(done)
        text("Fictional bill. No charges or submissions.",10,13,in:board)
        board.isHidden = true
        window.center()
        if let frame = NSScreen.main?.visibleFrame {
            window.setFrameTopLeftPoint(NSPoint(x:frame.maxX-456,y:frame.midY+184))
        }
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps:true)
    }
    @objc func selectPage(_ sender:NSButton) {
        window.makeFirstResponder(nil)
        if sender.tag == 2 {
            cost.stringValue = ""
            hours.stringValue = ""
            done.state = .off
        }
        bill.isHidden = sender.tag == 1
        board.isHidden = !bill.isHidden
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender:NSApplication) -> Bool { true }
}
let app = NSApplication.shared
let studio = Studio()
app.delegate = studio
app.setActivationPolicy(.regular)
app.run()

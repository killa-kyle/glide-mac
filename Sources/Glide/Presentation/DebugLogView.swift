import SwiftUI
import Combine

struct DebugLogView: View {
    @ObservedObject var log: GlideDebugLog
    @State private var follow = true
    @State private var pinned = true
    private enum Mode:String,CaseIterable {case activity = "Activity", debug = "Debug", both = "Both"}
    @State private var mode:Mode = .activity
    private struct Row:Codable,Identifiable {
        var id = UUID()
        let elapsed:String
        let detail:String?
        var activity:String?


        init(_ entry:GlideDebugLog.Entry) {
            elapsed = String(entry.text.prefix(7)).trimmingCharacters(in:.whitespaces)
            if case .activity = entry.event {detail = nil} else {detail = entry.text}
            activity = entry.activity
        }
    }


    @State private var rows:[Row] = []
    private var visible:[Row] {
        rows.filter {mode == .both || (mode == .debug ? $0.detail != nil : $0.activity != nil)}
    }
    private func append(_ row:Row) {
        if rows.count >= 500 {rows.removeFirst()}
        rows.append(row)
    }
    var body: some View {
        VStack(spacing:0) {
            HStack {
                Circle().fill(.green).frame(width:8,height:8)
                Text("Live").fontWeight(.medium)
                Picker("View",selection:$mode) {
                    ForEach(Mode.allCases,id:\.self) {Text($0.rawValue)}
                }.labelsHidden().pickerStyle(.segmented).fixedSize()
                Spacer()
                Toggle("On top",isOn:$pinned).toggleStyle(.checkbox)
                Toggle("Follow",isOn:$follow).toggleStyle(.checkbox)
                Button("Copy") {
                    let contents = visible.flatMap { row in
                        [mode == .debug ? nil : row.activity, mode == .activity ? nil : row.detail].compactMap { $0 }
                    }.joined(separator:"\n")
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(contents,forType:.string)
                }.disabled(rows.isEmpty)
                Button("Clear") {log.clear();rows.removeAll()}.disabled(rows.isEmpty)
            }.padding(12)
            Divider()
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment:.leading,spacing:5) {
                        ForEach(visible) { entry in
                            VStack(alignment:.leading,spacing:4) {
                                if mode != .debug, let line = entry.activity {
                                    HStack(alignment:.firstTextBaseline,spacing:10) {
                                        Text(entry.elapsed+"s").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                                        Text(line).font(.body.weight(.medium)).fixedSize(horizontal:false,vertical:true)
                                    }.padding(.vertical,5)
                                }
                                if mode != .activity, let raw = entry.detail {
                                    Text(raw).font(.system(.callout,design:.monospaced))
                                        .foregroundStyle(mode == .debug ? Color.primary : Color.secondary)
                                }
                            }.id(entry.id)
                        }
                    }.frame(maxWidth:.infinity,alignment:.leading).padding()
                }
                .textSelection(.enabled)
                .onChange(of:visible.last?.id) { _, id in
                    if follow, let id {proxy.scrollTo(id,anchor:.bottom)}
                }
                .overlay {
                    if visible.isEmpty {
                        ContentUnavailableView("Waiting for a desktop task",systemImage:"waveform.path.ecg",
                            description:Text("Activity appears here while Glide works. Closing this window clears the log."))
                    }
                }
            }
        }
        .frame(minWidth:620,minHeight:270)
        .background(LogWindow(pinned:pinned))
        .onAppear {
            log.includesActivity = true
            log.enabled = true
        }
        .onReceive(log.$entries.dropFirst().compactMap { $0.last }) { entry in
            if log.enabled {append(Row(entry))}
        }
        .onDisappear {
            log.enabled = false
            log.includesActivity = false
            log.clear()
            rows.removeAll()
        }
    }
}

private struct LogWindow:NSViewRepresentable {
    let pinned:Bool
    final class Anchor:NSView {
        var pinned = true
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard let window else {return}
            VirtualInput.diagnosticWindow = window
            window.level = pinned ? .floating : .normal
            guard let screen = window.screen, screen.visibleFrame.width >= 2 * window.frame.width else {return}
            let area = screen.visibleFrame.insetBy(dx:20,dy:20)
            window.setFrameTopLeftPoint(NSPoint(x:area.maxX-window.frame.width,y:area.maxY))
        }
    }
    func makeNSView(context:Context) -> Anchor {Anchor()}
    func updateNSView(_ view:Anchor,context:Context) {
        view.pinned = pinned
        view.window?.level = pinned ? .floating : .normal
    }
}

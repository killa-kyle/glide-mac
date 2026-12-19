import SwiftUI

struct Parachutist:View {
    var body:some View {
        Canvas { ctx,_ in
            var canopy = Path()
            canopy.move(to:CGPoint(x:1,y:27))
            canopy.addCurve(to:CGPoint(x:61,y:27),control1:CGPoint(x:3,y:-7),control2:CGPoint(x:59,y:-7))
            for x in [61,41,21] {
                canopy.addQuadCurve(to:CGPoint(x:x-20,y:27),control:CGPoint(x:x-10,y:17))
                var line = Path()
                line.move(to:CGPoint(x:x,y:27))
                line.addLine(to:CGPoint(x:x>31 ? 41:21,y:45))
                ctx.stroke(line,with:.color(.primary),lineWidth:1)
            }
            canopy.closeSubpath()
            ctx.fill(canopy,with:.linearGradient(Gradient(colors:[.cyan,.blue,.indigo]),startPoint:.zero,endPoint:CGPoint(x:55,y:28)))
            var cord = Path()
            cord.move(to:CGPoint(x:1,y:27))
            cord.addLine(to:CGPoint(x:21,y:45))
            ctx.stroke(cord,with:.color(.primary),lineWidth:1)
            ctx.fill(Path(ellipseIn:CGRect(x:26,y:37,width:10,height:10)),with:.color(.orange))
            var suit = Path()
            suit.addLines([CGPoint(x:21,y:45),CGPoint(x:31,y:51),CGPoint(x:41,y:45)])
            suit.addLines([CGPoint(x:31,y:51),CGPoint(x:31,y:58),CGPoint(x:24,y:67)])
            suit.addLines([CGPoint(x:31,y:58),CGPoint(x:38,y:67)])
            ctx.stroke(suit,with:.color(.primary),style:StrokeStyle(lineWidth:4,lineCap:.round,lineJoin:.round))
        }
    }
}

/// Reopen events carry no tile rectangle. Use the click near a Dock edge
/// and skip motion for other launches. The editor is usable throughout.
@MainActor final class ParachuteFlight {
    private var animation:Task<Void,Never>?
    private var panel:NSPanel?

    func cancel() {
        animation?.cancel()
        animation = nil
        panel?.orderOut(nil)
        panel = nil
    }

    func start(from origin:NSPoint,to composer:NSWindow) {
        cancel()
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion,
              let screen = NSScreen.screens.first(where:{$0.frame.contains(origin)}) else {return}
        let area = screen.visibleFrame.insetBy(dx:80,dy:80)
        guard origin.y < area.minY || origin.x < area.minX || origin.x > area.maxX else {return}
        let window = NSPanel(contentRect:NSRect(x:0,y:0,width:88,height:92),
                             styleMask:[.borderless,.nonactivatingPanel],backing:.buffered,defer:false)
        window.title = "Glide parachute"
        window.isOpaque = false
        window.backgroundColor = .clear
        window.ignoresMouseEvents = true
        window.hidesOnDeactivate = false
        window.hasShadow = false
        window.level = .statusBar
        window.collectionBehavior = [.canJoinAllSpaces,.fullScreenAuxiliary,.ignoresCycle]
        let view = NSHostingView(rootView:Parachutist().environment(\.colorScheme,.dark)
            .frame(width:62,height:72).shadow(color:.black.opacity(0.6),radius:3,y:2).frame(width:88,height:92))
        window.contentView = view
        panel = window
        window.setFrameOrigin(NSPoint(x:origin.x-44,y:origin.y-46))
        window.orderFrontRegardless()
        animation = Task { [weak self,weak composer] in
            let start = CACurrentMediaTime()
            while !Task.isCancelled {
                guard let composer, composer.isVisible else {break}
                let t = min(1,(CACurrentMediaTime()-start)/0.46)
                let progress = t*(2-t)
                let arc = sin(progress * .pi)
                let x = origin.x + (composer.frame.minX+26-origin.x)*progress + arc*38
                let y = origin.y + (composer.frame.maxY-25-origin.y)*progress + arc*42
                window.setFrameOrigin(NSPoint(x:x-44,y:y-46))
                window.alphaValue = min(1,(1-t)*5)
                view.layer?.setAffineTransform(CGAffineTransform(rotationAngle:0.18*arc)
                    .scaledBy(x:1-0.66*t*t,y:1-0.66*t*t))
                if t >= 1 {break}
                do {try await Task.sleep(for:.milliseconds(12))} catch {return}
            }
            if self?.panel === window {self?.cancel()}
        }
    }
}

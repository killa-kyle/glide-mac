import AppKit

/// Compact client commands use window-local points in Glide. A signed pair
/// is relative to the previous explicit move, never to the hardware cursor.
enum PointerCommand {
    case move(CGPoint,Double?)
    case down(CGMouseButton)
    case angle(Double)
    case mark(GlideAnnotationCanvas.Mark)

    // Explicit host actions only. Names are stable even if enum order changes.
    static func visual(_ line:String) throws -> PointerCommand? {
        let tokens = line.split(separator:" ")
        guard let first = tokens.first else {return nil}
        let invalid = Problem("Check the pointer angle or annotation coordinates.")
        if first == "angle" {
            guard tokens.count == 2, let angle = Double(tokens[1]),angle.isFinite else {throw invalid}
            return .angle(angle.truncatingRemainder(dividingBy:360))
        }
        if line == "annotations.clear" {return .mark(try .init(.clearAnnotations))}
        guard first == "annotate" else {return nil}
        guard tokens.count >= 3, let kind = GlideCommandKind(rawValue:String(tokens[1])) else {throw invalid}
        var args = Array(tokens.dropFirst(2))
        var label = "", start = 0.0, sweep = 90.0
        if kind == .label {
            guard args.count >= 2 else {throw invalid}
            label = args.dropFirst().joined(separator:" ")
            args = [args[0]]
        } else if kind == .arc {
            guard args.count == 4,let s = Double(args[2]),let d = Double(args[3]) else {throw invalid}
            start = s
            sweep = d
            args.removeLast(2)
        }
        let points = try args.map { token -> CGPoint in
            let xy = token.split(separator:",",omittingEmptySubsequences:false)
            guard xy.count == 2,let x = Double(xy[0]),let y = Double(xy[1]) else {throw invalid}
            return CGPoint(x:x,y:y)
        }
        do {return .mark(try .init(kind,points:points,text:label,startDegrees:start,sweepDegrees:sweep))}
        catch {throw invalid}
    }
    case release
    case wheel(Int32,Int32)
    case pause(Int)

    static func parse(_ line:String) throws -> PointerCommand? {
        let match = TaskGrounding.match
        let invalid = Problem("Check the pointer coordinates, speed and mouse button.")
        if let p = match(line,#"^move\s*([+-]?\d+(?:\.\d+)?),\s*([+-]?\d+(?:\.\d+)?)(?:\s+(\d+(?:\.\d+)?))?$"#) {
            guard let x = Double(p[0]),let y = Double(p[1]),x.isFinite,y.isFinite else {throw invalid}
            let speed = Double(p[2])
            if !p[2].isEmpty && !(speed.map {$0.isFinite && $0 >= 1} ?? false) {throw invalid}
            return .move(CGPoint(x:x,y:y),speed)
        }
        if let p = match(line,#"^hold (?:mouse )?(left|right|middle)(?: button)?$"#) {
            return .down(p[0].lowercased() == "left" ? .left : p[0].lowercased() == "right" ? .right : .center)
        }
        if line.lowercased() == "release" {return .release}
        if let p = match(line,#"^scroll\s*([+-]?\d+)(?:,\s*([+-]?\d+))?$"#) {
            guard let dy = Int32(p[0]), let dx = Int32(p[1].isEmpty ? "0":p[1]),
                  (-4000...4000).contains(dy), (-4000...4000).contains(dx) else {throw invalid}
            return .wheel(dy,dx)
        }
        if let p = match(line,#"^sleep\s*(\d+)$"#), let ms = Int(p[0]), (0...3000).contains(ms) {
            return .pause(ms)
        }
        return nil
    }

    // Resolve all relative waypoints before review. A missing release or
    // invalid final coordinate must not leave a partially executed path.
    static func resolve(_ steps:[InputCommand],lines:[String]) throws -> [InputCommand] {
        var origin:CGPoint?
        var held = false, keyboard = false
        let invalid = Problem("Start with an absolute move. Pair each mouse hold with release in the same window.")
        let releaseFirst = Problem("Release held keys before typing or choosing a menu. End each hold with release.")
        let resolved:[InputCommand] = try steps.enumerated().map {index,step in
            guard case .pointer(let action) = step else {
                guard !held else {throw invalid}
                switch step {
                case .hold,.modifier: keyboard = true
                case .text,.menu: guard !keyboard else {throw releaseFirst}
                case .key,.tapModifier,.wait: break
                default: origin = nil
                }
                return step
            }
            switch action {
            case .move(var p,let speed):
                if TaskGrounding.match(lines[index],#"^move\s*(?:[+-]|[^,]+,\s*[+-])"#) != nil {
                    guard let previous = origin else {throw invalid}
                    p.x += previous.x
                    p.y += previous.y
                }
                if let speed, let previous = origin, hypot(p.x-previous.x,p.y-previous.y)/speed > 30 {
                    throw Problem("Choose a speed that finishes the move in 30 seconds or less.")
                }
                origin = p
                return .pointer(.move(p,speed))
            case .down: guard origin != nil, !held else {throw invalid}; held = true
            case .release:
                guard held || keyboard else {throw invalid}
                held = false
                keyboard = false
            case .wheel: guard !held else {throw invalid}
            case .pause,.angle: break
            case .mark: guard !held && !keyboard else {throw invalid}
            }
            return step
        }
        guard !held else {throw Problem("End a held mouse gesture with release.")}
        guard !keyboard else {throw releaseFirst}
        return resolved
    }
}

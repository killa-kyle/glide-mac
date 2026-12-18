import Foundation

enum CursorSpeed:String,CaseIterable {
    case fast = "Fast", balanced = "Balanced", deliberate = "Deliberate"

    static let preference = "cursor.speed"
    static var selected:Self {
        UserDefaults.standard.string(forKey:preference).flatMap(Self.init(rawValue:)) ?? .balanced
    }

    // Preset strings and interpolated values at 0x100a6bec8...0x100a6bf9c.
    var rate:Double? {
        switch self {
        case .fast: return nil
        case .balanced: return 5200
        case .deliberate: return 2600
        }
    }
}

/// Timing for one window-local move. Keep route checks in VirtualInput so
/// planning and testing the trajectory never posts a system event.
struct CursorMotion {
    static let tick = Duration.milliseconds(8)
    let duration:Duration
    let dragging:Bool

    init(distance:Double,dragging:Bool,speed:Double?,preset:CursorSpeed) throws {
        self.dragging = dragging
        guard distance.isFinite, distance >= 0 else {throw Problem("Check the move distance.")}
        guard let rate = speed ?? preset.rate else {duration = .zero;return}
        guard rate.isFinite, rate >= 1 else {throw Problem("Check the move speed.")}
        // 0x100ad3280 compares strictly above 5200. A held button keeps
        // the timed path. Explicit speeds bypass logarithmic calibration.
        if rate > 5200 && !dragging {duration = .zero;return}
        let length = speed == nil && !dragging ? log1p(distance / 100) * 600 / log(7.0) : distance
        let seconds = length / rate
        guard seconds <= 30 else {throw Problem("Move duration exceeds 30 seconds.")}
        // 0x100ad43c8 and 0x100ac6024 multiply twice, then round up.
        duration = .nanoseconds(Int64(ceil(seconds * 1000 * 1_000_000)))
    }

    func progress(at elapsed:Duration) -> Double {
        guard duration > .zero, elapsed < duration else {return 1}
        guard elapsed > .zero else {return 0}
        let t = elapsed / duration
        // The two interpolation branches at 0x100ad4834...0x100ad48a8.
        if dragging {return t*t*(3-2*t)}
        return (1-(1+7*t)*exp(-7*t))/(1-8*exp(-7.0))
    }
}

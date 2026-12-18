import CoreMedia
import Foundation


/// Picture metadata only. The local serial stands in for the reference
/// picture NTP identifier. Capture times are in the host clock domain.
struct PictureLedger {
    struct Ticket:Equatable {
        fileprivate let generation:UInt64
        let serial:Int
    }
    private(set) var generation:UInt64 = 0
    private(set) var retired:Int?
    private(set) var captureAfter:CMTime?
    private var recent:[Ticket] = []
    private var oldest = 0

    func canAdmit(serial:Int,at pts:CMTime) -> Bool {
        pts.isNumeric && (captureAfter.map {pts > $0} ?? true)
            && (retired.map {serial > $0} ?? true)
    }
    mutating func admit(serial:Int,at pts:CMTime) -> Ticket? {
        guard canAdmit(serial:serial,at:pts) else {return nil}
        let ticket = Ticket(generation:generation,serial:serial)
        if recent.contains(ticket) {return ticket}
        if recent.count == 1024 {
            retire(recent[oldest].serial)
            recent[oldest] = ticket
            oldest = (oldest + 1) % 1024
        } else {recent.append(ticket)}
        return ticket
    }
    func current(_ ticket:Ticket) -> Bool {
        ticket.generation == generation && (retired.map {ticket.serial > $0} ?? true)
            && recent.contains(ticket)
    }
    private mutating func retire(_ serial:Int) {
        retired = max(retired ?? serial,serial)
    }
    mutating func invalidate(at cutoff:CMTime,through serial:Int? = nil) {
        generation += 1
        if cutoff.isNumeric, captureAfter.map({cutoff > $0}) ?? true {captureAfter = cutoff}
        if let serial {retire(serial)}
        if let last = recent.map(\.serial).max() {retire(last)}
        recent.removeAll(keepingCapacity:true)
        oldest = 0
    }
}

import AppKit

// Equivalent delivery branches to client 26.1214.1002552 at 0x1004b8328.
// Destination choice is a separate policy. Never fall back to global delivery.
enum EventDestination:Equatable {
    case desktop, process(pid_t)
    init(packed:UInt64) {
        self = (packed >> 32) & 0xff == 1 ? .desktop : .process(Int32(truncatingIfNeeded:packed))
    }
    func send(_ event:CGEvent) {
        switch self {
        case .desktop: event.post(tap:.cghidEventTap)
        case .process(let pid): event.postToPid(pid)
        }
    }
}

enum NativeEvents {
    // 0x100ad0ea4...0x100ad0ef4. The same signed delta registers feed both
    // field pairs. The meaning of the undocumented second pair is unknown.
    static func mouse(_ event:CGEvent,clicks:Int,dx:Int64,dy:Int64) {
        event.setIntegerValueField(.mouseEventClickState,value:Int64(clicks))
        event.setIntegerValueField(.mouseEventDeltaX,value:dx)
        event.setIntegerValueField(.mouseEventDeltaY,value:dy)
        if let x = CGEventField(rawValue:170), let y = CGEventField(rawValue:171) {
            event.setIntegerValueField(x,value:dx)
            event.setIntegerValueField(y,value:dy)
        }
    }
    // 0x100ac3998...0x100ac3a38 preserves the second pair as doubles.
    static func relocate(_ event:CGEvent,to location:CGPoint) {
        let dx = event.getIntegerValueField(.mouseEventDeltaX)
        let dy = event.getIntegerValueField(.mouseEventDeltaY)
        let x = CGEventField(rawValue:170), y = CGEventField(rawValue:171)
        let preciseX = x.map {event.getDoubleValueField($0)}
        let preciseY = y.map {event.getDoubleValueField($0)}
        event.location = location
        event.setIntegerValueField(.mouseEventDeltaX,value:dx)
        event.setIntegerValueField(.mouseEventDeltaY,value:dy)
        if let x, let y, let preciseX, let preciseY {
            event.setDoubleValueField(x,value:preciseX)
            event.setDoubleValueField(y,value:preciseY)
        }
    }

    static func wheel(vertical:Int32,horizontal:Int32) -> CGEvent? {
        CGEvent(scrollWheelEvent2Source:nil,units:.pixel,wheelCount:2,
                wheel1:vertical,wheel2:horizontal,wheel3:0)
    }
}

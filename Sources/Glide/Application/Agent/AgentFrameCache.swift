import Foundation
import CoreGraphics

/// Only the latest observation for a process/window pair can ground new input.
struct AgentFrameCache {
    struct FrameTransform {
        let id: String
        let windowID: CGWindowID
        let pid: pid_t
        let bounds: CGRect
        let imageWidth: Double
        let imageHeight: Double
        let document: URL?
    }

    private var entries: [FrameTransform] = []

    subscript(id: String) -> FrameTransform? {
        entries.first { $0.id == id }
    }

    mutating func invalidate(pid: pid_t, windowID: CGWindowID) {
        // Zero is an unresolved window, accepted by the host for the same PID.
        entries.removeAll {
            $0.pid == pid && (windowID == 0 || $0.windowID == 0 || $0.windowID == windowID)
        }
    }

    mutating func register(_ frame: FrameTransform) {
        invalidate(pid: frame.pid, windowID: frame.windowID)
        if entries.count == 16 { entries.removeFirst() }
        entries.append(frame)
    }

    mutating func removeAll() { entries.removeAll() }
}

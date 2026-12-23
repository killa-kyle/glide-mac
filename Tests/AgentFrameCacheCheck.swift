// swiftc Sources/Glide/Application/Agent/AgentFrameCache.swift Tests/AgentFrameCacheCheck.swift -o <check>
import Foundation

@main enum AgentFrameCacheCheck {
    static func main() {
        var cache = AgentFrameCache()
        func frame(_ id: String, _ pid: Int32, _ window: UInt32) -> AgentFrameCache.FrameTransform {
            .init(id: id, windowID: window, pid: pid, bounds: .zero,
                  imageWidth: 100, imageHeight: 100, document: nil)
        }
        cache.register(frame("otherProcess", 2, 1))
        cache.register(frame("otherWindow", 1, 2))
        for i in 0..<24 {
            cache.register(frame("old", 1, 1))
            let id = "current-\(i)"
            cache.register(frame(id, 1, 1))
            precondition(cache["old"] == nil)
            let batch = cache[id]
            cache.invalidate(pid: 1, windowID: 1)
            // A cancelled batch has no post-action frame to publish.
            precondition(batch?.id == id && cache[id] == nil)
            precondition(cache["otherProcess"] != nil && cache["otherWindow"] != nil)
        }
        cache.register(frame("unknown", 1, 0))
        precondition(cache["otherWindow"] == nil && cache["otherProcess"] != nil)
        cache.register(frame("known", 1, 4))
        precondition(cache["unknown"] == nil && cache["known"] != nil)
        cache.invalidate(pid: 1, windowID: 0)
        precondition(cache["known"] == nil && cache["otherProcess"] != nil)
        for i in 1...17 { cache.register(frame("f\(i)", 3, UInt32(i))) }
        precondition(cache["f1"] == nil && cache["f2"] != nil && cache["f17"] != nil)
        cache.removeAll()
        precondition(cache["f17"] == nil)
        print("Frame replacement, cancellation, window isolation, eviction and reset passed")
    }
}

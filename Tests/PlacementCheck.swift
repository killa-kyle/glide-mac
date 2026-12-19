import AppKit

@main enum PlacementCheck {
    static func main() {
        for area in [CGRect(x:0,y:64,width:1440,height:810),
                     CGRect(x:-1600,y:-250,width:1600,height:1000)] {
            for size in [CGSize(width:254,height:44),CGSize(width:442,height:220)] {
                var positions = Set<String>()
                for slot in ComposerSlot.allCases {
                    let frame = slot.frame(size:size,in:area)
                    precondition(area.contains(frame))
                    let center = CGPoint(x:frame.midX,y:frame.midY)
                    precondition(ComposerSlot.nearest(center,in:area) == slot)
                    positions.insert(NSStringFromPoint(center))
                }
                precondition(positions.count == 6)
            }
        }
        print("All six slots passed on two displays with compact and expanded sizes")
    }
}

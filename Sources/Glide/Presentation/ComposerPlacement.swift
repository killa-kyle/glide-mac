import SwiftUI

enum ComposerSlot:Int, CaseIterable {
    case topLeft, topMiddle, topRight, bottomLeft, bottomMiddle, bottomRight

    static func nearest(_ point:CGPoint,in area:CGRect) -> ComposerSlot {
        let column = point.x < area.midX-area.width/4 ? 0 : point.x > area.midX+area.width/4 ? 2 : 1
        return allCases[column + (point.y >= area.midY ? 0 : 3)]
    }

    func frame(size:CGSize,in visible:CGRect) -> CGRect {
        let area = visible.insetBy(dx:16,dy:18)
        let x = area.minX + max(0,area.width-size.width)*CGFloat(rawValue%3)/2
        let y = rawValue < 3 ? max(area.minY,area.maxY-size.height) : area.minY
        return CGRect(origin:CGPoint(x:x.rounded(),y:y.rounded()),size:size)
    }
}

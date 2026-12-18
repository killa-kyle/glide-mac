import Foundation

enum HistoryRetention:Int,CaseIterable {
    case session = 0, day = 1, week = 7, month = 30
    var label:String {
        switch self {
        case .session:return "Until quit"
        case .day:return "1 day"
        case .week:return "7 days"
        case .month:return "30 days"
        }
    }
}

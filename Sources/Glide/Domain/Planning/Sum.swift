import Foundation

struct Sum {
    let left:Int
    let right:Int
    let plus:Bool
    var result:Int {plus ? left+right : left-right}
    var keys:[String] {
        let digits=["Zero","One","Two","Three","Four","Five","Six","Seven","Eight","Nine"]
        func names(_ n:Int)->[String] {String(n).compactMap { $0.wholeNumberValue.map {digits[$0]} }}
        return ["AllClear"] + names(left) + [plus ? "Add":"Subtract"] + names(right) + ["Equals"]
    }
    static func parse(_ input:String)->Sum? {
        let pattern = #"^(?:in calculator only, clear the display and )?calculate ([0-9]{1,4}) (plus|minus|\+|-) ([0-9]{1,4})[.]?$"#
        let text=input.lowercased() as NSString
        guard let regex=try? NSRegularExpression(pattern:pattern),
              let m=regex.firstMatch(in:text as String,range:NSRange(location:0,length:text.length)),
              let left=Int(text.substring(with:m.range(at:1))),
              let right=Int(text.substring(with:m.range(at:3))) else {return nil}
        return Sum(left:left,right:right,plus:["plus","+"].contains(text.substring(with:m.range(at:2))))
    }
}

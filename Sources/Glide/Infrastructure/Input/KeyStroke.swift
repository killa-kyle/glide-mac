import AppKit
import Carbon.HIToolbox

struct KeyStroke {
    let code:CGKeyCode
    let flags:CGEventFlags

    // Use the installed keyboard layout for printable shortcut keys. Physical
    // key names are layout independent. Literal text takes the Unicode path.
    // 0x100adc508 enumerates four modifier combinations with and without
    // Command. Prefer non-keypad spellings where the same character repeats.
    static let keypad:Set<UInt16> = [82,83,84,85,86,87,88,89,91,92,65,67,69,71,75,76,78,81,95]
    private static func printable(_ key:String,command:Bool) -> (CGKeyCode,CGEventFlags)? {
        guard key.count == 1, let source = TISCopyCurrentKeyboardLayoutInputSource()?.takeRetainedValue(),
              let raw = TISGetInputSourceProperty(source,kTISPropertyUnicodeKeyLayoutData) else {return nil}
        defer {withExtendedLifetime(source) {}}
        let data = Unmanaged<CFData>.fromOpaque(raw).takeUnretainedValue()
        guard let bytes = CFDataGetBytePtr(data) else {return nil}
        let layout = UnsafeRawPointer(bytes).assumingMemoryBound(to:UCKeyboardLayout.self)
        let type = UInt32(LMGetKbdType())
        var fallback:(CGKeyCode,CGEventFlags)?
        let variants:[(UInt32,CGEventFlags)] = [(0,[]),(2,.maskShift),(8,.maskAlternate),(10,[.maskShift,.maskAlternate])]
        for (modifier,flags) in variants {
            for code:UInt16 in 0..<128 {
                var dead:UInt32 = 0, count = 0
                var buffer = [UniChar](repeating:0,count:4)
                guard UCKeyTranslate(layout,code,UInt16(kUCKeyActionDisplay),modifier | (command ? 1:0),type,
                                     OptionBits(kUCKeyTranslateNoDeadKeysMask),&dead,4,&count,&buffer) == noErr,
                      count > 0, String(decoding:buffer.prefix(count),as:UTF16.self).lowercased() == key else {continue}
                if !keypad.contains(code) {return (code,flags)}
                if fallback == nil {fallback = (code,flags)}
            }
        }
        return fallback
    }
    // Physical tokens from the 89-entry client table. Printable press
    // shortcuts still use UCKeyTranslate for the user's current layout.
    private static let physicalCodes:[String:CGKeyCode] = [
        "a":0,"s":1,"d":2,"f":3,"h":4,"g":5,"z":6,"x":7,"c":8,"v":9,"b":11,
        "q":12,"w":13,"e":14,"r":15,"y":16,"t":17,"1":18,"2":19,"3":20,
        "4":21,"6":22,"5":23,"equal":24,"9":25,"7":26,"minus":27,"8":28,
        "0":29,"right_bracket":30,"o":31,"u":32,"left_bracket":33,"i":34,"p":35,
        "enter":36,"return":36,"l":37,"j":38,"apostrophe":39,"k":40,"semicolon":41,
        "backslash":42,"comma":43,"slash":44,"n":45,"m":46,"period":47,"tab":48,
        "space":49,"grave":50,"backspace":51,"esc":53,"escape":53,
        "f1":122,"f2":120,"f3":99,"f4":118,"f5":96,"f6":97,"f7":98,"f8":100,
        "f9":101,"f10":109,"f11":103,"f12":111,"home":115,"pageup":116,
        "delete":117,"end":119,"pagedown":121,"left":123,"right":124,"down":125,"up":126
    ]
    private init(physical:CGKeyCode) {code = physical; flags = []}
    static func physical(_ token:String) -> Self? {
        physicalCodes[token.lowercased()].map {Self(physical:$0)}
    }
    static let modifiers:[String:CGEventFlags] = ["command":.maskCommand,"cmd":.maskCommand,"⌘":.maskCommand,
            "control":.maskControl,"ctrl":.maskControl,"⌃":.maskControl,"shift":.maskShift,"⇧":.maskShift,
            "option":.maskAlternate,"alt":.maskAlternate,"⌥":.maskAlternate]
    init?(_ raw:String,commandHeld:Bool = false) {
        let named:[String:CGKeyCode] = ["return":36,"enter":36,"tab":48,"space":49,"delete":51,"backspace":51,
            "escape":53,"esc":53,"home":115,"end":119,"page up":116,"page down":121,
            "left":123,"right":124,"down":125,"up":126,"forward delete":117]
        var key = raw.lowercased().trimmingCharacters(in:.whitespaces)
        var held:CGEventFlags = []
        while let mod = Self.modifiers.keys.first(where:{ key.hasPrefix($0+" ") || key.hasPrefix($0+"+") ||
            key.hasPrefix($0+"-") || ($0.count == 1 && key.hasPrefix($0)) }) {
            guard let flag = Self.modifiers[mod], !held.contains(flag) else {return nil}
            held.insert(flag)
            key = String(key.dropFirst(mod.count)).trimmingCharacters(in:.whitespaces)
            if key.first == "+" || key.first == "-" {key.removeFirst();key = key.trimmingCharacters(in:.whitespaces)}
        }
        if key.hasSuffix(" arrow") {key = String(key.dropLast(6))}
        if let physical = named[key] {
            code = physical
            flags = held
        } else {
            guard let (value,implicit) = Self.printable(key,command:commandHeld || held.contains(.maskCommand)) else {return nil}
            code = value
            flags = held.union(implicit)
        }
    }
}

// The client builds its modifier dictionary at 0x100acca08 from nine
// (UInt16, UInt64) records beginning at 0x1010040d0, stride 16.
// Public CGEventFlags alone omit the device-specific left/right bits.
enum NativeModifier:CGKeyCode,CaseIterable {
    case control = 59, rightControl = 62, option = 58, rightOption = 61
    case shift = 56, rightShift = 60, command = 55, rightCommand = 54, function = 63

    var flags:CGEventFlags {
        switch self {
        case .command: return .init(rawValue:0x100008)
        case .rightCommand: return .init(rawValue:0x100010)
        case .shift: return .init(rawValue:0x20002)
        case .rightShift: return .init(rawValue:0x20004)
        case .option: return .init(rawValue:0x80020)
        case .rightOption: return .init(rawValue:0x80040)
        case .control: return .init(rawValue:0x40001)
        case .rightControl: return .init(rawValue:0x42000)
        case .function: return .init(rawValue:0x800000)
        }
    }

    static func named(_ name:String) -> Self? {
        let label = name.lowercased().replacingOccurrences(of:"_",with:" ")
        if label == "fn" || label == "function" {return .function}
        let right = label.hasPrefix("right ")
        let base = right ? String(label.dropFirst(6)) : label.hasPrefix("left ") ? String(label.dropFirst(5)) : label
        switch KeyStroke.modifiers[base] {
        case .maskControl: return right ? .rightControl:.control
        case .maskAlternate: return right ? .rightOption:.option
        case .maskShift: return right ? .rightShift:.shift
        case .maskCommand: return right ? .rightCommand:.command
        default: return nil
        }
    }

    static func additions(for flags:CGEventFlags,active:CGEventFlags) -> [Self] {
        let defaults:[(CGEventFlags,Self)] = [(.maskControl,.control),(.maskAlternate,.option),
                                              (.maskShift,.shift),(.maskCommand,.command)]
        return defaults.compactMap { flag,key in flags.contains(flag) && !active.contains(flag) ? key:nil }
    }
}

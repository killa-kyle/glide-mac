import AudioToolbox
import Foundation

/// A quiet system tap for a spoken request. It plays without blocking and follows
/// the alert volume and "Play user interface sound effects" in System Settings.
@MainActor enum AcknowledgementSound {
    private static let id:SystemSoundID? = {
        var id = SystemSoundID()
        let file = URL(fileURLWithPath:"/System/Library/Sounds/Tink.aiff")
        return AudioServicesCreateSystemSoundID(file as CFURL,&id) == kAudioServicesNoError ? id : nil
    }()

    static func prepare() {_ = id}
    static func play() -> Bool {
        guard let id else {return false}
        AudioServicesPlaySystemSound(id)
        return true
    }
}

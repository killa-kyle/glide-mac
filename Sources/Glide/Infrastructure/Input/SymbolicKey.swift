import AppKit

// Declaration order follows the client's symbolic shortcut ID table.
enum SymbolicKey:UInt32, CaseIterable {
    case focus_menu_bar = 7, focus_dock = 8, focus_next_window = 9, focus_toolbar = 10
    case focus_floating_window = 11, toggle_full_keyboard_access = 12, focus_next_control = 13
    case toggle_zoom = 15, zoom_in = 17, zoom_out = 19, invert_screen = 21
    case toggle_zoom_smoothing = 23, increase_contrast = 25, decrease_contrast = 26
    case focus_application_window = 27, screenshot = 28, screenshot_to_clipboard = 29
    case screenshot_region = 30, screenshot_region_to_clipboard = 31, mission_control = 32
    case application_windows = 33, show_desktop = 36, character_viewer = 50
    case toggle_dock_autohide = 52, focus_status_items = 57, toggle_voice_over = 59
    case previous_input_source = 60, next_input_source = 61, spotlight = 64
    case spotlight_window = 65, look_up_word = 70, space_left = 79, space_right = 81, help = 98

    var name:String {String(describing:self).replacingOccurrences(of:"_",with:" ")}
    struct Binding:Equatable {
        let code:UInt16
        let flags:CGEventFlags
    }
    enum Failure:Error {case unavailable, disabled, unassigned}
    func resolve() throws -> Binding {
        typealias Read = @convention(c) (UInt32,UnsafeMutablePointer<UInt16>,UnsafeMutablePointer<UInt16>,UnsafeMutablePointer<UInt64>)->Int32
        typealias Enabled = @convention(c) (UInt32)->Bool
        let handle = UnsafeMutableRawPointer(bitPattern:-2)
        guard let read = dlsym(handle,"CGSGetSymbolicHotKeyValue"),
              let enabled = dlsym(handle,"CGSIsSymbolicHotKeyEnabled") else {throw Failure.unavailable}
        var character:UInt16 = 0, code:UInt16 = .max, flags:UInt64 = 0
        guard unsafeBitCast(read,to:Read.self)(rawValue,&character,&code,&flags) == 0 else {throw Failure.unavailable}
        guard unsafeBitCast(enabled,to:Enabled.self)(rawValue) else {throw Failure.disabled}
        guard code != .max, code != 0 || character != 0 else {throw Failure.unassigned}
        return Binding(code:code,flags:CGEventFlags(rawValue:flags))
    }
}

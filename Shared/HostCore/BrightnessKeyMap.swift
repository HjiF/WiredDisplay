/// Which key codes adjust the iPad's brightness while it is the target display.
public enum BrightnessKeyMap {
    /// HID consumer "Display Brightness Increment/Decrement" (many third-party keyboards).
    public static let consumerUp: Int64 = 144, consumerDown: Int64 = 145
    /// F15 / F14: what a Mac keyboard's brightness action keys send when another
    /// brightness app (such as BetterDisplay) is running, and what macOS uses for
    /// brightness on keyboards with these keys.
    public static let f15: Int64 = 113, f14: Int64 = 107
    /// F2 / F1: kept for people who used fn+F1/F2, but only while another
    /// brightness app runs, so plain F1/F2 still reach other apps otherwise.
    public static let f2: Int64 = 120, f1: Int64 = 122

    /// true = brighter, false = dimmer, nil = not a brightness key (pass it on).
    /// Command or Control turns a function key back into an ordinary key.
    public static func direction(keyCode: Int64, commandOrControl: Bool, otherBrightnessAppRunning: Bool) -> Bool? {
        switch keyCode {
        case consumerUp: return true
        case consumerDown: return false
        case f15, f14:
            return commandOrControl ? nil : keyCode == f15
        case f2, f1:
            return commandOrControl || !otherBrightnessAppRunning ? nil : keyCode == f2
        default:
            return nil
        }
    }

    /// Apps that also take the brightness keys.
    public static let otherBrightnessApps: Set<String> = [
        "pro.betterdisplay.BetterDisplay",
        "me.guillaumeb.MonitorControl",
        "fyi.lunar.Lunar",
    ]
}

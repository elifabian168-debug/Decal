import Foundation
import IOKit.ps

/// Whether to go easy on power: on battery, or in Low Power Mode. Looked up at most every half minute.
/// (Shared with the screen saver; inside its sandbox the battery may not be readable, which counts as plugged in.)
enum PowerState {
    private static var checked = Date.distantPast
    private static var cached = false

    static var isSaving: Bool {
        if Date().timeIntervalSince(checked) > 30 {
            checked = Date()
            cached = ProcessInfo.processInfo.isLowPowerModeEnabled || onBattery()
        }
        return cached
    }

    /// How often the line being sung redraws: 30 times a second, or 20 when saving power. (A word takes a
    /// third of a second or more to light up, so either looks smooth.)
    static var lyricsFrameInterval: Double { isSaving ? 1.0 / 20 : 1.0 / 30 }

    private static func onBattery() -> Bool {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let source = IOPSGetProvidingPowerSourceType(info)?.takeUnretainedValue() else { return false }
        return (source as String) == kIOPSBatteryPowerValue
    }
}

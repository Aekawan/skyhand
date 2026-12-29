import CoreGraphics
import Foundation
import ObjectiveC
import RemoteProtocol

/// Built-in display brightness (DisplayServices), keyboard backlight (CoreBrightness) and output volume.
/// Private frameworks are loaded at run time; anything missing reports nil instead of failing.
enum MacControls {
    private typealias GetB = @convention(c) (UInt32, UnsafeMutablePointer<Float>) -> Int32
    private typealias SetB = @convention(c) (UInt32, Float) -> Int32
    private typealias KbdGet = @convention(c) (AnyObject, Selector, UInt64) -> Float
    private typealias KbdSet = @convention(c) (AnyObject, Selector, Float, UInt64) -> Bool

    private static let displayServices = dlopen("/System/Library/PrivateFrameworks/DisplayServices.framework/DisplayServices", RTLD_NOW)
    private static let keyboard: (client: NSObject, id: UInt64)? = {
        _ = dlopen("/System/Library/PrivateFrameworks/CoreBrightness.framework/CoreBrightness", RTLD_NOW)
        guard let cls = NSClassFromString("KeyboardBrightnessClient") as? NSObject.Type else { return nil }
        let c = cls.init()
        let sel = NSSelectorFromString("copyKeyboardBacklightIDs")
        guard c.responds(to: sel),
              let ids = c.perform(sel)?.takeRetainedValue() as? [NSNumber], let id = ids.first else { return nil }
        return (c, id.uint64Value)
    }()

    /// The built-in panel if there is one (brightness only works there), else the main display.
    private static var display: CGDirectDisplayID {
        var ids = [CGDirectDisplayID](repeating: 0, count: 8)
        var n: UInt32 = 0
        CGGetOnlineDisplayList(8, &ids, &n)
        return ids.prefix(Int(n)).first { CGDisplayIsBuiltin($0) != 0 } ?? CGMainDisplayID()
    }

    static var screens: Int {
        var n: UInt32 = 0
        CGGetOnlineDisplayList(0, nil, &n)
        return Int(n)
    }

    @MainActor
    static func state() -> MacControlsState {
        let sound = volumeState()
        var s = MacControlsState(brightness: brightness(), keyboard: keyboardBrightness(),
                                 volume: sound?.volume, muted: sound?.muted, curtain: PrivacyCurtain.shared.isOn,
                                 lockOnLeave: LockOnLeave.isOn)
        s.uncovered = PrivacyCurtain.shared.uncovered == 0 ? nil : PrivacyCurtain.shared.uncovered
        return s
    }

    @MainActor
    static func set(_ control: MacControl, _ value: Double) {
        let v = min(1, max(0, value))
        switch control {
        case .curtain:
            PrivacyCurtain.shared.set(v >= 0.5)
        case .lockOnLeave:
            LockOnLeave.isOn = v >= 0.5
        case .brightness:
            guard let ds = displayServices, let f = dlsym(ds, "DisplayServicesSetBrightness") else { return }
            _ = unsafeBitCast(f, to: SetB.self)(display, Float(v))
        case .keyboard:
            guard let k = keyboard else { return }
            let sel = NSSelectorFromString("setBrightness:forKeyboard:")
            guard k.client.responds(to: sel) else { return }
            _ = unsafeBitCast(k.client.method(for: sel), to: KbdSet.self)(k.client, sel, Float(v), k.id)
        case .volume:
            runScript("set volume output volume \(Int((v * 100).rounded()))" + (v > 0 ? "\nset volume output muted false" : ""))
        case .muted:
            runScript("set volume output muted \(v >= 0.5 ? "true" : "false")")
        }
    }

    static func brightness() -> Double? {
        guard let ds = displayServices, let f = dlsym(ds, "DisplayServicesGetBrightness") else { return nil }
        var b: Float = -1
        guard unsafeBitCast(f, to: GetB.self)(display, &b) == 0, b >= 0 else { return nil }
        return Double(b)
    }

    static func keyboardBrightness() -> Double? {
        guard let k = keyboard else { return nil }
        let sel = NSSelectorFromString("brightnessForKeyboard:")
        guard k.client.responds(to: sel) else { return nil }
        return Double(unsafeBitCast(k.client.method(for: sel), to: KbdGet.self)(k.client, sel, k.id))
    }

    private static func volumeState() -> (volume: Double, muted: Bool)? {
        guard let out = runScript("set s to get volume settings\nreturn (output volume of s as text) & \",\" & (output muted of s as text)"),
              case let parts = out.split(separator: ","), parts.count == 2, let vol = Double(parts[0]) else { return nil }
        return (vol / 100, parts[1] == "true")
    }

    @discardableResult
    private static func runScript(_ source: String) -> String? {
        var error: NSDictionary?
        return NSAppleScript(source: source)?.executeAndReturnError(&error).stringValue
    }
}


/// "Lock the Mac when the phone leaves", remembered on the Mac.
enum LockOnLeave {
    static var isOn: Bool {
        get { UserDefaults.standard.bool(forKey: "lockOnLeave") }
        set { UserDefaults.standard.set(newValue, forKey: "lockOnLeave") }
    }
    /// A lost link (tunnel, background, network change) gets this long to come back before the Mac locks.
    static let graceSeconds = 120.0

    static var screenLocked: Bool {
        let session = CGSessionCopyCurrentDictionary() as? [String: Any]
        return (session?["CGSSessionScreenIsLocked"] as? Bool) ?? false
    }

    static func lockNow(_ why: String) {
        guard isOn, !screenLocked else { return }
        remoteLog("power", "locking the Mac: \(why)")
        PowerControl.perform(.lockScreen)
    }
}

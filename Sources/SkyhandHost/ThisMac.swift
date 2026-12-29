import AppKit
import CoreGraphics
import IOKit
import IOKit.ps
import RemoteProtocol
import UniformTypeIdentifiers

/// Which Mac Skyhand runs on. It can't change while the app runs, so it is read once; only its displays do.
enum ThisMac {
    static var model: MacModel {
        var m = itself
        if !m.family.hasScreen { m.displays = ConnectedDisplays.shared.now() }
        return m
    }
    private static let itself = MacModel(name: productName, identifier: identifier, hasBattery: hasBattery, hasOwnScreen: hasOwnScreen,
                                color: finish?.rawValue)

    /// The name Apple put in the machine itself ("MacBook Pro (14-inch, Nov 2023)"): every Mac with Apple
    /// silicon has it, new models included, without asking the network. Intel Macs don't; their identifier
    /// names the family.
    private static var productName: String? {
        let entry = IORegistryEntryFromPath(kIOMainPortDefault, "IODeviceTree:/product")
        guard entry != 0 else { return nil }
        defer { IOObjectRelease(entry) }
        guard let data = IORegistryEntryCreateCFProperty(entry, "product-name" as CFString, kCFAllocatorDefault, 0)?
            .takeRetainedValue() as? Data else { return nil }
        return String(data: data.prefix { $0 != 0 }, encoding: .utf8)
    }

    private static var identifier: String {
        var size = 0
        guard sysctlbyname("hw.model", nil, &size, nil, 0) == 0, size > 0 else { return "" }
        var buffer = [CChar](repeating: 0, count: size)
        guard sysctlbyname("hw.model", &buffer, &size, nil, 0) == 0 else { return "" }
        return String(cString: buffer)
    }

    // MARK: Its colour

    /// Macs with Apple silicon carry the number of their colour; what it stands for differs from model to model,
    /// and macOS has the list (it draws the Mac in "About This Mac" from it). No permission is needed for either.
    static var finish: MacFinish? { colorCode.flatMap { finish(code: "\($0)") } ?? finishOfIcon }

    private static func type(code: String) -> UTType? {
        UTType(tag: "\(identifier)@ECOLOR=\(code)", tagClass: UTTagClass(rawValue: "com.apple.device-model-code"), conformingTo: nil)
            .flatMap { $0.isDeclared ? $0 : nil }
    }
    private static func finish(code: String) -> MacFinish? { type(code: code).flatMap { MacFinish(typeName: $0.identifier) } }

    /// Four 32-bit numbers, the last one the body's. Apple doesn't document it: nil if it ever looks different.
    private static var colorCode: UInt8? {
        let entry = IORegistryEntryFromPath(kIOMainPortDefault, "IODeviceTree:/chosen")
        guard entry != 0 else { return nil }
        defer { IOObjectRelease(entry) }
        guard let data = IORegistryEntryCreateCFProperty(entry, "housing-color" as CFString, kCFAllocatorDefault, 0)?
            .takeRetainedValue() as? Data, data.count == 16 else { return nil }
        let last = [UInt8](data.suffix(4))
        return last[0] > 0 && last[1...].allSatisfy { $0 == 0 } ? last[0] : nil
    }

    /// The other way, also for Intel Macs: macOS has a picture of this very Mac, and one for each colour it was
    /// sold in. The colour whose picture is the same is ours.
    static var finishOfIcon: MacFinish? {
        guard let mine = NSImage(named: NSImage.computerName).flatMap(pixels) else { return nil }
        let codes = (1...20).map(String.init) + ["225,225,223", "157,157,160", "155,158,159", "217,180,154", "235,215,191", "232,201,195"]
        let same = codes.filter { c in type(code: c).map { pixels(NSWorkspace.shared.icon(for: $0)) == mine } ?? false }
        let found = Set(same.compactMap(finish(code:)))
        return found.count == 1 ? found.first : nil
    }

    private static func pixels(_ image: NSImage) -> Data? {
        let n = 128
        var out = Data(count: n * n * 4)
        let ok = out.withUnsafeMutableBytes { b -> Bool in
            guard let c = CGContext(data: b.baseAddress, width: n, height: n, bitsPerComponent: 8, bytesPerRow: n * 4,
                                    space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            var r = CGRect(x: 0, y: 0, width: n, height: n)
            guard let i = image.cgImage(forProposedRect: &r, context: nil, hints: nil) else { return false }
            c.draw(i, in: CGRect(x: 0, y: 0, width: n, height: n))
            return true
        }
        return ok ? out : nil
    }

    private static var hasOwnScreen: Bool {
        var ids = [CGDirectDisplayID](repeating: 0, count: 16), n: UInt32 = 0
        return CGGetOnlineDisplayList(16, &ids, &n) == .success && ids.prefix(Int(n)).contains { CGDisplayIsBuiltin($0) != 0 }
    }

    private static var hasBattery: Bool {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let list = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef] else { return false }
        return list.contains {
            let d = IOPSGetPowerSourceDescription(info, $0)?.takeUnretainedValue() as? [String: Any]
            return d?[kIOPSTypeKey] as? String == kIOPSInternalBatteryType
        }
    }
}

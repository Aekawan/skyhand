import CoreGraphics
import Foundation
import RemoteProtocol
import ScreenCaptureKit

/// The desktop picture, for the Mac drawn on the iPhone's home screen: its 12 colours (`MacLight`) and a small copy of
/// it (`MacPicture`).
///
/// Taken from the window macOS itself shows the desktop picture in, with the Screen Recording permission
/// Skyhand already has. Not from the picture's file: that can sit in Downloads or Documents, and opening it
/// would make macOS ask the user for one more permission. This way moving and changing pictures work too.
enum DesktopLight {
    /// nil: it can't be read now (not allowed, or the screen is locked). `.none`: read, but too dark to give light.
    static func read() async -> MacLight? {
        guard let image = await capture(width: 160) else { return nil }
        return MacLight(of: image) ?? .none
    }

    static func picture() async -> MacPicture? { await capture(width: MacPicture.width).flatMap(MacPicture.init) }

    /// Only the picture: no windows, icons or menu bar are in it.
    private static func capture(width: Int) async -> CGImage? {
        guard CGPreflightScreenCaptureAccess(),   // never asks
              let content = try? await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true) else { return nil }
        let main = CGDisplayBounds(CGMainDisplayID())
        let level = Int(CGWindowLevelForKey(.desktopWindow))
        let pictures = content.windows.filter { $0.windowLayer <= level && ($0.title ?? "").hasPrefix("Wallpaper") }
        guard let window = pictures.first(where: { main.contains(CGPoint(x: $0.frame.midX, y: $0.frame.midY)) }) ?? pictures.first else { return nil }
        let config = SCStreamConfiguration()
        config.width = width
        // The window's own shape: anything else comes back with an empty strip.
        config.height = max(2, Int((Double(width) * window.frame.height / max(1, window.frame.width)).rounded(.down)))
        config.showsCursor = false
        config.scalesToFit = true
        // What the phone draws it in; a wide-gamut display would hand over its own colours.
        config.colorSpaceName = CGColorSpace.sRGB
        return try? await SCScreenshotManager.captureImage(contentFilter: SCContentFilter(desktopIndependentWindow: window), configuration: config)
    }

    /// Changes when another picture is chosen (and now and then without that). Only the date of macOS's own list is
    /// looked at.
    static func chosen() -> Date? {
        let list = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/com.apple.wallpaper/Store/Index.plist")
        return (try? FileManager.default.attributesOfItem(atPath: list.path))?[.modificationDate] as? Date
    }
}

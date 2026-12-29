import Foundation

// Features that carry private content (screen text, prompts, agent output) travel as `Message.sealed`:
// a JSON `ServiceMessage` sealed with the session's ChaCha20-Poly1305 key, so they stay private even on
// a LAN without Tailscale.
//
// A case is encoded under its own name, so a build that leaves some cases out still reads and writes
// the others the same way. A message a build does not know fails to decode and is dropped by the receiver.

/// A rectangle in normalized coordinates of the streamed display (0…1, origin top-left).
public struct NormRect: Codable, Sendable, Hashable {
    public var x: Double, y: Double, width: Double, height: Double
    public init(x: Double, y: Double, width: Double, height: Double) {
        self.x = x; self.y = y; self.width = width; self.height = height
    }
}

public enum MacControl: String, Codable, Sendable { case brightness, keyboard, volume, muted, curtain, lockOnLeave }

public struct MacControlsState: Codable, Sendable, Equatable {
    public var brightness: Double?
    public var keyboard: Double?
    public var volume: Double?
    public var muted: Bool?
    /// Black cover over the Mac's screens (the phone still sees through it).
    public var curtain: Bool?
    /// Displays the cover would not stay on, so people at the Mac see them. nil: none, or an older Mac.
    public var uncovered: Int?
    /// Lock the Mac when the phone leaves: at once on "disconnect", after 2 minutes if the link was lost.
    public var lockOnLeave: Bool?
    public init(brightness: Double?, keyboard: Double?, volume: Double?, muted: Bool?, curtain: Bool? = nil,
                lockOnLeave: Bool? = nil) {
        self.brightness = brightness; self.keyboard = keyboard; self.volume = volume; self.muted = muted
        self.curtain = curtain; self.lockOnLeave = lockOnLeave
    }
}

public struct FileEntry: Codable, Sendable, Identifiable, Equatable {
    public var name: String
    public var isDir: Bool
    public var size: Int64
    public var modified: Date
    public var id: String { name }
    public init(name: String, isDir: Bool, size: Int64, modified: Date) {
        self.name = name; self.isDir = isDir; self.size = size; self.modified = modified
    }
}

/// One thing on a clipboard: an image or a file. `name` is set for files (and named images).
public struct ClipItem: Codable, Sendable, Equatable {
    public var name: String?
    /// Uniform type identifier, e.g. "public.png", "com.adobe.pdf".
    public var type: String
    public var data: Data
    public init(name: String?, type: String, data: Data) { self.name = name; self.type = type; self.data = data }

    /// Everything in one clipboard message, at most (bigger things go through the Files page).
    public static let maxTotalBytes = 16 * 1024 * 1024

    /// A safe file name: no folders, no leading dots, not empty.
    public static func safeName(_ raw: String?, fallback: String) -> String {
        let base = (raw ?? "").replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
            .trimmingCharacters(in: CharacterSet(charactersIn: ". ").union(.whitespacesAndNewlines))
        return base.isEmpty ? fallback : String(base.prefix(200))
    }
}

public enum FileTransferConstants {
    public static let chunkSize = 512 * 1024
    public static let window = 4
}

public enum ServiceMessage: Codable, Sendable {
    // Screen text (OCR on the Mac, at full resolution)
    case ocrRequest(id: String, rect: NormRect)
    case ocrResult(id: String, text: String?, error: String?)
    /// The selected part of the screen as an image (PNG, or JPEG when large), full resolution.
    case snapshotRequest(id: String, rect: NormRect)
    case snapshotResult(id: String, image: Data?, error: String?)
    /// Watch part of the screen; the Mac sends a notification when it changes (then stops watching).
    /// `untilText`: notify only once any of these words (comma-separated) appears, instead of on any change.
    case watchStart(id: String, rect: NormRect, label: String, untilText: String?)
    /// nil = stop all
    case watchStop(id: String?)
    case watchState(count: Int)
    /// Phone → Mac: open Skyhand's permission setup window on the Mac's screen (for whoever is at the Mac).
    case showPermissionSetup
    /// Screen brightness, keyboard backlight and sound (0…1). nil = not available on this Mac.
    case controlsRequest
    case controlsState(MacControlsState)
    case setControl(MacControl, value: Double)
    /// Phone → Mac: open this web link in the Mac's default browser (http/https only).
    case openURL(String)
    /// Scroll the selected part down page by page and stitch it into one tall image + its text.
    case longCaptureRequest(id: String, rect: NormRect)
    case longCaptureResult(id: String, image: Data?, text: String?, pages: Int, error: String?)
    // Pause/resume the video while e.g. only the agent page is used (saves mobile data)
    case video(on: Bool)
    /// Phone → Mac: at most this many pictures a second (nil = as many as usual), for a small view of the screen.
    case videoPace(fps: Int?)
    /// Phone → Mac: send the Mac's sound (or stop).
    case audio(on: Bool)
    /// Phone → Mac: the user is disconnecting on purpose (not a lost link).
    case leaving
    /// Either way: images or files copied on one side, for the other side's clipboard.
    case clipboardItems([ClipItem])
    /// Mac → phone: something was copied but not sent (e.g. too large), with why.
    case clipboardSkipped(String)
    /// Phone → Mac: how the phone's NAT behaves (STUN from two places), for the Mac's log.
    case natReport(String)
    /// Phone → Mac, after reconnecting: why the connection before this one ended, for the Mac's log.
    case linkReport(String)
    /// Phone → Mac: put this text into whatever field has focus on the Mac (pasted, so Thai, emoji and
    /// long text arrive whole), then press Return if asked. The Mac's clipboard is put back afterwards.
    case insertText(id: String, text: String, enter: Bool)
    /// Mac → phone: done, or why not.
    case insertTextDone(id: String, error: String?)
    /// Phone → Mac, while video goes through the relay: look for a direct path again (both sides
    /// punch through their NATs). When the phone's sealed hello arrives directly, the Mac moves video
    /// to that path inside the same session: no reconnect, no new handshake.
    case tryDirect
    // Files on the Mac ("" or "~" = home folder)
    case fileList(path: String)
    case fileListing(path: String, entries: [FileEntry], error: String?)
    case fileRead(path: String, offset: Int64, length: Int)
    case fileData(path: String, offset: Int64, data: Data, total: Int64, error: String?)
    /// Upload: chunks in order; the first creates the file (never overwrites), `final` closes it.
    case fileWrite(uploadID: String, directory: String, name: String, offset: Int64, data: Data, final: Bool)
    case fileWriteAck(uploadID: String, offset: Int64, savedPath: String?, error: String?)
    // Live Preview: one window instead of the whole screen
    case windowListRequest
    case windowList([MacWindow])
    /// nil = the whole display again.
    case selectWindow(UInt32?)
}

extension SessionKeys {
    static let servicePurpose = "service"

    public func seal(_ message: ServiceMessage) throws -> Data {
        try seal(JSONEncoder().encode(message), purpose: Self.servicePurpose)
    }

    public func openService(_ sealed: Data) throws -> ServiceMessage {
        try JSONDecoder().decode(ServiceMessage.self, from: open(sealed, purpose: Self.servicePurpose))
    }
}

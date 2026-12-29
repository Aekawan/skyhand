import AppKit
import UniformTypeIdentifiers
import IOKit.ps
import RemoteProtocol

/// Watches the Mac clipboard (text, pictures, copied files) and sets it from the phone without echoing it back.
@MainActor
final class ClipboardSync {
    private var lastChange = NSPasteboard.general.changeCount
    private var timer: Timer?
    var onChange: ((String) -> Void)?
    /// Images or files were copied: send them (or say why not).
    var onItems: (([ClipItem]) -> Void)?
    var onSkipped: ((String) -> Void)?

    func start() {
        timer = Timer.scheduledTimer(withTimeInterval: 0.8, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.poll() }
        }
    }

    /// Types `text` into the focused field the way a person would paste it: clipboard + ⌘V, then
    /// (optionally) Return. Thai, emoji and long text arrive whole and in one undo step, which typing
    /// key by key can't promise. What was on the clipboard (any types: text, images, files) is put
    /// back once the app has read it, and none of this is sent to the phone as a clipboard change.
    func insert(_ text: String, enter: Bool, done: @escaping @Sendable (String?) -> Void) {
        guard AXIsProcessTrusted() else { done(String(localized: "Skyhand needs Accessibility access on the Mac")); return }
        let pb = NSPasteboard.general
        let saved: [NSPasteboardItem] = (pb.pasteboardItems ?? []).map { item in
            let copy = NSPasteboardItem()
            for t in item.types { if let d = item.data(forType: t) { copy.setData(d, forType: t) } }
            return copy
        }
        let transient = NSPasteboard.PasteboardType("org.nspasteboard.TransientType")
        pb.clearContents()
        pb.declareTypes([.string, transient], owner: nil)
        pb.setString(text, forType: .string)
        pb.setData(Data(), forType: transient)
        let ours = pb.changeCount
        lastChange = ours
        Self.press(9, .maskCommand)   // V
        // Apps read the clipboard when they handle ⌘V; some (Electron, Terminal with a big paste) a
        // little later. Wait before pressing Return or putting the old clipboard back.
        let wait = 0.45 + min(1.5, Double(text.utf8.count) / 100_000)
        DispatchQueue.main.asyncAfter(deadline: .now() + wait) { [weak self] in
            if enter { Self.press(36, []) }   // Return
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                // Only if nobody copied something else meanwhile.
                if pb.changeCount == ours {
                    pb.clearContents()
                    if !saved.isEmpty { pb.writeObjects(saved) }
                }
                self?.lastChange = pb.changeCount
                done(nil)
            }
        }
    }

    private static func press(_ key: CGKeyCode, _ flags: CGEventFlags) {
        for down in [true, false] {
            let e = CGEvent(keyboardEventSource: nil, virtualKey: key, keyDown: down)
            e?.flags = flags
            PhoneKeys.post(e)
        }
    }

    private func poll() {
        let pb = NSPasteboard.general
        guard pb.changeCount != lastChange else { return }
        lastChange = pb.changeCount
        // Skip what password managers mark as concealed/transient.
        let types = pb.types ?? []
        if types.contains(NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType"))
            || types.contains(NSPasteboard.PasteboardType("org.nspasteboard.TransientType")) { return }
        // Files copied in Finder (checked first: Finder also puts their names on as text).
        if let urls = pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL],
           !urls.isEmpty {
            sendFiles(urls)
            return
        }
        if let text = pb.string(forType: .string), !text.isEmpty {
            if text.utf8.count <= 1_000_000 { onChange?(text) }
            return
        }
        // A picture (a screenshot to the clipboard, "Copy Image" in a browser…).
        if let png = Self.pngData(from: pb) {
            if png.count <= ClipItem.maxTotalBytes {
                onItems?([ClipItem(name: nil, type: UTType.png.identifier, data: png)])
            } else {
                onSkipped?(String(localized: "The copied image is larger than \(ClipItem.maxTotalBytes / 1_048_576) MB"))
            }
        }
    }

    private func sendFiles(_ urls: [URL]) {
        var items: [ClipItem] = []
        var total = 0
        for url in urls.prefix(20) {
            let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey, .contentTypeKey])
            guard values?.isRegularFile == true else {
                onSkipped?(String(localized: "Folders can't be copied. Use Files in the app instead."))
                return
            }
            total += values?.fileSize ?? 0
            guard total <= ClipItem.maxTotalBytes else {
                onSkipped?(String(localized: "The copied files are larger than \(ClipItem.maxTotalBytes / 1_048_576) MB. Use Files in the app instead."))
                return
            }
            guard let data = try? Data(contentsOf: url) else { continue }
            items.append(ClipItem(name: url.lastPathComponent,
                                  type: (values?.contentType ?? .data).identifier, data: data))
        }
        if !items.isEmpty { onItems?(items) }
    }

    private static func pngData(from pb: NSPasteboard) -> Data? {
        if let png = pb.data(forType: .png) { return png }
        guard let tiff = pb.data(forType: .tiff), let rep = NSBitmapImageRep(data: tiff) else { return nil }
        return rep.representation(using: .png, properties: [:])
    }

    func set(_ text: String) {
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(text, forType: .string)
        lastChange = pb.changeCount
    }

    /// From the phone: files are saved to ~/Downloads/Skyhand and put on the clipboard as files
    /// (⌘V in Finder copies them, in Mail attaches them); images also go on as pictures, so ⌘V
    /// in a chat or document pastes the image itself. Returns what was saved.
    @discardableResult
    func set(_ items: [ClipItem]) -> [URL] {
        let folder = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Downloads/Skyhand", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var saved: [URL] = []
        var pbItems: [NSPasteboardItem] = []
        for (i, item) in items.enumerated() {
            let type = UTType(item.type) ?? .data
            let ext = type.preferredFilenameExtension.map { ".\($0)" } ?? ""
            let fallback = (type.conforms(to: .image) ? "Image" : "File") + (items.count > 1 ? " \(i + 1)" : "") + ext
            var name = ClipItem.safeName(item.name, fallback: fallback)
            if (name as NSString).pathExtension.isEmpty { name += ext }
            let url = Self.unique(folder.appendingPathComponent(name))
            guard (try? item.data.write(to: url, options: .atomic)) != nil else { continue }
            saved.append(url)
            let pi = NSPasteboardItem()
            if type.conforms(to: .image), let image = NSImage(data: item.data), let tiff = image.tiffRepresentation {
                if type == .png { pi.setData(item.data, forType: .png) }
                pi.setData(tiff, forType: .tiff)
            }
            pi.setString(url.absoluteString, forType: .fileURL)
            pbItems.append(pi)
        }
        guard !pbItems.isEmpty else { return [] }
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.writeObjects(pbItems)
        lastChange = pb.changeCount
        return saved
    }

    private static func unique(_ url: URL) -> URL {
        let fm = FileManager.default
        guard fm.fileExists(atPath: url.path) else { return url }
        let base = url.deletingPathExtension().lastPathComponent, ext = url.pathExtension
        for n in 2...999 {
            let candidate = url.deletingLastPathComponent()
                .appendingPathComponent("\(base) \(n)" + (ext.isEmpty ? "" : ".\(ext)"))
            if !fm.fileExists(atPath: candidate.path) { return candidate }
        }
        return url
    }
}

enum HostStatusReader {
    /// The lock screen is up, or another user has the screen.
    static var screenLocked: Bool {
        let session = CGSessionCopyCurrentDictionary() as? [String: Any]
        return (session?["CGSSessionScreenIsLocked"] as? Bool) ?? false
            || (session?["kCGSSessionOnConsoleKey"] as? Bool) == false
    }

    static func power() -> (percent: Int?, charging: Bool?, onAC: Bool) {
        var battery: Int?
        var charging: Bool?
        var onAC = true
        if let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
           let list = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef] {
            for ps in list {
                guard let d = IOPSGetPowerSourceDescription(info, ps)?.takeUnretainedValue() as? [String: Any],
                      d[kIOPSTypeKey] as? String == kIOPSInternalBatteryType else { continue }
                if let cur = d[kIOPSCurrentCapacityKey] as? Int, let max = d[kIOPSMaxCapacityKey] as? Int, max > 0 {
                    battery = cur * 100 / max
                }
                charging = d[kIOPSIsChargingKey] as? Bool
                onAC = (d[kIOPSPowerSourceStateKey] as? String) == kIOPSACPowerValue
            }
        }
        return (battery, charging, onAC)
    }

    static func read(keepingAwake: Bool) -> HostStatus {
        let (battery, charging, onAC) = power()
        let values = try? URL(fileURLWithPath: "/").resourceValues(forKeys: [
            .volumeAvailableCapacityForImportantUsageKey, .volumeTotalCapacityKey])
        let v = ProcessInfo.processInfo.operatingSystemVersion
        var status = HostStatus(batteryPercent: battery, charging: charging, onACPower: onAC,
                          diskFreeBytes: values?.volumeAvailableCapacityForImportantUsage ?? 0,
                          diskTotalBytes: Int64(values?.volumeTotalCapacity ?? 0),
                          uptimeSeconds: Int(ProcessInfo.processInfo.systemUptime),
                          macOSVersion: "\(v.majorVersion).\(v.minorVersion).\(v.patchVersion)",
                          screenLocked: screenLocked, keepingAwake: keepingAwake)
        status.addresses = HostIdentity.addresses().map(\.ip)
        status.relay = RelayControl.shared.choice.told
        status.model = ThisMac.model
        status.missingPermissions = SkyhandPermission.allCases.filter { $0.isRequired && !$0.isGranted }.map(\.rawValue)
        return status
    }
}

enum PowerControl {
    static func perform(_ action: PowerAction) {
        remoteLog("power", "\(action.rawValue) requested by the connected device")
        switch action {
        case .lockScreen:
            // ⌃⌘Q, the system "Lock Screen" shortcut.
            let src = CGEventSource(stateID: .hidSystemState)
            for down in [true, false] {
                let e = CGEvent(keyboardEventSource: src, virtualKey: 12, keyDown: down)  // Q
                e?.flags = [.maskCommand, .maskControl]
                e?.post(tap: .cghidEventTap)
            }
        case .sleep:
            run("/usr/bin/pmset", ["sleepnow"])
        case .restart:
            // "Really restart": no confirmation dialog on the Mac (apps may still ask to save).
            run("/usr/bin/osascript", ["-e", "tell application \"loginwindow\" to «event aevtrrst»"])
        case .shutDown:
            run("/usr/bin/osascript", ["-e", "tell application \"loginwindow\" to «event aevtrsdn»"])
        }
    }

    private static func run(_ path: String, _ args: [String]) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: path)
        p.arguments = args
        try? p.run()
    }
}

/// Notifications for the phone: `SkyhandHost --notify "title" --body "…"` (e.g. from a Claude Code
/// or Codex hook) drops a file in <state>/notify-inbox; the running host delivers it to the connected
/// device, or keeps it until one connects.
enum NotifyInbox {
    static func directory(_ state: URL) -> URL { state.appendingPathComponent("notify-inbox", isDirectory: true) }

    static func post(_ n: HostNotification, stateDirectory: URL) throws {
        let dir = directory(stateDirectory)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let e = JSONEncoder()
        e.dateEncodingStrategy = .secondsSince1970
        let name = String(format: "%.6f-%@.json", n.date.timeIntervalSince1970, n.id)
        try e.encode(n).write(to: dir.appendingPathComponent(name), options: .atomic)
        // Keep at most 50 waiting.
        let files = ((try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []).sorted()
        for f in files.dropLast(50) { try? FileManager.default.removeItem(at: dir.appendingPathComponent(f)) }
    }

    /// Oldest first, with the file to delete once delivered.
    static func pending(stateDirectory: URL) -> [(HostNotification, URL)] {
        let dir = directory(stateDirectory)
        let d = JSONDecoder()
        d.dateDecodingStrategy = .secondsSince1970
        return ((try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []).sorted().compactMap { f in
            let url = dir.appendingPathComponent(f)
            guard f.hasSuffix(".json"), let data = try? Data(contentsOf: url),
                  let n = try? d.decode(HostNotification.self, from: data) else { return nil }
            return (n, url)
        }
    }
}

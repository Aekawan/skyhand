import AppKit
import ApplicationServices
import RemoteProtocol

/// Lists running apps (with their windows) and installed apps, and activates/raises/launches them.
/// Everything runs on the main thread (AppKit + Accessibility).
@MainActor
final class AppManager {
    private var iconCache: [String: Data] = [:]
    private var installedCache: (date: Date, apps: [InstalledAppInfo])?
    /// App path → last time it came to the front, kept by Skyhand (Spotlight's "last used" is often missing).
    private var activated: [String: Double] = UserDefaults.standard.dictionary(forKey: "appLastActive") as? [String: Double] ?? [:]
    private var observer: NSObjectProtocol?

    init() {
        observer = NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didActivateApplicationNotification,
                                                                     object: nil, queue: .main) { [weak self] note in
            guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
                  let path = app.bundleURL?.path else { return }
            MainActor.assumeIsolated {
                guard let self else { return }
                self.activated[path] = Date().timeIntervalSince1970
                if self.activated.count > 300 {
                    self.activated = Dictionary(uniqueKeysWithValues: self.activated.sorted { $0.value > $1.value }.prefix(200).map { ($0.key, $0.value) })
                }
                UserDefaults.standard.set(self.activated, forKey: "appLastActive")
            }
        }
    }

    func list(includeInstalled: Bool) -> AppList {
        let trusted = AXIsProcessTrusted()
        let running = NSWorkspace.shared.runningApplications
            .filter { $0.activationPolicy == .regular && !$0.isTerminated }
            .map { app -> RunningAppInfo in
                RunningAppInfo(pid: app.processIdentifier, name: app.localizedName ?? app.bundleIdentifier ?? "?",
                               bundleID: app.bundleIdentifier, isActive: app.isActive, isHidden: app.isHidden,
                               windows: trusted ? windows(of: app.processIdentifier) : [],
                               icon: app.bundleURL.flatMap { icon(forPath: $0.path) })
            }
            // Front app first, then apps with windows, then by name.
            .sorted { a, b in
                if a.isActive != b.isActive { return a.isActive }
                if a.windows.isEmpty != b.windows.isEmpty { return !a.windows.isEmpty }
                return a.name.localizedCaseInsensitiveCompare(b.name) == .orderedAscending
            }
        return AppList(running: running, installed: includeInstalled ? installed() : nil, canListWindows: trusted)
    }

    func perform(_ action: AppAction) {
        switch action {
        case .activate(let pid):
            guard let app = NSRunningApplication(processIdentifier: pid) else { return }
            app.unhide()
            app.activate(options: [.activateAllWindows])
            remoteLog("apps", "activated \(app.localizedName ?? "\(pid)")")

        case .focusWindow(let pid, let index, let title):
            guard let app = NSRunningApplication(processIdentifier: pid) else { return }
            app.unhide()
            if let w = findWindow(pid: pid, index: index, title: title) {
                AXUIElementSetAttributeValue(w, kAXMinimizedAttribute as CFString, kCFBooleanFalse)
                AXUIElementPerformAction(w, kAXRaiseAction as CFString)
                AXUIElementSetAttributeValue(w, kAXMainAttribute as CFString, kCFBooleanTrue)
            }
            app.activate()
            remoteLog("apps", "focused a window of \(app.localizedName ?? "\(pid)")")

        case .launch(let path):
            // Only apps the host itself listed: a client can't make it run arbitrary files.
            guard installed().contains(where: { $0.path == path }) else {
                remoteLog("apps", "refused to launch an unlisted path")
                return
            }
            let config = NSWorkspace.OpenConfiguration()
            config.activates = true
            NSWorkspace.shared.openApplication(at: URL(fileURLWithPath: path), configuration: config) { _, error in
                if let error { remoteLog("apps", "launch failed: \(error.localizedDescription)") }
            }
            remoteLog("apps", "launching \((path as NSString).lastPathComponent)")
        }
    }

    // MARK: Windows (Accessibility)

    private func axWindows(pid: Int32) -> [AXUIElement] {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.3)   // a hung app must not stall the list
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app, kAXWindowsAttribute as CFString, &value) == .success,
              let list = value as? [AXUIElement] else { return [] }
        return list
    }

    private func string(_ e: AXUIElement, _ attr: String) -> String? {
        var v: CFTypeRef?
        guard AXUIElementCopyAttributeValue(e, attr as CFString, &v) == .success else { return nil }
        return v as? String
    }

    private func bool(_ e: AXUIElement, _ attr: String) -> Bool {
        var v: CFTypeRef?
        guard AXUIElementCopyAttributeValue(e, attr as CFString, &v) == .success else { return false }
        return (v as? Bool) ?? false
    }

    private func windows(of pid: Int32) -> [WindowInfo] {
        axWindows(pid: pid).enumerated().compactMap { i, w in
            let subrole = string(w, kAXSubroleAttribute)
            let title = string(w, kAXTitleAttribute) ?? ""
            // Real document/browser windows only (no palettes, popovers or invisible helpers).
            guard subrole == kAXStandardWindowSubrole as String || subrole == kAXDialogSubrole as String || !title.isEmpty
            else { return nil }
            return WindowInfo(index: i, title: title, minimized: bool(w, kAXMinimizedAttribute))
        }
    }

    private func findWindow(pid: Int32, index: Int, title: String) -> AXUIElement? {
        let list = axWindows(pid: pid)
        if list.indices.contains(index), string(list[index], kAXTitleAttribute) ?? "" == title { return list[index] }
        return list.first { string($0, kAXTitleAttribute) == title } ?? (list.indices.contains(index) ? list[index] : nil)
    }

    // MARK: Installed apps

    private func installed() -> [InstalledAppInfo] {
        if let c = installedCache, Date().timeIntervalSince(c.date) < 300 { return c.apps }
        let fm = FileManager.default
        let home = fm.homeDirectoryForCurrentUser.path
        let roots = ["/Applications", "/Applications/Utilities", "/System/Applications",
                     "/System/Applications/Utilities", "\(home)/Applications"]
        var seen = Set<String>()
        var apps: [InstalledAppInfo] = []
        func add(_ path: String) {
            let id = Bundle(path: path)?.bundleIdentifier
            guard seen.insert(id ?? path).inserted else { return }
            let name = fm.displayName(atPath: path).replacingOccurrences(of: ".app", with: "")
            var last: Double?, count: Int?
            if let md = MDItemCreate(nil, path as CFString) {
                last = (MDItemCopyAttribute(md, kMDItemLastUsedDate) as? Date)?.timeIntervalSince1970
                count = (MDItemCopyAttribute(md, "kMDItemUseCount" as CFString) as? NSNumber)?.intValue
            }
            if let seen = activated[path] { last = max(last ?? 0, seen) }
            apps.append(InstalledAppInfo(name: name, path: path, bundleID: id, icon: icon(forPath: path), lastUsed: last, useCount: count))
        }
        for root in roots {
            guard let items = try? fm.contentsOfDirectory(atPath: root) else { continue }
            for item in items {
                let path = "\(root)/\(item)"
                if item.hasSuffix(".app") { add(path); continue }
                // Suites keep their apps one folder down (Adobe, Microsoft, JetBrains Toolbox…).
                var isDir: ObjCBool = false
                guard !item.hasPrefix("."), fm.fileExists(atPath: path, isDirectory: &isDir), isDir.boolValue,
                      let inner = try? fm.contentsOfDirectory(atPath: path) else { continue }
                for sub in inner where sub.hasSuffix(".app") { add("\(path)/\(sub)") }
            }
        }
        apps.sort { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        installedCache = (Date(), apps)
        return apps
    }

    private func icon(forPath path: String) -> Data? {
        if let d = iconCache[path] { return d }
        let image = NSWorkspace.shared.icon(forFile: path)
        let size = 64
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: size, pixelsHigh: size, bitsPerSample: 8,
                                         samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                         colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return nil }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        image.draw(in: NSRect(x: 0, y: 0, width: size, height: size))
        NSGraphicsContext.restoreGraphicsState()
        let data = rep.representation(using: .png, properties: [:])
        iconCache[path] = data
        return data
    }
}

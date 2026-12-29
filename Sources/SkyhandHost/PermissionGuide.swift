import AppKit
import ApplicationServices
import Darwin
import RemoteProtocol
import SwiftUI

// Permission setup, the way Claude, ChatGPT and Codex do it: one window lists what Skyhand needs and why.
// "Allow" opens the exact page in System Settings › Privacy & Security, and a small panel sits next to
// System Settings saying where the switch is, with Skyhand's icon to drag into the list when Skyhand isn't
// there yet. Every permission is re-checked twice a second, so a row turns green the moment it's on.

// MARK: - Permissions

enum SkyhandPermission: String, CaseIterable, Identifiable {
    case screenRecording, accessibility, fullDiskAccess

    var id: String { rawValue }

    /// Skyhand can't show or control the Mac without these. Full Disk Access only widens file browsing.
    var isRequired: Bool { self != .fullDiskAccess }

    var title: String {
        switch self {
        case .screenRecording: String(localized: "Screen Recording")
        case .accessibility: String(localized: "Accessibility")
        case .fullDiskAccess: String(localized: "Full Disk Access")
        }
    }

    var reason: String {
        switch self {
        case .screenRecording: String(localized: "Shows this screen and plays the Mac's sound on iPhone.")
        case .accessibility: String(localized: "Lets iPhone move the mouse, click and type on this Mac.")
        case .fullDiskAccess: String(localized: "Lets iPhone browse every folder without macOS asking on this screen, where nobody may be to answer.")
        }
    }

    /// The page's name in System Settings › Privacy & Security, as macOS shows it.
    var settingsPage: String {
        switch self {
        case .screenRecording: String(localized: "Screen & System Audio Recording")
        case .accessibility: String(localized: "Accessibility")
        case .fullDiskAccess: String(localized: "Full Disk Access")
        }
    }

    var symbol: String {
        switch self {
        case .screenRecording: "rectangle.dashed.badge.record"
        case .accessibility: "cursorarrow.click.2"
        case .fullDiskAccess: "externaldrive.fill"
        }
    }

    var tint: Color {
        switch self {
        case .screenRecording: .red
        case .accessibility: .blue
        case .fullDiskAccess: .gray
        }
    }

    var settingsURL: URL {
        let anchor = switch self {
        case .screenRecording: "Privacy_ScreenCapture"
        case .accessibility: "Privacy_Accessibility"
        case .fullDiskAccess: "Privacy_AllFiles"
        }
        return URL(string: "x-apple.systempreferences:com.apple.preference.security?\(anchor)")!
    }

    var isGranted: Bool {
        switch self {
        case .screenRecording: Permissions.screenRecording
        case .accessibility: Permissions.accessibility(prompt: false)
        case .fullDiskAccess: Permissions.fullDiskAccess
        }
    }

    static var requiredGranted: Bool { allCases.allSatisfy { !$0.isRequired || $0.isGranted } }
}

extension Permissions {
    /// macOS has no query for Full Disk Access. Opening a file only it unlocks tells, without a prompt.
    static var fullDiskAccess: Bool {
        let home = NSHomeDirectory()
        let probes = [home + "/Library/Application Support/com.apple.TCC/TCC.db",
                      home + "/Library/Safari",
                      "/Library/Application Support/com.apple.TCC/TCC.db"]
        for path in probes {
            let fd = open(path, O_RDONLY)
            if fd >= 0 { close(fd); return true }
        }
        return false
    }
}

// MARK: - Coordinator

@MainActor
final class PermissionGuide: NSObject, ObservableObject, NSWindowDelegate {
    static let shared = PermissionGuide()

    @Published private(set) var granted: Set<SkyhandPermission> = []
    /// The permission the floating panel is helping with right now.
    @Published private(set) var active: SkyhandPermission?
    /// Permissions the person went to turn on (shows the "reopen Skyhand" hint for Screen Recording).
    @Published private(set) var attempted: Set<SkyhandPermission> = []
    /// Where the panel sits relative to System Settings, so its arrow points at the list.
    @Published private(set) var arrowEdge: Edge = .top

    private var window: NSWindow?
    private var panel: NSPanel?
    private var timer: Timer?
    private var sawSettingsWindow = false
    private var settingsGoneSince: Date?
    private var closeTask: Task<Void, Never>?

    var allRequiredGranted: Bool { SkyhandPermission.allCases.allSatisfy { !$0.isRequired || granted.contains($0) } }

    // MARK: Window

    func showWindow() {
        refresh()
        let w = window ?? makeWindow()
        window = w
        startTimer()
        NSApp.activate(ignoringOtherApps: true)
        w.makeKeyAndOrderFront(nil)
    }

    private func makeWindow() -> NSWindow {
        let hosting = NSHostingController(rootView: PermissionsView(guide: self))
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 540, height: 480),
                         styleMask: [.titled, .closable, .fullSizeContentView], backing: .buffered, defer: false)
        w.contentViewController = hosting
        w.title = String(localized: "Skyhand Permissions")
        w.titlebarAppearsTransparent = true
        w.titleVisibility = .hidden
        w.isMovableByWindowBackground = true
        w.isReleasedWhenClosed = false
        w.delegate = self
        w.center()
        return w
    }

    func closeWindow() { window?.performClose(nil) }

    func windowWillClose(_ notification: Notification) {
        guard (notification.object as? NSWindow) === window else { return }
        if panel == nil { stopTimer() }
    }

    // MARK: Guiding one permission

    /// Opens the right System Settings page and puts the guide panel next to it.
    func guide(_ permission: SkyhandPermission) {
        if window == nil || window?.isVisible == false { showWindow() }
        closeTask?.cancel()
        active = permission
        attempted.insert(permission)
        sawSettingsWindow = false
        settingsGoneSince = nil
        // Screen Recording: the request puts Skyhand in the list (macOS shows its own note the first time).
        if permission == .screenRecording, !permission.isGranted { Permissions.requestScreenRecording() }
        NSWorkspace.shared.open(permission.settingsURL)
        showPanel()
        startTimer()
    }

    func endGuide() {
        closeTask?.cancel()
        active = nil
        panel?.orderOut(nil)
        panel = nil
        if window?.isVisible != true { stopTimer() }
    }

    private func showPanel() {
        if panel == nil {
            let p = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 400, height: 260),
                            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            p.isFloatingPanel = true
            p.level = .floating
            p.hidesOnDeactivate = false
            p.isOpaque = false
            p.backgroundColor = .clear
            p.hasShadow = true
            p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
            let host = NSHostingView(rootView: GuidePanelView(guide: self))
            host.sizingOptions = [.intrinsicContentSize]
            p.contentView = host
            panel = p
        }
        guard let panel else { return }
        panel.setContentSize(panel.contentView?.fittingSize ?? panel.frame.size)
        if let screen = NSScreen.main {
            let vf = screen.visibleFrame
            panel.setFrameOrigin(NSPoint(x: vf.midX - panel.frame.width / 2, y: vf.minY + 40))
        }
        panel.orderFrontRegardless()
        place()
    }

    // MARK: Polling

    private func startTimer() {
        guard timer == nil else { return }
        timer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
    }

    private func stopTimer() {
        timer?.invalidate()
        timer = nil
    }

    private func refresh() {
        let now = Set(SkyhandPermission.allCases.filter(\.isGranted))
        if now != granted { granted = now }
    }

    private func tick() {
        let before = granted
        refresh()
        guard let active else { return }
        if granted.contains(active), !before.contains(active) {
            remoteLog("host", "permission granted: \(active.rawValue)")
            closeTask = Task { [weak self] in
                try? await Task.sleep(for: .seconds(1.6))
                guard !Task.isCancelled, let self else { return }
                self.endGuide()
                self.showWindow()
            }
            return
        }
        place()
    }

    // MARK: Following System Settings

    /// Keeps the panel beside the System Settings window: below it, else to its right or left, else
    /// over the bottom of its sidebar. Closes the panel once System Settings has been closed.
    private func place() {
        guard let panel, active != nil else { return }
        guard let settings = Self.settingsWindowFrame() else {
            if sawSettingsWindow {
                if let since = settingsGoneSince {
                    if Date().timeIntervalSince(since) > 1.5, !granted.contains(active!) { endGuide() }
                } else {
                    settingsGoneSince = Date()
                }
            }
            return
        }
        sawSettingsWindow = true
        settingsGoneSince = nil
        let size = panel.contentView?.fittingSize ?? panel.frame.size
        let screen = NSScreen.screens.first { $0.frame.intersects(settings) } ?? NSScreen.main
        guard let vf = screen?.visibleFrame else { return }
        let gap: CGFloat = 12
        var origin: NSPoint
        var edge: Edge
        if settings.minY - gap - size.height >= vf.minY {
            origin = NSPoint(x: settings.midX - size.width / 2, y: settings.minY - gap - size.height)
            edge = .top
        } else if settings.maxX + gap + size.width <= vf.maxX {
            origin = NSPoint(x: settings.maxX + gap, y: settings.maxY - size.height - 80)
            edge = .leading
        } else if settings.minX - gap - size.width >= vf.minX {
            origin = NSPoint(x: settings.minX - gap - size.width, y: settings.maxY - size.height - 80)
            edge = .trailing
        } else {
            // No room outside: cover the bottom of System Settings' sidebar, never the list of apps.
            origin = NSPoint(x: max(vf.minX + 8, settings.minX - gap - size.width), y: settings.minY + 20)
            edge = .trailing
        }
        origin.x = min(max(origin.x, vf.minX + 8), vf.maxX - size.width - 8)
        origin.y = min(max(origin.y, vf.minY + 8), vf.maxY - size.height - 8)
        if edge != arrowEdge { arrowEdge = edge }
        let frame = NSRect(origin: origin, size: size)
        if abs(frame.minX - panel.frame.minX) > 1 || abs(frame.minY - panel.frame.minY) > 1
            || abs(frame.height - panel.frame.height) > 1 {
            panel.setFrame(frame, display: true)
        }
        panel.orderFrontRegardless()
    }

    /// The frontmost System Settings window, in AppKit screen coordinates. Window bounds need no permission.
    private static func settingsWindowFrame() -> NSRect? {
        guard let app = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.systempreferences").first,
              let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
                as? [[String: Any]] else { return nil }
        for info in list {
            guard (info[kCGWindowOwnerPID as String] as? Int32) == app.processIdentifier,
                  (info[kCGWindowLayer as String] as? Int) == 0,
                  let b = info[kCGWindowBounds as String] as? [String: CGFloat],
                  let w = b["Width"], let h = b["Height"], w > 300, h > 200 else { continue }
            let primaryHeight = NSScreen.screens.first?.frame.height ?? 0
            return NSRect(x: b["X"] ?? 0, y: primaryHeight - (b["Y"] ?? 0) - h, width: w, height: h)
        }
        return nil
    }

    // MARK: Relaunch

    /// Some macOS versions only hand screen pictures to a fresh process after Screen Recording is turned on.
    func relaunch() {
        remoteLog("host", "reopening Skyhand after a permission change")
        if LoginAgent.isRunningUnderAgent { exit(1) }   // the login agent restarts Skyhand after a failed exit
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = ["-c", "sleep 1; /usr/bin/open \"$0\"", Bundle.main.bundleURL.path]
        try? p.run()
        exit(0)
    }

    /// Dragging works only from the real app bundle (System Settings adds apps, not bare binaries).
    var appURL: URL? {
        #if DEBUG
        if let url = previewAppURL { return url }
        #endif
        return Bundle.main.bundleURL.pathExtension == "app" ? Bundle.main.bundleURL : nil
    }
    #if DEBUG
    private static var previewURLStore: URL?
    var previewAppURL: URL? {
        get { Self.previewURLStore }
        set { Self.previewURLStore = newValue }
    }
    #endif
    var appName: String {
        (Bundle.main.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String) ?? "Skyhand"
    }
}

// MARK: - Window content

private struct PermissionsView: View {
    @ObservedObject var guide: PermissionGuide

    var body: some View {
        VStack(spacing: 0) {
            VStack(spacing: 8) {
                Image(nsImage: NSApp.applicationIconImage)
                    .resizable()
                    .frame(width: 76, height: 76)
                    .shadow(color: .black.opacity(0.15), radius: 6, y: 3)
                Text(guide.allRequiredGranted ? "Skyhand is ready" : "Let Skyhand work on this Mac")
                    .font(.title2.weight(.semibold))
                Text(guide.allRequiredGranted
                     ? "Everything iPhone needs is on. You can change these any time in Skyhand Settings."
                     : "macOS asks you to turn on a few switches once. Click Allow and Skyhand shows you where each one is.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.top, 34)
            .padding(.horizontal, 40)

            VStack(spacing: 10) {
                ForEach(SkyhandPermission.allCases) { PermissionRow(permission: $0, guide: guide) }
            }
            .padding(.horizontal, 24)
            .padding(.top, 22)

            HStack {
                Label("Skyhand uses these only while your paired iPhone is connected.", systemImage: "lock.fill")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                if guide.allRequiredGranted {
                    Button("Done") { guide.closeWindow() }
                        .keyboardShortcut(.defaultAction)
                        .buttonStyle(.borderedProminent)
                        .controlSize(.large)
                } else {
                    Button("Later") { guide.closeWindow() }
                        .controlSize(.large)
                }
            }
            .padding(24)
        }
        .frame(width: 540)
        .animation(.easeInOut(duration: 0.25), value: guide.granted)
    }
}

private struct PermissionRow: View {
    let permission: SkyhandPermission
    @ObservedObject var guide: PermissionGuide

    private var granted: Bool { guide.granted.contains(permission) }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 14) {
                PermissionIcon(permission: permission, size: 38)
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(verbatim: permission.title).font(.headline)
                        Text(permission.isRequired ? "Required" : "Optional")
                            .font(.caption2.weight(.medium))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 1)
                            .background(Capsule().fill(.quaternary))
                            .foregroundStyle(.secondary)
                    }
                    Text(verbatim: permission.reason)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 12)
                if granted {
                    Label("Allowed", systemImage: "checkmark.circle.fill")
                        .labelStyle(.titleAndIcon)
                        .foregroundStyle(.green)
                        .font(.callout.weight(.medium))
                        .transition(.scale.combined(with: .opacity))
                } else if guide.active == permission {
                    HStack(spacing: 6) {
                        ProgressView().controlSize(.small)
                        Text("Waiting…").font(.callout).foregroundStyle(.secondary)
                    }
                } else if permission.isRequired {
                    Button("Allow") { guide.guide(permission) }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.large)
                } else {
                    Button("Allow") { guide.guide(permission) }
                        .controlSize(.large)
                }
            }
            if permission == .screenRecording, !granted, guide.attempted.contains(permission), guide.active == nil {
                HStack(spacing: 6) {
                    Text("Turned it on already?").foregroundStyle(.secondary)
                    Button("Reopen Skyhand") { guide.relaunch() }.buttonStyle(.link)
                }
                .font(.caption)
                .padding(.leading, 52)
            }
        }
        .padding(14)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(.quaternary.opacity(0.45)))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous)
            .strokeBorder(granted ? Color.green.opacity(0.35) : .clear, lineWidth: 1))
    }
}

private struct PermissionIcon: View {
    let permission: SkyhandPermission
    let size: CGFloat

    var body: some View {
        RoundedRectangle(cornerRadius: size * 0.26, style: .continuous)
            .fill(permission.tint.gradient)
            .frame(width: size, height: size)
            .overlay(Image(systemName: permission.symbol)
                .font(.system(size: size * 0.46, weight: .semibold))
                .foregroundStyle(.white))
    }
}

// MARK: - Floating guide next to System Settings

private struct GuidePanelView: View {
    @ObservedObject var guide: PermissionGuide
    @State private var bounce = false

    var body: some View {
        Group {
            if let permission = guide.active {
                content(permission)
            }
        }
        .padding(16)
        .frame(width: 360)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(.separator, lineWidth: 0.5))
        .padding(1)
    }

    @ViewBuilder
    private func content(_ permission: SkyhandPermission) -> some View {
        let done = guide.granted.contains(permission)
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top, spacing: 12) {
                PermissionIcon(permission: permission, size: 34)
                VStack(alignment: .leading, spacing: 2) {
                    Text(done ? "\(guide.appName) is allowed" : "Turn on \(guide.appName)")
                        .font(.headline)
                    Text(verbatim: String(localized: "Privacy & Security") + " › " + permission.settingsPage)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button { guide.endGuide() } label: {
                    Image(systemName: "xmark.circle.fill").font(.title3).foregroundStyle(.tertiary)
                }
                .buttonStyle(.plain)
                .help(Text("Close"))
            }

            if done {
                HStack(spacing: 10) {
                    Image(systemName: "checkmark.circle.fill").font(.system(size: 30)).foregroundStyle(.green)
                    Text("Done. You can close System Settings.").font(.callout)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .transition(.scale.combined(with: .opacity))
            } else {
                Step(number: 1, text: "Find **\(guide.appName)** in the list and turn on its switch, on the right.")
                HStack(alignment: .center, spacing: 12) {
                    Step(number: 2, text: "Not in the list? Drag this icon into the list.")
                    Spacer(minLength: 4)
                    dragTile
                }
                if permission == .screenRecording {
                    Note(symbol: "arrow.clockwise",
                         text: "If macOS asks, choose **Quit & Reopen**. Skyhand opens again by itself.")
                }
                Note(symbol: "touchid", text: "macOS may ask for your password or Touch ID.")
            }
        }
        .animation(.easeInOut(duration: 0.25), value: done)
    }

    @ViewBuilder
    private var dragTile: some View {
        if let url = guide.appURL {
            VStack(spacing: 4) {
                Image(systemName: arrowSymbol)
                    .font(.caption.weight(.bold))
                    .foregroundStyle(.tint)
                    .offset(arrowOffset)
                    .animation(.easeInOut(duration: 0.7).repeatForever(autoreverses: true), value: bounce)
                Image(nsImage: NSApp.applicationIconImage)
                    .resizable()
                    .frame(width: 44, height: 44)
                Text(verbatim: guide.appName).font(.caption2.weight(.medium))
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(.background.opacity(0.6)))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(Color.accentColor.opacity(0.6), style: StrokeStyle(lineWidth: 1.2, dash: [4, 3])))
            .onDrag { NSItemProvider(object: url as NSURL) }
            .help(Text("Drag into the list in System Settings"))
            .onAppear { bounce = true }
        }
    }

    private var arrowSymbol: String {
        switch guide.arrowEdge {
        case .leading: "arrow.left"
        case .trailing: "arrow.right"
        default: "arrow.up"
        }
    }

    private var arrowOffset: CGSize {
        let d: CGFloat = bounce ? 3 : -1
        switch guide.arrowEdge {
        case .leading: return CGSize(width: -d, height: 0)
        case .trailing: return CGSize(width: d, height: 0)
        default: return CGSize(width: 0, height: -d)
        }
    }
}

private struct Step: View {
    let number: Int
    let text: LocalizedStringKey

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(verbatim: "\(number)")
                .font(.caption.weight(.bold))
                .foregroundStyle(.white)
                .frame(width: 20, height: 20)
                .background(Circle().fill(Color.accentColor))
                .alignmentGuide(.firstTextBaseline) { $0[VerticalAlignment.center] + 4 }
            Text(text)
                .font(.callout)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

private struct Note: View {
    let symbol: String
    let text: LocalizedStringKey

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Image(systemName: symbol).frame(width: 20).foregroundStyle(.secondary)
            Text(text)
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

// MARK: - Snapshots (development aid)

#if DEBUG
extension PermissionGuide {
    /// SKYHAND_PERMISSIONS_SNAPSHOT=<dir>: renders the window and the guide panel, light and dark, to PNGs.
    static func snapshots(to dir: URL) {
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.prohibited)
        let g = PermissionGuide.shared
        g.refresh()
        g.previewAppURL = URL(fileURLWithPath: "/Applications/Skyhand.app")
        func render(_ view: some View, _ name: String) {
            for appearance in [NSAppearance.Name.aqua, .darkAqua] {
                let host = NSHostingView(rootView: view)
                let size = host.fittingSize
                let w = NSWindow(contentRect: NSRect(origin: NSPoint(x: -20000, y: -20000), size: size),
                                 styleMask: [.borderless], backing: .buffered, defer: false)
                w.appearance = NSAppearance(named: appearance)
                w.backgroundColor = appearance == .darkAqua ? NSColor(white: 0.16, alpha: 1) : NSColor(white: 0.93, alpha: 1)
                w.contentView = host
                w.orderFrontRegardless()
                RunLoop.main.run(until: Date().addingTimeInterval(0.5))
                guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { continue }
                host.cacheDisplay(in: host.bounds, to: rep)
                let file = dir.appendingPathComponent("\(name)-\(appearance == .darkAqua ? "dark" : "light").png")
                try? rep.representation(using: .png, properties: [:])?.write(to: file)
                w.orderOut(nil)
            }
        }
        render(PermissionsView(guide: g), "permissions-current")
        g.granted = []
        render(PermissionsView(guide: g), "permissions-none")
        g.granted = [.screenRecording]
        g.active = .accessibility
        render(PermissionsView(guide: g), "permissions-waiting")
        for p in [SkyhandPermission.screenRecording, .accessibility] {
            g.active = p
            g.granted = []
            render(GuidePanelView(guide: g), "guide-\(p.rawValue)")
            g.granted = [p]
            render(GuidePanelView(guide: g), "guide-\(p.rawValue)-done")
        }
        g.active = nil
    }
}
#endif

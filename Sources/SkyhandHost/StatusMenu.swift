import AppKit
import CoreImage.CIFilterBuiltins
import RemoteProtocol

/// Menu bar icon: connection status, pairing QR, paired devices, login agent, keep-awake.
@MainActor
final class StatusMenu: NSObject, NSMenuDelegate {
    private let options: HostOptions
    let state: HostState
    private let codes: PairingCodes
    private let power: PowerManager
    private let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    private var status = HostServer.Status()
    private var pairingWindow: PairingWindow?
    private var confirmingOwner = false
    private var settingsWindow: SettingsWindowController?
    /// For "Disconnect" and "Pause remote access" (set by main.swift).
    var server: HostServer?
    /// Pairing through iCloud, for Settings (set by main.swift).
    var iCloud: ICloudHost?
    /// The router port mapping, for Settings (set by main.swift).
    var portMapping: (() -> PortMapper.Mapping?)?
    /// Updates, in a downloaded build (set by main.swift); nil in a copy built from source.
    var updater: AppUpdater?

    init(options: HostOptions, state: HostState, codes: PairingCodes, power: PowerManager) {
        self.options = options
        self.state = state
        self.codes = codes
        self.power = power
        super.init()
        let menu = NSMenu()
        menu.delegate = self
        item.menu = menu
        updateIcon()
    }

    func update(_ status: HostServer.Status) {
        self.status = status
        updateIcon()
        header?.show(status: status, relay: RelayStatus.shared.snapshot)   // live while the menu is open
        settingsWindow?.update(status)
    }

    func devicePaired(_ name: String) {
        pairingWindow?.showPaired(name)
    }

    private func updateIcon() {
        // The Skyhand mark: full strength while a device is connected, dimmed while waiting.
        let connected = status.deviceName != nil
        if let mark = Bundle.main.image(forResource: "MenuBarIcon") {
            mark.isTemplate = true
            mark.accessibilityDescription = "Skyhand"
            item.button?.image = mark
            item.button?.alphaValue = connected ? 1 : 0.55
        } else {
            let image = NSImage(systemSymbolName: connected ? "display.and.arrow.down" : "display",
                                accessibilityDescription: "Skyhand")
            image?.isTemplate = true
            item.button?.image = image
        }
        item.button?.toolTip = status.deviceName.map { String(localized: "Skyhand — connected to \($0)") } ?? String(localized: "Skyhand — waiting for a connection")
        // Hard to miss while someone is connected: a coloured dot and words next to the mark.
        if connected {
            item.button?.attributedTitle = NSAttributedString(string: " ● " + String(localized: "Remote"), attributes: [
                .foregroundColor: NSColor.systemOrange, .font: NSFont.systemFont(ofSize: 12, weight: .semibold)])
            item.button?.imagePosition = .imageLeading
        } else if server?.paused == true {
            item.button?.attributedTitle = NSAttributedString(string: " " + String(localized: "Paused"), attributes: [
                .foregroundColor: NSColor.secondaryLabelColor, .font: NSFont.systemFont(ofSize: 12, weight: .medium)])
            item.button?.imagePosition = .imageLeading
        } else {
            item.button?.title = ""
            item.button?.imagePosition = .imageOnly
        }
    }

    private var header: MenuHeader?

    // Rebuilt every time it opens, so it always shows the current state.
    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()

        // Header: the mark, the name and one clear status.
        let head = MenuHeader()
        head.show(status: status, relay: RelayStatus.shared.snapshot)
        header = head
        let headItem = NSMenuItem()
        headItem.view = head
        menu.addItem(headItem)
        menu.addItem(.separator())

        // Who's connected, and the way to end it right now.
        if let name = status.deviceName {
            let item = action(String(localized: "Disconnect \(name)"), #selector(disconnectNow), symbol: "xmark.circle")
            menu.addItem(item)
        }
        // A newer version that a scheduled check found: Sparkle's window may have opened behind others.
        if let version = updater?.pendingVersion {
            menu.addItem(action(String(localized: "Update to Skyhand \(version)…"), #selector(checkForUpdates), symbol: "arrow.down.circle.fill"))
        }
        if server?.paused == true {
            menu.addItem(action(String(localized: "Resume remote access"), #selector(resumeAccess), symbol: "play.circle"))
        } else {
            let pause = action(String(localized: "Disconnect all and pause remote access"), #selector(pauseAccess), symbol: "pause.circle")
            pause.toolTip = String(localized: "Ends every connection and refuses new ones, even from paired devices, until you resume here.")
            menu.addItem(pause)
        }
        menu.addItem(.separator())

        // Things to fix first, if any.
        let screen = Permissions.screenRecording, ax = Permissions.accessibility(prompt: false)
        if !screen { menu.addItem(action(String(localized: "Allow screen recording…"), #selector(openScreenRecordingSettings), symbol: "exclamationmark.triangle")) }
        if !ax { menu.addItem(action(String(localized: "Allow mouse and keyboard control…"), #selector(openAccessibilitySettings), symbol: "exclamationmark.triangle")) }
        let unfinished = state.removalUnsaved
        if unfinished {
            let item = disabled(String(localized: "Unpairing isn't saved yet: trying again"))
            item.image = symbol("exclamationmark.triangle")
            menu.addItem(item)
        }
        if !screen || !ax || unfinished { menu.addItem(.separator()) }

        // Devices.
        menu.addItem(action(String(localized: "Pair a new device…"), #selector(showPairing), key: "n", symbol: "qrcode"))
        let devices = NSMenuItem(title: String(localized: "Paired devices"), action: nil, keyEquivalent: "")
        devices.image = symbol("iphone")
        if #available(macOS 14, *) { devices.badge = NSMenuItemBadge(count: state.pairedDevices.count) }
        let sub = NSMenu()
        if state.pairedDevices.isEmpty { sub.addItem(disabled(String(localized: "No devices yet"))) }
        let df = DateFormatter()
        df.dateStyle = .medium
        df.timeStyle = .short
        df.doesRelativeDateFormatting = true
        for d in state.pairedDevices {
            let item = NSMenuItem(title: d.name, action: nil, keyEquivalent: "")
            item.image = symbol(d.name == status.deviceName ? "iphone.radiowaves.left.and.right" : "iphone")
            let one = NSMenu()
            one.addItem(disabled(d.lastSeen.map { String(localized: "Last used \(df.string(from: $0))") } ?? String(localized: "Never connected")))
            one.addItem(disabled(String(localized: "Key \(d.fingerprint)")))
            if d.iCloud == true { one.addItem(disabled(String(localized: "Paired through your Apple Account"))) }
            one.addItem(.separator())
            let remove = action(String(localized: "Unpair…"), #selector(removeDevice(_:)), symbol: "minus.circle")
            remove.representedObject = d.publicKey
            one.addItem(remove)
            item.submenu = one
            sub.addItem(item)
        }
        devices.submenu = sub
        menu.addItem(devices)

        menu.addItem(.separator())

        // Settings.
        let awake = action(String(localized: "Keep Mac awake"), #selector(toggleSleep), symbol: "moon.zzz")
        awake.state = power.preventsSleep ? .on : .off
        awake.toolTip = String(localized: "Stay reachable from iPhone, even when you're away from the Mac")
        menu.addItem(awake)
        let lock = action(String(localized: "Lock Mac when iPhone disconnects"), #selector(toggleLockOnLeave), symbol: "lock")
        lock.state = LockOnLeave.isOn ? .on : .off
        lock.toolTip = String(localized: "Locks right away when you disconnect on iPhone. If the connection drops, locks after 2 minutes without reconnecting.")
        menu.addItem(lock)
        let login = action(String(localized: "Open at login"), #selector(toggleLoginAgent), symbol: "power")
        login.state = LoginAgent.isInstalled ? .on : .off
        login.isEnabled = LoginAgent.bundledExecutable != nil
        login.toolTip = String(localized: "Also reopens Skyhand if it stops responding")
        menu.addItem(login)
        menu.addItem(.separator())

        // Details, out of the way: click any line to copy it.
        let details = NSMenuItem(title: String(localized: "Addresses and keys"), action: nil, keyEquivalent: "")
        details.image = symbol("network")
        let dm = NSMenu()
        dm.addItem(sectionHeader(String(localized: "This Mac's addresses · Click to copy")))
        // Private-network addresses (Tailscale and the like) still work if present, but aren't advertised.
        let addrs = HostIdentity.addresses().filter { !$0.tailscale }
        for a in addrs.prefix(4) {
            let text = "\(a.ip):\(options.port)"
            let v6 = a.interface == "ipv6"
            dm.addItem(copyItem(v6 ? "[\(a.ip)]:\(options.port)" : text,
                                detail: v6 ? String(localized: "IPv6 · Direct from cellular if your router allows it") : "Wi-Fi / LAN",
                                symbol: v6 ? "globe" : "wifi"))
        }
        if let relay = RelayStatus.shared.snapshot {
            dm.addItem(.separator())
            dm.addItem(sectionHeader(String(localized: "Skyhand Wind")))
            dm.addItem(copyItem(relay.address, detail: relay.online ? String(localized: "Connected") : String(localized: "Not responding"), symbol: "server.rack"))
            if let id = relay.id { dm.addItem(copyItem(id, detail: String(localized: "This Mac's ID on the server"), symbol: "number")) }
        }
        dm.addItem(.separator())
        dm.addItem(sectionHeader(String(localized: "This Mac's key")))
        dm.addItem(copyItem(state.identity.fingerprint, detail: String(localized: "Matches the key iPhone shows when pairing"), symbol: "key"))
        details.submenu = dm
        menu.addItem(details)
        menu.addItem(action(String(localized: "Open log"), #selector(openLog), symbol: "doc.text"))
        if updater != nil {
            menu.addItem(action(String(localized: "Check for Updates…"), #selector(checkForUpdates), symbol: "arrow.triangle.2.circlepath"))
        }
        menu.addItem(action(String(localized: "Settings…"), #selector(showSettings), key: ",", symbol: "gearshape"))
        menu.addItem(.separator())
        menu.addItem(action(String(localized: "Quit Skyhand"), #selector(quit), key: "q"))
    }

    func symbol(_ name: String) -> NSImage? {
        NSImage(systemSymbolName: name, accessibilityDescription: nil)
    }

    private func sectionHeader(_ title: String) -> NSMenuItem {
        NSMenuItem.sectionHeader(title: title)
    }

    private func copyItem(_ value: String, detail: String, symbol name: String) -> NSMenuItem {
        let i = action(value, #selector(copyValue(_:)), symbol: name)
        i.representedObject = value
        if #available(macOS 14.4, *) { i.subtitle = detail } else { i.title = "\(value)  ·  \(detail)" }
        return i
    }


    @objc private func copyValue(_ sender: NSMenuItem) {
        guard let v = sender.representedObject as? String else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(v, forType: .string)
    }

    private func disabled(_ title: String) -> NSMenuItem {
        let i = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        i.isEnabled = false
        return i
    }

    func action(_ title: String, _ sel: Selector, key: String = "", symbol name: String? = nil) -> NSMenuItem {
        let i = NSMenuItem(title: title, action: sel, keyEquivalent: key)
        i.target = self
        if let name { i.image = symbol(name) }
        return i
    }

    @objc func showSettings() {
        if settingsWindow == nil {
            settingsWindow = SettingsWindowController(menu: self, options: options, state: state, power: power)
        }
        settingsWindow?.update(status)
        settingsWindow?.show()
    }

    @objc private func disconnectNow() {
        server?.disconnectAll(pause: false)
    }

    @objc private func pauseAccess() {
        server?.disconnectAll(pause: true)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in self?.updateIcon() }
    }

    @objc private func resumeAccess() {
        server?.resume()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in self?.updateIcon() }
    }

    @objc func showPairing() {
        // Scam check: callers who "help" over the phone usually already control the Mac with a remote app.
        let signs = CoercionCheck.signs(connectedDevice: status.deviceName)
        if !signs.isEmpty {
            let alert = NSAlert()
            alert.alertStyle = .critical
            alert.messageText = String(localized: "Is someone helping you over the phone?")
            alert.informativeText = String(localized: "This Mac may be controlled remotely right now (\(signs.joined(separator: ", "))). Pairing gives a device full control of this Mac. Only pair an iPhone or iPad that you own and are holding. Skyhand, banks and the police will never ask you to pair. If someone asked you to do this, stop and hang up.")
            alert.addButton(withTitle: String(localized: "Cancel"))
            alert.addButton(withTitle: String(localized: "I'm pairing my own device"))
            NSApp.activate(ignoringOtherApps: true)
            remoteLog("pairing", "pairing opened while the Mac may be remote-controlled (\(signs.joined(separator: ", ")))")
            guard alert.runModal() == .alertSecondButtonReturn else { return }
        }
        // Touch ID or the Mac's password, every time: an unlocked Mac alone must not be enough to add a device.
        guard !confirmingOwner else { return }
        confirmingOwner = true
        NSApp.activate(ignoringOtherApps: true)
        OwnerCheck.confirm(reason: String(localized: "show the code for pairing a new device")) { [weak self] ok in
            self?.confirmingOwner = false
            if ok { self?.showPairingCode(allowCopy: signs.isEmpty) }
        }
    }

    private func showPairingCode(allowCopy: Bool) {
        let code = codes.newOneTimeCode()
        let invite = HostIdentity.invite(port: options.port, bind: options.bindAddress, code: code.code, state: state)
        pairingWindow?.close()
        let w = PairingWindow(invite: invite, expires: code.expires, allowCopy: allowCopy) { [weak self] in
            self?.codes.cancelOneTime()
            self?.pairingWindow = nil
        }
        pairingWindow = w
        w.show()
    }

    @objc private func removeDevice(_ sender: NSMenuItem) {
        guard let key = sender.representedObject as? String else { return }
        state.removeDevice(publicKey: key, by: "Unpair in the menu on this Mac")
        Self.warnIfUnsaved(state)
    }

    /// The device is out from now on; only the list in the Keychain still names it.
    static func warnIfUnsaved(_ state: HostState) {
        guard state.removalUnsaved else { return }
        let a = NSAlert()
        a.alertStyle = .warning
        a.messageText = String(localized: "The device is unpaired, but the Keychain didn't save it")
        a.informativeText = String(localized: "The device can't connect any more. Skyhand keeps trying to save this: leave it open until the note in its menu is gone.")
        NSApp.activate(ignoringOtherApps: true)
        a.runModal()
    }

    @objc private func toggleSleep() {
        power.setPreventSleep(!power.preventsSleep)
    }

    @objc func toggleLoginAgent() {
        if LoginAgent.isInstalled {
            // This copy goes on running; it just won't be opened at the next login.
            LoginAgent.uninstall()
        } else {
            do {
                // When launchd has started its own copy, this one steps aside.
                if try LoginAgent.install() { exit(0) }
            } catch {
                let alert = NSAlert()
                alert.messageText = String(localized: "Couldn't set Skyhand to open at login")
                alert.informativeText = "\(error)"
                alert.runModal()
            }
        }
    }

    @objc func openScreenRecordingSettings() { PermissionGuide.shared.guide(.screenRecording) }

    @objc func openAccessibilitySettings() { PermissionGuide.shared.guide(.accessibility) }

    @objc func openFullDiskAccessSettings() { PermissionGuide.shared.guide(.fullDiskAccess) }

    @objc func showPermissions() { PermissionGuide.shared.showWindow() }

    @objc private func toggleLockOnLeave() {
        LockOnLeave.isOn.toggle()
    }

    /// Sparkle's window: a newer version with its release notes, or "you're up to date".
    @objc func checkForUpdates() { updater?.checkForUpdates() }

    @objc func openLog() {
        NSWorkspace.shared.open(LoginAgent.logURL)
    }

    @objc func quit() {
        remoteLog("host", "quit from menu")
        exit(0)
    }
}

/// Shows the pairing QR code; the code is never written to the log.
@MainActor
final class PairingWindow: NSObject, NSWindowDelegate {
    private let window: NSWindow
    private let invite: PairingInvite
    private let expires: Date
    private let onClose: () -> Void
    private let statusLabel = NSTextField(labelWithString: "")
    private var timer: Timer?

    init(invite: PairingInvite, expires: Date, allowCopy: Bool, onClose: @escaping () -> Void) {
        self.invite = invite
        self.expires = expires
        self.onClose = onClose
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 380, height: 560),
                          styleMask: [.titled, .closable], backing: .buffered, defer: false)
        super.init()
        window.title = String(localized: "Pair a device with Skyhand")
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.level = .floating

        let title = NSTextField(labelWithString: String(localized: "Scan with Skyhand on iPhone or iPad"))
        title.font = .boldSystemFont(ofSize: 15)
        let image = NSImageView(image: Self.qrImage(for: invite.url.absoluteString, size: 300))
        image.imageScaling = .scaleProportionallyUpOrDown
        let detail = NSTextField(wrappingLabelWithString:
            String(localized: "Mac: \(invite.hostName)\nAddress: \(invite.addresses.prefix(2).joined(separator: ", "))\nKey: \(invite.hostFingerprint)\nWorks once, within 10 minutes"))
        detail.font = .systemFont(ofSize: 12)
        detail.textColor = .secondaryLabelColor
        let copy = NSButton(title: String(localized: "Copy link (paste it in the app)"), target: nil, action: nil)
        copy.target = self
        copy.action = #selector(copyLink)
        statusLabel.font = .systemFont(ofSize: 12)
        let warning = NSTextField(wrappingLabelWithString:
            String(localized: "Never share this code or link with anyone. Whoever scans it can control this Mac."))
        warning.font = .systemFont(ofSize: 12, weight: .semibold)
        warning.textColor = .systemOrange
        warning.alignment = .center

        let stack = NSStackView(views: allowCopy ? [title, image, detail, warning, copy, statusLabel]
                                                 : [title, image, detail, warning, statusLabel])
        stack.orientation = .vertical
        stack.alignment = .centerX
        stack.spacing = 12
        stack.edgeInsets = NSEdgeInsets(top: 20, left: 20, bottom: 20, right: 20)
        image.widthAnchor.constraint(equalToConstant: 300).isActive = true
        image.heightAnchor.constraint(equalToConstant: 300).isActive = true
        window.contentView = stack
        tick()
    }

    func show() {
        window.center()
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
    }

    func close() { window.close() }

    func showPaired(_ name: String) {
        timer?.invalidate()
        statusLabel.stringValue = String(localized: "Paired with \(name)")
        statusLabel.textColor = .systemGreen
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in self?.window.close() }
    }

    private func tick() {
        let left = Int(expires.timeIntervalSinceNow)
        if left <= 0 {
            statusLabel.stringValue = String(localized: "Expired. Close this and choose Pair a new device again.")
            timer?.invalidate()
        } else {
            statusLabel.stringValue = String(localized: "Expires in \(left / 60):\(String(format: "%02d", left % 60))")
        }
    }

    @objc private func copyLink() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(invite.url.absoluteString, forType: .string)
        statusLabel.stringValue = String(localized: "Copied. With Universal Clipboard on, you can paste it in Skyhand on iPhone.")
    }

    func windowWillClose(_ notification: Notification) {
        timer?.invalidate()
        onClose()
    }

    static func qrImage(for text: String, size: CGFloat) -> NSImage {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(text.utf8)
        filter.correctionLevel = "M"
        guard let output = filter.outputImage else { return NSImage() }
        let scale = size / output.extent.width
        let scaled = output.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        let rep = NSCIImageRep(ciImage: scaled)
        let image = NSImage(size: rep.size)
        image.addRepresentation(rep)
        return image
    }
}

/// Top of the menu: the Skyhand mark, the name, and what is happening right now.
@MainActor
final class MenuHeader: NSView {
    private let mark = NSImageView()
    private let title = NSTextField(labelWithString: "Skyhand")
    private let dot = NSImageView()
    private let line1 = NSTextField(labelWithString: "")
    private let line2 = NSTextField(labelWithString: "")

    init() {
        super.init(frame: NSRect(x: 0, y: 0, width: 300, height: 74))
        // The app icon itself (the K spar tile), so the menu carries the brand.
        mark.image = Bundle.main.image(forResource: "AppIcon")
            ?? NSImage(contentsOfFile: "assets/AppIcon.icns")
            ?? NSApp.applicationIconImage
        mark.imageScaling = .scaleProportionallyUpOrDown
        title.font = .systemFont(ofSize: 15, weight: .semibold)
        line1.font = .systemFont(ofSize: 12)
        line2.font = .systemFont(ofSize: 11)
        line2.textColor = .secondaryLabelColor
        dot.image = NSImage(systemSymbolName: "circle.fill", accessibilityDescription: nil)
        dot.symbolConfiguration = .init(pointSize: 7, weight: .regular)
        for v in [mark, title, dot, line1, line2] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            addSubview(v)
        }
        NSLayoutConstraint.activate([
            mark.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10),
            mark.centerYAnchor.constraint(equalTo: centerYAnchor),
            mark.widthAnchor.constraint(equalToConstant: 44),
            mark.heightAnchor.constraint(equalToConstant: 44),
            title.leadingAnchor.constraint(equalTo: mark.trailingAnchor, constant: 8),
            title.topAnchor.constraint(equalTo: topAnchor, constant: 12),
            dot.leadingAnchor.constraint(equalTo: title.leadingAnchor),
            dot.centerYAnchor.constraint(equalTo: line1.centerYAnchor),
            dot.widthAnchor.constraint(equalToConstant: 7),
            dot.heightAnchor.constraint(equalToConstant: 7),
            line1.leadingAnchor.constraint(equalTo: dot.trailingAnchor, constant: 6),
            line1.topAnchor.constraint(equalTo: title.bottomAnchor, constant: 2),
            line1.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -16),
            line2.leadingAnchor.constraint(equalTo: title.leadingAnchor),
            line2.topAnchor.constraint(equalTo: line1.bottomAnchor, constant: 2),
            line2.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -16),
        ])
    }

    required init?(coder: NSCoder) { fatalError() }

    func show(status: HostServer.Status, relay: (online: Bool, address: String, id: String?)?) {
        if let name = status.deviceName {
            let path: String
            switch status.route {
            case .lan: path = String(localized: "Direct · Same Wi-Fi")
            case .tailscale: path = String(localized: "Direct over the internet")
            case .internet: path = String(localized: "Direct over the internet")
            case .relay: path = String(localized: "Through Skyhand Wind")
            case nil: path = String(localized: "Connected")
            }
            line1.stringValue = "\(name) · \(path)"
            dot.contentTintColor = status.route == .relay ? .systemOrange : .systemGreen
            line2.stringValue = status.fps > 0
                ? String(format: "%d fps · %.1f Mbps", Int(status.fps.rounded()), status.mbps)
                : String(localized: "Starting video")
        } else {
            line1.stringValue = String(localized: "Waiting for a connection")
            dot.contentTintColor = .secondaryLabelColor
            switch relay {
            case nil: line2.stringValue = String(localized: "Connect on the same Wi-Fi or directly over the internet")
            case let r? where r.online: line2.stringValue = String(localized: "Reachable away from home through Skyhand Wind")
            default: line2.stringValue = String(localized: "Skyhand Wind isn't responding · Home connections still work")
            }
        }
    }
}

#if DEBUG
extension MenuHeader {
    static func snapshots(to dir: URL) {
        let cases: [(String, HostServer.Status, (online: Bool, address: String, id: String?)?)] = [
            ("waiting", HostServer.Status(), (true, "relay.example.com:7443", "6c39143c")),
            ("lan", HostServer.Status(deviceName: "iPhone", transport: .udp, fps: 58, mbps: 4.2, route: .lan), nil),
            ("relay", HostServer.Status(deviceName: "iPhone", transport: .tcp, fps: 30, mbps: 0.3, route: .relay), nil),
        ]
        for appearance in [NSAppearance.Name.darkAqua, .aqua] {
            for (name, status, relay) in cases {
                let v = MenuHeader()
                v.appearance = NSAppearance(named: appearance)
                v.wantsLayer = true
                v.layer?.backgroundColor = (appearance == .darkAqua ? NSColor(white: 0.16, alpha: 1) : NSColor(white: 0.96, alpha: 1)).cgColor
                v.show(status: status, relay: relay)
                v.layoutSubtreeIfNeeded()
                guard let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds) else { continue }
                NSAppearance(named: appearance)!.performAsCurrentDrawingAppearance { v.cacheDisplay(in: v.bounds, to: rep) }
                let file = dir.appendingPathComponent("\(name)-\(appearance == .darkAqua ? "dark" : "light").png")
                try? rep.representation(using: .png, properties: [:])?.write(to: file)
            }
        }
    }
}
#endif



/// Signs that the Mac is being remote-controlled while someone opens pairing: a typical phone scam.
enum CoercionCheck {
    /// Remote-desktop apps scammers ask victims to install.
    static let remoteApps: [String: String] = [
        "com.philandro.anydesk": "AnyDesk", "com.teamviewer.TeamViewer": "TeamViewer",
        "com.teamviewer.TeamViewerHost": "TeamViewer", "com.teamviewer.TeamViewerQS": "TeamViewer",
        "com.carriez.rustdesk": "RustDesk", "com.carriez.RustDesk": "RustDesk",
        "com.splashtop.Splashtop-Streamer": "Splashtop", "com.logmein.GoToAssist": "GoTo",
        "com.screenconnect.client": "ScreenConnect", "com.connectwise.control": "ScreenConnect",
        "com.google.chromeremotedesktop.me2me": "Chrome Remote Desktop", "com.ultraviewer.UltraViewer": "UltraViewer",
        "com.supremo.Supremo": "Supremo", "com.zoho.assist": "Zoho Assist", "com.parsec.www": "Parsec",
    ]

    static func signs(connectedDevice: String?) -> [String] {
        var out: [String] = []
        if let d = connectedDevice { out.append(String(localized: "Skyhand: \(d)")) }
        let running = Set(NSWorkspace.shared.runningApplications.compactMap(\.bundleIdentifier))
        for (id, name) in remoteApps where running.contains(id) && !out.contains(name) { out.append(name) }
        if processRunning("screensharingd") { out.append(String(localized: "Screen Sharing")) }
        return out
    }

    private static func processRunning(_ name: String) -> Bool {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/pgrep")
        p.arguments = ["-x", name]
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        guard (try? p.run()) != nil else { return false }
        p.waitUntilExit()
        return p.terminationStatus == 0
    }
}

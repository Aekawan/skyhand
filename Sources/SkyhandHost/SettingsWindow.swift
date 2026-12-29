import AppKit
import SwiftUI
import RemoteProtocol

// Settings window: SwiftUI hosted in an AppKit window (the host is an accessory app without a
// SwiftUI App lifecycle). Opened from the menu bar ("Settings…", ⌘,). One instance, reused.
// Everything here reads the host's real state; options without a setter today are shown read-only.

// MARK: - Window

@MainActor
final class SettingsWindowController: NSObject, NSWindowDelegate {
    private let model: SettingsModel
    private var window: NSWindow?
    private var timer: Timer?

    init(menu: StatusMenu?, options: HostOptions, state: HostState, power: PowerManager) {
        model = SettingsModel(menu: menu, options: options, state: state, power: power)
        super.init()
    }

    func update(_ status: HostServer.Status) {
        model.status = status
    }

    func show() {
        let window = self.window ?? makeWindow()
        self.window = window
        model.refresh()
        model.refreshSlow()
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.model.refresh() }
        }
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }

    private func makeWindow() -> NSWindow {
        let hosting = NSHostingController(rootView: SettingsRootView(model: model))
        hosting.sizingOptions = []
        let w = SettingsNSWindow(contentRect: NSRect(x: 0, y: 0, width: 680, height: 500),
                                 styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                                 backing: .buffered, defer: false)
        w.contentViewController = hosting
        w.title = String(localized: "Skyhand Settings")
        w.toolbar = NSToolbar(identifier: "SkyhandSettings")
        w.toolbarStyle = .unified
        w.isReleasedWhenClosed = false
        w.minSize = NSSize(width: 620, height: 420)
        w.setContentSize(NSSize(width: 720, height: 520))
        w.delegate = self
        // Remember where the person put it.
        if !w.setFrameUsingName("SkyhandSettings") { w.center() }
        w.setFrameAutosaveName("SkyhandSettings")
        return w
    }

    func windowWillClose(_ notification: Notification) {
        timer?.invalidate()
        timer = nil
    }
}

/// The app has no main menu (it lives in the menu bar), so the usual window shortcuts are handled here.
private final class SettingsNSWindow: NSWindow {
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if flags == .command, let key = event.charactersIgnoringModifiers {
            switch key {
            case "w":
                performClose(nil)
                return true
            case "m":
                performMiniaturize(nil)
                return true
            case "c":
                if NSApp.sendAction(#selector(NSText.copy(_:)), to: nil, from: self) { return true }
            default:
                break
            }
        }
        return super.performKeyEquivalent(with: event)
    }
}

// MARK: - Model

@MainActor
final class SettingsModel: ObservableObject {
    struct Address: Identifiable, Hashable {
        enum Kind { case lan, ipv6 }
        let text: String
        let kind: Kind
        var id: String { text }
    }

    struct Helper: Equatable {
        var installed = false
        var running: Bool?
        var installedAt: Date?
        /// Same bytes as the helper copy that make-app.sh builds next to the app; nil if that copy is missing.
        var matchesLatestBuild: Bool?
    }

    struct Relay: Equatable {
        var online: Bool
        var address: String
        var id: String?
    }

    nonisolated static let helperBinary = "/Library/PrivilegedHelperTools/com.example.skyhand.mac.helper"
    nonisolated static let helperPlist = "/Library/LaunchDaemons/com.example.skyhand.mac.helper.plist"
    nonisolated static let helperLabel = "com.example.skyhand.mac.helper"

    weak var menu: StatusMenu?
    let state: HostState
    let power: PowerManager
    let port: UInt16
    let bindAddress: String?
    let fingerprint: String

    @Published var status = HostServer.Status()
    @Published var devices: [HostState.PairedDevice] = []
    @Published var loginAgentOn = false
    @Published var loginAgentAvailable = false
    @Published var keepAwake = false
    /// Updates (Sparkle): whether this build updates itself, and the person's "check automatically" choice.
    @Published var updatesAvailable = false
    @Published var automaticUpdateChecks = false
    @Published var lockOnLeave = false
    @Published var curtainOn = false
    @Published var relay: Relay?
    @Published var relayChoice = RelayControl.Choice.skyhand
    @Published var addresses: [Address] = []
    @Published var portMapping: PortMapper.Mapping?
    @Published var screenRecording = false
    @Published var accessibility = false
    @Published var fullDiskAccess = false
    @Published var helper = Helper()
    @Published var fileVault: Bool?
    @Published var installing = false
    @Published var installMessage: String?
    @Published var installFailed = false
    /// Pairing through iCloud (devices on the same Apple Account).
    @Published var iCloudOn = false
    @Published var iCloudStatus = ICloudHost.Status.unavailable

    init(menu: StatusMenu?, options: HostOptions, state: HostState, power: PowerManager) {
        self.menu = menu
        self.state = state
        self.power = power
        port = options.port
        bindAddress = options.bindAddress
        fingerprint = state.identity.fingerprint
        refresh()
    }

    /// Cheap reads, every 2 seconds while the window is open.
    func refresh() {
        devices = state.pairedDevices.sorted { ($0.lastSeen ?? $0.pairedAt) > ($1.lastSeen ?? $1.pairedAt) }
        if let iCloud = menu?.iCloud {
            let on = iCloud.enabled, status = iCloud.status
            if on != iCloudOn { iCloudOn = on }
            if status != iCloudStatus { iCloudStatus = status }
        }
        loginAgentOn = LoginAgent.isInstalled
        loginAgentAvailable = LoginAgent.bundledExecutable != nil
        keepAwake = power.preventsSleep
        updatesAvailable = menu?.updater != nil
        automaticUpdateChecks = menu?.updater?.automaticChecks ?? false
        lockOnLeave = LockOnLeave.isOn
        curtainOn = PrivacyCurtain.shared.isOn
        if relayChoice != RelayControl.shared.choice { relayChoice = RelayControl.shared.choice }
        relay = RelayStatus.shared.snapshot.map { Relay(online: $0.online, address: $0.address, id: $0.id) }
        var found = HostIdentity.addresses().filter { !$0.tailscale }
        addresses = found.prefix(6).map { a in
            let v6 = a.interface == "ipv6"
            return Address(text: a.ip, kind: v6 ? .ipv6 : .lan)
        }
        portMapping = menu?.portMapping?()
        screenRecording = Permissions.screenRecording
        accessibility = Permissions.accessibility(prompt: false)
        fullDiskAccess = Permissions.fullDiskAccess
        let fm = FileManager.default
        let installed = fm.fileExists(atPath: Self.helperBinary) && fm.fileExists(atPath: Self.helperPlist)
        if installed != helper.installed { helper.installed = installed; refreshSlow() }
    }

    /// Slower checks (FileVault, launchd, comparing the helper binary), when the window opens.
    func refreshSlow() {
        Task {
            let (helper, fileVault) = await Self.slowChecks()
            self.helper = helper
            self.fileVault = fileVault
        }
    }

    nonisolated private static func slowChecks() async -> (Helper, Bool?) {
        let fm = FileManager.default
        var h = Helper()
        h.installed = fm.fileExists(atPath: helperBinary) && fm.fileExists(atPath: helperPlist)
        if h.installed {
            h.installedAt = (try? fm.attributesOfItem(atPath: helperBinary))?[.modificationDate] as? Date
            let r = run("/bin/launchctl", ["print", "system/\(helperLabel)"])
            h.running = r.status == 0 ? r.output.contains("state = running") : nil
            let latest = HelperInstaller.helper.path
            if fm.fileExists(atPath: latest) {
                h.matchesLatestBuild = fm.contentsEqual(atPath: helperBinary, andPath: latest)
            }
        }
        let fv = run("/usr/bin/fdesetup", ["status"])
        let fileVault: Bool? = fv.status == 0 ? fv.output.contains("FileVault is On") : nil
        return (h, fileVault)
    }

    nonisolated private static func run(_ path: String, _ args: [String]) -> (status: Int32, output: String) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: path)
        p.arguments = args
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = pipe
        do { try p.run() } catch { return (-1, "\(error)") }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return (p.terminationStatus, String(decoding: data, as: UTF8.self))
    }

    // MARK: Actions (the same ones the menu uses)

    func setLoginAgent(_ on: Bool) {
        guard on != LoginAgent.isInstalled else { return }
        menu?.toggleLoginAgent()
        refresh()
    }

    func setAutomaticUpdateChecks(_ on: Bool) {
        menu?.updater?.automaticChecks = on
        refresh()
    }

    func checkForUpdates() { menu?.checkForUpdates() }

    /// "1.0.1 (10001)": the version people see and the build number updates are compared by.
    var versionText: String {
        let info = Bundle.main.infoDictionary ?? [:]
        guard let version = info["CFBundleShortVersionString"] as? String else { return "" }
        return (info["CFBundleVersion"] as? String).map { "\(version) (\($0))" } ?? version
    }

    func setKeepAwake(_ on: Bool) {
        power.setPreventSleep(on)
        refresh()
    }

    func setLockOnLeave(_ on: Bool) {
        LockOnLeave.isOn = on
        refresh()
    }

    func unpair(_ device: HostState.PairedDevice) {
        state.removeDevice(publicKey: device.publicKey, by: "Unpair in Settings on this Mac")
        refresh()
        StatusMenu.warnIfUnsaved(state)
    }

    func pairNewDevice() { menu?.showPairing() }

    func setICloud(_ on: Bool) {
        iCloudOn = on
        menu?.iCloud?.setEnabled(on)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { self.refresh() }
    }

    /// The owner's own relay, once it answered like one; nil: Skyhand's again. Says what is wrong, else nil.
    func useRelay(_ own: RelayServer?) async -> String? {
        if let own, let problem = await RelayCheck.run(own, identity: state.identity) {
            return switch problem {
            case .noAnswer: String(localized: "No answer from \(own.address). Check the address and that the server is running. Nothing was changed.")
            case .notTrusted where own.fingerprint == nil:
                String(localized: "The server’s certificate can’t be checked. Add its key after the address: relay.example.com:7443#key. Nothing was changed.")
            case .notTrusted: String(localized: "The server has another key than the one in this address, or it runs without TLS. Nothing was changed.")
            case .notARelay: String(localized: "Something answers at \(own.address), but it isn’t Skyhand’s relay. Nothing was changed.")
            }
        }
        do { try RelayControl.shared.use(own) } catch { return error.localizedDescription }
        menu?.iCloud?.syncSoon()
        refresh()
        return nil
    }

    func openLog() { menu?.openLog() }
    func openScreenRecordingSettings() { PermissionGuide.shared.guide(.screenRecording) }
    func openAccessibilitySettings() { PermissionGuide.shared.guide(.accessibility) }
    func openFullDiskAccessSettings() { PermissionGuide.shared.guide(.fullDiskAccess) }
    func showPermissions() { PermissionGuide.shared.showWindow() }
    func quit() { menu?.quit() }

    func revealLog() {
        NSWorkspace.shared.activateFileViewerSelecting([LoginAgent.logURL])
    }

    func openDataFolder() {
        NSWorkspace.shared.open(state.directory)
    }

    func openDownloadsFolder() {
        let folder = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Downloads/Skyhand", isDirectory: true)
        NSWorkspace.shared.open(FileManager.default.fileExists(atPath: folder.path) ? folder : folder.deletingLastPathComponent())
    }

    func openLanguageSettings() {
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.Localization-Settings.extension")!)
    }

    func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    /// macOS shows its own administrator password dialog; Skyhand never sees the password.
    func installHelper() {
        guard !installing else { return }
        installing = true
        installMessage = nil
        installFailed = false
        Task {
            let r = await Self.runInstaller()
            installing = false
            if r.status == 0 {
                installMessage = String(localized: "Helper installed.")
            } else if r.output.contains("-128") {
                installMessage = nil   // cancelled in the password dialog
            } else {
                let last = r.output.split(separator: "\n").last.map(String.init) ?? ""
                installMessage = String(localized: "Couldn't install the helper: \(last)")
                installFailed = true
            }
            refresh()
            refreshSlow()
        }
    }

    nonisolated private static func runInstaller() async -> (status: Int32, output: String) {
        let command = HelperInstaller.command(helper: HelperInstaller.helper.path, team: HelperInstaller.runningTeam(), user: NSUserName())
        return run("/usr/bin/osascript", ["-e", HelperInstaller.appleScript(command)])
    }

    // MARK: Text shared by several panes

    var connectionLine: String {
        guard let name = status.deviceName else { return String(localized: "Waiting for a connection") }
        return "\(name) · \(routeText(status.route))"
    }

    func routeText(_ route: HostServer.Route?) -> String {
        switch route {
        case .lan: String(localized: "Direct · Same Wi-Fi")
        case .tailscale: String(localized: "Direct over the internet")
        case .internet: String(localized: "Direct over the internet")
        case .relay: String(localized: "Through Skyhand Wind")
        case nil: String(localized: "Connected")
        }
    }

    var statusColor: Color {
        guard status.deviceName != nil else { return .secondary }
        return status.route == .relay ? .orange : .green
    }

    static func date(_ d: Date) -> String {
        let f = DateFormatter()
        f.dateStyle = .medium
        f.timeStyle = .short
        f.doesRelativeDateFormatting = true
        return f.string(from: d)
    }

    var version: String {
        let info = Bundle.main.infoDictionary
        guard let short = info?["CFBundleShortVersionString"] as? String else { return String(localized: "Development build") }
        let build = info?["CFBundleVersion"] as? String
        return build.map { "\(short) (\($0))" } ?? short
    }

    var languageName: String {
        let code = Bundle.main.preferredLocalizations.first ?? "en"
        return Locale.current.localizedString(forLanguageCode: code)?.localizedCapitalized ?? code
    }
}

// MARK: - Panes

enum SettingsPane: String, CaseIterable, Identifiable {
    case general, devices, connection
    case privacy, unlock, advanced
    var id: String { rawValue }

    var title: String {
        switch self {
        case .general: String(localized: "General")
        case .devices: String(localized: "Devices")
        case .connection: String(localized: "Connection")
        case .privacy: String(localized: "Privacy")
        case .unlock: String(localized: "Unlock")
        case .advanced: String(localized: "Advanced")
        }
    }

    var symbol: String {
        switch self {
        case .general: "gearshape.fill"
        case .devices: "iphone"
        case .connection: "network"
        case .privacy: "hand.raised.fill"
        case .unlock: "lock.open.fill"
        case .advanced: "slider.horizontal.3"
        }
    }

    var tint: Color {
        switch self {
        case .general: .gray
        case .devices: .blue
        case .connection: .teal
        case .privacy: .indigo
        case .unlock: .orange
        case .advanced: .gray
        }
    }
}

struct SettingsRootView: View {
    @ObservedObject var model: SettingsModel
    @AppStorage("settingsPane") private var paneID = SettingsPane.general.rawValue

    private var pane: SettingsPane { SettingsPane(rawValue: paneID) ?? .general }

    var body: some View {
        NavigationSplitView {
            List(selection: Binding(get: { pane }, set: { if let p = $0 { paneID = p.rawValue } })) {
                ForEach(SettingsPane.allCases) { p in
                    Label {
                        Text(p.title)
                    } icon: {
                        SidebarIcon(symbol: p.symbol, tint: p.tint)
                    }
                    .tag(p)
                }
            }
            .listStyle(.sidebar)
            .navigationSplitViewColumnWidth(min: 228, ideal: 232, max: 280)
            .toolbar(removing: .sidebarToggle)
        } detail: {
            detail
                .navigationTitle(pane.title)
        }
    }

    @ViewBuilder private var detail: some View {
        switch pane {
        case .general: GeneralPane(model: model)
        case .devices: DevicesPane(model: model)
        case .connection: ConnectionPane(model: model)
        case .privacy: PrivacyPane(model: model)
        case .unlock: UnlockPane(model: model)
        case .advanced: AdvancedPane(model: model)
        }
    }
}

private struct SidebarIcon: View {
    let symbol: String
    let tint: Color

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(.white)
            .frame(width: 20, height: 20)
            .background(RoundedRectangle(cornerRadius: 5, style: .continuous).fill(tint))
    }
}

/// A small status dot with a label, the way System Settings shows "On" / "Off" states.
struct StatusText: View {
    let text: String
    let color: Color

    var body: some View {
        HStack(spacing: 6) {
            Circle().fill(color).frame(width: 7, height: 7)
            Text(text)
        }
        .foregroundStyle(.secondary)
    }
}

/// Section footer: one or two plain sentences, aligned with the rows like System Settings.
struct Footer: View {
    let key: LocalizedStringKey
    init(_ key: LocalizedStringKey) { self.key = key }

    var body: some View {
        Text(key)
            .font(.callout)
            .foregroundStyle(.secondary)
            .multilineTextAlignment(.leading)
            .frame(maxWidth: .infinity, alignment: .leading)
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// A value that can be selected and copied.
struct CopyableValue: View {
    let value: String
    let copy: (String) -> Void

    var body: some View {
        HStack(spacing: 6) {
            Text(verbatim: value)
                .font(.body.monospacedDigit())
                .foregroundStyle(.secondary)
                .textSelection(.enabled)
                .lineLimit(1)
                .truncationMode(.middle)
            Button {
                copy(value)
            } label: {
                Image(systemName: "doc.on.doc")
            }
            .buttonStyle(.borderless)
            .help(Text("Copy"))
            .accessibilityLabel(Text("Copy"))
        }
    }
}

// MARK: General

private struct GeneralPane: View {
    @ObservedObject var model: SettingsModel

    var body: some View {
        Form {
            Section {
                Toggle("Open at login", isOn: Binding(get: { model.loginAgentOn }, set: { model.setLoginAgent($0) }))
                    .disabled(!model.loginAgentAvailable)
            } footer: {
                if model.loginAgentAvailable {
                    Footer("Starts Skyhand when you log in and reopens it if it stops responding. Turning this on restarts Skyhand once.")
                } else {
                    Footer("Available when Skyhand runs as the app from your Applications folder.")
                }
            }

            Section {
                Toggle("Keep Mac awake", isOn: Binding(get: { model.keepAwake }, set: { model.setKeepAwake($0) }))
            } footer: {
                Footer("Stops idle sleep so iPhone can always reach this Mac. The display can still turn off. This turns back on each time Skyhand starts.")
            }

            Section {
                Toggle("Check for updates automatically", isOn: Binding(get: { model.automaticUpdateChecks },
                                                                        set: { model.setAutomaticUpdateChecks($0) }))
                    .disabled(!model.updatesAvailable)
                LabeledContent("Version") {
                    HStack(spacing: 10) {
                        Text(verbatim: model.versionText).foregroundStyle(.secondary)
                        if model.updatesAvailable {
                            Button("Check for Updates…") { model.checkForUpdates() }
                        }
                    }
                }
            } footer: {
                if model.updatesAvailable {
                    Footer("Skyhand looks for a new version once a day and shows what changed. Nothing is installed until you choose to; Skyhand then closes for a moment and reopens.")
                } else {
                    Footer("This copy of Skyhand was built from source and does not update itself. The app from the download does.")
                }
            }

            Section {
                LabeledContent("Status") {
                    StatusText(text: model.connectionLine, color: model.statusColor)
                }
                if model.status.deviceName != nil {
                    LabeledContent("Video") {
                        if model.status.fps > 0 {
                            Text(verbatim: String(format: "%d fps · %.1f Mbps", Int(model.status.fps.rounded()), model.status.mbps))
                                .foregroundStyle(.secondary)
                        } else {
                            Text("Starting video").foregroundStyle(.secondary)
                        }
                    }
                }
            } header: {
                Text("Menu bar")
            } footer: {
                Footer("The Skyhand icon in the menu bar is bright while iPhone is connected and dimmed while it waits.")
            }

            Section {
                LabeledContent("Language") {
                    HStack(spacing: 10) {
                        Text(verbatim: model.languageName).foregroundStyle(.secondary)
                        Button("Language & Region…") { model.openLanguageSettings() }
                    }
                }
            } footer: {
                Footer("Skyhand follows your Mac's language. To choose a language for Skyhand only, add it under Applications in Language & Region.")
            }
        }
        .formStyle(.grouped)
    }
}

// MARK: Devices

private struct DevicesPane: View {
    @ObservedObject var model: SettingsModel
    @State private var confirming: HostState.PairedDevice?

    var body: some View {
        Form {
            Section {
                if model.devices.isEmpty {
                    VStack(spacing: 6) {
                        Image(systemName: "iphone")
                            .font(.system(size: 28, weight: .light))
                            .foregroundStyle(.tertiary)
                        Text("No paired devices").font(.headline)
                        Text("Pair your iPhone to reach this Mac from anywhere.")
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 12)
                } else {
                    ForEach(model.devices, id: \.publicKey) { device in
                        DeviceRow(device: device, connected: device.name == model.status.deviceName,
                                  unpair: { confirming = device }, copy: model.copy)
                    }
                }
            } header: {
                Text("Paired devices")
            } footer: {
                Footer("Unpairing removes the device's key from this Mac. If it's connected, its session ends right away.")
            }

            Section {
                Toggle("Show this Mac on my Apple Account devices",
                       isOn: Binding(get: { model.iCloudOn }, set: { model.setICloud($0) }))
                    .disabled(model.iCloudStatus == .unavailable)
                LabeledContent("Status") { iCloudStatusText.foregroundStyle(.secondary).multilineTextAlignment(.trailing) }
            } header: {
                Text("Apple Account")
            } footer: {
                Footer("Skyhand on an iPhone or iPad signed in to your Apple Account lists this Mac by itself, with no code to scan. This Mac's name, addresses and a pairing key are kept in your iCloud Keychain, where only your own devices can read them. The first time a device connects, this Mac asks you to allow it.")
            }

            Section {
                Button("Pair a new iPhone…") { model.pairNewDevice() }
            } footer: {
                Footer("Shows a QR code to scan with Skyhand on iPhone. The code works once, for 10 minutes. Use it for a device on another Apple Account.")
            }
        }
        .formStyle(.grouped)
        .alert(Text("Unpair \(confirming?.name ?? "")?"), isPresented: Binding(get: { confirming != nil }, set: { if !$0 { confirming = nil } }),
               presenting: confirming) { device in
            Button("Unpair", role: .destructive) { model.unpair(device) }
            Button("Cancel", role: .cancel) {}
        } message: { device in
            if device.iCloud == true {
                Text("\(device.name) is removed from this Mac and from this Mac's entry in iCloud, so this Mac disappears from that device. To use it again, add this Mac in Skyhand on the device and allow it here.")
            } else {
                Text("\(device.name) will need to scan a new QR code before it can connect again.")
            }
        }
    }

    private var iCloudStatusText: Text {
        switch model.iCloudStatus {
        case .unavailable: Text("Not available: this copy of Skyhand isn't signed for iCloud Keychain")
        case .off: Text("Off")
        case .starting: Text("Checking…")
        case .published: Text("In your iCloud Keychain")
        case .failed(let why): Text("Couldn't use the Keychain (\(why))")
        }
    }
}

private struct DeviceRow: View {
    let device: HostState.PairedDevice
    let connected: Bool
    let unpair: () -> Void
    let copy: (String) -> Void

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: connected ? "iphone.radiowaves.left.and.right" : "iphone")
                .font(.system(size: 18))
                .foregroundStyle(connected ? Color.accentColor : Color.secondary)
                .frame(width: 28)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(verbatim: device.name).fontWeight(.medium)
                    if connected {
                        Text("Connected")
                            .font(.caption)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 1)
                            .background(Capsule().fill(Color.green.opacity(0.18)))
                            .foregroundStyle(.green)
                    }
                    if device.iCloud == true {
                        Label("Apple Account", systemImage: "icloud")
                            .font(.caption)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 1)
                            .background(Capsule().fill(Color.secondary.opacity(0.15)))
                            .foregroundStyle(.secondary)
                    }
                }
                Group {
                    if let seen = device.lastSeen {
                        Text("Last used \(SettingsModel.date(seen))")
                    } else {
                        Text("Never connected")
                    }
                    Text("Paired \(SettingsModel.date(device.pairedAt))")
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }
            Spacer()
            Button("Unpair…", action: unpair)
        }
        .padding(.vertical, 2)
        .contextMenu {
            Button("Copy key") { copy(device.fingerprint) }
        }
        .help(Text("Key \(device.fingerprint)"))
    }
}

// MARK: Connection

private struct ConnectionPane: View {
    @ObservedObject var model: SettingsModel

    var body: some View {
        Form {
            Section {
                LabeledContent("Status") {
                    StatusText(text: model.connectionLine, color: model.statusColor)
                }
            } footer: {
                Footer("Direct connections give the sharpest picture. Through Skyhand Wind, video is limited to keep it smooth.")
            }

            Section {
                LabeledContent("Port") {
                    Text(verbatim: "\(model.port)").font(.body.monospacedDigit()).foregroundStyle(.secondary)
                }
                if let bind = model.bindAddress {
                    LabeledContent("Listening on") { CopyableValue(value: bind, copy: model.copy) }
                }
                ForEach(model.addresses) { a in
                    LabeledContent {
                        CopyableValue(value: a.kind == .ipv6 ? "[\(a.text)]:\(model.port)" : "\(a.text):\(model.port)", copy: model.copy)
                    } label: {
                        switch a.kind {
                        case .lan: Text("Wi-Fi / LAN")
                        case .ipv6: Text("IPv6")
                        }
                    }
                }
                LabeledContent("This Mac's key") { CopyableValue(value: model.fingerprint, copy: model.copy) }
            } header: {
                Text("This Mac")
            } footer: {
                Footer("The key matches the one iPhone shows when pairing. The port can only be changed with the --port option.")
            }

            Section {
                RelayPicker(model: model)
                if let relay = model.relay {
                    LabeledContent("Status") {
                        StatusText(text: relay.online ? String(localized: "Connected") : String(localized: "Not responding"),
                                   color: relay.online ? .green : .orange)
                    }
                    if let key = model.relayChoice.own?.fingerprint {
                        LabeledContent("Server’s key") { CopyableValue(value: key, copy: model.copy) }
                            .help("iPhone shows the same key when it asks about this server")
                    } else {
                        LabeledContent("Address") { CopyableValue(value: relay.address, copy: model.copy) }
                    }
                    if let id = relay.id {
                        LabeledContent("This Mac's ID") { CopyableValue(value: id, copy: model.copy) }
                    }
                } else {
                    LabeledContent("Status") { StatusText(text: String(localized: "Off"), color: .secondary) }
                }
            } header: {
                Text("Skyhand Wind")
            } footer: {
                Footer("Lets iPhone reach this Mac when a direct connection isn't possible. The server only passes encrypted data along.")
            }

            Section {
                LabeledContent("Port mapping") {
                    if let m = model.portMapping {
                        StatusText(text: String(localized: "Open with \(m.method)"), color: .green)
                    } else {
                        StatusText(text: String(localized: "Not available"), color: .secondary)
                    }
                }
                if let m = model.portMapping, let ip = m.externalIP, ip != "0.0.0.0" {
                    LabeledContent("Public address") { CopyableValue(value: "\(ip):\(m.externalPort)", copy: model.copy) }
                }
            } header: {
                Text("Router")
            } footer: {
                Footer("Skyhand asks your router to open its port using PCP, NAT-PMP or UPnP, so iPhone can connect directly from more networks. If none works, turn on UPnP in your router's settings.")
            }
        }
        .formStyle(.grouped)
    }
}

/// Skyhand's server, or one the owner runs. A new address is tried before it is used.
private struct RelayPicker: View {
    @ObservedObject var model: SettingsModel
    @State private var own = false
    @State private var address = ""
    @State private var checking = false
    @State private var problem: String?

    private var inUse: RelayServer? { model.relayChoice.own }
    private var fixed: Bool { if case .given(_, option: true) = model.relayChoice { true } else { false } }

    var body: some View {
        Picker("Server", selection: Binding(get: { own }, set: choose)) {
            Text("Skyhand’s").tag(false)
            Text("My own").tag(true)
        }
        .disabled(fixed || checking)
        .onChange(of: model.relayChoice, initial: true) {
            own = inUse != nil
            if let inUse { address = inUse.text }
        }
        if own {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    TextField("Server address", text: $address, prompt: Text(verbatim: "relay.example.com:7443#key"))
                        .labelsHidden()
                        .textFieldStyle(.roundedBorder)
                        .font(.body.monospaced())
                        .onSubmit(use)
                    if checking { ProgressView().controlSize(.small) }
                    if let inUse, address == inUse.text {
                        Button("Copy") { model.copy(inUse.text) }.help("Copy the address with its key, for iPhone")
                    } else {
                        Button("Check and use", action: use).disabled(address.isEmpty)
                    }
                }
                .disabled(fixed || checking)
                if let problem {
                    Text(problem).font(.callout).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
                }
                Text("For people who run Skyhand’s relay themselves. Put its key after the address, as the relay shows it when it starts. iPhones you pair from now on get this address; paired ones ask you once, the next time they reach this Mac. Notifications still go through Skyhand’s own service.")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func choose(_ mine: Bool) {
        own = mine
        problem = nil
        if !mine, inUse != nil { Task { problem = await model.useRelay(nil) } }
    }

    private func use() {
        guard !checking else { return }
        guard let server = RelayServer(own: address) else {
            problem = String(localized: "That isn’t a server address. It looks like relay.example.com, or relay.example.com:7443#key.")
            return
        }
        problem = nil
        checking = true
        Task {
            problem = await model.useRelay(server.isBuilds ? nil : server)
            checking = false
            if problem == nil, server.isBuilds { own = false }
        }
    }
}

// MARK: Privacy & Curtain

private struct PrivacyPane: View {
    @ObservedObject var model: SettingsModel

    var body: some View {
        Form {
            Section {
                LabeledContent("Curtain") {
                    StatusText(text: model.curtainOn ? String(localized: "On") : String(localized: "Off"),
                               color: model.curtainOn ? .green : .secondary)
                }
                LabeledContent("Show the screen at the Mac") {
                    Text(verbatim: "⌃⌥⌘O")
                        .font(.body.monospaced())
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(RoundedRectangle(cornerRadius: 5).strokeBorder(.quaternary))
                }
            } header: {
                Text("Screen curtain")
            } footer: {
                Footer("Turn on the curtain from iPhone to black out this Mac's screens while you work. iPhone still sees everything. At the Mac, press ⌃⌥⌘O or click the bar on the curtain, then enter the login password to lift it. Until then this Mac's own keyboard, mouse and trackpad do nothing else.")
            }

            Section {
                Toggle("Lock Mac when iPhone disconnects", isOn: Binding(get: { model.lockOnLeave }, set: { model.setLockOnLeave($0) }))
            } footer: {
                Footer("Locks right away when you disconnect on iPhone. If the connection drops, locks after 2 minutes without reconnecting.")
            }

            Section {
                LabeledContent("Clipboard sync") {
                    Text("On while iPhone is connected").foregroundStyle(.secondary)
                }
                LabeledContent("Files from iPhone") {
                    Button("Downloads › Skyhand") { model.openDownloadsFolder() }
                        .buttonStyle(.link)
                }
            } header: {
                Text("Clipboard")
            } footer: {
                Footer("Text, pictures and copied files go both ways while iPhone is connected, up to \(ClipItem.maxTotalBytes / 1_048_576) MB at a time.")
            }

            Section {
                Button("Open log") { model.openLog() }
            } header: {
                Text("What's logged")
            } footer: {
                Footer("The log on this Mac records connections, device names, network addresses, names of files received and errors. It never records passwords, pairing codes, screen contents or clipboard text.")
            }
        }
        .formStyle(.grouped)
    }
}

// MARK: Unlock

private struct UnlockPane: View {
    @ObservedObject var model: SettingsModel

    var body: some View {
        Form {
            Section {
                LabeledContent("Status") { helperStatus }
                if model.helper.installed {
                    if let at = model.helper.installedAt {
                        LabeledContent("Installed") {
                            Text(verbatim: SettingsModel.date(at)).foregroundStyle(.secondary)
                        }
                    }
                    if let same = model.helper.matchesLatestBuild {
                        LabeledContent("Version") {
                            StatusText(text: same ? String(localized: "Matches the latest Skyhand build")
                                                  : String(localized: "Older than the latest Skyhand build"),
                                       color: same ? .green : .orange)
                        }
                    }
                }
                HStack {
                    Button(model.helper.installed ? String(localized: "Reinstall helper…") : String(localized: "Install helper…")) {
                        model.installHelper()
                    }
                    .disabled(model.installing)
                    if model.installing {
                        ProgressView().controlSize(.small)
                    }
                    if let message = model.installMessage {
                        Text(verbatim: message)
                            .font(.callout)
                            .foregroundStyle(model.installFailed ? Color.red : Color.secondary)
                            .lineLimit(2)
                    }
                }
            } header: {
                Text("Unlock helper")
            } footer: {
                VStack(alignment: .leading, spacing: 4) {
                    Footer("The helper lets iPhone type your Mac password at the lock screen and login window, and restart past FileVault. It only answers paired devices and never stores the password.")
                    Footer("Installing asks for an administrator password in a macOS dialog.")
                }
            }

            Section {
                LabeledContent(String(localized: "FileVault")) {
                    switch model.fileVault {
                    case true?: StatusText(text: String(localized: "On"), color: .green)
                    case false?: StatusText(text: String(localized: "Off"), color: .secondary)
                    case nil: Text("Checking…").foregroundStyle(.secondary)
                    }
                }
            } footer: {
                Footer("With FileVault on, a restart from iPhone skips the FileVault screen once, so you can reach the Mac again after it starts.")
            }
        }
        .formStyle(.grouped)
    }

    @ViewBuilder private var helperStatus: some View {
        if !model.helper.installed {
            StatusText(text: String(localized: "Not installed"), color: .secondary)
        } else if model.helper.running == false {
            StatusText(text: String(localized: "Installed, not running"), color: .orange)
        } else {
            StatusText(text: String(localized: "Installed"), color: .green)
        }
    }
}

// MARK: Advanced

private struct AdvancedPane: View {
    @ObservedObject var model: SettingsModel

    var body: some View {
        Form {
            Section {
                permissionRow(String(localized: "Screen Recording"), granted: model.screenRecording,
                              open: model.openScreenRecordingSettings)
                permissionRow(String(localized: "Accessibility"), granted: model.accessibility,
                              open: model.openAccessibilitySettings)
                permissionRow(String(localized: "Full Disk Access"), granted: model.fullDiskAccess,
                              open: model.openFullDiskAccessSettings)
                Button("Set up permissions…") { model.showPermissions() }
            } header: {
                Text("Permissions")
            } footer: {
                Footer("Screen Recording shows this screen on iPhone. Accessibility lets iPhone use the mouse and keyboard. Full Disk Access is optional: it lets iPhone browse every folder without macOS asking on this screen.")
            }

            Section {
                Button("Open log") { model.openLog() }
                Button("Show log in Finder") { model.revealLog() }
                Button("Show data folder") { model.openDataFolder() }
            } header: {
                Text("Files")
            } footer: {
                Footer("The data folder holds this Mac's key, the list of paired devices and Skyhand Wind setting.")
            }

            Section {
                LabeledContent("Version") { Text(verbatim: model.version).foregroundStyle(.secondary) }
                LabeledContent("Protocol") {
                    Text(verbatim: "\(RemoteProtocolConstants.version)").foregroundStyle(.secondary)
                }
            } header: {
                Text("About")
            }

            Section {
                Button("Quit Skyhand", role: .destructive) { model.quit() }
            } footer: {
                Footer("iPhone can't reach this Mac until Skyhand opens again.")
            }
        }
        .formStyle(.grouped)
    }

    private func permissionRow(_ title: String, granted: Bool, open: @escaping () -> Void) -> some View {
        LabeledContent {
            HStack(spacing: 10) {
                StatusText(text: granted ? String(localized: "Allowed") : String(localized: "Not allowed"),
                           color: granted ? .green : .orange)
                if !granted { Button("Allow…", action: open) }
            }
        } label: {
            Text(verbatim: title)
        }
    }
}

// MARK: - Snapshots (development aid)

#if DEBUG
enum SettingsSnapshots {
    /// SKYHAND_SETTINGS_SNAPSHOT=<dir>: renders every pane, light and dark, to PNGs (no server is started).
    @MainActor
    static func render(to dir: URL) {
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.prohibited)
        let stateDir = dir.appendingPathComponent("state", isDirectory: true)
        guard let state = try? HostState(directory: stateDir) else { return }
        if state.pairedDevices.isEmpty {
            state.addDevice(name: "iPhone 16 Pro", key: Data((0..<32).map { _ in UInt8.random(in: 0...255) }))
            state.addDevice(name: "iPad mini", key: Data((0..<32).map { _ in UInt8.random(in: 0...255) }))
        }
        let model = SettingsModel(menu: nil, options: HostOptions(), state: state, power: PowerManager())
        model.status = HostServer.Status(deviceName: "iPhone 16 Pro", transport: .udp, fps: 58, mbps: 4.2, route: .lan)
        model.fileVault = true
        // SKYHAND_OWN_RELAY=<address#key>: the connection pane as it is with a server of the owner's own.
        if let own = ProcessInfo.processInfo.environment["SKYHAND_OWN_RELAY"].flatMap(RelayServer.init(own:)) {
            RelayControl.shared.pretend(.own(own))
            RelayStatus.shared.set(online: true, address: "\(own.host):\(own.port)", id: SkyhandRelay.hostID(publicKey: state.identity.publicKey))
            model.refresh()
        }
        let height = ProcessInfo.processInfo.environment["SKYHAND_SNAPSHOT_HEIGHT"].flatMap(Double.init) ?? 540
        for appearance in [NSAppearance.Name.aqua, .darkAqua] {
            for pane in SettingsPane.allCases {
                UserDefaults.standard.set(pane.rawValue, forKey: "settingsPane")
                let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 680, height: 500),
                                      styleMask: [.titled, .fullSizeContentView], backing: .buffered, defer: false)
                window.appearance = NSAppearance(named: appearance)
                window.toolbar = NSToolbar(identifier: "snap")
                window.toolbarStyle = .unified
                let host = NSHostingView(rootView: SettingsRootView(model: model))
                window.contentView = host
                window.setFrame(NSRect(x: -20000, y: -20000, width: 680, height: height), display: true)
                window.orderFrontRegardless()
                RunLoop.main.run(until: Date().addingTimeInterval(0.6))
                guard let view = window.contentView?.superview ?? window.contentView,
                      let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { continue }
                view.cacheDisplay(in: view.bounds, to: rep)
                let file = dir.appendingPathComponent("\(pane.rawValue)-\(appearance == .darkAqua ? "dark" : "light").png")
                try? rep.representation(using: .png, properties: [:])?.write(to: file)
                window.orderOut(nil)
            }
        }
    }
}
#endif

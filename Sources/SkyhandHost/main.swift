import AppKit
import CoreGraphics
import Foundation
import RemoteProtocol


// Asked by scripts/make-app.sh of the app it has just signed: does the Sparkle framework inside load?
if CommandLine.arguments.count >= 2, CommandLine.arguments[1] == "--updater-check" {
    AppUpdater.printCheck()
}

// Asked by scripts/make-app.sh as well: can this build keep its paired devices from other programs?
if CommandLine.arguments.count >= 2, CommandLine.arguments[1] == "--pairing-vault-check" {
    KeychainPairingVault.printCheck()
}

enum Permissions {
    static var screenRecording: Bool { CGPreflightScreenCaptureAccess() }

    @discardableResult
    static func requestScreenRecording() -> Bool { CGRequestScreenCaptureAccess() }

    /// With `prompt`, macOS shows the "grant Accessibility" dialog when not yet trusted.
    static func accessibility(prompt: Bool) -> Bool {
        AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": prompt] as CFDictionary)
    }
}

/// Prints the addresses a client can use, marking Tailscale's 100.64.0.0/10 range.
func logLocalAddresses(port: UInt16) {
    let lines = HostIdentity.addresses().map { "  \($0.ip):\(port)  (\($0.interface)\($0.tailscale ? ", Tailscale" : ""))" }
    if !lines.isEmpty { remoteLog("host", "reachable at:\n" + lines.joined(separator: "\n")) }
}

let options: HostOptions
do {
    options = try HostOptions.parse(CommandLine.arguments)
} catch {
    FileHandle.standardError.write(Data("error: \(error)\n\n\(HostOptions.usage)\n".utf8))
    exit(2)
}

// A signed Skyhand holds the user's Screen Recording and Accessibility permissions, so another program must
// not be able to start it with a pairing code of its own choosing. The scripted tests run unsigned builds.
if options.testPattern || options.pairingCode != nil || options.iCloudDirectory != nil || options.iCloudApprove != nil,
   LockTyper.ownTeam() != nil {
    FileHandle.standardError.write(Data("test options work only in a development build\n".utf8))
    exit(2)
}

#if DEBUG
// Development aid: SKYHAND_SETTINGS_SNAPSHOT=<dir> renders the Settings panes to PNGs and exits.
if let dir = ProcessInfo.processInfo.environment["SKYHAND_SETTINGS_SNAPSHOT"] {
    MainActor.assumeIsolated { SettingsSnapshots.render(to: URL(fileURLWithPath: dir)) }
    exit(0)
}
#endif

if let title = options.notifyTitle {
    let dir = options.stateDirectory ?? HostState.defaultDirectory
    do {
        try NotifyInbox.post(HostNotification(title: title, body: options.notifyBody, source: options.notifySource),
                             stateDirectory: dir)
        exit(0)
    } catch {
        FileHandle.standardError.write(Data("cannot queue notification: \(error)\n".utf8))
        exit(1)
    }
}

if options.unlockHelper {
    guard let dir = options.stateDirectory else {
        FileHandle.standardError.write(Data("--unlock-helper needs --state-dir\n".utf8))
        exit(2)
    }
    UnlockHelper(stateDirectory: dir, port: options.port + UnlockHelperConstants.portOffset,
                 bind: options.bindAddress).run()
}

if options.uninstallAgent {
    LoginAgent.uninstall()
    print("login agent removed")
    exit(0)
}
if options.installAgent {
    do {
        try LoginAgent.install()
        print("installed \(LoginAgent.plistURL.path) — Skyhand now starts at login (log: \(LoginAgent.logURL.path))")
        exit(0)
    } catch {
        print("error: \(error)")
        exit(1)
    }
}
// Opened outside launchd (a double-click, or Sparkle reopening the app after an update) while the login
// agent is set up for this copy: let the agent's copy be the one that runs (LoginAgent.handOverIfNeeded).
if options.menuBar && !options.testPattern { LoginAgent.handOverIfNeeded() }
if options.menuBar { LoginAgent.rotateLogIfNeeded() }

if options.checkPermissionsOnly {
    let screen = Permissions.screenRecording || Permissions.requestScreenRecording()
    let ax = Permissions.accessibility(prompt: true)
    print("Screen Recording: \(screen ? "granted" : "NOT granted")")
    print("Accessibility:    \(ax ? "granted" : "NOT granted")")
    if !screen || !ax {
        print("""

        Grant the missing permission(s) in System Settings › Privacy & Security to the app that runs
        this binary (your terminal app when run from a shell, or Skyhand.app when packaged),
        then quit and relaunch that app.
        """)
    }
    exit(screen && ax ? 0 : 1)
}

if options.listDisplays {
    Task {
        do {
            for (i, d) in try await ScreenCaptureSource.displays().enumerated() {
                let (pw, ph) = ScreenCaptureSource.nativePixelSize(of: d)
                print("[\(i)] display \(d.displayID): \(d.width)x\(d.height) pt, \(pw)x\(ph) px\(d.displayID == CGMainDisplayID() ? " (main)" : "")")
            }
            exit(0)
        } catch {
            print("cannot list displays: \(error.localizedDescription) — is Screen Recording granted?")
            exit(1)
        }
    }
    RunLoop.main.run()
}

// The menu bar app shows its own permission guide instead of macOS's prompts (see PermissionGuide).
if !options.testPattern && !options.menuBar && !Permissions.screenRecording {
    remoteLog("host", "Screen Recording permission not granted — requesting. "
              + "After granting in System Settings, quit and relaunch.")
    Permissions.requestScreenRecording()
}
// Don't pop the system dialog for synthetic test runs; still report the state.
if !Permissions.accessibility(prompt: !options.testPattern && !options.menuBar) {
    remoteLog("host", "Accessibility permission not granted — remote input will be ignored until it is.")
}
signal(SIGPIPE, SIG_IGN)
let state: HostState
do {
    state = try HostState(directory: options.stateDirectory ?? HostState.defaultDirectory, vault: KeychainPairingVault())
} catch {
    remoteLog("host", "cannot open state directory: \(error)")
    exit(1)
}
let codes = PairingCodes()
// A fixed pairing code never expires, so it's for scripted tests against the test pattern only (L14):
// it can't be used to leave a real screen open to whoever learns the code.
if let code = options.pairingCode {
    guard options.testPattern else {
        FileHandle.standardError.write(Data("--pairing-code works only with --test-pattern\n".utf8))
        exit(2)
    }
    codes.addPermanent(code)
}
// The same goes for a stand-in for iCloud Keychain and for answering "allow this device?" unattended.
if (options.iCloudDirectory != nil || options.iCloudApprove != nil) && !options.testPattern {
    FileHandle.standardError.write(Data("--icloud-dir and --icloud-approve work only with --test-pattern\n".utf8))
    exit(2)
}
let power = PowerManager()
if options.preventSleep { power.setPreventSleep(true) }

let server = HostServer(options: options, state: state, codes: codes, power: power)
DispatchQueue.global(qos: .utility).async { LoginAgent.followMove() }
LockTyper.pairedDevices = { .init(keys: state.pairedDevices.map(\.publicKey), protected: state.isProtected) }
LockTyper.serve(stateDirectory: state.directory)
MainActor.assumeIsolated { PrivacyCurtain.shared.onChange = { server.pushControls() } }
do {
    try server.start()
} catch {
    remoteLog("host", "cannot start server: \(error)")
    exit(1)
}
logLocalAddresses(port: options.port)
// Pairing for devices on the same Apple Account: this Mac's entry in iCloud Keychain.
let iCloud = ICloudHost(state: state, codes: codes, options: options,
                        pairing: options.iCloudDirectory.map { ICloudPairing(store: ICloudFolderStore(directory: $0)) }
                            ?? ICloudPairing.bundled)
if let answer = options.iCloudApprove {
    server.askApproval = { name, _, _, done in
        remoteLog("pairing", "--icloud-approve: \(answer ? "allowing" : "not allowing") \"\(name)\"")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { done(answer) }
    }
} else if options.menuBar {
    server.askApproval = { name, fingerprint, connected, done in
        MainActor.assumeIsolated {
            DeviceApproval.ask(deviceName: name, fingerprint: fingerprint, connected: connected, done: done)
        }
    }
    server.cancelApproval = { MainActor.assumeIsolated { DeviceApproval.cancel() } }
}
RelayControl.shared.start(option: options.relay, directory: state.directory, identity: state.identity, server: server)
iCloud.start()   // its entry says which relay
remoteLog("host", "host key \(state.identity.fingerprint), \(state.pairedDevices.count) paired device(s)"
          + (options.preventSleep ? ", keeping the Mac awake" : ""))
// Which ones, at every start: a device missing here but not logged as removed went while Skyhand wasn't running.
for d in state.pairedDevices { remoteLog("host", "paired: \"\(d.name)\" (\(d.fingerprint))") }

// The pairing link is a secret: show it only on an interactive terminal, never in a log file.
if options.printPairing || (state.pairedDevices.isEmpty && options.pairingCode == nil && !options.menuBar) {
    let show = {
        let c = codes.newOneTimeCode()
        let invite = HostIdentity.invite(port: options.port, bind: options.bindAddress, code: c.code, state: state)
        FileHandle.standardError.write(Data("""

        Pair a device (one time, valid 10 min) — open this link on the iPhone/iPad, or paste it into the app:
          \(invite.url.absoluteString)
        Host key fingerprint: \(state.identity.fingerprint)

        """.utf8))
    }
    if isatty(STDERR_FILENO) != 0 {
        // Any program can start Skyhand with a terminal of its own and read the link: ask the owner.
        if options.testPattern { show() } else {
            OwnerCheck.confirm(reason: String(localized: "show the code for pairing a new device")) { if $0 { show() } }
        }
    } else if options.printPairing {
        remoteLog("host", "--pair needs an interactive terminal (the link is not written to logs); use the menu bar instead")
    }
}

Watchdog(queues: [("main", .main), ("server", server.serverQueue)]).start()

var signalSources: [DispatchSourceSignal] = []
for sig in [SIGINT, SIGTERM] {
    signal(sig, SIG_IGN)
    let src = DispatchSource.makeSignalSource(signal: sig, queue: .main)
    src.setEventHandler {
        remoteLog("host", "bye")
        exit(0)
    }
    src.resume()
    signalSources.append(src)
}

// ScreenCaptureKit and TCC prompts want a running AppKit app; no Dock icon.
let app = NSApplication.shared
if options.menuBar {
    app.setActivationPolicy(.accessory)
    let menu = MainActor.assumeIsolated { StatusMenu(options: options, state: state, codes: codes, power: power) }
    #if DEBUG
    // Development aid: SKYHAND_MENU_SNAPSHOT=<dir> renders the menu header states to PNGs and exits.
    if let dir = ProcessInfo.processInfo.environment["SKYHAND_MENU_SNAPSHOT"] {
        MainActor.assumeIsolated { MenuHeader.snapshots(to: URL(fileURLWithPath: dir)) }
        exit(0)
    }
    #endif
    #if DEBUG
    if let dir = ProcessInfo.processInfo.environment["SKYHAND_PERMISSIONS_SNAPSHOT"] {
        MainActor.assumeIsolated { PermissionGuide.snapshots(to: URL(fileURLWithPath: dir)) }
        exit(0)
    }
    // SKYHAND_PERMISSIONS_DEMO=<permission>: opens the guide for it, to try the live flow.
    if let name = ProcessInfo.processInfo.environment["SKYHAND_PERMISSIONS_DEMO"], let p = SkyhandPermission(rawValue: name) {
        DispatchQueue.main.async { MainActor.assumeIsolated { PermissionGuide.shared.guide(p) } }
    }
    #endif
    if !options.testPattern && !SkyhandPermission.requiredGranted {
        remoteLog("host", "permissions missing (screen: \(Permissions.screenRecording), "
                  + "accessibility: \(Permissions.accessibility(prompt: false))) — showing the permission guide")
        DispatchQueue.main.async { MainActor.assumeIsolated { PermissionGuide.shared.showWindow() } }
    }
    server.onStatus = { status in MainActor.assumeIsolated { menu.update(status) } }
    server.onPaired = { name in MainActor.assumeIsolated { menu.devicePaired(name) } }
    MainActor.assumeIsolated { menu.portMapping = { server.portMapping }; menu.server = server; menu.iCloud = iCloud }
    // Updates (Sparkle): only in a downloaded build, and not while a scripted test drives the app.
    if !options.testPattern { MainActor.assumeIsolated { menu.updater = AppUpdater.start() } }
    withExtendedLifetime(menu) { app.run() }
} else {
    app.setActivationPolicy(.prohibited)
    app.run()
}

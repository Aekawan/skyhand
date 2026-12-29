import CoreGraphics
import Foundation
import OpenDirectory
import IOKit
import IOKit.pwr_mgt
import Network
import RemoteProtocol

/// `SkyhandHost --unlock-helper --state-dir <the user's state dir>`, run as root by the LaunchDaemon
/// com.example.skyhand.mac.helper from a root-owned copy in /Library/PrivilegedHelperTools.
///
/// It listens on port + 1 and does three things for a paired phone only (same Ed25519 handshake as the
/// host; pairing codes are never accepted here): report lock state, type the Mac password into the lock
/// screen / login window, and restart once past FileVault (fdesetup authrestart).
/// The password arrives sealed with the per-connection session key, is used once, and is never stored or
/// logged. Five wrong-looking attempts in 15 minutes pause unlocking for 15 minutes.
/// It also keeps the Mac awake while nobody is logged in, so the phone can still reach the login window.
final class UnlockHelper: @unchecked Sendable {
    private let stateDirectory: URL
    private let port: UInt16
    private let queue = DispatchQueue(label: "skyhand.helper")
    private var listener: NWListener?
    private var attempts: [Date] = []
    private var sleepAssertion: IOPMAssertionID = 0
    private var busy = false
    private var connections: [ObjectIdentifier: MessageConnection] = [:]
    /// SKYHAND_HELPER_TEST=1 (selftest only): runs without root and refuses unlock/restart.
    private var testMode: Bool { getuid() != 0 }

    /// Listen only on this address (same as the host's --bind), else on all.
    private let bind: String?

    init(stateDirectory: URL, port: UInt16, bind: String? = nil) {
        self.bind = bind
        self.stateDirectory = stateDirectory
        self.port = port
    }

    func run() -> Never {
        let testMode = ProcessInfo.processInfo.environment["SKYHAND_HELPER_TEST"] == "1"
        guard getuid() == 0 || testMode else {
            remoteLog("helper", "must run as root (it is installed as a LaunchDaemon)")
            exit(1)
        }
        guard (try? loadIdentity()) != nil else {
            remoteLog("helper", "no host key in \(stateDirectory.path) — run Skyhand once as the user first")
            exit(1)
        }
        do {
            let params = MessageConnection.tcpParameters()
            if let bind { params.requiredLocalEndpoint = .hostPort(host: NWEndpoint.Host(bind), port: NWEndpoint.Port(rawValue: port)!) }
            let l = try NWListener(using: params, on: NWEndpoint.Port(rawValue: port)!)
            l.newConnectionHandler = { [weak self] nw in self?.accept(nw) }
            l.stateUpdateHandler = { state in
                if case .failed(let e) = state {
                    remoteLog("helper", "listener failed: \(e)")
                    exit(1)
                }
            }
            l.start(queue: queue)
            listener = l
        } catch {
            remoteLog("helper", "cannot listen on \(port): \(error)")
            exit(1)
        }
        remoteLog("helper", "unlock helper listening on \(port), FileVault \(Self.fileVaultOn ? "on" : "off")")
        let t = DispatchSource.makeTimerSource(queue: queue)
        t.schedule(deadline: .now(), repeating: 20)
        t.setEventHandler { [weak self] in
            self?.updateSleepAssertion()
            self?.askHostForPaired()
        }
        t.resume()
        dispatchMain()
    }

    // MARK: State (read-only; the user's host owns these files)

    private func loadIdentity() throws -> DeviceIdentity {
        try DeviceIdentity(rawRepresentation: Data(contentsOf: stateDirectory.appendingPathComponent("host-key")))
    }

    /// The host's list as it last gave it, in a folder only root can write to (H2). The host itself is asked
    /// (it is signed, LockTyper.verifyPeer), because at the login window it isn't running.
    private var trustFile: URL {
        let uid = (try? FileManager.default.attributesOfItem(atPath: stateDirectory.path))?[.ownerAccountID] as? NSNumber
        return URL(fileURLWithPath: "/Library/Application Support/Skyhand/paired-\(uid?.intValue ?? -1).json")
    }
    private var lastAsked = Date.distantPast

    private func askHostForPaired() {
        guard !testMode, Date().timeIntervalSince(lastAsked) > 3 else { return }
        lastAsked = Date()
        guard let keys = LockTyper.pairedFromHost(stateDirectory: stateDirectory),
              let data = try? JSONEncoder().encode(keys.sorted()) else { return }
        let url = trustFile
        guard (try? Data(contentsOf: url)) != data else { return }
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o755])
            try data.write(to: url, options: .atomic)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
            remoteLog("helper", "paired devices taken over from Skyhand (\(keys.count))")
        } catch {
            remoteLog("helper", "cannot save the paired devices: \(error)")
        }
    }

    /// Before the host has given its list once (or with a host that cannot), the user's file counts.
    private func pairedKeys() -> Set<String> {
        if !testMode, let data = try? Data(contentsOf: trustFile) {
            return Set((try? JSONDecoder().decode([String].self, from: data)) ?? [])
        }
        struct Device: Decodable { var publicKey: String }
        guard let data = try? Data(contentsOf: stateDirectory.appendingPathComponent("paired-devices.json")),
              let list = try? JSONDecoder().decode([Device].self, from: data) else { return [] }
        return Set(list.map(\.publicKey))
    }

    /// The user who owns the state directory: the account whose password unlocks the Mac.
    private var ownerName: String? {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: stateDirectory.path),
              let uid = attrs[.ownerAccountID] as? NSNumber, let pw = getpwuid(uid_t(uid.uint32Value)) else { return nil }
        return String(cString: pw.pointee.pw_name)
    }

    struct ConsoleState { var user: String?; var locked: Bool }

    static func consoleState() -> ConsoleState {
        let root = IORegistryGetRootEntry(kIOMainPortDefault)
        defer { IOObjectRelease(root) }
        guard let users = IORegistryEntryCreateCFProperty(root, "IOConsoleUsers" as CFString, kCFAllocatorDefault, 0)?
            .takeRetainedValue() as? [[String: Any]] else { return ConsoleState(user: nil, locked: false) }
        guard let s = users.first(where: { ($0["kCGSSessionOnConsoleKey"] as? Bool) == true }) else {
            return ConsoleState(user: nil, locked: false) // login window
        }
        return ConsoleState(user: s["kCGSSessionUserNameKey"] as? String,
                            locked: (s["CGSSessionScreenIsLocked"] as? Bool) == true)
    }

    /// Checks an account password with Open Directory (the same check the login window uses).
    static func passwordIsValid(user: String, password: String) -> Bool {
        guard let node = try? ODNode(session: ODSession.default(), type: ODNodeType(kODNodeTypeLocalNodes)),
              let record = try? node.record(withRecordType: kODRecordTypeUsers, name: user, attributes: nil) else { return false }
        return (try? record.verifyPassword(password)) != nil
    }

    static var fileVaultOn: Bool {
        let out = run("/usr/bin/fdesetup", ["status"], stdin: nil).output
        return out.contains("FileVault is On")
    }

    /// Nobody logged in: hold the Mac awake so the phone can still reach the login window.
    private func updateSleepAssertion() {
        let atLoginWindow = Self.consoleState().user == nil
        if atLoginWindow, sleepAssertion == 0 {
            IOPMAssertionCreateWithName(kIOPMAssertPreventUserIdleSystemSleep as CFString,
                                        IOPMAssertionLevel(kIOPMAssertionLevelOn),
                                        "Skyhand: reachable at the login window" as CFString, &sleepAssertion)
        } else if !atLoginWindow, sleepAssertion != 0 {
            IOPMAssertionRelease(sleepAssertion)
            sleepAssertion = 0
        }
    }

    // MARK: Connection

    private func accept(_ nw: NWConnection) {
        let conn = MessageConnection(connection: nw, queue: queue)
        var handshake: HostHandshake?
        var keys: SessionKeys?
        var deviceName = "?"
        conn.onMessage = { [weak self, weak conn] message in
            guard let self, let conn else { return }
            switch message {
            case .hello(let hello):
                guard handshake == nil, !hello.pairing, hello.version == UnlockHelperConstants.protocolVersion,
                      let identity = try? self.loadIdentity() else {
                    conn.send(.error("unlock helper: paired devices only"))
                    conn.close()
                    return
                }
                let hs = HostHandshake(identity: identity, hostName: Host.current().localizedName ?? "Mac")
                do {
                    conn.send(.challenge(try hs.challenge(for: hello, activeCodes: [])))
                    handshake = hs
                } catch {
                    conn.send(.error("\(error)"))
                    conn.close()
                }
            case .auth(let auth):
                guard let hs = handshake, keys == nil else { return }
                // Asked again first: the device may have been paired or removed a moment ago.
                self.askHostForPaired()
                let paired = self.pairedKeys()
                do {
                    let r = try hs.verify(auth) { paired.contains(Base64URL.encode($0)) }
                    keys = r.keys
                    deviceName = r.deviceName
                } catch {
                    conn.send(.error("\(error)"))
                    conn.close()
                }
            case .secureAction(let sealed):
                guard let keys else { return }
                guard let plain = try? keys.open(sealed, purpose: SecureAction.sealPurpose),
                      let action = try? JSONDecoder().decode(SecureAction.self, from: plain) else {
                    conn.send(.error("bad request"))
                    conn.close()
                    return
                }
                var result = self.perform(action, device: deviceName)
                result.sealed = nil
                if action.sealReply == true, let body = try? JSONEncoder().encode(result),
                   let sealedReply = try? keys.seal(body, purpose: SecureResult.sealPurpose) {
                    conn.send(.secureResultSealed(sealedReply))
                } else {
                    conn.send(.secureResult(result))
                }
                self.queue.asyncAfter(deadline: .now() + 0.5) { conn.close() }
            default:
                break
            }
        }
        let id = ObjectIdentifier(conn)
        guard connections.count < 8 else { nw.cancel(); return }
        connections[id] = conn
        conn.onClose = { [weak self] _ in self?.connections[id] = nil }
        conn.start()
        queue.asyncAfter(deadline: .now() + 15) { [weak conn] in conn?.close() }
    }

    private func perform(_ action: SecureAction, device: String) -> SecureResult {
        let state = Self.consoleState()
        let fv = Self.fileVaultOn
        func result(_ ok: Bool, _ msg: String) -> SecureResult {
            SecureResult(ok: ok, message: msg, consoleUser: state.user, fileVault: fv)
        }
        switch action.kind {
        case .status:
            return result(true, state.user == nil ? "atLoginWindow" : state.locked ? "locked" : "unlocked")

        case .unlock where testMode, .authRestart where testMode:
            return result(false, "test mode: not root")

        case .unlock:
            guard let password = action.password, !password.isEmpty else { return result(false, String(localized: "No password set")) }
            if state.user != nil, !state.locked { return result(true, String(localized: "The Mac is already unlocked")) }
            guard allowAttempt() else { return result(false, String(localized: "Too many tries. Unlock is paused for 15 minutes.")) }
            guard !busy else { return result(false, String(localized: "Already unlocking")) }
            busy = true
            defer { busy = false }
            remoteLog("helper", "unlock requested by \"\(device)\" (\(state.user == nil ? "login window" : "lock screen"))")
            Self.wakeDisplay()
            Thread.sleep(forTimeInterval: 1.5)
            // Someone may have unlocked at the Mac meanwhile: then typing would put the password
            // (and Return) into whatever app is in front.
            let now = Self.consoleState()
            if now.user != nil, !now.locked { return result(true, String(localized: "The Mac is already unlocked")) }
            if CGPreflightPostEventAccess() {
                // Login window: this works when the account is already selected (one user on this Mac);
                // it does not pick a user tile or type a user name.
                KeyTyper.type(password)
                KeyTyper.press(36) // Return
            } else if state.user != nil {
                // Lock screen: macOS won't let this root helper post keys; the user's host types instead.
                if let why = LockTyper.typeViaHost(password, stateDirectory: stateDirectory) {
                    remoteLog("helper", "host could not type: \(why)")
                    return result(false, String(localized: "Couldn't unlock: \(why)"))
                }
            } else {
                remoteLog("helper", "no Accessibility for the helper (login window)")
                return result(false, String(localized: "The Mac is at the login window after a restart. The unlock helper needs Accessibility access first: System Settings › Privacy & Security › Accessibility › + › /Library/PrivilegedHelperTools/com.example.skyhand.mac.helper"))
            }
            // Give loginwindow time to check the password.
            for _ in 0..<12 {
                Thread.sleep(forTimeInterval: 0.5)
                let now = Self.consoleState()
                if now.user != nil, !now.locked {
                    attempts.removeAll()
                    remoteLog("helper", "unlocked")
                    return result(true, String(localized: "Unlocked"))
                }
            }
            remoteLog("helper", "still locked after typing the password")
            return result(false, String(localized: "Typed the password, but the Mac is still locked. The password saved in the app may be wrong (try setting it again), or the screen wasn't on the password field."))

        case .authRestart:
            guard let password = action.password, !password.isEmpty else { return result(false, String(localized: "No password set")) }
            guard let user = ownerName else { return result(false, String(localized: "Couldn't find the user account name")) }
            guard allowAttempt() else { return result(false, String(localized: "Too many tries. Paused for 15 minutes.")) }
            remoteLog("helper", "restart requested by \"\(device)\" (FileVault \(fv ? "on: authrestart" : "off"))")
            if !fv {
                // Without FileVault nothing else checks the password, and the trust files live in the
                // user's folder: require the real account password before restarting.
                guard Self.passwordIsValid(user: user, password: password) else {
                    remoteLog("helper", "restart refused: wrong password")
                    return result(false, String(localized: "Couldn't restart. The password may be wrong."))
                }
                attempts.removeAll()
                queue.asyncAfter(deadline: .now() + 1) { _ = Self.run("/sbin/shutdown", ["-r", "now"], stdin: nil) }
                return result(true, String(localized: "Restarting"))
            }
            let plist: [String: String] = ["Username": user, "Password": password]
            guard let data = try? PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0) else {
                return result(false, "internal error")
            }
            // -delayminutes 0: restart now. fdesetup reads the password from stdin; it is never on a command line.
            let r = Self.run("/usr/bin/fdesetup", ["authrestart", "-inputplist", "-delayminutes", "0"], stdin: data)
            if r.status == 0 {
                attempts.removeAll()
                return result(true, String(localized: "Restarting (skipping FileVault once)"))
            }
            remoteLog("helper", "authrestart failed (exit \(r.status))")
            return result(false, String(localized: "Couldn't restart. The password may be wrong."))
        }
    }

    private func allowAttempt() -> Bool {
        let cutoff = Date().addingTimeInterval(-15 * 60)
        attempts.removeAll { $0 < cutoff }
        guard attempts.count < 5 else { return false }
        attempts.append(Date())
        return true
    }

    static func wakeDisplay() {
        var id: IOPMAssertionID = 0
        IOPMAssertionDeclareUserActivity("Skyhand unlock" as CFString, kIOPMUserActiveLocal, &id)
        if id != 0 { DispatchQueue.global().asyncAfter(deadline: .now() + 5) { IOPMAssertionRelease(id) } }
    }

    @discardableResult
    static func run(_ path: String, _ args: [String], stdin: Data?) -> (status: Int32, output: String) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: path)
        p.arguments = args
        let out = Pipe()
        p.standardOutput = out
        p.standardError = out
        let input = Pipe()
        p.standardInput = input
        do { try p.run() } catch { return (-1, "") }
        if let stdin { input.fileHandleForWriting.write(stdin) }
        try? input.fileHandleForWriting.close()
        let data = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return (p.terminationStatus, String(decoding: data, as: UTF8.self))
    }
}

/// Types text with real key codes (US layout; password fields force an ASCII-capable layout) and the
/// character attached, posted at the HID level so it reaches the lock screen.
enum KeyTyper {
    private static let source = CGEventSource(stateID: .hidSystemState)

    // ASCII → (key code, needs shift) for the US layout.
    private static let map: [Character: (CGKeyCode, Bool)] = {
        var m: [Character: (CGKeyCode, Bool)] = [:]
        let letters: [(Character, CGKeyCode)] = [("a", 0), ("s", 1), ("d", 2), ("f", 3), ("h", 4), ("g", 5), ("z", 6),
            ("x", 7), ("c", 8), ("v", 9), ("b", 11), ("q", 12), ("w", 13), ("e", 14), ("r", 15), ("y", 16), ("t", 17),
            ("o", 31), ("u", 32), ("i", 34), ("p", 35), ("l", 37), ("j", 38), ("k", 40), ("n", 45), ("m", 46)]
        for (c, k) in letters {
            m[c] = (k, false)
            m[Character(c.uppercased())] = (k, true)
        }
        let plain: [(Character, CGKeyCode)] = [("1", 18), ("2", 19), ("3", 20), ("4", 21), ("6", 22), ("5", 23),
            ("=", 24), ("9", 25), ("7", 26), ("-", 27), ("8", 28), ("0", 29), ("]", 30), ("[", 33), ("'", 39),
            (";", 41), ("\\", 42), (",", 43), ("/", 44), (".", 47), ("`", 50), (" ", 49)]
        for (c, k) in plain { m[c] = (k, false) }
        let shifted: [(Character, CGKeyCode)] = [("!", 18), ("@", 19), ("#", 20), ("$", 21), ("^", 22), ("%", 23),
            ("+", 24), ("(", 25), ("&", 26), ("_", 27), ("*", 28), (")", 29), ("}", 30), ("{", 33), ("\"", 39),
            (":", 41), ("|", 42), ("<", 43), ("?", 44), (">", 47), ("~", 50)]
        for (c, k) in shifted { m[c] = (k, true) }
        return m
    }()

    static func type(_ text: String) {
        for ch in text {
            let (code, shift) = map[ch] ?? (0, false)
            if shift { post(56, down: true, flags: .maskShift) }
            let flags: CGEventFlags = shift ? .maskShift : []
            for down in [true, false] {
                guard let e = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: down) else { continue }
                e.flags = flags
                let utf16 = Array(String(ch).utf16)
                e.keyboardSetUnicodeString(stringLength: utf16.count, unicodeString: utf16)
                e.post(tap: .cghidEventTap)
                usleep(12_000)
            }
            if shift { post(56, down: false, flags: []) }
        }
    }

    static func press(_ code: CGKeyCode) {
        post(code, down: true, flags: [])
        post(code, down: false, flags: [])
    }

    private static func post(_ code: CGKeyCode, down: Bool, flags: CGEventFlags) {
        guard let e = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: down) else { return }
        e.flags = flags
        e.post(tap: .cghidEventTap)
        usleep(12_000)
    }
}

import CoreGraphics
import Security
import RemoteProtocol
import Foundation

/// The root unlock helper is not allowed to post key events (macOS keeps it out of Accessibility), but this
/// host runs in the user's session with Accessibility and keeps running while the screen is locked.
/// So for the lock screen the helper hands the password to the host over `<state>/type.sock`, and the
/// host types it. Only root may connect (checked with getpeereid); nothing is logged or written.
enum LockTyper {
    struct Request: Codable { var text: String }
    struct Reply: Codable { var ok: Bool; var error: String? }
    /// The helper asks which devices are paired. Not a kind of Request: an older host must not take it for
    /// text to type.
    struct PairedRequest: Codable { var pairedDevices: Bool }
    struct PairedReply: Codable { var keys: [String]; var protected: Bool }
    /// Host side: the paired keys, and whether other programs are kept out of that list (HostState).
    nonisolated(unsafe) static var pairedDevices: (() -> PairedReply)?

    static func socketPath(_ stateDirectory: URL) -> String {
        stateDirectory.appendingPathComponent("type.sock").path
    }

    // MARK: Host side

    static func serve(stateDirectory: URL) {
        let path = socketPath(stateDirectory)
        unlink(path)
        guard let fd = bindUnix(path) else { return remoteLog("locktyper", "cannot listen") }
        chmod(path, 0o600)
        Thread.detachNewThread {
            while true {
                let c = accept(fd, nil, nil)
                guard c >= 0 else { continue }
                Thread.detachNewThread { handle(c) }
            }
        }
    }

    private static func handle(_ fd: Int32) {
        defer { close(fd) }
        var uid: uid_t = 0, gid: gid_t = 0
        guard getpeereid(fd, &uid, &gid) == 0, uid == 0 else { return }
        var reply = Reply(ok: false, error: "bad request")
        let line = readLine(fd, limit: 4096)
        if let line, (try? JSONDecoder().decode(PairedRequest.self, from: line)) != nil {
            if let paired = pairedDevices?(), var data = try? JSONEncoder().encode(paired) {
                data.append(0x0A)
                data.withUnsafeBytes { _ = write(fd, $0.baseAddress, $0.count) }
            }
            return
        }
        if let line, let req = try? JSONDecoder().decode(Request.self, from: line) {
            if !CGPreflightPostEventAccess() {
                reply = Reply(ok: false, error: String(localized: "Skyhand on the Mac doesn't have Accessibility access yet"))
            } else {
                DispatchQueue.main.sync { PrivacyCurtain.shared.remoteUnlockAt = Date() }
                // Wake the lock screen with a bare Shift tap. (Not Esc: on the lock screen Esc turns the display off.)
                KeyTyper.press(56)
                usleep(700_000)
                // Someone may have unlocked at the Mac meanwhile: never type the password into an app.
                if UnlockHelper.consoleState().locked {
                    KeyTyper.type(req.text)
                    KeyTyper.press(36)        // Return
                    reply = Reply(ok: true, error: nil)
                } else {
                    reply = Reply(ok: false, error: String(localized: "The Mac is already unlocked, so the password wasn't typed"))
                }
            }
        }
        if var data = try? JSONEncoder().encode(reply) {
            data.append(0x0A)
            data.withUnsafeBytes { _ = write(fd, $0.baseAddress, $0.count) }
        }
    }

    // MARK: Helper side (root)

    /// Asks the user's host to type `text`. Returns nil on success, else why not.
    static func typeViaHost(_ text: String, stateDirectory: URL) -> String? {
        let (line, why) = ask(Request(text: text), stateDirectory: stateDirectory, timeout: 10)
        if let why { return why }
        guard let line, let reply = try? JSONDecoder().decode(Reply.self, from: line) else {
            return String(localized: "Skyhand on the Mac isn't responding")
        }
        return reply.ok ? nil : (reply.error ?? String(localized: "Couldn't type the password"))
    }

    /// The host's list of paired keys; nil when it isn't running, is an older one, or keeps its list in a
    /// file any program can write to.
    static func pairedFromHost(stateDirectory: URL) -> [String]? {
        guard let line = ask(PairedRequest(pairedDevices: true), stateDirectory: stateDirectory, timeout: 2).line,
              let reply = try? JSONDecoder().decode(PairedReply.self, from: line), reply.protected else { return nil }
        return reply.keys
    }

    private static func ask(_ request: some Encodable, stateDirectory: URL, timeout: Int) -> (line: Data?, why: String?) {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return (nil, "socket error") }
        defer { close(fd) }
        var tv = timeval(tv_sec: timeout, tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        guard var addr = unixAddress(socketPath(stateDirectory)) else { return (nil, "path too long") }
        let size = socklen_t(MemoryLayout<sockaddr_un>.size)
        let r = withUnsafePointer(to: &addr) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, size) } }
        guard r == 0 else { return (nil, String(localized: "Skyhand isn't open on the Mac")) }
        // The socket lives in a folder the user can write to, so anything running as the user could put
        // its own socket there. Only hand the password to the real Skyhand host: same signer as this helper.
        if let why = verifyPeer(fd) {
            remoteLog("helper", "type.sock: refused: \(why)")
            return (nil, String(localized: "Couldn't verify Skyhand on the Mac"))
        }
        guard var data = try? JSONEncoder().encode(request) else { return (nil, "internal error") }
        data.append(0x0A)
        data.withUnsafeBytes { _ = write(fd, $0.baseAddress, $0.count) }
        data.resetBytes(in: 0..<data.count)
        return (readLine(fd), nil)
    }

    /// nil when the process at the other end of `fd` is signed as com.example.skyhand.mac by the same team
    /// as this helper (checked by audit token, so a recycled PID can't fool it).
    static func verifyPeer(_ fd: Int32) -> String? {
        var token = audit_token_t()
        var len = socklen_t(MemoryLayout<audit_token_t>.size)
        guard getsockopt(fd, SOL_LOCAL, LOCAL_PEERTOKEN, &token, &len) == 0 else { return "no peer token" }
        let tokenData = withUnsafeBytes(of: &token) { Data($0) }
        var code: SecCode?
        guard SecCodeCopyGuestWithAttributes(nil, [kSecGuestAttributeAudit: tokenData] as CFDictionary, [], &code) == errSecSuccess,
              let code else { return "cannot identify peer" }
        let requirementText: String
        if let team = ownTeam() {
            requirementText = "identifier \"com.example.skyhand.mac\" and anchor apple generic and certificate leaf[subject.OU] = \"\(team)\""
        } else if getuid() != 0 {
            return nil   // selftest without root, unsigned build
        } else {
            return "helper is not signed"
        }
        var req: SecRequirement?
        guard SecRequirementCreateWithString(requirementText as CFString, [], &req) == errSecSuccess, let req else {
            return "bad requirement"
        }
        let status = SecCodeCheckValidity(code, [], req)
        guard status == errSecSuccess else { return "peer is not the Skyhand host (\(status))" }
        // A genuine binary is not enough: without the hardened runtime, other code running as the user
        // could start it with injected libraries and speak for it. Require the runtime flag.
        var staticCode: SecStaticCode?
        var info: CFDictionary?
        guard SecCodeCopyStaticCode(code, [], &staticCode) == errSecSuccess, let staticCode,
              SecCodeCopySigningInformation(staticCode, SecCSFlags(rawValue: kSecCSDynamicInformation), &info) == errSecSuccess,
              let flags = (info as? [String: Any])?[kSecCodeInfoFlags as String] as? UInt32 else {
            return "cannot read the peer's signing flags"
        }
        let runtime: UInt32 = 0x10000   // kSecCodeSignatureRuntime
        return flags & runtime != 0 ? nil : "peer is not running with the hardened runtime"
    }

    /// The team this copy is signed by; nil for a development build (ad-hoc or linker signed).
    static func ownTeam() -> String? {
        var me: SecCode?
        guard SecCodeCopySelf([], &me) == errSecSuccess, let me else { return nil }
        var staticCode: SecStaticCode?
        guard SecCodeCopyStaticCode(me, [], &staticCode) == errSecSuccess, let staticCode else { return nil }
        var info: CFDictionary?
        guard SecCodeCopySigningInformation(staticCode, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess,
              let dict = info as? [String: Any] else { return nil }
        return dict[kSecCodeInfoTeamIdentifier as String] as? String
    }

    // MARK: Sockets

    private static func unixAddress(_ path: String) -> sockaddr_un? {
        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let ok = withUnsafeMutableBytes(of: &addr.sun_path) { buf -> Bool in
            let bytes = Array(path.utf8)
            guard bytes.count < buf.count else { return false }
            buf.copyBytes(from: bytes + [0])
            return true
        }
        return ok ? addr : nil
    }

    private static func bindUnix(_ path: String) -> Int32? {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0, var addr = unixAddress(path) else { return nil }
        let size = socklen_t(MemoryLayout<sockaddr_un>.size)
        let bound = withUnsafePointer(to: &addr) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, size) } }
        guard bound == 0, listen(fd, 4) == 0 else { close(fd); return nil }
        return fd
    }
}

/// One line from a socket or pipe, without its newline; nil at the end of the stream.
func readLine(_ fd: Int32, limit: Int = 4 << 20) -> Data? {
    var out = Data()
    var byte: UInt8 = 0
    while out.count < limit {
        let n = read(fd, &byte, 1)
        if n <= 0 { return out.isEmpty ? nil : out }
        if byte == 0x0A { return out }
        out.append(byte)
    }
    return out
}

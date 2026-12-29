import Foundation
import RemoteClient
import RemoteProtocol

struct ViewerOptions {
    var host = "127.0.0.1"
    /// Dial through a Skyhand relay ("host:port") instead of connecting to --host directly (TCP).
    var relay: String?
    var port: UInt16 = RemoteProtocolConstants.defaultPort
    var stateDirectory = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("Skyhand/viewer", isDirectory: true)
    var pairingCode: Data?
    var expectedFingerprint: String?
    /// A folder standing in for iCloud Keychain (SkyhandHost --icloud-dir): pair with the Mac entry in it.
    var iCloudDirectory: URL?
    /// With --icloud-dir: "leave" writes this viewer's "removed that Mac" note, "listed" exits 0 when the
    /// Mac's entry lists this viewer's key. Both exit without connecting.
    var iCloudAction: String?
    var headless = false
    var seconds: Double?
    var dumpPath: String?
    var demoInput = false
    /// Headless: after 1 s, ask the host to switch to this display (tests display switching).
    var switchDisplay: Int?
    /// Headless: print the Mac's running apps/windows and installed app count.
    var listApps = false
    /// Live Preview check: list windows, stream one, go back (the full build also answers a permission question).
    var bridgeTest = false
    /// Connect the way the phone answers a notification: no video, then answer what's waiting.
    var servicesOnly = false
    /// Ask for the Mac's sound and decode it (reports packets and level).
    var audio = false
    var tryDirect = false
    /// Put this file on the Mac's clipboard (as the phone's paste button does), and log clipboard items.
    var clipSend: String?
    /// --secure status|unlock: one request to the unlock helper (port + 1), print the result, exit.
    var secureAction: SecureAction.Kind?
    /// --ocr x,y,w,h (normalized): read the text in that part of the screen, print it, exit.
    var ocrRect: NormRect?
    /// What --bridge-test does, for the usage text.
    static let usageBridge = "Live Preview round trip"
    /// --put <file> uploads to ~/Downloads then --get downloads it back (file transfer test).
    var putFile: String?
    var snapRect: NormRect?
    var watchRect: NormRect?
    var longRect: NormRect?
    var controls: [(MacControl, Double)]?
    var forwardInput = false
    var transport: Transport = .udp
    /// Drop this fraction of incoming UDP packets (to test FEC, recovery and bitrate adaptation).
    var simulatedLoss = 0.0
    var directDeath: TimeInterval?
    var relayLeft = false
    /// Connect like the iPhone's home screen, without the picture: order something, then stay this long.
    var homeLink: TimeInterval?

    var isLocalHost: Bool { ["127.0.0.1", "localhost", "::1"].contains(host) }

    static let usage = """
    SkyhandViewer — test client for SkyhandHost (stands in for the iOS app).

    USAGE: SkyhandViewer [options]

      --host <ip>         Host address (default 127.0.0.1; use the Mac's Tailscale 100.x IP remotely)
      --port <n>          Port (default \(RemoteProtocolConstants.defaultPort))
      --pair <link>       Pair with a host using its skyhand://pair link (sets --host/--port too)
      --pairing-code <c>  Pair using a raw code (scripted tests with SkyhandHost --pairing-code)
      --icloud-dir <path> Pair the way a device on the same Apple Account does, with the Mac entry in
                          this folder (scripted tests with SkyhandHost --icloud-dir)
      --icloud <leave|listed>  With --icloud-dir: leave a "removed this Mac" note / check the entry lists us
      --state-dir <path>  Where this viewer's key and known hosts live
                          (default ~/Library/Application Support/Skyhand/viewer)
      --transport udp|tcp Video + input transport (default udp; tcp as a fallback)
      --relay-left        With --relay: print the free relay time this Mac has left today
      --simulate-direct-death <s> With --relay: lose the direct path s seconds after it opened (testing)
      --simulate-loss <p> Drop this fraction of incoming UDP packets, e.g. 0.03 (testing)
      --headless          No window: decode with VideoToolbox and print stats
      --seconds <n>       Headless: stop after n seconds; exit code 1 if nothing decoded
      --dump <file|->     Headless: write the raw Annex-B stream (play with: ffplay -f hevc <file>)
      --list-apps         Headless: print running apps, their windows, and installed apps
      --bridge-test       Headless: \(usageBridge)
      --secure <status|unlock>  Ask the unlock helper (port+1); unlock reads the password from stdin
      --switch-display <n> Headless: switch to display n after 1 s
      --demo-input        Headless: move the host's mouse in a small circle for 3 s (tests injection)
      --forward-input     Window: start with input forwarding on (toggle with ⌃⌘I)
      -h, --help          Show this help
    """

    static func parse(_ args: [String]) throws -> ViewerOptions {
        var o = ViewerOptions()
        var it = args.dropFirst().makeIterator()
        func value(_ flag: String) throws -> String {
            guard let v = it.next() else { throw ViewerError("\(flag) needs a value") }
            return v
        }
        while let arg = it.next() {
            switch arg {
            case "--host": o.host = try value(arg)
            case "--relay": o.relay = try value(arg)
            case "--port":
                guard let p = UInt16(try value(arg)) else { throw ViewerError("bad --port") }
                o.port = p
            case "--pair":
                guard let invite = PairingInvite(string: try value(arg)) else { throw ViewerError("bad --pair link") }
                o.host = invite.addresses[0]
                o.port = invite.port
                o.pairingCode = invite.code
                o.expectedFingerprint = invite.hostFingerprint
            case "--pairing-code":
                guard let c = Base64URL.decode(try value(arg)), c.count == PairingConstants.codeLength else {
                    throw ViewerError("bad --pairing-code")
                }
                o.pairingCode = c
            case "--icloud-dir": o.iCloudDirectory = URL(fileURLWithPath: (try value(arg) as NSString).expandingTildeInPath)
            case "--icloud":
                let a = try value(arg)
                guard ["leave", "listed"].contains(a) else { throw ViewerError("bad --icloud (leave or listed)") }
                o.iCloudAction = a
            case "--state-dir": o.stateDirectory = URL(fileURLWithPath: (try value(arg) as NSString).expandingTildeInPath)
            case "--transport":
                guard let t = Transport(rawValue: try value(arg).lowercased()) else { throw ViewerError("bad --transport") }
                o.transport = t
            case "--relay-left": o.relayLeft = true
            case "--home-link": o.homeLink = Double(try value(arg))
            case "--simulate-direct-death": o.directDeath = Double(try value(arg))
            case "--simulate-loss":
                guard let p = Double(try value(arg)), (0..<1).contains(p) else { throw ViewerError("bad --simulate-loss") }
                o.simulatedLoss = p
            case "--headless": o.headless = true
            case "--audio": o.audio = true
            case "--try-direct": o.tryDirect = true
            case "--clip-send": o.clipSend = try value(arg)
            case "--seconds":
                guard let s = Double(try value(arg)), s > 0 else { throw ViewerError("bad --seconds") }
                o.seconds = s
            case "--dump": o.dumpPath = try value(arg)
            case "--demo-input": o.demoInput = true
            case "--list-apps": o.listApps = true
            case "--bridge-test": o.bridgeTest = true; o.headless = true
            case "--services-only": o.servicesOnly = true; o.bridgeTest = true; o.headless = true
            case "--secure":
                guard let k = SecureAction.Kind(rawValue: try value(arg)), k != .authRestart else {
                    throw ViewerError("--secure takes status or unlock")
                }
                o.secureAction = k
            case "--ocr":
                let v = try value(arg).split(separator: ",").compactMap { Double($0) }
                guard v.count == 4 else { throw ViewerError("--ocr x,y,w,h (0…1)") }
                o.ocrRect = NormRect(x: v[0], y: v[1], width: v[2], height: v[3])
            case "--put": o.putFile = try value(arg)
            case "--control":
                // e.g. brightness=0,volume=0.3 ; "--control state" just reads
                let v = try value(arg)
                o.controls = v == "state" ? [] : try v.split(separator: ",").map { kv in
                    let p = kv.split(separator: "=")
                    guard p.count == 2, let c = MacControl(rawValue: String(p[0])), let d = Double(p[1]) else {
                        throw ViewerError("--control name=value[,…] (brightness, keyboard, volume, muted)")
                    }
                    return (c, d)
                }
            case "--snap", "--watch", "--long":
                let v = try value(arg).split(separator: ",").compactMap { Double($0) }
                guard v.count == 4 else { throw ViewerError("\(arg) x,y,w,h (0…1)") }
                let r = NormRect(x: v[0], y: v[1], width: v[2], height: v[3])
                if arg == "--snap" { o.snapRect = r } else if arg == "--long" { o.longRect = r } else { o.watchRect = r }
            case "--switch-display":
                guard let d = Int(try value(arg)), d >= 0 else { throw ViewerError("bad --switch-display") }
                o.switchDisplay = d
            case "--forward-input": o.forwardInput = true
            case "-h", "--help":
                print(usage)
                exit(0)
            default:
                throw ViewerError("unknown option \(arg)")
            }
        }
        if o.dumpPath != nil || o.demoInput || o.seconds != nil { o.headless = true }
        return o
    }
}

struct ViewerError: Error, CustomStringConvertible {
    let description: String
    init(_ d: String) { description = d }
}

/// The viewer's own key and the host keys it has paired with (files, mode 0600).
struct ViewerKeys {
    let identity: DeviceIdentity
    private let knownHostsURL: URL
    private var knownHosts: [String: String]

    init(directory: URL) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        let keyURL = directory.appendingPathComponent("device-key")
        if let raw = try? Data(contentsOf: keyURL) {
            identity = try DeviceIdentity(rawRepresentation: raw)
        } else {
            identity = DeviceIdentity.generate()
            FileManager.default.createFile(atPath: keyURL.path, contents: identity.rawRepresentation,
                                           attributes: [.posixPermissions: 0o600])
        }
        knownHostsURL = directory.appendingPathComponent("known-hosts.json")
        knownHosts = (try? JSONDecoder().decode([String: String].self, from: Data(contentsOf: knownHostsURL))) ?? [:]
    }

    func hostKey(for endpoint: String) -> Data? { knownHosts[endpoint].flatMap(Base64URL.decode) }

    mutating func remember(_ key: Data, for endpoint: String) {
        knownHosts[endpoint] = Base64URL.encode(key)
        if let data = try? JSONEncoder().encode(knownHosts) { try? data.write(to: knownHostsURL, options: .atomic) }
    }
}

extension ViewerOptions {
    /// Reads the Mac's entry from the stand-in folder. With an action, does it and exits; otherwise sets
    /// the pairing code and fingerprint from the entry, the way the iPhone app does.
    mutating func applyICloud() throws {
        guard let dir = iCloudDirectory else { return }
        let pairing = ICloudPairing(store: ICloudFolderStore(directory: dir))
        guard let record = try pairing.macRecords().first, let invite = record.invite else {
            throw ViewerError("no Mac entry in \(dir.path)")
        }
        let keys = try ViewerKeys(directory: stateDirectory)
        switch iCloudAction {
        case "leave":
            try pairing.leave(ICloudLeftNote(hostID: record.id, device: keys.identity.fingerprint, name: "SkyhandViewer"))
            print("left a note for \(record.name)")
            exit(0)
        case "listed":
            let listed = record.devices.contains(keys.identity.fingerprint)
            print(listed ? "listed in \(record.name)'s entry (rev \(record.rev))" : "not listed in \(record.name)'s entry (rev \(record.rev))")
            exit(listed ? 0 : 1)
        default:
            // Listed in the entry (the Mac allowed this key before): connect as a paired device.
            if !record.devices.contains(keys.identity.fingerprint) {
                pairingCode = invite.code
                expectedFingerprint = invite.hostFingerprint
            }
        }
    }

    var endpoint: String { "\(host):\(port)" }

    func clientConfig(keys: ViewerKeys) -> StreamClientConfig {
        var c = StreamClientConfig(host: host, port: port, identity: keys.identity, pinnedHostKey: keys.hostKey(for: endpoint),
                                   pairingCode: pairingCode, expectedHostFingerprint: expectedFingerprint,
                                   transport: transport,
                                   clientName: "SkyhandViewer@\(Host.current().localizedName ?? "mac")",
                                   simulatedLoss: simulatedLoss)
        c.servicesOnly = servicesOnly
        c.simulatedDirectDeath = directDeath
        return c
    }

    /// --relay: "host:port" as the build's own, "host:port#key" as somebody's own.
    var relayServer: RelayServer? { relay.flatMap(RelayServer.init(option:)) }

    /// Same as `config`, but reached through the relay: the pinned key still comes from --host/--port.
    func relayedConfig(_ keys: ViewerKeys) -> StreamClientConfig {
        var c = clientConfig(keys: keys)
        guard let server = relayServer, let key = c.pinnedHostKey else { return c }
        c.host = server.host
        c.port = server.port
        c.relayTrust = server.trust
        c.relayHostID = SkyhandRelay.hostID(publicKey: key)
        return c
    }

    /// Creates the client, remembering the host key when this run pairs.
    func makeClient() throws -> StreamClient {
        var keys = try ViewerKeys(directory: stateDirectory)
        if pairingCode == nil, keys.hostKey(for: endpoint) == nil {
            throw ViewerError("not paired with \(endpoint) yet — run SkyhandHost --pair (or use its menu bar QR) "
                              + "and pass the link with --pair <link>")
        }
        let client = StreamClient(config: relay == nil ? clientConfig(keys: keys) : relayedConfig(keys))
        let endpoint = self.endpoint
        client.onAuthenticated = { result in
            if result.paired {
                keys.remember(result.hostKey, for: endpoint)
                remoteLog("viewer", "paired with \"\(result.hostName)\" — saved its key for \(endpoint)")
            }
        }
        return client
    }

    func runSecure(_ kind: SecureAction.Kind) -> Never {
        do {
            let keys = try ViewerKeys(directory: stateDirectory)
            guard let hostKey = keys.hostKey(for: endpoint) else { throw ViewerError("not paired with \(endpoint)") }
            var password: String?
            if kind == .unlock { password = readLine(strippingNewline: true) }
            let action = SecureAction(kind: kind, password: password)
            let sem = DispatchSemaphore(value: 0)
            nonisolated(unsafe) var outcome: Result<SecureResult, Error> = .failure(ViewerError("no answer"))
            let (h, p, id) = (host, port, keys.identity)
            Task {
                do {
                    outcome = .success(try await UnlockClient().send(action, host: h, hostPort: p, identity: id,
                                                                    pinnedHostKey: hostKey, clientName: "SkyhandViewer"))
                } catch { outcome = .failure(error) }
                sem.signal()
            }
            sem.wait()
            let r = try outcome.get()
            print("secure \(kind.rawValue): ok=\(r.ok) message=\(r.message) consoleUser=\(r.consoleUser ?? "-") fileVault=\(r.fileVault.map { "\($0)" } ?? "-")")
            exit(r.ok ? 0 : 1)
        } catch {
            print("secure \(kind.rawValue) failed: \(error)")
            exit(1)
        }
    }
}

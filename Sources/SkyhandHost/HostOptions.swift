import Foundation
import RemoteProtocol

struct HostOptions {
    var port: UInt16 = RemoteProtocolConstants.defaultPort
    var bindAddress: String?
    /// Skyhand relay "host:port"; also read from <state dir>/relay. "off" disables it.
    var relay: String?
    var fps = 60
    var bitrateMbps = 15.0
    var minBitrateMbps = 2.0
    var adaptiveBitrate = true
    var fecGroupSize = UDPConstants.defaultFECGroupSize
    var codec: VideoCodec = .hevc
    var stateDirectory: URL?
    /// Fixed pairing code for scripted tests (base64url, 16 bytes); valid for the whole run.
    var pairingCode: Data?
    /// Print a one-time pairing link on start.
    var printPairing = false
    /// Scripted tests: a folder that stands in for iCloud Keychain (ICloudFolderStore).
    var iCloudDirectory: URL?
    /// Scripted tests: answer "allow this device?" without a person (true = allow, false = don't).
    var iCloudApprove: Bool?
    /// Run as a menu bar app (set by the LaunchAgent and when started from Skyhand.app).
    var menuBar = false
    var preventSleep = true
    var installAgent = false
    /// --notify: post a notification to the phone through the running host, then exit.
    var notifyTitle: String?
    var notifyBody = ""
    var notifySource: String?
    var uninstallAgent = false
    /// --unlock-helper: run as the root unlock helper (LaunchDaemon) instead of the host.
    var unlockHelper = false
    var displayIndex = 0
    var scale = 1.0
    /// The usage lines of options this build does not have.
    static let usageSetup = "", usageAgents = ""
    var testPattern = false
    var testPatternSize = (width: 1280, height: 720)
    var checkPermissionsOnly = false
    var listDisplays = false

    static let usage = """
    SkyhandHost — stream this Mac's screen (HEVC/H.264, hardware) and accept remote input.

    USAGE: SkyhandHost [options]

      --port <n>            TCP control + UDP media port (default \(RemoteProtocolConstants.defaultPort))
      --bind <ip>           Listen only on this address, e.g. your Tailscale 100.x IP (default: all)
      --notify <title>      Send a notification to the paired phone via the running host (or queue it
                            until the phone connects), then exit. With --body <text>, --source <name>
      --pair                Print a one-time pairing link (valid 10 min) for a new device
      --menubar             Run with a menu bar icon (pairing QR, status, paired devices)
      --allow-sleep         Don't keep the Mac awake (default: no idle sleep while the host runs)
    \(usageSetup)  --install-agent       Start Skyhand.app at login and restart it if it crashes, then exit
      --uninstall-agent     Remove that login agent and exit
      --state-dir <path>    Where the host key and paired devices live
                            (default ~/Library/Application Support/Skyhand)
      --pairing-code <b64>  Accept this fixed pairing code for the whole run (scripted tests only)
      --icloud-dir <path>   Use this folder in place of iCloud Keychain (scripted tests only)
      --icloud-approve allow|deny
                            Answer "allow this device?" without asking (scripted tests only)
    \(usageAgents)  --fps <n>             Capture/encode frame rate (default 60)
      --bitrate <mbps>      Starting/maximum bitrate in Mbit/s (default 15)
      --min-bitrate <mbps>  Floor for adaptive bitrate over UDP (default 2)
      --no-adapt            Keep the bitrate fixed (no adaptation to loss/RTT)
      --fec <n>             UDP: one parity packet per n data packets, 0 = off (default \(UDPConstants.defaultFECGroupSize))
      --codec hevc|h264     Video codec (default hevc)
      --display <index>     Which display to capture (default 0, see --list-displays)
      --scale <0.25-1>      Downscale factor for the captured resolution (default 1 = native pixels)
      --test-pattern        Stream a synthetic pattern instead of the screen (no permissions needed)
      --list-displays       Print displays and exit
      --check-permissions   Report/request Screen Recording + Accessibility and exit
      -h, --help            Show this help
    """

    static func parse(_ args: [String]) throws -> HostOptions {
        var o = HostOptions()
        var it = args.dropFirst().makeIterator()
        func value(_ flag: String) throws -> String {
            guard let v = it.next() else { throw OptionError("\(flag) needs a value") }
            return v
        }
        while let arg = it.next() {
            switch arg {
            case "--port":
                guard let p = UInt16(try value(arg)) else { throw OptionError("bad --port") }
                o.port = p
            case "--bind": o.bindAddress = try value(arg)
            case "--relay": o.relay = try value(arg)
            case "--notify": o.notifyTitle = try value(arg)
            case "--body": o.notifyBody = try value(arg)
            case "--source": o.notifySource = try value(arg)
            case "--pair": o.printPairing = true
            case "--unlock-helper": o.unlockHelper = true
            case "--menubar": o.menuBar = true
            case "--allow-sleep": o.preventSleep = false
            case "--install-agent": o.installAgent = true
            case "--uninstall-agent": o.uninstallAgent = true
            case "--state-dir": o.stateDirectory = URL(fileURLWithPath: (try value(arg) as NSString).expandingTildeInPath)
            case "--pairing-code":
                guard let c = Base64URL.decode(try value(arg)), c.count == PairingConstants.codeLength else {
                    throw OptionError("bad --pairing-code (base64url of 16 bytes)")
                }
                o.pairingCode = c
            case "--icloud-dir": o.iCloudDirectory = URL(fileURLWithPath: (try value(arg) as NSString).expandingTildeInPath)
            case "--icloud-approve":
                switch try value(arg) {
                case "allow": o.iCloudApprove = true
                case "deny": o.iCloudApprove = false
                default: throw OptionError("bad --icloud-approve (allow or deny)")
                }
            case "--fps":
                guard let f = Int(try value(arg)), (1...240).contains(f) else { throw OptionError("bad --fps") }
                o.fps = f
            case "--bitrate":
                guard let b = Double(try value(arg)), b > 0.1, b <= 500 else { throw OptionError("bad --bitrate") }
                o.bitrateMbps = b
            case "--min-bitrate":
                guard let b = Double(try value(arg)), b > 0.1 else { throw OptionError("bad --min-bitrate") }
                o.minBitrateMbps = b
            case "--no-adapt": o.adaptiveBitrate = false
            case "--fec":
                guard let n = Int(try value(arg)), (0...64).contains(n) else { throw OptionError("bad --fec (0-64)") }
                o.fecGroupSize = n
            case "--codec":
                guard let c = VideoCodec(rawValue: try value(arg).lowercased()) else { throw OptionError("bad --codec") }
                o.codec = c
            case "--display":
                guard let d = Int(try value(arg)), d >= 0 else { throw OptionError("bad --display") }
                o.displayIndex = d
            case "--scale":
                guard let s = Double(try value(arg)), s >= 0.25, s <= 1 else { throw OptionError("bad --scale") }
                o.scale = s
            case "--test-pattern": o.testPattern = true
            case "--list-displays": o.listDisplays = true
            case "--check-permissions": o.checkPermissionsOnly = true
            case "-h", "--help":
                print(usage)
                exit(0)
            default:
                throw OptionError("unknown option \(arg)")
            }
        }
        o.minBitrateMbps = min(o.minBitrateMbps, o.bitrateMbps)
        // Double-clicking Skyhand.app passes no arguments: behave as the menu bar app.
        if args.count == 1, Bundle.main.bundleURL.pathExtension == "app" { o.menuBar = true }
        return o
    }
}

struct OptionError: Error, CustomStringConvertible {
    let description: String
    init(_ d: String) { description = d }
}

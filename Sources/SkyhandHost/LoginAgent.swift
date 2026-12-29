import Foundation
import RemoteProtocol

/// ~/Library/LaunchAgents/com.example.skyhand.mac.plist: starts the host at login and restarts it
/// if it crashes or the watchdog kills it. Choosing "Quit" in the menu exits cleanly (status 0),
/// which launchd leaves alone until the next login.
enum LoginAgent {
    static let label = "com.example.skyhand.mac"
    /// The agent's name before the rename. Installing the current one takes it out, so only one starts.
    static let oldLabel = "local.macremote.host"
    static var oldPlistURL: URL {
        home.appendingPathComponent("Library/LaunchAgents/\(oldLabel).plist")
    }

    // What the tests replace, so that they never touch this Mac's own login agent.
    nonisolated(unsafe) static var home = FileManager.default.homeDirectoryForCurrentUser
    /// The launchd job this process is, if it is one.
    nonisolated(unsafe) static var job = ProcessInfo.processInfo.environment["XPC_SERVICE_NAME"]
    nonisolated(unsafe) static var executable = { bundledExecutable }
    nonisolated(unsafe) static var runLaunchctl: ([String]) -> (status: Int32, output: String) = systemLaunchctl

    static var plistURL: URL {
        home.appendingPathComponent("Library/LaunchAgents/\(label).plist")
    }

    static var logURL: URL {
        home.appendingPathComponent("Library/Logs/Skyhand/host.log")
    }

    static var isInstalled: Bool { FileManager.default.fileExists(atPath: plistURL.path) }

    /// The installed agent still starts an older copy (MacRemoteHost.app before the rename): point it here.
    /// The plist is rewritten only; launchd reads it at the next start, so this process keeps running.
    static func followMove() {
        guard isInstalled, let exe = bundledExecutable,
              let data = try? Data(contentsOf: plistURL),
              var plist = (try? PropertyListSerialization.propertyList(from: data, format: nil)) as? [String: Any],
              var args = plist["ProgramArguments"] as? [String], let first = args.first, first != exe else { return }
        args[0] = exe
        plist["ProgramArguments"] = args
        if let out = try? PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0) {
            try? out.write(to: plistURL, options: .atomic)
        }
    }

    /// The executable inside Skyhand.app, when running from the bundle.
    static var bundledExecutable: String? {
        guard Bundle.main.bundleURL.pathExtension == "app" else { return nil }
        return Bundle.main.executablePath
    }

    enum AgentError: Error, CustomStringConvertible {
        case notInBundle
        case launchctl(String)
        var description: String {
            switch self {
            case .notInBundle:
                return "run this from Skyhand.app (scripts/make-app.sh installs it in ~/Applications) so the "
                    + "login agent and macOS permissions belong to the app, not to a terminal"
            case .launchctl(let m): return "launchctl: \(m)"
            }
        }
    }

    /// Sets Skyhand to open at login. True when launchd has started a copy of its own for it, so that this
    /// process should step aside.
    ///
    /// A process must never boot out the job it is itself: launchd ends it there and then, before the next
    /// line runs, and nothing starts again. When this process already is the job (under today's name or the
    /// old one), it stays as it is for this session, and the file written here takes over at the next login.
    @discardableResult
    static func install(extraArguments: [String] = []) throws -> Bool {
        guard let exe = executable() else { throw AgentError.notInBundle }
        try FileManager.default.createDirectory(at: plistURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: logURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        let plist: [String: Any] = [
            "Label": label,
            "ProgramArguments": [exe, "--menubar"] + extraArguments,
            "RunAtLoad": true,
            "KeepAlive": ["SuccessfulExit": false],
            "ThrottleInterval": 5,
            "ProcessType": "Interactive",
            "LimitLoadToSessionType": "Aqua",
            "StandardOutPath": logURL.path,
            "StandardErrorPath": logURL.path,
        ]
        let data = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
        try data.write(to: plistURL, options: .atomic)
        if isSupervised {
            try? FileManager.default.removeItem(at: oldPlistURL)
            return false
        }
        // Load it for the current session too (it would otherwise only start at next login).
        _ = launchctl(["bootout", "gui/\(getuid())/\(label)"])
        _ = launchctl(["bootout", "gui/\(getuid())/\(oldLabel)"])
        try? FileManager.default.removeItem(at: oldPlistURL)
        let r = launchctl(["bootstrap", "gui/\(getuid())", plistURL.path])
        if r.status != 0 && !r.output.contains("already") {
            throw AgentError.launchctl(r.output.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        return true
    }

    /// Skyhand no longer opens at login. The job itself keeps running until it quits or the user logs out;
    /// from any other process (`--uninstall-agent`) the running job is ended too.
    static func uninstall() {
        try? FileManager.default.removeItem(at: plistURL)
        guard !isSupervised else { return }
        _ = launchctl(["bootout", "gui/\(getuid())/\(label)"])
    }

    /// Whether this process was started by the login agent.
    static var isRunningUnderAgent: Bool {
        job == label
    }

    /// The same, under today's name or the one before the rename.
    static var isSupervised: Bool { job == label || job == oldLabel }

    /// One menu bar copy, and the supervised one. Called first thing by a copy that is about to become
    /// the menu bar app.
    ///
    /// After an update Sparkle reopens the app through LaunchServices, like a double-click. That copy
    /// is not the login agent's: launchd would not restart it after a crash or a watchdog exit, and at
    /// the next login the agent would start a second one beside it. Having Sparkle not reopen the app
    /// and exiting with a failure so that launchd restarts it is no answer either: launchd restarts at
    /// once, before the installer has replaced the bundle, and the old version would come back.
    ///
    /// So when the login agent is set up for this very copy and this process is not the agent's, the
    /// agent is asked to start (`kickstart`: starts the job, does nothing when it already runs) and this
    /// process leaves before it has opened a port or put an icon in the menu bar. The same covers a
    /// double-click on Skyhand.app while the agent's copy is running.
    ///
    /// It returns, and this process carries on as the app, when there is no agent, when the agent is for
    /// another copy, or when launchd would not start it: an unsupervised Skyhand is better than none.
    static func handOverIfNeeded() {
        guard !isRunningUnderAgent, isInstalled, let exe = bundledExecutable,
              let data = try? Data(contentsOf: plistURL),
              let plist = (try? PropertyListSerialization.propertyList(from: data, format: nil)) as? [String: Any],
              let first = (plist["ProgramArguments"] as? [String])?.first,
              URL(fileURLWithPath: first).resolvingSymlinksInPath().path == URL(fileURLWithPath: exe).resolvingSymlinksInPath().path
        else { return }
        // Still running under the old name for this session (see install): that copy is the one.
        if agentIsRunning(oldLabel) { exit(0) }
        let target = "gui/\(getuid())/\(label)"
        var r = launchctl(["kickstart", target])
        if r.status != 0 {
            // The job is not loaded in this login session (somebody booted it out): load it. RunAtLoad starts it.
            r = launchctl(["bootstrap", "gui/\(getuid())", plistURL.path])
        }
        guard r.status == 0 else {
            remoteLog("host", "the login agent would not start (\(r.output.trimmingCharacters(in: .whitespacesAndNewlines))); running without it")
            return
        }
        // Leave only once launchd really has a process for the job.
        for _ in 0..<40 {
            if agentIsRunning(label) { exit(0) }
            usleep(250_000)
        }
        remoteLog("host", "the login agent did not start within 10 s; running without it")
    }

    /// Whether launchd has a live process for the login agent's job.
    static func agentIsRunning(_ label: String) -> Bool {
        let r = launchctl(["print", "gui/\(getuid())/\(label)"])
        guard r.status == 0 else { return false }
        return r.output.split(separator: "\n").contains { line in
            let t = line.trimmingCharacters(in: .whitespaces)
            return t.hasPrefix("pid = ") && (Int32(t.dropFirst(6)) ?? 0) > 0
        }
    }

    @discardableResult
    static func launchctl(_ args: [String]) -> (status: Int32, output: String) { runLaunchctl(args) }

    private static func systemLaunchctl(_ args: [String]) -> (status: Int32, output: String) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/launchctl")
        p.arguments = args
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = pipe
        do { try p.run() } catch { return (-1, "\(error)") }
        p.waitUntilExit()
        let out = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        return (p.terminationStatus, out)
    }

    /// Keeps the log from growing without bound: one rotation at 5 MB.
    static func rotateLogIfNeeded() {
        let fm = FileManager.default
        guard let size = (try? fm.attributesOfItem(atPath: logURL.path))?[.size] as? Int, size > 5_000_000 else { return }
        let old = logURL.appendingPathExtension("1")
        try? fm.removeItem(at: old)
        try? fm.copyItem(at: logURL, to: old)
        // Truncate in place: launchd keeps the file open for stdout/stderr.
        if let h = try? FileHandle(forWritingTo: logURL) { try? h.truncate(atOffset: 0); try? h.close() }
    }
}

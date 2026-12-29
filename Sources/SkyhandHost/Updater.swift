import AppKit
import RemoteProtocol

// Updates for the Mac app, with Sparkle 2: a daily look at the signed feed (`SUFeedURL`), Sparkle's own
// window with the release notes, download, signature check (`SUPublicEDKey`), install and reopen.
//
// Sparkle is not a dependency of this package (the iPhone project uses the package too, and would
// download it with every build). scripts/make-app.sh fetches the framework (scripts/sparkle-fetch.sh)
// and points a release build at it; only then can this file see it, and only then is the real
// `AppUpdater` compiled. Every other build (`swift build`, `swift test`, the copy installed from
// source) gets the stand-in at the end of the file, which never updates anything. The rest of the app
// uses `AppUpdater` the same way in both cases.
#if canImport(Sparkle)
import Sparkle

/// Only a downloaded build updates itself. scripts/make-app.sh writes the feed address and the public
/// key into Info.plist for a release (and for `--build-only`), never for the copy it installs from
/// source: that one would otherwise be offered every release as an "update".
///
/// Sparkle.framework is linked weakly (scripts/make-app.sh), because the same binary also runs where
/// the framework is not beside it (the root unlock helper is a lone copy of it). Nothing here may touch
/// a Sparkle class before `frameworkVersion` says the framework is loaded.
///
/// Reopening after an install: Sparkle quits this app (a clean exit, so the login agent leaves it
/// alone), replaces the bundle and opens the new copy through LaunchServices. That copy is not the login
/// agent's, so it hands over to the agent first thing and steps aside: see
/// `LoginAgent.handOverIfNeeded()`. One copy runs afterwards, and it is the supervised one.
@MainActor
final class AppUpdater: NSObject, SPUUpdaterDelegate, SPUStandardUserDriverDelegate {
    /// The version of the Sparkle.framework that is loaded into this process, or nil when there is none.
    nonisolated static var frameworkVersion: String? {
        guard let cls = NSClassFromString("SPUStandardUpdaterController") else { return nil }
        return Bundle(for: cls).object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?"
    }

    /// Where this build looks for updates; nil for a build that has no feed or no key (built from source).
    nonisolated static var feedURL: URL? {
        guard Bundle.main.bundleURL.pathExtension == "app",
              let feed = Bundle.main.object(forInfoDictionaryKey: "SUFeedURL") as? String, !feed.isEmpty,
              let key = Bundle.main.object(forInfoDictionaryKey: "SUPublicEDKey") as? String, !key.isEmpty else { return nil }
        return URL(string: feed)
    }

    /// `--updater-check`: what scripts/make-app.sh asks the freshly signed app, to know that the
    /// framework inside it loads under the hardened runtime. Exit status 1 when it does not.
    nonisolated static func printCheck() -> Never {
        guard let version = frameworkVersion else {
            print("Sparkle: not loaded (no Sparkle.framework beside this binary, or macOS refused its signature)")
            exit(1)
        }
        print("Sparkle: \(version)")
        let info = Bundle.main.infoDictionary ?? [:]
        print("version: \(info["CFBundleShortVersionString"] ?? "?") (\(info["CFBundleVersion"] ?? "?"))")
        if let feed = feedURL {
            print("updates: on")
            print("feed: \(feed.absoluteString)")
            print("automatic checks by default: \((info["SUEnableAutomaticChecks"] as? Bool) == true ? "on" : "off")")
        } else {
            print("updates: off (this build has no feed address or no public key)")
        }
        exit(0)
    }

    /// Sparkle's updater with its standard windows. It keeps its delegates (this object) weakly.
    private var controller: SPUStandardUpdaterController!
    /// A newer version that a scheduled check found and nobody has looked at yet: the menu offers it.
    private(set) var pendingVersion: String?

    /// Starts Sparkle (it schedules its own checks). Nil when this build does not update itself.
    static func start() -> AppUpdater? {
        guard feedURL != nil else { return nil }
        guard frameworkVersion != nil else {
            remoteLog("update", "Sparkle.framework is missing from the app: no updates")
            return nil
        }
        return AppUpdater()
    }

    private override init() {
        super.init()
        controller = SPUStandardUpdaterController(startingUpdater: true, updaterDelegate: self, userDriverDelegate: self)
        remoteLog("update", "Sparkle \(Self.frameworkVersion ?? "?"), automatic checks \(automaticChecks ? "on" : "off")")
    }

    /// Shows Sparkle's window: the update with its release notes, or "you're up to date".
    func checkForUpdates() {
        // A menu bar app is not the active app when its menu closes; Sparkle's window would open behind.
        NSApp.activate(ignoringOtherApps: true)
        controller.checkForUpdates(nil)
    }

    /// The person's choice, kept by Sparkle in the app's defaults (on until they turn it off).
    var automaticChecks: Bool {
        get { controller.updater.automaticallyChecksForUpdates }
        set { controller.updater.automaticallyChecksForUpdates = newValue }
    }

    // MARK: SPUStandardUserDriverDelegate (Sparkle calls these on the main thread)

    // A menu bar app has no Dock icon, so the window of a scheduled check may open behind other windows
    // and never be seen. Saying "yes" here tells Sparkle that the app shows the news itself: the menu
    // gets an "Update to Skyhand x…" line until somebody has looked.
    nonisolated var supportsGentleScheduledUpdateReminders: Bool { true }

    nonisolated func standardUserDriverWillHandleShowingUpdate(_ handleShowingUpdate: Bool, forUpdate update: SUAppcastItem,
                                                               state: SPUUserUpdateState) {
        guard !state.userInitiated else { return }
        let version = update.displayVersionString
        remoteLog("update", "version \(version) is available")
        MainActor.assumeIsolated { pendingVersion = version }
    }

    nonisolated func standardUserDriverDidReceiveUserAttention(forUpdate update: SUAppcastItem) {
        MainActor.assumeIsolated { pendingVersion = nil }
    }

    nonisolated func standardUserDriverWillFinishUpdateSession() {
        MainActor.assumeIsolated { pendingVersion = nil }
    }

    // MARK: SPUUpdaterDelegate

    func updater(_ updater: SPUUpdater, willInstallUpdate item: SUAppcastItem) {
        remoteLog("update", "installing version \(item.displayVersionString) (\(item.versionString))")
    }

    func updaterWillRelaunchApplication(_ updater: SPUUpdater) {
        remoteLog("update", "closing for the update; Skyhand reopens when it is installed")
    }

    func updater(_ updater: SPUUpdater, didAbortWithError error: Error) {
        let e = error as NSError
        // "No update found" is not worth a line in the log every day.
        guard !(e.domain == SUSparkleErrorDomain && e.code == Int(SUError.noUpdateError.rawValue)) else { return }
        remoteLog("update", "stopped: \(e.localizedDescription)")
    }
}

#else

/// The stand-in for a build made without Sparkle: there is no updater, and the menu and Settings show
/// none. `--updater-check` fails, so scripts/make-app.sh cannot take such a build for a release that
/// updates itself.
@MainActor
final class AppUpdater {
    nonisolated static var frameworkVersion: String? { nil }
    nonisolated static var feedURL: URL? { nil }

    nonisolated static func printCheck() -> Never {
        print("Sparkle: not built in (this build was made without the updater; scripts/make-app.sh adds it to a release)")
        print("updates: off")
        exit(1)
    }

    static func start() -> AppUpdater? { nil }
    private init() {}

    var pendingVersion: String? { nil }
    func checkForUpdates() {}
    var automaticChecks: Bool {
        get { false }
        set { }
    }
}

#endif

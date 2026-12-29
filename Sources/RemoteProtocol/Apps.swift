import Foundation

// What's open on the Mac, and actions on apps/windows (control channel, JSON).

public struct WindowInfo: Codable, Sendable, Equatable, Hashable {
    /// Position in the app's window list when the list was made (used with the title to find it again).
    public var index: Int
    public var title: String
    public var minimized: Bool

    public init(index: Int, title: String, minimized: Bool) {
        self.index = index
        self.title = title
        self.minimized = minimized
    }
}

public struct RunningAppInfo: Codable, Sendable, Equatable, Hashable {
    public var pid: Int32
    public var name: String
    public var bundleID: String?
    public var isActive: Bool
    public var isHidden: Bool
    public var windows: [WindowInfo]
    /// 64×64 PNG.
    public var icon: Data?

    public init(pid: Int32, name: String, bundleID: String?, isActive: Bool, isHidden: Bool,
                windows: [WindowInfo], icon: Data?) {
        self.pid = pid
        self.name = name
        self.bundleID = bundleID
        self.isActive = isActive
        self.isHidden = isHidden
        self.windows = windows
        self.icon = icon
    }
}

public struct InstalledAppInfo: Codable, Sendable, Equatable, Hashable {
    public var name: String
    public var path: String
    public var bundleID: String?
    public var icon: Data?
    /// When it was last opened (seconds since 1970) and how often, from Spotlight; nil if unknown.
    public var lastUsed: Double?
    public var useCount: Int?

    public init(name: String, path: String, bundleID: String?, icon: Data?, lastUsed: Double? = nil, useCount: Int? = nil) {
        self.name = name
        self.path = path
        self.bundleID = bundleID
        self.icon = icon
        self.lastUsed = lastUsed
        self.useCount = useCount
    }
}

public struct AppList: Codable, Sendable, Equatable {
    public var running: [RunningAppInfo]
    /// Sent only when asked for (the list is large and rarely changes).
    public var installed: [InstalledAppInfo]?
    /// False when the host lacks Accessibility: window titles and window switching are unavailable.
    public var canListWindows: Bool

    public init(running: [RunningAppInfo], installed: [InstalledAppInfo]?, canListWindows: Bool) {
        self.running = running
        self.installed = installed
        self.canListWindows = canListWindows
    }
}

public struct AppListRequest: Codable, Sendable, Equatable {
    public var includeInstalled: Bool
    public init(includeInstalled: Bool) { self.includeInstalled = includeInstalled }
}

public enum AppAction: Codable, Sendable, Equatable {
    /// Bring an app to the front (unhides it).
    case activate(pid: Int32)
    /// Raise one window (unminimizes it) and bring its app to the front.
    case focusWindow(pid: Int32, index: Int, title: String)
    /// Open an installed app (must be one from the host's own installed list).
    case launch(path: String)
}

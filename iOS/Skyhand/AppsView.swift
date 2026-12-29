import RemoteProtocol
import SwiftUI
import UIKit

/// What's open on the Mac: apps and their windows (tap to bring forward, or stream just that window),
/// plus every installed app (search, tap to open). Replaces the separate "Show one window" picker.
struct AppsView: View {
    @EnvironmentObject private var session: RemoteSession
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var expanded: Set<Int32> = []

    private var filteredRunning: [RunningAppInfo] {
        guard !query.isEmpty else { return session.runningApps }
        return session.runningApps.filter {
            $0.name.localizedCaseInsensitiveContains(query) || $0.windows.contains { $0.title.localizedCaseInsensitiveContains(query) }
        }
    }

    private var filteredInstalled: [InstalledAppInfo] {
        let running = Set(session.runningApps.compactMap(\.bundleID))
        let notOpen = session.installedApps.filter { $0.bundleID.map { !running.contains($0) } ?? true }
        guard !query.isEmpty else { return notOpen }
        return notOpen.filter { $0.name.localizedCaseInsensitiveContains(query) }
    }

    var body: some View {
        NavigationStack {
            List {
                if session.liveWindow != nil {
                    Button {
                        session.selectWindow(nil)
                        done()
                    } label: {
                        Label("Back to the whole screen", systemImage: "display")
                    }
                }
                if session.appsLoaded && !session.canListWindows {
                    Label("Window names are hidden. On the Mac, choose “Allow mouse and keyboard control” in the Skyhand menu.", systemImage: "exclamationmark.triangle")
                        .font(.footnote)
                        .foregroundStyle(Theme.warn)
                }

                if !filteredRunning.isEmpty {
                    Section {
                        ForEach(filteredRunning, id: \.pid) { app in
                            runningRow(app)
                        }
                    } header: {
                        Text("Open on Mac")
                    } footer: {
                        Text("Tap to bring it to the front. Tap \(Image(systemName: "rectangle.dashed")) to show only that window on this iPhone: taps go into it even when other windows cover it.")
                    }
                }

                if query.isEmpty, !recent.isEmpty {
                    Section("Recently used") {
                        ForEach(recent, id: \.path) { app in installedRow(app) }
                    }
                }

                if !filteredInstalled.isEmpty {
                    Section(query.isEmpty ? String(localized: "All apps") : String(localized: "Open app")) {
                        ForEach(filteredInstalled, id: \.path) { app in
                            installedRow(app)
                        }
                    }
                }
            }
            .overlay {
                if !session.appsLoaded {
                    ProgressView("Checking what’s open on the Mac…")
                } else if filteredRunning.isEmpty && filteredInstalled.isEmpty {
                    if query.isEmpty {
                        ContentUnavailableView {
                            Label("No apps to show", systemImage: "square.grid.2x2")
                        } description: {
                            Text("The Mac didn’t send a list of apps. Pull down or tap Refresh to ask again.")
                        } actions: {
                            Button("Refresh") { session.refreshApps() }.buttonStyle(.quiet)
                        }
                    } else {
                        ContentUnavailableView.search(text: query)
                    }
                }
            }
            .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "Search apps and windows")
            .refreshable { session.refreshApps() }
            .themedList()
            .sheetChrome("Apps and windows")
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    Button { session.refreshApps() } label: { Image(systemName: "arrow.clockwise") }
                        .accessibilityLabel("Refresh")
                }
            }
            .onAppear { session.refreshApps(); session.bridge.requestWindows(session: session) }
        }
    }

    @ViewBuilder
    private func runningRow(_ app: RunningAppInfo) -> some View {
        let showWindows = app.windows.count > 1 && (expanded.contains(app.pid) || !query.isEmpty)
        Button {
            session.perform(.activate(pid: app.pid))
            done()
        } label: {
            HStack(spacing: Theme.Space.s) {
                AppIcon(data: app.icon, size: 40)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(app.name).font(.headline).foregroundStyle(.primary)
                        if app.isActive {
                            Text("Front").font(.caption2.bold()).padding(.horizontal, 6).padding(.vertical, 2)
                                .background(.tint.opacity(0.25), in: Capsule())
                        }
                        if app.isHidden { Text("Hidden").font(.caption2).foregroundStyle(.secondary) }
                    }
                    if app.windows.count == 1 {
                        Text(app.windows[0].title.isEmpty ? String(localized: "1 window") : app.windows[0].title)
                            .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    } else if app.windows.count > 1 {
                        Text("\(app.windows.count) windows").font(.caption).foregroundStyle(.secondary)
                    } else if session.canListWindows {
                        Text("No open windows").font(.caption).foregroundStyle(Theme.tertiaryText)
                    }
                }
                Spacer()
                if app.windows.count == 1 { showOnlyButton(app, app.windows[0]) }
                if app.windows.count > 1 {
                    Button {
                        withAnimation {
                            if expanded.contains(app.pid) { expanded.remove(app.pid) } else { expanded.insert(app.pid) }
                        }
                    } label: {
                        Image(systemName: showWindows ? "chevron.up" : "chevron.down")
                            .hitTarget()
                    }
                    .buttonStyle(.borderless)
                    .accessibilityLabel(showWindows ? String(localized: "Hide windows") : String(localized: "Show windows"))
                }
            }
        }
        if showWindows {
            ForEach(app.windows, id: \.self) { w in
                Button {
                    session.perform(.focusWindow(pid: app.pid, index: w.index, title: w.title))
                    done()
                } label: {
                    HStack(spacing: 10) {
                        Image(systemName: w.minimized ? "minus.rectangle" : "macwindow")
                            .foregroundStyle(.secondary)
                            .frame(width: 40)
                            .accessibilityHidden(true)
                        Text(w.title.isEmpty ? String(localized: "(Untitled)") : w.title)
                            .foregroundStyle(.primary)
                            .lineLimit(2)
                        if w.minimized { Text("Minimized").font(.caption2).foregroundStyle(.secondary) }
                        Spacer()
                        showOnlyButton(app, w)
                    }
                }
            }
        }
    }

    /// The Mac window (for Live Preview) that matches this app window: same app, same title.
    private func macWindow(_ app: RunningAppInfo, _ w: WindowInfo) -> MacWindow? {
        let mine = session.bridge.windows.filter { $0.app == app.name || ($0.bundleID != nil && $0.bundleID == app.bundleID) }
        return mine.first { $0.title == w.title } ?? (mine.count == 1 ? mine.first : nil)
    }

    /// "Show only this window": streams just that window (Live Preview); taps go into it even when covered.
    @ViewBuilder
    private func showOnlyButton(_ app: RunningAppInfo, _ w: WindowInfo) -> some View {
        if !w.minimized, let mw = macWindow(app, w) {
            let live = session.liveWindow?.id == mw.id
            Button {
                session.selectWindow(live ? nil : mw.id)
                done()
            } label: {
                Image(systemName: live ? "rectangle.inset.filled" : "rectangle.dashed")
                    .foregroundStyle(live ? Theme.accent : .secondary)
                    .hitTarget()
            }
            .buttonStyle(.borderless)
            .accessibilityLabel(live ? String(localized: "Show the whole screen again") : String(localized: "Show only this window"))
        }
    }

    @ViewBuilder
    private func installedRow(_ app: InstalledAppInfo) -> some View {
        Button {
            Self.noteLaunch(app)
            session.perform(.launch(path: app.path))
            done()
        } label: {
            HStack(spacing: Theme.Space.s) {
                AppIcon(data: app.icon, size: 32)
                Text(app.name).foregroundStyle(.primary)
                Spacer()
                Image(systemName: "arrow.up.forward.app").foregroundStyle(.secondary)
                    .accessibilityHidden(true)
            }
        }
        .accessibilityLabel(app.name)
        .accessibilityHint("Opens it on the Mac")
    }

    /// Apps opened from this phone, newest first (with the Mac's own "last used" this orders Recently used).
    private static func noteLaunch(_ app: InstalledAppInfo) {
        var list = UserDefaults.standard.stringArray(forKey: "recentLaunches") ?? []
        list.removeAll { $0 == app.path }
        list.insert(app.path, at: 0)
        UserDefaults.standard.set(Array(list.prefix(20)), forKey: "recentLaunches")
    }

    /// Not running now; opened from this phone lately, or used most recently on the Mac (last 30 days).
    private var recent: [InstalledAppInfo] {
        let running = Set(session.runningApps.compactMap(\.bundleID))
        let mine = UserDefaults.standard.stringArray(forKey: "recentLaunches") ?? []
        let monthAgo = Date().timeIntervalSince1970 - 30 * 86_400
        func score(_ a: InstalledAppInfo) -> Double {
            if let i = mine.firstIndex(of: a.path) { return 1e12 - Double(i) }
            return (a.lastUsed ?? 0) + Double(min(a.useCount ?? 0, 500)) * 3_600
        }
        return session.installedApps
            .filter { app in !(app.bundleID.map(running.contains) ?? false) }
            .filter { mine.contains($0.path) || ($0.lastUsed ?? 0) > monthAgo }
            .sorted { score($0) > score($1) }
            .prefix(8).map { $0 }
    }

    private func done() {
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        dismiss()
    }
}

struct AppIcon: View {
    let data: Data?
    let size: CGFloat

    var body: some View {
        Group {
            if let data, let image = UIImage(data: data) {
                Image(uiImage: image).resizable().interpolation(.high).frame(width: size, height: size)
            } else {
                Image(systemName: "app.dashed").resizable().foregroundStyle(.secondary).frame(width: size * 0.8, height: size * 0.8)
                    .frame(width: size, height: size)
            }
        }
        .accessibilityHidden(true)
    }
}

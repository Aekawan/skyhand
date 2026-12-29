import RemoteProtocol
import SwiftUI

/// What can be done with the Mac without opening its screen, pulled up from the home screen. Every switch shows how
/// the Mac really is, also when that was changed at the Mac.
struct ManageMac: View {
    let host: SavedHost
    @ObservedObject var watch: HostWatch
    var unlock: () -> Void
    var openScreen: () -> Void
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var typeSize
    /// The last state heard, so the rows stay where they are when the connection drops for a moment.
    @State private var last: MacNow?
    @State private var askSleep = false

    private var status: HostWatch.Status { watch[host] }
    private var live: Bool { status.now != nil }

    var body: some View {
        NavigationStack {
            List {
                if let now = status.now ?? last {
                    if !live {
                        Label("Connection lost, reconnecting", systemImage: "wifi.exclamationmark").font(.subheadline).foregroundStyle(Theme.warn)
                    }
                    Section { screenAndSound(now) } footer: {
                        if let t = watch.trouble { Text(t).foregroundStyle(Theme.warn) }
                    }
                    .disabled(!live || status.doing != nil)
                    Section { power(now) } footer: {
                        Text("Locked or dark, the Mac works on and you can come back to it from anywhere. Asleep, it stops.")
                    }
                    .disabled(!live || status.doing != nil)
                } else {
                    HStack(spacing: Theme.Space.s) { ProgressView(); Text("Checking status…").foregroundStyle(.secondary) }
                        .accessibilityElement(children: .combine)
                }
            }
            .listSectionSpacing(Theme.Space.s)
            .contentMargins(.top, Theme.Space.xs, for: .scrollContent)
            .themedList()
            .sheetChrome(verbatim: host.name)
        }
        .presentationDetents(typeSize > .xLarge ? [.large] : [.height(590), .large])
        .presentationDragIndicator(.visible)
        .preferredColorScheme(.dark)
        .onChange(of: status.now, initial: true) { _, now in if let now { last = now } }
        .onChange(of: status.resting) { _, asleep in if asleep { dismiss() } }
        .onAppear { watch.trouble = nil }
    }

    // MARK: Rows


    @ViewBuilder private func screenAndSound(_ now: MacNow) -> some View {
        if now.takes(.hideScreen) {
            let open = now.hidden && (now.uncovered ?? 0) > 0
            toggle(.hideScreen, now.hidden, "Hide the screen",
                   open ? String(localized: "One of the Mac’s screens can’t be hidden. Skyhand locked the Mac instead.")
                       : String(localized: "People at the Mac see black and can't use it. You still see everything here."), "eye.slash", tint: open ? Theme.warn : nil)
        }
        if now.takes(.lightOff), let off = now.lightOff {
            toggle(.lightOff, off, "Turn off the light",
                   now.hidden ? String(localized: "Already off while the screen is hidden.")
                       : now.locked ? String(localized: "Screen and keyboard go dark.")
                       : now.otherScreens == true ? String(localized: "Mac's own screen and keyboard only. It isn't locked.")
                       : String(localized: "Screen and keyboard go dark. The Mac isn't locked."), "sun.min")
                .disabled(now.hidden)
        }
        if now.takes(.mute), let muted = now.muted {
            toggle(.mute, muted, "Mute", nil, "speaker.slash")
        }
    }

    @ViewBuilder private func power(_ now: MacNow) -> some View {
        if now.locked {
            // Straight to the Mac the password goes from here; from elsewhere it is typed on the lock screen.
            Button { dismiss(); if status.address != nil { unlock() } else { openScreen() } } label: {
                row("Unlock", String(localized: "The Mac is locked"), "lock.open")
            }
            .buttonStyle(.plain)
        } else if now.takes(.lock) {
            Button { watch.order(.lock, host) } label: { row("Lock Mac", nil, "lock", busy: status.doing == .lock) }
                .buttonStyle(.plain)
        }
        if now.takes(.sleep) {
            Button { askSleep = true } label: { row("Put to sleep…", nil, "moon", busy: status.doing == .sleep) }
                .buttonStyle(.plain)
                .confirmationDialog("Put the Mac to sleep?", isPresented: $askSleep, titleVisibility: .visible) {
                    Button("Sleep", role: .destructive) { watch.order(.sleep, host) }
                    Button("Cancel", role: .cancel) {}
                } message: { Text(sleepWarning(now)) }
        }
    }

    private func sleepWarning(_ now: MacNow) -> String {
        let near = status.address != nil && host.wake.map(WakeSender.isNear) == true
        let back = near ? String(localized: "You can wake it from here only while this iPhone is on the same Wi-Fi as the Mac. If it doesn't wake, someone has to open it.")
            : String(localized: "You can't wake it from where you are now. Someone has to wake it at the Mac.")
        return back
    }

    // MARK: Parts

    private func toggle(_ action: MacOrder.Action, _ on: Bool, _ title: LocalizedStringKey, _ detail: String?, _ symbol: String, tint: Color? = nil) -> some View {
        // Moves with the finger; goes back when the Mac didn't do it.
        Toggle(isOn: Binding(get: { status.doing == action ? !on : on }, set: { watch.order(action, on: $0, host) })) {
            words(title, detail, tint: tint, symbol: symbol)
        }
        .tint(Theme.ok)
    }

    private func row(_ title: LocalizedStringKey, _ detail: String?, _ symbol: String, busy: Bool = false) -> some View {
        HStack(spacing: Theme.Space.s) {
            words(title, detail, symbol: symbol)
            Spacer(minLength: 0)
            if busy { ProgressView().controlSize(.small) }
        }
        .frame(minHeight: 32)
        .contentShape(Rectangle())
    }

    private func words(_ title: LocalizedStringKey, _ detail: String?, tint: Color? = nil, symbol: String) -> some View {
        HStack(spacing: Theme.Space.s) {
            Image(systemName: symbol).font(.system(size: 17)).foregroundStyle(Theme.accent).frame(width: 26).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(Theme.TextStyle.rowTitle).foregroundStyle(.white)
                if let detail {
                    Text(detail).font(Theme.TextStyle.detail).foregroundStyle(tint ?? Theme.secondaryText).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .accessibilityElement(children: .combine)
    }
}


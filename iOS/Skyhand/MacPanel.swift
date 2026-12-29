import RemoteProtocol
import SwiftUI
import UniformTypeIdentifiers

/// The Mac at a glance: status, clipboard, and power buttons (with confirmation).
struct MacPanel: View {
    @EnvironmentObject private var session: RemoteSession
    @Environment(\.dismiss) private var dismiss
    @State private var confirm: PowerAction?

    var body: some View {
        NavigationStack {
            List {
                if let host = session.currentHost {
                    UnlockSection(host: host, sessionLocked: session.hostStatus?.screenLocked)
                }


                MacControlsSection()


                Section("Status") {
                    if let s = session.hostStatus {
                        if let b = s.batteryPercent {
                            row(String(localized: "Battery"), s.charging == true ? String(localized: "\(b)% · Charging") : s.onACPower ? String(localized: "\(b)% · Plugged in") : String(localized: "\(b)% · On battery"),
                                battery(b, charging: s.charging == true), warn: b < 20 && !s.onACPower)
                        } else {
                            row(String(localized: "Power"), String(localized: "Plugged in"), "powerplug")
                        }
                        let free = Double(s.diskFreeBytes) / 1e9, total = Double(s.diskTotalBytes) / 1e9
                        row(String(localized: "Free disk space"), String(format: String(localized: "%.1f GB of %.0f GB"), free, total), "internaldrive", warn: free < 10)
                        row(String(localized: "Uptime"), uptime(s.uptimeSeconds), "clock")
                        row(String(localized: "Keep awake"), s.keepingAwake ? String(localized: "On") : String(localized: "Off (the Mac may sleep and become unreachable)"), "cup.and.saucer",
                            warn: !s.keepingAwake)
                        row("macOS", s.macOSVersion, "apple.logo")
                    } else {
                        HStack(spacing: Theme.Space.s) { ProgressView(); Text("Checking status…").foregroundStyle(.secondary) }
                            .accessibilityElement(children: .combine)
                    }
                }

                Section {
                    PasteButton(supportedContentTypes: [.plainText, .url, .image, .fileURL, .item]) { providers in
                        Task { @MainActor in
                            await session.sendPasted(providers)
                            dismiss()
                        }
                    }
                    .labelStyle(.titleAndIcon)
                } header: {
                    Text("Clipboard")
                } footer: {
                    Text("Send what you copied on your iPhone (text, images, files) to the Mac clipboard, then press ⌘V. Anything you copy on the Mac can be pasted on your iPhone too (up to 16 MB; files are also saved in Files › Skyhand › From Mac).")
                }

                Section {
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 10), count: 4), spacing: 10) {
                        powerTile(.lockScreen, String(localized: "Lock"), "lock", .white)
                        powerTile(.sleep, String(localized: "Sleep"), "moon", .white)
                        powerTile(.restart, String(localized: "Restart"), "arrow.clockwise", .white)
                        powerTile(.shutDown, String(localized: "Shut down"), "power", Theme.bad)
                    }
                    .padding(.vertical, 4)
                } header: {
                    Text("Power")
                }
            }
            .themedList()
            .sheetChrome(verbatim: session.targetName ?? "Mac")
            .confirmationDialog(confirmTitle, isPresented: Binding(get: { confirm != nil }, set: { if !$0 { confirm = nil } }),
                                titleVisibility: .visible) {
                if let action = confirm {
                    Button(confirmButton(action), role: .destructive) {
                        session.power(action)
                        confirm = nil
                        dismiss()
                    }
                }
                Button("Cancel", role: .cancel) { confirm = nil }
            } message: {
                Text(confirmMessage)
            }
        }
    }

    private func row(_ title: String, _ value: String, _ symbol: String, warn: Bool = false) -> some View {
        // Side by side normally; stacked at accessibility text sizes so long values don't squeeze the title.
        ViewThatFits(in: .horizontal) {
            HStack {
                Label(title, systemImage: symbol)
                Spacer()
                Text(value).foregroundStyle(warn ? Theme.warn : .secondary).multilineTextAlignment(.trailing)
            }
            VStack(alignment: .leading, spacing: Theme.Space.xxs) {
                Label(title, systemImage: symbol)
                Text(value).foregroundStyle(warn ? Theme.warn : .secondary)
            }
        }
        .accessibilityElement(children: .combine)
    }

    private func powerTile(_ action: PowerAction, _ title: String, _ symbol: String, _ tint: Color) -> some View {
        Button { confirm = action } label: {
            VStack(spacing: 6) {
                Image(systemName: symbol)
                    .font(.system(size: 18, weight: .regular))
                    .frame(width: 48, height: 48)
                    .background(Theme.raised, in: RoundedRectangle(cornerRadius: Theme.Radius.tile, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: Theme.Radius.tile, style: .continuous).strokeBorder(Theme.hairline))
                    .foregroundStyle(tint)
                Text(title).font(.caption).foregroundStyle(Theme.secondaryText)
                    .lineLimit(2).minimumScaleFactor(0.8).multilineTextAlignment(.center)
            }
            .frame(maxWidth: .infinity)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
        .accessibilityHint("Asks you to confirm first")
    }

    private var confirmTitle: String {
        switch confirm {
        case .lockScreen: return String(localized: "Lock the Mac?")
        case .sleep: return String(localized: "Put the Mac to sleep?")
        case .restart: return String(localized: "Restart the Mac?")
        case .shutDown: return String(localized: "Shut down the Mac?")
        case nil: return ""
        }
    }

    private var confirmMessage: String {
        switch confirm {
        case .lockScreen: return String(localized: "You can unlock it again from this app.")
        case .sleep: return String(localized: "You won’t be able to connect from your iPhone until someone wakes the Mac.")
        case .restart: return String(localized: "Someone will need to enter the password at the Mac after it starts up. If you’re away from the Mac, use “Restart and sign right back in” above instead.")
        case .shutDown: return String(localized: "It can only be turned back on at the Mac.")
        case nil: return ""
        }
    }

    private func confirmButton(_ a: PowerAction) -> String {
        switch a {
        case .lockScreen: return String(localized: "Lock")
        case .sleep: return String(localized: "Sleep")
        case .restart: return String(localized: "Restart")
        case .shutDown: return String(localized: "Shut down")
        }
    }

    private func battery(_ p: Int, charging: Bool) -> String {
        if charging { return "battery.100percent.bolt" }
        return p > 75 ? "battery.100percent" : p > 50 ? "battery.75percent" : p > 25 ? "battery.50percent" : "battery.25percent"
    }

    private func uptime(_ s: Int) -> String {
        let d = s / 86400, h = (s % 86400) / 3600, m = (s % 3600) / 60
        return d > 0 ? String(localized: "\(d) d \(h) hr") : h > 0 ? String(localized: "\(h) hr \(m) min") : String(localized: "\(m) min")
    }
}

/// Screen brightness, keyboard light and sound of the Mac.
private struct MacControlsSection: View {
    @EnvironmentObject private var session: RemoteSession

    var body: some View {
        Section {
            if let st = session.macControls {
                Button {
                    session.screenHidden ? session.showMacScreen() : session.hideMacScreen()
                } label: {
                    Label(session.screenHidden ? String(localized: "Show Mac screen") : String(localized: "Hide Mac screen"),
                          systemImage: session.screenHidden ? "sun.max" : "eye.slash")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.primary)
                .listRowSeparator(.hidden)
                if let b = st.brightness {
                    ControlSlider(title: String(localized: "Brightness"), symbol: "sun.max", value: b) { session.setControl(.brightness, $0) }
                }
                if let k = st.keyboard {
                    ControlSlider(title: String(localized: "Keyboard light"), symbol: "light.max", value: k) { session.setControl(.keyboard, $0) }
                }
                if let v = st.volume {
                    HStack(spacing: 10) {
                        ControlSlider(title: String(localized: "Volume"), symbol: st.muted == true ? "speaker.slash.fill" : "speaker.wave.2",
                                      value: st.muted == true ? 0 : v) { session.setControl(.volume, $0) }
                        Button {
                            session.setControl(.muted, st.muted == true ? 0 : 1)
                        } label: {
                            Image(systemName: st.muted == true ? "speaker.slash.fill" : "speaker.wave.2.fill")
                        }
                        .buttonStyle(.quiet)
                        .foregroundStyle(st.muted == true ? Theme.bad : .white)
                        .accessibilityLabel(st.muted == true ? String(localized: "Unmute") : String(localized: "Mute"))
                    }
                }
                if let lock = st.lockOnLeave {
                    Toggle(isOn: Binding(get: { lock }, set: { session.setControl(.lockOnLeave, $0 ? 1 : 0) })) {
                        Label("Lock Mac when done", systemImage: "lock")
                    }
                    .tint(Theme.accent)
                }
            } else {
                HStack(spacing: Theme.Space.s) { ProgressView(); Text("Loading…").foregroundStyle(.secondary) }
                    .accessibilityElement(children: .combine)
            }
        } header: {
            Text("Display and sound")
        } footer: {
            Text("Anyone at the Mac sees only a black screen, while you keep seeing and using it as usual. The screen stays hidden even after you leave the app.\nTo show the screen at the Mac: press ⌃⌥⌘O or click the notice on the black screen, then enter the Mac password.\nLock Mac when done: the Mac locks as soon as you disconnect. If the connection drops, it locks if you don’t reconnect within 2 minutes.")
        }
        .onAppear { session.send(.controlsRequest) }
    }
}

private struct ControlSlider: View {
    let title: String
    let symbol: String
    let value: Double
    let set: (Double) -> Void
    @State private var local: Double?
    @State private var lastSent = Date.distantPast

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Label(title, systemImage: symbol).font(.subheadline)
                Spacer()
                Text("\(Int(((local ?? value) * 100).rounded()))%").font(.footnote.monospacedDigit()).foregroundStyle(.secondary)
                    .accessibilityHidden(true)
            }
            Slider(value: Binding(get: { local ?? value }, set: { v in
                local = v
                if Date().timeIntervalSince(lastSent) > 0.12 { lastSent = Date(); set(v) }
            }), in: 0...1) {
                Text(title)
            } onEditingChanged: { editing in
                if !editing, let v = local {
                    set(v)
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { local = nil }
                }
            }
        }
    }
}

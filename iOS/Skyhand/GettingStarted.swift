import Darwin
import SwiftUI

/// First run: what Skyhand is in one line, the three things to do, then straight to the scanner.
struct WelcomeView: View {
    @EnvironmentObject private var hosts: HostStore
    @Environment(\.dismiss) private var dismiss
    /// Close this sheet and open the pairing scanner.
    let onScan: () -> Void

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: Theme.Space.section) {
                    VStack(alignment: .leading, spacing: Theme.Space.xs) {
                        Text("Welcome to Skyhand").font(Theme.TextStyle.display).accessibilityAddTraits(.isHeader)
                        Text("Use your Mac from your iPhone, at home or away.")
                            .font(.title3).foregroundStyle(Theme.secondaryText)
                    }
                    .padding(.top, Theme.Space.xs)

                    ThemedSection("Set up in three steps",
                                  footer: "Everything between your iPhone and Mac is end-to-end encrypted. You only pair once.",
                                  padding: Theme.Space.m + 2) {
                        SetupSteps()
                    }

                    VStack(spacing: Theme.Space.s) {
                        Button(action: onScan) {
                            Label("Scan pairing code", systemImage: "qrcode.viewfinder").frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.primary)
                        NavigationLink {
                            FeatureTour()
                        } label: {
                            Text("What Skyhand can do").font(.subheadline.weight(.medium))
                                .foregroundStyle(Theme.secondaryText)
                                .hitTarget()
                        }
                        NavigationLink {
                            AwayFromHomeGuide()
                        } label: {
                            Text("Using Skyhand away from home").font(.subheadline.weight(.medium))
                                .foregroundStyle(Theme.secondaryText)
                                .hitTarget()
                        }
                    }
                }
                .padding(.horizontal, Theme.Space.page)
                .padding(.bottom, Theme.Space.section)
                .frame(maxWidth: 640)
                .frame(maxWidth: .infinity)
            }
            .background(Theme.background.ignoresSafeArea())
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() } } }
        }
    }
}

/// The three setup steps, used on the welcome sheet and under the pairing scanner.
struct SetupSteps: View {
    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Space.m) {
            SetupStep(number: 1, title: String(localized: "Install Skyhand on your Mac"),
                      detail: String(localized: "Open it once. Its icon appears in the menu bar at the top of the screen."))
            SetupStep(number: 2, title: String(localized: "Allow screen and control access"),
                      detail: String(localized: "In the Skyhand menu, choose “Allow screen recording” and “Allow mouse and keyboard control”, then turn Skyhand on in System Settings."))
            SetupStep(number: 3, title: String(localized: "Pair your Mac"),
                      detail: String(localized: "A Mac signed in to your Apple Account shows up here by itself: tap “Pair and connect”. For any other Mac, choose “Pair a new device” in the Skyhand menu and scan the code with this iPhone."))
        }
    }
}

struct SetupStep: View {
    let number: Int
    let title: String
    let detail: String

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: Theme.Space.s + 2) {
            Text(number, format: .number)
                .font(.footnote.weight(.semibold).monospacedDigit())
                .foregroundStyle(Theme.onAccent)
                .frame(minWidth: 22, minHeight: 22)
                .background(Theme.accent, in: Circle())
                .alignmentGuide(.firstTextBaseline) { $0[.bottom] - 6 }
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(Theme.TextStyle.rowTitle)
                Text(detail).font(Theme.TextStyle.detail).foregroundStyle(Theme.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(String(localized: "Step \(number): \(title)"))
        .accessibilityValue(detail)
    }
}

/// How Skyhand connects: same Wi-Fi at home; elsewhere straight across the internet when the networks
/// allow it, else through the Skyhand server. All automatic. Opened from the home screen and the welcome sheet.
struct AwayFromHomeGuide: View {
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Theme.Space.section) {
                Text("Skyhand picks the best route by itself. Every route is end-to-end encrypted.")
                    .font(.subheadline).foregroundStyle(Theme.secondaryText)

                ThemedSection("At home") {
                    row("wifi", String(localized: "Same Wi-Fi works right away"),
                        String(localized: "Nothing to set up. Your Mac and iPhone connect directly, with no server in between."))
                }

                ThemedSection("Away from home") {
                    row("point.3.connected.trianglepath.dotted", String(localized: "Directly over the internet"),
                        String(localized: "Skyhand finds a direct path between your iPhone and your Mac from Wi-Fi or cellular. The picture is as sharp as at home and nothing goes through a server."))
                }

                ThemedSection("When a direct path isn't possible") {
                    row("arrow.triangle.swap", String(localized: "Through Skyhand Wind"),
                        String(localized: "Some networks block direct connections. Then Skyhand goes through its server, which only passes along encrypted data. It can't read it or pose as your Mac. The picture is limited to 3 Mbps, and Skyhand moves back to a direct path as soon as one opens."))
                }
            }
            .padding(.horizontal, Theme.Space.page)
            .padding(.vertical, Theme.Space.s)
            .frame(maxWidth: 640)
            .frame(maxWidth: .infinity)
        }
        .background(Theme.background.ignoresSafeArea())
        .navigationTitle("Use away from home")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func row(_ symbol: String, _ title: String, _ detail: String) -> some View {
        HStack(alignment: .top, spacing: Theme.Space.s + 2) {
            Image(systemName: symbol).font(.body).frame(width: 22).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(Theme.TextStyle.rowTitle)
                Text(detail).font(Theme.TextStyle.detail).foregroundStyle(Theme.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

/// What Skyhand does, in one screen: the Mac itself, the agents on it, and the small things worth knowing.
/// Opened from the welcome sheet and from Settings.
struct FeatureTour: View {
    private struct Item: Identifiable {
        let symbol: String, title: String, detail: String
        var id: String { title }
    }

    private let mac = [
        Item(symbol: "macbook.and.iphone", title: String(localized: "See and control your Mac"),
             detail: String(localized: "Watch the Mac’s screen live, and tap, type and scroll from here as if you were at the desk.")),
        Item(symbol: "eye.slash", title: String(localized: "Privacy Curtain"),
             detail: String(localized: "Tap “Hide Mac screen”. People near the Mac see only a black screen, while you still see everything here.")),
        Item(symbol: "square.on.square", title: String(localized: "Apps, displays and single windows"),
             detail: String(localized: "Open or switch apps, choose a display, or show just one window, from the ··· menu.")),
        Item(symbol: "doc.on.clipboard", title: String(localized: "Clipboard and files, both ways"),
             detail: String(localized: "Copy on one device and paste on the other, and send files between this iPhone and the Mac.")),
    ]

    private let more: [Item] = {
        var list = [
            Item(symbol: "icloud", title: String(localized: "Pair with your Apple Account"),
                 detail: String(localized: "A Mac signed in to your Apple Account shows up by itself, with no code to scan. For a Mac on another account, scan its code.")),
            Item(symbol: "waveform", title: String(localized: "Voice typing words"),
                 detail: String(localized: "Add your own words in Settings. Skyhand also gives dictation the names of your Mac’s projects, apps and agents.")),
        ]
        list.append(Item(symbol: "apps.iphone", title: String(localized: "Widget and Siri"),
                         detail: String(localized: "Connect to your last Mac from the Home Screen, the Lock Screen or with Siri.")))
        return list
    }()

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Theme.Space.section) {
                ThemedSection("Your Mac") { rows(mac) }
                ThemedSection("Good to know") { rows(more) }
            }
            .padding(.horizontal, Theme.Space.page)
            .padding(.vertical, Theme.Space.s)
            .frame(maxWidth: 640)
            .frame(maxWidth: .infinity)
        }
        .background(Theme.background.ignoresSafeArea())
        .navigationTitle("What Skyhand can do")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func rows(_ items: [Item]) -> some View {
        VStack(alignment: .leading, spacing: Theme.Space.m) {
            ForEach(items) { item in
                HStack(alignment: .top, spacing: Theme.Space.s + 2) {
                    Image(systemName: item.symbol).font(.body).frame(width: 24).accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(item.title).font(Theme.TextStyle.rowTitle)
                        Text(item.detail).font(Theme.TextStyle.detail).foregroundStyle(Theme.secondaryText)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .accessibilityElement(children: .combine)
            }
        }
    }
}

/// The guide as its own sheet (from the home screen).
struct AwayFromHomeSheet: View {
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        NavigationStack {
            AwayFromHomeGuide()
                .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() } } }
        }
    }
}

enum TailscaleCheck {
    /// Tailscale hands out addresses in 100.64.0.0/10 (and fd7a:115c:a1e0::/48 for IPv6).
    static func isTailscale(_ address: String) -> Bool {
        if address.lowercased().hasPrefix("fd7a:115c:a1e0") { return true }
        let parts = address.split(separator: ".").compactMap { Int($0) }
        return parts.count == 4 && parts[0] == 100 && (64...127).contains(parts[1])
    }

    /// Whether this iPhone currently has a Tailscale address (Tailscale is on).
    static func phoneHasTailscaleAddress() -> Bool {
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0, let first = list else { return false }
        defer { freeifaddrs(list) }
        var p: UnsafeMutablePointer<ifaddrs>? = first
        while let a = p {
            if let sa = a.pointee.ifa_addr, sa.pointee.sa_family == UInt8(AF_INET) {
                var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                if getnameinfo(sa, socklen_t(sa.pointee.sa_len), &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0,
                   isTailscale(String(cString: host)) { return true }
            }
            p = a.pointee.ifa_next
        }
        return false
    }
}

enum OtherNetworkApp {
    /// Another app (other than Tailscale, which Skyhand uses as a direct path) is routing this phone's traffic.
    /// It can hide the home network and the direct path, so Skyhand falls back to its server.
    static var isOn: Bool {
        guard let settings = CFNetworkCopySystemProxySettings()?.takeRetainedValue() as? [String: Any],
              let scoped = settings["__SCOPED__"] as? [String: Any] else { return false }
        let tunnel = scoped.keys.contains { k in ["tap", "tun", "ppp", "ipsec"].contains { k.hasPrefix($0) || k.contains("utun") } }
        return tunnel && !TailscaleCheck.phoneHasTailscaleAddress()
    }
}


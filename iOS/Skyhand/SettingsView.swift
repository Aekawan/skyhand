import RemoteProtocol
import SwiftUI

/// Everything about this iPhone's side of Skyhand, behind the gear on the home screen.
struct SettingsView: View {
    @EnvironmentObject private var session: RemoteSession
    @AppStorage("transport") private var transportRaw = Transport.udp.rawValue
    @AppStorage("autoConnect") private var autoConnect = true
    @AppStorage("relayEnabled") private var relayEnabled = true
    @ObservedObject private var lock = AppLock.shared

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Theme.Space.section) {
                connection
                unlocking
                gestures
                key
                about
            }
            .padding(.horizontal, Theme.Space.page)
            .padding(.vertical, Theme.Space.s)
            // iPad and landscape: a readable column instead of edge-to-edge cards.
            .frame(maxWidth: 640)
            .frame(maxWidth: .infinity)
        }
        .background(Theme.background.ignoresSafeArea())
        .navigationTitle("Settings")
        .navigationBarTitleDisplayMode(.inline)
    }


    private var connection: some View {
        ThemedSection("Connection", padding: 0) {
            VStack(spacing: 0) {
                Toggle(isOn: $autoConnect) {
                    Text("Connect to last Mac when Skyhand opens")
                    Text("After you close the Mac's screen, Skyhand opens on the home screen instead, already connected.")
                        .font(Theme.TextStyle.detail).foregroundStyle(Theme.secondaryText)
                }
                .padding(.vertical, Theme.Space.s)
                line
                HStack {
                    Text("Streaming")
                    Spacer()
                    Picker("Streaming", selection: $transportRaw) {
                        Text("UDP · Fastest").tag(Transport.udp.rawValue)
                        Text("TCP · Backup").tag(Transport.tcp.rawValue)
                    }
                    .labelsHidden()
                    .tint(Theme.secondaryText)
                }
                .frame(minHeight: Theme.minTarget)
                .padding(.vertical, Theme.Space.xxs)
                line
                Toggle("Use Skyhand Wind when a direct connection fails", isOn: $relayEnabled)
                    .padding(.vertical, Theme.Space.s)
                if relayEnabled {
                    line
                    row("Server address", detail: "Skyhand’s server, or your own") { ServersView() }
                }
                line
                row("Use away from home", detail: "Same Wi-Fi or anywhere, nothing to set up") { AwayFromHomeGuide() }
                line
                row("Voice typing words") { VoiceVocabularyView() }
                line
                row("What Skyhand can do") { FeatureTour() }
            }
            .font(.body)
            .tint(Theme.ok)
            .padding(.horizontal, Theme.Space.m)
        }
    }

    private var unlocking: some View {
        ThemedSection("Unlocking Skyhand",
                      footer: "When you have been away longer than this, Skyhand asks for Face ID, Touch ID or the passcode again. It always asks when it starts, and risky steps still ask each time.",
                      padding: 0) {
            HStack {
                Text("Ask to unlock again")
                Spacer()
                Picker("Ask to unlock again", selection: Binding { lock.wait } set: { new in Task { await lock.choose(new) } }) {
                    ForEach(AppLock.Wait.allCases) { wait in
                        switch wait {
                        case .immediately: Text("Immediately").tag(wait)
                        case .minute: Text("After 1 minute").tag(wait)
                        default: Text("After \(wait.rawValue / 60) minutes").tag(wait)
                        }
                    }
                }
                .labelsHidden()
                .tint(Theme.secondaryText)
            }
            .font(.body)
            .frame(minHeight: Theme.minTarget)
            .padding(.vertical, Theme.Space.xxs)
            .padding(.horizontal, Theme.Space.m)
        }
    }

    private var line: some View { Divider().overlay(Theme.hairline) }

    private var chevron: some View {
        Image(systemName: "chevron.right").font(.footnote.weight(.semibold))
            .foregroundStyle(Theme.tertiaryText).accessibilityHidden(true)
    }

    private func row<Page: View>(_ title: LocalizedStringKey, detail: LocalizedStringKey? = nil, value: String? = nil,
                                 @ViewBuilder page: @escaping () -> Page) -> some View {
        NavigationLink(destination: page) {
            HStack {
                VStack(alignment: .leading, spacing: 3) {
                    Text(title).foregroundStyle(.white)
                    if let detail { Text(detail).font(Theme.TextStyle.detail).foregroundStyle(Theme.secondaryText) }
                    if let value {
                        Text(verbatim: value).font(.footnote.monospaced()).foregroundStyle(Theme.secondaryText)
                            .lineLimit(1).truncationMode(.middle)
                    }
                }
                .multilineTextAlignment(.leading)
                Spacer()
                chevron
            }
            .padding(.vertical, Theme.Space.xs)
            .frame(minHeight: Theme.minTarget)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private var gestures: some View {
        ThemedSection("Gestures") {
            VStack(alignment: .leading, spacing: Theme.Space.s + 2) {
                gestureRow(String(localized: "Trackpad"), String(localized: "Drag one finger to move the pointer. Tap to click, tap with two fingers to right-click, and drag two fingers to scroll. Touch and hold, then drag, to drag and drop."))
                line
                gestureRow(String(localized: "Direct"), String(localized: "Tap anywhere to click there. Drag to drag and drop. Touch and hold to right-click."))
            }
        }
    }

    private func gestureRow(_ title: String, _ text: String) -> some View {
        VStack(alignment: .leading, spacing: Theme.Space.xxs) {
            Text(title).font(.subheadline.weight(.semibold))
            Text(text).font(Theme.TextStyle.detail).foregroundStyle(Theme.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    private var key: some View {
        ThemedSection("This iPhone's key",
                      footer: "Pair once and you're set, with no sign-in. Only paired devices can connect, and everything is end-to-end encrypted. Skyhand Wind only passes along encrypted data it can't read. Turn it off to connect only directly, never through the server.") {
            Text(verbatim: session.deviceFingerprint).font(.body.monospaced()).textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var about: some View {
        VStack(spacing: Theme.Space.xxs) {
            Text(verbatim: "Skyhand").font(.footnote.weight(.medium))
            Text("Version \(Self.version)").font(.footnote)
        }
        .foregroundStyle(Theme.tertiaryText)
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .combine)
    }

    private static let version: String = {
        let info = Bundle.main.infoDictionary
        let short = info?["CFBundleShortVersionString"] as? String ?? "?"
        return (info?["CFBundleVersion"] as? String).map { "\(short) (\($0))" } ?? short
    }()
}

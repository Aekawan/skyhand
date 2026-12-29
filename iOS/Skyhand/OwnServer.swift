import RemoteProtocol
import SwiftUI

// A Mac can be reached through a relay its owner runs, in place of Skyhand's. The Mac says which (in its pairing
// code, its iCloud entry, and each time it is connected); this iPhone uses it only after its owner said yes.

/// The Skyhand relay: used only when neither the same Wi-Fi nor Tailscale reaches the Mac.
enum RelaySettings {
    /// Stands in for the relay in a host's address list.
    static let marker = "kite-relay"

    static var enabled: Bool { UserDefaults.standard.object(forKey: "relayEnabled") as? Bool ?? true }

    /// The one this app comes with; nil in a build without one.
    static var skyhands: RelayServer? { RelayServer(option: SkyhandRelay.defaultAddress) }

    /// The one to reach this Mac through. nil when switched off, or there is none.
    static func server(for h: SavedHost) -> RelayServer? {
        guard enabled else { return nil }
        guard let own = h.relay else { return skyhands }
        return RelayServer(own: own)   // never Skyhand's in place of one that can't be read
    }

}

extension HostStore {
    /// What the Mac says about its relay (`MacNow.relay`): another one than this iPhone uses is asked about once.
    func learnRelay(_ id: SavedHost.ID, _ told: String?) {
        guard let told, let h = host(id), told.isEmpty || RelayServer(own: told) != nil else { return }
        update(id) {
            $0.relayAsk = told == h.relay ?? "" || told == h.relayRefused ? nil : told
            if told == h.relay ?? "" { $0.relayRefused = nil }
        }
    }

    func answerRelay(_ id: SavedHost.ID, use: Bool) {
        update(id) {
            guard let ask = $0.relayAsk else { return }
            if use { $0.relay = ask.isEmpty ? nil : ask; $0.relayRefused = nil } else { $0.relayRefused = ask }
            $0.relayAsk = nil
        }
    }

    /// Chosen by hand. nil: Skyhand's.
    func setRelay(_ id: SavedHost.ID, _ own: RelayServer?) {
        update(id) {
            $0.relay = own?.text
            $0.relayAsk = nil
            $0.relayRefused = nil
        }
    }
}

/// Asked before this iPhone goes through a server it doesn't know.
struct RelayQuestion: Identifiable, Equatable {
    enum Why: Equatable {
        case pairing(PairingInvite)
        /// Found through iCloud, and about to be paired.
        case pairingICloud(SavedHost)
        case changed(SavedHost)
    }
    var why: Why
    /// nil: back to Skyhand's.
    var server: RelayServer?

    var name: String {
        switch why {
        case .pairing(let i): i.hostName
        case .pairingICloud(let h), .changed(let h): h.name
        }
    }
    var isPairing: Bool { if case .changed = why { false } else { true } }
    var id: String { "\(name) \(server?.text ?? "")" }

    /// A saved Mac's, when there is one.
    init?(about h: SavedHost) {
        guard let ask = h.relayAsk else { return nil }
        server = ask.isEmpty ? nil : RelayServer(own: ask)
        if server == nil, !ask.isEmpty || h.needsICloudPairing { return nil }
        why = h.needsICloudPairing ? .pairingICloud(h) : .changed(h)
    }
    init(_ invite: PairingInvite) { why = .pairing(invite); server = invite.relay }
}

struct RelayQuestionView: View {
    let question: RelayQuestion
    let answer: (Bool) -> Void
    @State private var height: CGFloat = 480

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Theme.Space.l) {
                VStack(alignment: .leading, spacing: Theme.Space.s) {
                    title.font(Theme.TextStyle.title).foregroundStyle(.white).accessibilityAddTraits(.isHeader)
                    if question.server != nil {
                        Text("When there’s no direct way to the Mac, this iPhone goes through this server instead of Skyhand’s.")
                    } else {
                        Text("When there’s no direct way to the Mac, this iPhone goes through Skyhand’s server again.")
                    }
                }
                if let s = question.server {
                    ServerCard(server: s)
                    VStack(alignment: .leading, spacing: Theme.Space.s) {
                        point("lock", Text("It only passes along encrypted data. It can’t see the screen, what you type or your files."))
                        point("eye", Text("Whoever runs it can see this iPhone’s internet address, the names of both devices and when you connect."))
                    }
                    Text("Go on only if you know this server.").fontWeight(.medium).foregroundStyle(.white)
                }
                if !question.isPairing {
                    Text("If you don’t use it, this iPhone reaches the Mac only when there’s a direct way. You can change this in Settings, under Server address.")
                }
                VStack(spacing: Theme.Space.s) {
                    Button { answer(true) } label: { yes.frame(maxWidth: .infinity) }.buttonStyle(.primary)
                    Button { answer(false) } label: { Text(question.isPairing ? "Cancel" : "Don’t use it").frame(maxWidth: .infinity) }.buttonStyle(.quiet)
                }
                .padding(.top, Theme.Space.xxs)
            }
            .font(.subheadline)
            .foregroundStyle(Theme.secondaryText)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, Theme.Space.page + 4)
            .padding(.top, Theme.Space.section + 4)
            .padding(.bottom, Theme.Space.s)
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height = $0 }
        }
        .scrollBounceBehavior(.basedOnSize)
        .background(Theme.background.ignoresSafeArea())
        .presentationDetents([.height(height), .large])
        .interactiveDismissDisabled()
        .preferredColorScheme(.dark)
    }

    private var title: Text {
        guard question.server != nil else { return Text("\(question.name) is back on Skyhand’s server") }
        return question.isPairing ? Text("\(question.name) uses its own server") : Text("\(question.name) now uses its own server")
    }
    private var yes: Text {
        question.isPairing ? Text("Pair") : question.server == nil ? Text("Use Skyhand’s server") : Text("Use this server")
    }

    private func point(_ symbol: String, _ text: Text) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: Theme.Space.s) {
            Image(systemName: symbol).frame(width: 22).accessibilityHidden(true)
            text
        }
        .accessibilityElement(children: .combine)
    }
}

/// Address and key of somebody's own server, to compare with what the Mac shows.
private struct ServerCard: View {
    let server: RelayServer
    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Space.xs) {
            Text(verbatim: server.address).font(.body.monospaced()).foregroundStyle(.white).textSelection(.enabled)
            if let key = server.fingerprint {
                Text("Key \(key)").font(.footnote.monospaced())
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .card()
    }
}

// MARK: Settings

/// Which server each Mac is reached through.
struct ServersView: View {
    @EnvironmentObject private var hosts: HostStore

    var body: some View {
        if hosts.hosts.count == 1, let only = hosts.hosts.first {
            MacServerView(host: only)
        } else {
            ScrollView {
                ThemedSection(footer: hosts.hosts.isEmpty ? "Pair a Mac first. Each Mac has its own setting here." : nil, padding: 0) {
                    VStack(spacing: 0) {
                        ForEach(hosts.hosts) { h in
                            if h.id != hosts.hosts.first?.id { Divider().overlay(Theme.hairline) }
                            NavigationLink { MacServerView(host: h) } label: {
                                HStack {
                                    VStack(alignment: .leading, spacing: 3) {
                                        Text(verbatim: h.name).foregroundStyle(.white)
                                        h.serverName.font(Theme.TextStyle.detail).foregroundStyle(Theme.secondaryText)
                                    }
                                    Spacer()
                                    Image(systemName: "chevron.right").font(.footnote.weight(.semibold))
                                        .foregroundStyle(Theme.tertiaryText).accessibilityHidden(true)
                                }
                                .padding(.vertical, Theme.Space.s)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal, hosts.hosts.isEmpty ? 0 : Theme.Space.m)
                }
                .serverPage()
            }
            .background(Theme.background.ignoresSafeArea())
            .navigationTitle("Server address")
            .navigationBarTitleDisplayMode(.inline)
        }
    }
}

extension SavedHost {
    /// The server it is reached through, in words.
    var serverName: Text {
        relay.map { Text(verbatim: RelayServer(own: $0)?.address ?? $0) } ?? Text("Skyhand’s server")
    }
}

private struct MacServerView: View {
    let host: SavedHost
    @EnvironmentObject private var hosts: HostStore
    @State private var own = false
    @State private var address = ""
    @FocusState private var typing: Bool

    private var saved: SavedHost { hosts.host(host.id) ?? host }
    private var typed: RelayServer? { RelayServer(own: address) }
    private var changed: Bool { typed?.text != saved.relay }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Theme.Space.section) {
                ThemedSection(footer: "Used only when there’s no direct way to the Mac. The Mac has to use the same server: set it there first, in Skyhand › Settings › Connection.",
                              padding: 0) {
                    VStack(spacing: 0) {
                        choice("Skyhand’s server", "Nothing to set up", chosen: !own) {
                            typing = false; own = false
                            if saved.relay != nil { hosts.setRelay(host.id, nil) }
                        }
                        Divider().overlay(Theme.hairline)
                        choice("My own server", "For people who run Skyhand’s relay themselves", chosen: own) { own = true; if address.isEmpty { typing = true } }
                    }
                    .padding(.horizontal, Theme.Space.m)
                }
                if own { field }
            }
            .serverPage()
        }
        .scrollDismissesKeyboard(.interactively)
        .background(Theme.background.ignoresSafeArea())
        .navigationTitle(Text(verbatim: host.name))
        .navigationBarTitleDisplayMode(.inline)
        .onChange(of: saved.relay, initial: true) { _, now in
            own = now != nil
            if let now { address = now }
        }
    }

    private var field: some View {
        ThemedSection("Address", footer: "Copy it from the Mac: it includes the server’s key, so this iPhone knows it’s the right one. Skyhand’s daily free minutes don’t count here. Notifications still come through Skyhand’s own service.") {
            VStack(alignment: .leading, spacing: Theme.Space.s) {
                TextField(text: $address, prompt: Text(verbatim: "relay.example.com")) { Text("Server address") }
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .keyboardType(.URL)
                    .submitLabel(.done)
                    .focused($typing)
                    .font(.body.monospaced())
                    .frame(minHeight: Theme.minTarget)
                    .accessibilityLabel("Server address")
                if let key = typed?.fingerprint { Text("Key \(key)").font(.footnote.monospaced()).foregroundStyle(Theme.secondaryText) }
                if typed == nil, !address.isEmpty, !typing {
                    Text("That isn’t a server address. It looks like relay.example.com, or relay.example.com:7443#key.")
                        .font(Theme.TextStyle.detail).foregroundStyle(Theme.warn).fixedSize(horizontal: false, vertical: true)
                }
                if changed || typed == nil {
                    Button {
                        guard let typed else { typing = false; return }
                        typing = false
                        // The app's own server, typed in: nothing of its owner's to remember.
                        if typed.isBuilds { own = false; hosts.setRelay(host.id, nil) } else { hosts.setRelay(host.id, typed); address = typed.text }
                    } label: { Text("Use this server").frame(maxWidth: .infinity) }
                    .buttonStyle(.primary)
                    .disabled(address.isEmpty)
                } else {
                    Label("In use for \(host.name)", systemImage: "checkmark").font(Theme.TextStyle.detail).foregroundStyle(Theme.ok)
                }
            }
        }
    }

    private func choice(_ title: LocalizedStringKey, _ detail: LocalizedStringKey, chosen: Bool, _ choose: @escaping () -> Void) -> some View {
        Button(action: choose) {
            HStack {
                VStack(alignment: .leading, spacing: 3) {
                    Text(title).foregroundStyle(.white)
                    Text(detail).font(Theme.TextStyle.detail).foregroundStyle(Theme.secondaryText)
                }
                .multilineTextAlignment(.leading)
                Spacer()
                if chosen { Image(systemName: "checkmark").font(.body.weight(.semibold)).foregroundStyle(Theme.accent).accessibilityHidden(true) }
            }
            .padding(.vertical, Theme.Space.s)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(chosen ? .isSelected : [])
    }
}

private extension View {
    func serverPage() -> some View {
        padding(.horizontal, Theme.Space.page)
            .padding(.vertical, Theme.Space.s)
            .frame(maxWidth: 640)
            .frame(maxWidth: .infinity)
    }
}

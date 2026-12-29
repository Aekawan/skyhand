import Foundation
import RemoteProtocol
import UIKit

/// How a saved Mac relates to its entry in iCloud Keychain (see RemoteProtocol/ICloudPairing.swift).
/// Only Macs that were found through iCloud have one; a Mac paired with a QR code never does.
struct ICloudLink: Codable, Equatable, Hashable {
    /// Names the Mac's entry (`SkyhandRelay.hostID` of its key).
    var hostID: String
    /// The Mac has allowed this iPhone. Until then the first connection pairs: Face ID here, "Allow" there.
    var paired = false
    /// This iPhone has seen itself in the entry's device list. From then on, missing from the list
    /// means it was unpaired on the Mac. (Not before: the list reaches iCloud a moment after "Allow".)
    var listed = false
    /// The newest revision of the entry this iPhone has acted on; older copies are ignored.
    var rev = 0
}

extension ICloudPairing {
    /// The shared iCloud Keychain group this app is signed for (nil when the build has none).
    /// Debug builds can point at a folder instead, for tests in the simulator: -SkyhandICloudDir <path>.
    static let forThisApp: ICloudPairing? = {
        #if DEBUG
        if let dir = UserDefaults.standard.string(forKey: "SkyhandICloudDir"), !dir.isEmpty {
            return ICloudPairing(store: ICloudFolderStore(directory: URL(fileURLWithPath: dir)))
        }
        #endif
        return ICloudPairing.bundled
    }()
}

extension HostStore {
    /// Whether one more Mac may join the list (the full build: Skyhand Free pairs with one).
    private func canAdd(_ invite: PairingInvite) -> Bool {
        return true
    }

    private static let hiddenKey = "iCloudHiddenHosts"

    /// Macs removed on this iPhone (or that unpaired it): not added again by themselves. They stay in
    /// the pairing sheet, where the user can add them back.
    private var hiddenICloud: Set<String> {
        get { Set(UserDefaults.standard.stringArray(forKey: Self.hiddenKey) ?? []) }
        set { UserDefaults.standard.set(newValue.sorted(), forKey: Self.hiddenKey) }
    }

    private var myFingerprint: String { DeviceKeychain.identity().fingerprint }

    /// Reads the Macs' entries from iCloud Keychain and brings the list in line with them: new Macs
    /// appear, a Mac that unpaired this iPhone goes. Returns the names of Macs that went that way.
    /// A local read (iOS syncs the Keychain in the background), so it is cheap to call often.
    @discardableResult
    func syncICloud() -> [String] {
        guard let iCloud else { return [] }
        // Can't read right now (locked since restart, or not signed for it): change nothing.
        guard let records = try? iCloud.macRecords() else { return [] }
        iCloudRecords = Dictionary(records.map { ($0.id, $0) }, uniquingKeysWith: { a, b in a.rev >= b.rev ? a : b })
        let me = myFingerprint
        var hidden = hiddenICloud
        var removed: [String] = []
        for r in iCloudRecords.values.sorted(by: { $0.name < $1.name }) {
            guard let invite = r.invite else { continue }
            let listedNow = r.devices.contains(me)
            if let h = hosts.first(where: { $0.hostKey == r.hostKey }) {
                guard var link = h.iCloud else {
                    learnAddresses(h.id, r.addresses)   // paired with a QR code: only where it is found
                    learnRelay(h.id, r.relay)
                    continue
                }
                guard r.rev >= link.rev else { continue }
                if link.paired, link.listed, !listedNow {
                    // Unpaired on the Mac: it leaves this iPhone too, and doesn't come back by itself.
                    hidden.insert(r.id)
                    removed.append(h.name)
                    drop(h.id)
                    continue
                }
                link.rev = r.rev
                if listedNow { link.listed = true; link.paired = true }
                let pending = !link.paired
                update(h.id) {
                    $0.iCloud = link
                    $0.name = r.name
                    $0.port = r.port
                    if pending { $0.addresses = r.addresses }
                }
                if !pending { learnAddresses(h.id, r.addresses) }
                learnRelay(h.id, r.relay)
            } else if !hidden.contains(r.id), canAdd(invite) {
                append(Self.host(from: r, listed: listedNow))
            }
        }
        // The Mac turned this off before allowing this iPhone: nothing left to pair with.
        for h in hosts where h.needsICloudPairing && iCloudRecords[h.iCloud?.hostID ?? ""] == nil { drop(h.id) }
        if hidden != hiddenICloud { hiddenICloud = hidden }
        refreshICloudOffers()
        if let name = removed.first { removedOnMacNotice = name }
        return removed
    }

    private static func host(from r: ICloudMacRecord, listed: Bool) -> SavedHost {
        var host = SavedHost(name: r.name, addresses: r.addresses, port: r.port, hostKey: r.hostKey)
        // Already in the Mac's list (this app was reinstalled; the key lives on in the Keychain): no need to pair again.
        host.iCloud = ICloudLink(hostID: r.id, paired: listed, listed: listed, rev: r.rev)
        if let relay = r.relay, RelayServer(own: relay) != nil { host.relayAsk = relay }
        return host
    }

    func refreshICloudOffers() {
        let offers = iCloudRecords.values.filter { r in !hosts.contains { $0.hostKey == r.hostKey } }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        if offers != iCloudOffers { iCloudOffers = offers }
    }

    /// The user chose a Mac from the pairing sheet (one removed earlier, or one beyond Free's first).
    @discardableResult
    func addFromICloud(_ r: ICloudMacRecord) -> SavedHost? {
        guard r.isValid, !hosts.contains(where: { $0.hostKey == r.hostKey }) else { return nil }
        hiddenICloud.remove(r.id)
        try? iCloud?.clearLeft(hostID: r.id, device: myFingerprint)
        let host = Self.host(from: r, listed: r.devices.contains(myFingerprint))
        append(host)
        refreshICloudOffers()
        return host
    }

    /// Removed here: remember not to add it again, and leave a note in iCloud so the Mac forgets this
    /// iPhone's key and takes it off its entry.
    func leaveICloud(_ link: ICloudLink, name: String) {
        hiddenICloud.insert(link.hostID)
        guard link.paired else { return }   // never allowed there: the Mac holds nothing of ours
        try? iCloud?.leave(ICloudLeftNote(hostID: link.hostID, device: myFingerprint, name: UIDevice.current.name))
    }

    /// The Mac allowed this iPhone: from now on it is an ordinary paired Mac.
    func confirmICloudPaired(_ id: SavedHost.ID) {
        update(id) { $0.iCloud?.paired = true }
    }

    /// The pairing code in the Mac's entry, read now.
    func iCloudCode(for host: SavedHost) -> Data? {
        guard let link = host.iCloud else { return nil }
        syncICloud()
        return iCloudRecords[link.hostID]?.codeData
    }
}

#if DEBUG
/// The simulator can't be tapped from a script: `-SkyhandTestAction <connect|turn|remove|add|allow|deny|pair:<link>>`
/// does at launch what the button would. Debug builds only.
@MainActor
enum DevActions {
    static func run(session: RemoteSession, hosts: HostStore) -> Bool {
        guard let action = UserDefaults.standard.string(forKey: "SkyhandTestAction"), !action.isEmpty else { return false }
        hosts.syncICloud()
        func note(_ what: String) {
            NSLog("SkyhandTest %@: %@ (Macs: %d, offers: %d, iCloud: %@)", action, what, hosts.hosts.count,
                  hosts.iCloudOffers.count, hosts.iCloud == nil ? "none" : "ready")
        }
        switch action {
        case "connect":
            if let h = hosts.hosts.first { session.connect(to: h); note("connecting to \(h.name)") } else { note("no Mac") }
        case "turn":   // away again in the middle of the way in, or after `-turnAfter` milliseconds; in after `-turnWait`
            guard let h = hosts.hosts.first else { note("no Mac"); break }
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(UserDefaults.standard.integer(forKey: "turnWait")))
                session.connect(to: h)
                while !session.showsPicture { try? await Task.sleep(for: .milliseconds(5)) }
                try? await Task.sleep(for: .milliseconds(UserDefaults.standard.object(forKey: "turnAfter") == nil ? 190 : UserDefaults.standard.integer(forKey: "turnAfter")))
                note("turning")
                session.disconnect()
            }
        case "remove":
            if let h = hosts.hosts.first(where: { $0.iCloud != nil }) {
                hosts.remove(h.id)
                note("removed \(h.name), paired \(h.iCloud?.paired ?? false)")
            } else { note("no Mac from iCloud") }
        case "add":
            if let r = hosts.iCloudOffers.first { hosts.addFromICloud(r); note("added \(r.name)") } else { note("no offer") }
        default:
            if action.hasPrefix("pair:"), let url = URL(string: String(action.dropFirst(5))),
               let invite = PairingInvite(url: url) { session.pair(with: invite); note("pairing with a link") } else { note("unknown") }
        }
        return true
    }
}
#endif

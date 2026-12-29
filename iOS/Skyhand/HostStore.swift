import CoreGraphics
import Foundation
import RemoteProtocol
import Security

/// A Mac this device has paired with. Public data only (the host's public key, addresses);
/// this device's private key lives in the Keychain.
struct SavedHost: Codable, Identifiable, Equatable, Hashable {
    var id = UUID()
    var name: String
    /// Best first; the last address that worked is moved to the front.
    var addresses: [String]
    var port: UInt16
    var hostKey: String
    var pairedAt = Date()
    var lastConnected: Date?
    /// How to wake it from sleep (Wake-on-LAN), as the Mac last reported.
    var wake: WakeInfo?
    /// Which Mac it is, as it last reported; nil until the first connection to a version that says so.
    var model: MacModel?
    /// The colours of its desktop picture, and which one of `MacPictures` is that picture. Stay on this device: not in iCloud.
    var light: MacLight?
    var picture: String?
    /// Set when this Mac came from iCloud (same Apple Account) and not from a QR code. See ICloudHosts.swift.
    var iCloud: ICloudLink?
    /// The relay of its owner's own that it is reached through (`RelayServer.text`); nil: Skyhand's. See OwnServer.swift.
    var relay: String?
    /// Another one the Mac says it uses, not answered yet ("": back to Skyhand's), and the last one answered with no.
    var relayAsk: String?
    var relayRefused: String?

    /// Found through iCloud, and the Mac hasn't allowed this iPhone yet: the first connection pairs
    /// (Face ID here, "Allow" on the Mac).
    var needsICloudPairing: Bool { iCloud.map { !$0.paired } ?? false }

    var fingerprint: String { Base64URL.decode(hostKey).map(KeyFingerprint.of) ?? "?" }
    var hostKeyData: Data? { Base64URL.decode(hostKey) }
}

@MainActor
final class HostStore: ObservableObject {
    @Published private(set) var hosts: [SavedHost] = []
    private let defaultsKey = "savedHosts.v1"
    /// Macs on this Apple Account that aren't in the list (removed here, or over Free's one Mac):
    /// offered in the pairing sheet.
    @Published var iCloudOffers: [ICloudMacRecord] = []
    /// A Mac that unpaired this iPhone and so left the list: the home screen says so once.
    @Published var removedOnMacNotice: String?
    /// The Macs' entries as last read from iCloud Keychain, by host id.
    var iCloudRecords: [String: ICloudMacRecord] = [:]
    let iCloud = ICloudPairing.forThisApp

    init() {
        if UserDefaults.standard.data(forKey: defaultsKey) == nil, let (data, last) = LegacyMigration.importedHosts() {
            // First launch of the new app: the Macs the old app was paired with.
            UserDefaults.standard.set(data, forKey: defaultsKey)
            if let last { UserDefaults.standard.set(last, forKey: "lastHostID") }
        }
        if let data = UserDefaults.standard.data(forKey: defaultsKey),
           let list = try? JSONDecoder().decode([SavedHost].self, from: data) {
            hosts = list
        }
        MacPictures.keep(hosts)
    }

    #if DEBUG
    /// Screenshots: demo Macs, not saved.
    func demo(_ list: [SavedHost]) { hosts = list }
    #endif

    func save() {
        if let data = try? JSONEncoder().encode(hosts) { UserDefaults.standard.set(data, forKey: defaultsKey) }
    }

    /// Adds a Mac, or replaces the entry of the same one. Only the same key is the same Mac: a name is just what it
    /// says about itself, so another one with that name gets an entry of its own and takes nobody's place.
    @discardableResult
    func upsert(name: String, addresses: [String], port: UInt16, hostKey: Data, iCloud: ICloudLink? = nil, relay: RelayServer? = nil) -> SavedHost {
        let key = Base64URL.encode(hostKey)
        var host = SavedHost(name: name, addresses: addresses, port: port, hostKey: key)
        host.iCloud = iCloud
        host.relay = relay?.text
        if let i = hosts.firstIndex(where: { $0.hostKey == key }) {
            host.id = hosts[i].id; host.model = hosts[i].model; host.light = hosts[i].light; host.picture = hosts[i].picture
            hosts[i] = host
        } else {
            hosts.append(host)
        }
        save()
        return host
    }

    /// A saved Mac that has this name but another key: the same one after Skyhand was set up anew, or not.
    func namesake(of invite: PairingInvite) -> SavedHost? {
        hosts.contains { $0.fingerprint == invite.hostFingerprint } ? nil : hosts.first { $0.name == invite.hostName }
    }

    /// The Mac to connect to automatically when the app opens (the last one used).
    /// For Siri / the widget: the last Mac used (or the only/first one), ignoring the auto-connect toggle.
    var quickConnectHost: SavedHost? {
        if let raw = UserDefaults.standard.string(forKey: "lastHostID"), let id = UUID(uuidString: raw), let h = host(id) {
            return h
        }
        return hosts.max { ($0.lastConnected ?? .distantPast) < ($1.lastConnected ?? .distantPast) } ?? hosts.first
    }

    var autoConnectHost: SavedHost? {
        guard UserDefaults.standard.object(forKey: "autoConnect") as? Bool ?? true else { return nil }
        // A Mac found through iCloud is paired when the user asks for it, not as the app opens.
        let only = hosts.count == 1 && hosts[0].needsICloudPairing == false ? hosts.first : nil
        guard let raw = UserDefaults.standard.string(forKey: "lastHostID"), let id = UUID(uuidString: raw) else {
            return only
        }
        return host(id).flatMap { $0.needsICloudPairing ? nil : $0 } ?? only
    }

    func markConnected(_ id: SavedHost.ID, via address: String) {
        UserDefaults.standard.set(id.uuidString, forKey: "lastHostID")
        guard let i = hosts.firstIndex(where: { $0.id == id }) else { return }
        hosts[i].lastConnected = Date()
        if address != RelaySettings.marker {   // never put the relay ahead of direct paths
            hosts[i].addresses.removeAll { $0 == address }
            hosts[i].addresses.insert(address, at: 0)
        }
        save()
    }

    /// The Mac reported its current addresses: add new ones (e.g. a new LAN IP) so the same Wi-Fi keeps
    /// working without pairing again. Old ones stay (Tailscale may just be off right now), up to 8.
    func learnAddresses(_ id: SavedHost.ID, _ reported: [String]) {
        guard let i = hosts.firstIndex(where: { $0.id == id }) else { return }
        let new = reported.filter { !$0.isEmpty && !hosts[i].addresses.contains($0) }
        guard !new.isEmpty else { return }
        hosts[i].addresses = Array((hosts[i].addresses + new).prefix(8))
        save()
    }

    /// Removing a Mac that came from iCloud also tells the Mac through iCloud (see `leaveICloud`).
    func remove(_ id: SavedHost.ID) {
        if let h = host(id) {
            if let link = h.iCloud { leaveICloud(link, name: h.name) }
            erase(h)
        }
        hosts.removeAll { $0.id == id }
        MacPictures.keep(hosts)
        save()
        refreshICloudOffers()
    }

    /// What this iPhone kept of a Mac that leaves the list.
    func erase(_ h: SavedHost) {
        PasswordVault.remove(for: h)
    }

    /// Changes one saved Mac in place and saves.
    func update(_ id: SavedHost.ID, _ change: (inout SavedHost) -> Void) {
        guard let i = hosts.firstIndex(where: { $0.id == id }) else { return }
        let before = hosts[i]
        change(&hosts[i])
        if hosts[i] != before { save() }
    }

    func append(_ host: SavedHost) {
        hosts.append(host)
        save()
    }

    func drop(_ id: SavedHost.ID) {
        if let h = host(id) { erase(h) }
        hosts.removeAll { $0.id == id }
        MacPictures.keep(hosts)
        save()
    }

    func host(_ id: SavedHost.ID?) -> SavedHost? { hosts.first { $0.id == id } }

    func setWake(_ id: SavedHost.ID, _ wake: WakeInfo) {
        guard let i = hosts.firstIndex(where: { $0.id == id }), hosts[i].wake != wake else { return }
        hosts[i].wake = wake
        save()
    }
}

/// The desktop pictures of the saved Macs, for the screen of the drawn Mac. They can be private photos: only on this
/// device, encrypted while it is locked, in no backup, and gone with their Mac.
enum MacPictures {
    private static let folder = URL.applicationSupportDirectory.appending(path: "MacPictures", directoryHint: .isDirectory)
    private static func file(_ id: SavedHost.ID) -> URL { folder.appending(path: "\(id.uuidString).jpg") }

    static func save(_ p: MacPicture, for id: SavedHost.ID) -> Bool {
        guard MacPicture.image(p.jpeg) != nil else { return false }
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            var f = folder, v = URLResourceValues()
            v.isExcludedFromBackup = true
            try f.setResourceValues(v)
            try p.jpeg.write(to: file(id), options: [.atomic, .completeFileProtection])
            return true
        } catch { return false }
    }
    static func image(_ id: SavedHost.ID) -> CGImage? { (try? Data(contentsOf: file(id))).flatMap(MacPicture.image) }

    /// Removes those of any other Mac.
    static func keep(_ hosts: [SavedHost]) {
        let ours = Set(hosts.map { file($0.id).lastPathComponent })
        for f in (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? [] where !ours.contains(f.lastPathComponent) {
            try? FileManager.default.removeItem(at: f)
        }
    }
}

/// This device's long-term key: generated once, stored in the Keychain, never leaves the device
/// (not synced to iCloud, not in backups restored to another phone).
enum DeviceKeychain {
    static let service = "com.example.skyhand.device"
    /// The item's name before the rename. It may sit in the previous app's Keychain group, which this
    /// app can read too (LegacyMigration): the key found there is this phone's pairing, so it is kept.
    static let oldService = "local.macremote.client"
    private static let query: [CFString: Any] = [
        kSecClass: kSecClassGenericPassword,
        kSecAttrService: service,
        kSecAttrAccount: "device-identity-ed25519",
    ]

    /// This app's own Keychain group, which its extensions share.
    private static var ownGroup: String? {
        let g = Bundle.main.object(forInfoDictionaryKey: "SkyhandKeychainGroup") as? String ?? ""
        return g.isEmpty ? nil : g
    }

    /// `group` nil: every group this app can read.
    private static func stored(_ service: String, group: String?) -> DeviceIdentity? {
        var q = query
        q[kSecAttrService] = service
        q[kSecReturnData] = true
        if let group { q[kSecAttrAccessGroup] = group }
        var out: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let data = out as? Data else { return nil }
        return try? DeviceIdentity(rawRepresentation: data)
    }

    static func identity() -> DeviceIdentity {
        if let own = ownGroup, let id = stored(service, group: own) { return id }
        // Not in this app's own group yet: the key it had before (under either name, in any group it can
        // read), else a new one. Kept in the own group from now on, where the app's extensions find it too.
        let found = stored(service, group: nil) ?? stored(oldService, group: nil)
        if ownGroup == nil, let found { return found }
        let id = found ?? DeviceIdentity.generate()
        var add = query
        add[kSecValueData] = id.rawRepresentation
        // Available after first unlock so auto-reconnect works while the phone is locked in a pocket.
        add[kSecAttrAccessible] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        if let own = ownGroup {
            add[kSecAttrAccessGroup] = own
            if SecItemAdd(add as CFDictionary, nil) == errSecSuccess || found != nil { return id }
            add[kSecAttrAccessGroup] = nil   // a build without that group (unsigned, simulator): the default one
        }
        SecItemAdd(add as CFDictionary, nil)
        return id
    }

    /// Old versions kept a shared token here; it is no longer used.
    static func removeLegacyToken() {
        SecItemDelete([kSecClass: kSecClassGenericPassword, kSecAttrService: oldService,
                       kSecAttrAccount: "host-token"] as CFDictionary)
    }
}

/// What this phone can reach right now, so connection attempts skip hopeless addresses.
enum NetworkNow {
    /// On Wi-Fi or Ethernet (updated by RemoteSession's path monitor). Assume yes until told otherwise.
    nonisolated(unsafe) static var onLAN = true

    static func canTry(_ address: String) -> Bool {
        if TailscaleCheck.isTailscale(address) { return TailscaleCheck.phoneHasTailscaleAddress() }
        if SkyhandRelay.isIPv6(address) { return !SkyhandRelay.globalIPv6().isEmpty }
        if SkyhandRelay.isPrivate(address) { return onLAN }
        return true
    }
}

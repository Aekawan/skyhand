import Foundation
import RemoteProtocol

/// Persistent host state in ~/Library/Application Support/Skyhand (or --state-dir):
///   host-key           this Mac's Ed25519 private key (mode 0600, like an SSH host key)
///   paired-devices.json public keys of paired devices (not secret). In a build signed with a provisioning
///                       profile this is only a copy: the list that counts is in the Keychain (PairingVault)
/// The host key is a file rather than the Keychain so a rebuilt/re-signed binary never triggers a Keychain
/// prompt that would need someone at the Mac.
final class HostState: @unchecked Sendable {
    struct PairedDevice: Codable, Equatable {
        var name: String
        var publicKey: String
        var pairedAt: Date
        var lastSeen: Date?
        /// Paired through iCloud (same Apple Account) and allowed on this Mac, not with a QR code.
        var iCloud: Bool?
        var fingerprint: String { Base64URL.decode(publicKey).map(KeyFingerprint.of) ?? "?" }
    }

    let directory: URL
    let identity: DeviceIdentity
    private let lock = NSLock()
    private var devices: [PairedDevice]
    private let vault: PairingVault?
    private var listFile: URL { directory.appendingPathComponent("paired-devices.json") }
    /// The vault could not be read: nobody is trusted until it can (tried again when a device asks).
    private var unread = false
    private var nextTry = Date.distantPast
    private var adopting = false
    /// Saves one after another, so an older list never lands on top of a newer one.
    private let saving = NSLock()
    /// Whether the list is out of reach of other programs. The root helper asks (LockTyper).
    private(set) var isProtected = false
    /// Called (on an arbitrary queue) when the paired-device list changes.
    var onChange: (() -> Void)?
    /// The same, for the iCloud entry (ICloudHost), which lists the devices paired through iCloud.
    var onDevicesChanged: (() -> Void)?
    /// Called (on an arbitrary queue) with each device that was unpaired.
    private var removalHandlers: [(PairedDevice) -> Void] = []
    func whenRemoved(_ handler: @escaping (PairedDevice) -> Void) { lock.withLock { removalHandlers.append(handler) } }

    /// The vault didn't take the last change; it is tried again until it does.
    private var unsaved = false
    /// Devices unpaired while the vault didn't take it (removed-devices.json): it still lists them, so they are left
    /// out when it is read. Empty outside of that.
    private struct Removed: Codable { var publicKey: String; var at: Date }
    private var removed: [Removed] = []
    private var removedFile: URL { directory.appendingPathComponent("removed-devices.json") }
    /// Seconds between tries. Tests shorten it.
    var retryAfter: Double = 10
    /// Unpairing isn't finished: the menu says so.
    var removalUnsaved: Bool { lock.withLock { unsaved && !removed.isEmpty } }
    /// The list of devices could not be read yet.
    var isUnread: Bool { lock.withLock { unread } }

    /// ~/Library/Application Support/Skyhand. A Mac set up before the rename keeps using its "MacRemote"
    /// folder where it is: the host key, the paired devices and the root helper's settings all point there.
    static var defaultDirectory: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let current = base.appendingPathComponent("Skyhand", isDirectory: true)
        let old = base.appendingPathComponent("MacRemote", isDirectory: true)
        let fm = FileManager.default
        return !fm.fileExists(atPath: current.path) && fm.fileExists(atPath: old.path) ? old : current
    }

    /// `vault` nil: the file is the list (tests, and builds that are not signed for the Keychain).
    /// `adoptFile`: tests only; see load(adopting:).
    init(directory: URL, vault: PairingVault? = nil, adoptFile: Bool? = nil) throws {
        self.directory = directory
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        let keyURL = directory.appendingPathComponent("host-key")
        if let raw = try? Data(contentsOf: keyURL) {
            identity = try DeviceIdentity(rawRepresentation: raw)
        } else {
            identity = DeviceIdentity.generate()
            try Self.writePrivate(identity.rawRepresentation, to: keyURL)
            remoteLog("host", "created host key \(identity.fingerprint)")
        }
        self.vault = vault
        devices = []
        if vault != nil, let data = try? Data(contentsOf: directory.appendingPathComponent("removed-devices.json")) {
            removed = (try? JSONDecoder().decode([Removed].self, from: data)) ?? []
        }
        adopting = adoptFile ?? (directory.standardizedFileURL == Self.defaultDirectory.standardizedFileURL)
        load()
    }

    private static let adoptedAccount = "adopted"
    private var account: String { "devices-" + SkyhandRelay.hostID(publicKey: identity.publicKey) }

    private static func decode(_ data: Data) -> [PairedDevice]? {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try? decoder.decode([PairedDevice].self, from: data)
    }

    private static func encode(_ list: [PairedDevice]) -> Data? {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try? encoder.encode(list)
    }

    /// Reads the list. `adopting`: a list from before the vault existed may be taken over from the file.
    /// That happens once per Mac and only for the ordinary folder. Afterwards a file never adds a device,
    /// whatever folder or host key Skyhand is started with.
    private func load() {
        let file = (try? Data(contentsOf: listFile)).flatMap(Self.decode) ?? []
        guard let vault else { devices = file; return }
        switch vault.load(account) {
        case .unavailable:
            devices = file
        case .failed(let why):
            unread = true
            nextTry = Date().addingTimeInterval(5)
            remoteLog("pairing", "cannot read the paired devices (\(why)): no device is let in until that works")
        case .found(let data):
            guard let list = Self.decode(data) else {
                remoteLog("pairing", "the saved list of paired devices is damaged: pair again")
                use([], insteadOf: file)
                return
            }
            // Stopped halfway through taking the file over: finish that.
            if adopting, vault.load(Self.adoptedAccount) == .empty { _ = vault.save(Self.adoptedAccount, Data("1".utf8)) }
            use(list, insteadOf: file)
        case .empty:
            switch adopting ? vault.load(Self.adoptedAccount) : .found(Data()) {
            case .empty:
                devices = file
                unread = false
                // The list first: a stop in between only repeats this.
                isProtected = Self.encode(file).map { vault.save(account, $0) && vault.save(Self.adoptedAccount, Data("1".utf8)) } ?? false
                if isProtected { remoteLog("pairing", "the list of paired devices is now protected (\(file.count) carried over)") }
            case .failed(let why):
                unread = true
                nextTry = Date().addingTimeInterval(5)
                remoteLog("pairing", "cannot read the paired devices (\(why)): no device is let in until that works")
            case .found, .unavailable:
                use([], insteadOf: file)
            }
        }
    }

    /// The vault's list counts. A device that is only in the file was not paired here: say so, keep that file
    /// aside, and write the copy anew.
    private func use(_ all: [PairedDevice], insteadOf file: [PairedDevice]) {
        let list = all.filter { d in !removed.contains { $0.publicKey == d.publicKey && $0.at >= d.pairedAt } }
        if list.count != all.count || !removed.isEmpty { tryAgainSoon() }
        devices = list
        unread = false
        isProtected = true
        let known = Set(list.map(\.publicKey))
        let strangers = file.filter { !known.contains($0.publicKey) }
        for d in strangers {
            remoteLog("pairing", "ignored \"\(d.name.prefix(40))\" (\(d.fingerprint)): it is in paired-devices.json but was not paired on this Mac")
        }
        if !strangers.isEmpty, let data = try? Data(contentsOf: listFile) {
            try? data.write(to: directory.appendingPathComponent("paired-devices.ignored.json"), options: .atomic)
        }
        if list != file, let data = Self.encode(list) { try? data.write(to: listFile, options: .atomic) }
    }

    /// With `lock` held: another try at a vault that could not be read.
    private func readAgain() {
        guard unread, Date() >= nextTry else { return }
        load()
    }

    private static func writePrivate(_ data: Data, to url: URL) throws {
        let tmp = url.appendingPathExtension("tmp")
        FileManager.default.createFile(atPath: tmp.path, contents: nil, attributes: [.posixPermissions: 0o600])
        try data.write(to: tmp)
        _ = try FileManager.default.replaceItemAt(url, withItemAt: tmp)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }

    var pairedDevices: [PairedDevice] {
        lock.lock(); defer { lock.unlock() }
        readAgain()
        return devices
    }

    func isPaired(_ key: Data) -> Bool {
        let k = Base64URL.encode(key)
        return pairedDevices.contains { $0.publicKey == k }
    }

    func name(of key: Data) -> String? {
        let k = Base64URL.encode(key)
        return pairedDevices.first { $0.publicKey == k }?.name
    }

    func addDevice(name: String, key: Data, iCloud: Bool = false) {
        let k = Base64URL.encode(key)
        mutate { list in
            list.removeAll { $0.publicKey == k }
            list.append(PairedDevice(name: name, publicKey: k, pairedAt: Date(), lastSeen: Date(),
                                     iCloud: iCloud ? true : nil))
        }
        onDevicesChanged?()
    }

    func touch(_ key: Data) {
        let k = Base64URL.encode(key)
        mutate { list in
            if let i = list.firstIndex(where: { $0.publicKey == k }) { list[i].lastSeen = Date() }
        }
    }

    /// `by`: what removed it, for the log. A phone that can't connect any more is explained there.
    func removeDevice(publicKey: String, by: String) {
        var gone: [PairedDevice] = []
        mutate(removing: publicKey) { list in
            gone = list.filter { $0.publicKey == publicKey }
            list.removeAll { $0.publicKey == publicKey }
        }
        let handlers = lock.withLock { removalHandlers }
        for d in gone { remoteLog("pairing", "removed \"\(d.name)\" (\(d.fingerprint)) from the paired devices: \(by)") }
        onDevicesChanged?()
        for d in gone { handlers.forEach { $0(d) } }
    }

    private func mutate(removing: String? = nil, _ body: (inout [PairedDevice]) -> Void) {
        saving.lock()
        lock.lock()
        readAgain()
        body(&devices)
        // Paired again since: it counts as any other device.
        if removed.contains(where: { r in devices.contains { $0.publicKey == r.publicKey } }) {
            removed.removeAll { r in devices.contains { $0.publicKey == r.publicKey } }
            writeRemoved()
        }
        let snapshot = devices, unread = unread
        lock.unlock()
        // A list that could not be read is not written over: this change lasts until Skyhand quits.
        if !unread, let data = Self.encode(snapshot) {
            if isProtected, let vault { settle(saved: vault.save(account, data), removing: removing) }
            try? data.write(to: listFile, options: .atomic)
        }
        saving.unlock()
        onChange?()
    }

    /// With `saving` held, after each try at the vault.
    private func settle(saved: Bool, removing: String? = nil) {
        lock.lock()
        if saved {
            let late = unsaved || !removed.isEmpty
            unsaved = false
            if !removed.isEmpty { removed = []; writeRemoved() }
            lock.unlock()
            if late { remoteLog("pairing", "the list of paired devices is saved now") }
            return
        }
        if let removing {
            removed.append(Removed(publicKey: removing, at: Date()))
            writeRemoved()
        }
        tryAgainSoon()
        lock.unlock()
        remoteLog("pairing", "the list of paired devices could not be saved\(removing == nil ? "" : " after unpairing a device"): trying again")
    }

    /// With `lock` held.
    private func writeRemoved() {
        if removed.isEmpty { try? FileManager.default.removeItem(at: removedFile); return }
        if let data = try? JSONEncoder().encode(removed) { try? data.write(to: removedFile, options: .atomic) }
    }

    /// With `lock` held.
    private var trying = false
    private func tryAgainSoon() {
        guard !trying else { return }
        trying = true
        unsaved = true
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + retryAfter) { [weak self] in
            guard let self else { return }
            self.saving.lock()
            self.lock.lock()
            self.trying = false
            let snapshot = self.devices, waiting = self.unsaved && !self.unread && self.isProtected
            self.lock.unlock()
            if waiting, let vault = self.vault, let data = Self.encode(snapshot) { self.settle(saved: vault.save(self.account, data)) }
            self.saving.unlock()
            self.onChange?()
        }
    }
}

/// Pairing codes the host currently accepts. A code from the menu (or --pair) lasts 10 minutes
/// and works once; a --pairing-code given on the command line (for scripted tests) lasts for the
/// whole run.
final class PairingCodes: @unchecked Sendable {
    private struct Entry {
        let code: Data
        let expires: Date?
        let singleUse: Bool
    }

    private let lock = NSLock()
    private var entries: [Entry] = []
    private var failures = 0
    /// The code in this Mac's iCloud Keychain entry, while iCloud pairing is on. It stays valid, but a
    /// device that pairs with it still has to be allowed on the Mac (HostServer.needsApproval).
    private var iCloudCode: Data?

    func setICloud(_ code: Data?) {
        lock.lock(); defer { lock.unlock() }
        iCloudCode = code
    }

    func isICloud(_ code: Data) -> Bool {
        lock.lock(); defer { lock.unlock() }
        return iCloudCode == code
    }

    /// Whether a hello's code id names the iCloud code.
    func isICloud(codeID: String?) -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard let codeID, let code = iCloudCode else { return false }
        return PairingInvite.codeID(code) == codeID
    }

    func addPermanent(_ code: Data) {
        lock.lock(); defer { lock.unlock() }
        entries.append(Entry(code: code, expires: nil, singleUse: false))
    }

    /// Replaces any previous one-time code.
    func newOneTimeCode(validFor seconds: TimeInterval = 600) -> (code: Data, expires: Date) {
        let code = PairingInvite.newCode()
        let expires = Date().addingTimeInterval(seconds)
        lock.lock(); defer { lock.unlock() }
        entries.removeAll { $0.singleUse }
        entries.append(Entry(code: code, expires: expires, singleUse: true))
        failures = 0
        return (code, expires)
    }

    var active: [Data] {
        lock.lock(); defer { lock.unlock() }
        let now = Date()
        entries.removeAll { $0.expires.map { $0 < now } ?? false }
        return entries.map(\.code) + (iCloudCode.map { [$0] } ?? [])
    }

    /// Uses a QR code to pair: true only while it is still valid, and only once for a one-time code. A device
    /// proves the code a moment after it was looked up, so it may have been used, withdrawn or switched off
    /// since. The iCloud code never pairs by itself (that takes an answer on the Mac).
    func redeem(_ code: Data) -> Bool {
        lock.lock(); defer { lock.unlock() }
        let now = Date()
        guard code != iCloudCode,
              let i = entries.firstIndex(where: { $0.code == code && ($0.expires.map { $0 >= now } ?? true) }) else { return false }
        if entries[i].singleUse { entries.remove(at: i) }
        return true
    }

    /// After 5 failed pairing attempts the one-time code is withdrawn.
    func recordFailure() {
        lock.lock(); defer { lock.unlock() }
        failures += 1
        if failures >= 5 {
            entries.removeAll { $0.singleUse }
            failures = 0
            remoteLog("pairing", "too many failed pairing attempts — one-time code withdrawn")
        }
    }

    func cancelOneTime() {
        lock.lock(); defer { lock.unlock() }
        entries.removeAll { $0.singleUse }
    }
}

enum HostIdentity {
    static var name: String { Host.current().localizedName ?? ProcessInfo.processInfo.hostName }

    /// IPv4 addresses a client could use, Tailscale (100.64.0.0/10) first.
    static func addresses() -> [(ip: String, interface: String, tailscale: Bool)] {
        var ifaddr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddr) == 0, let first = ifaddr else { return [] }
        defer { freeifaddrs(ifaddr) }
        var out: [(String, String, Bool)] = []
        for ptr in sequence(first: first, next: { $0.pointee.ifa_next }) {
            guard let sa = ptr.pointee.ifa_addr, sa.pointee.sa_family == UInt8(AF_INET) else { continue }
            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            guard getnameinfo(sa, socklen_t(sa.pointee.sa_len), &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0 else { continue }
            let ip = String(cString: host)
            let octets = ip.split(separator: ".").compactMap { Int($0) }
            let tailscale = octets.count == 4 && octets[0] == 100 && (64...127).contains(octets[1])
            if ip.hasPrefix("127.") || ip.hasPrefix("169.254.") { continue }
            out.append((ip, String(cString: ptr.pointee.ifa_name), tailscale))
        }
        // Global IPv6 last: direct from carrier networks that are IPv6-native (like many mobile ones),
        // whenever the home network has IPv6 and its router lets the connection in.
        let v6 = SkyhandRelay.globalIPv6().map { ($0, "ipv6", false) }
        return out.sorted { $0.2 && !$1.2 } + v6
    }

    static func invite(port: UInt16, bind: String?, code: Data, state: HostState) -> PairingInvite {
        var addrs = bind.map { [$0] } ?? addresses().map(\.ip)
        if addrs.isEmpty { addrs = ["127.0.0.1"] }
        return PairingInvite(hostName: name, addresses: addrs, port: port, code: code,
                             hostFingerprint: state.identity.fingerprint, relay: RelayControl.shared.choice.own)
    }
}

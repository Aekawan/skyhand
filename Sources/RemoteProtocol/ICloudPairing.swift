import Foundation
import Security

// Pairing for devices on the same Apple Account, without a QR code.
//
// Each Mac keeps one entry in the user's iCloud Keychain (a synchronizable item in an access group
// the Mac and iPhone apps share). The entry is a long-lived pairing invite: the Mac's name, id, public
// key, addresses and a 128-bit pairing code. iCloud Keychain is end-to-end encrypted and only the
// user's own devices can read it, so holding the code shows a device is on the same Apple Account.
//
// The iPhone reads the entry, lists the Mac, and on the first connection runs the same handshake as
// QR pairing with that code (Pairing.swift): nothing new on the wire except `Challenge.needsApproval`.
// The Mac still asks its user before it trusts a device paired this way.
//
// Removal, either side:
//   on the Mac     the device leaves `devices` in the Mac's entry; the iPhone sees that and drops the Mac
//   on the iPhone  the iPhone leaves a note; the Mac unpairs the device, updates its entry, deletes the note
//
// Each item has one writer (the Mac writes its entry, a phone writes its own notes), so two devices
// never overwrite each other's changes.

/// A Mac's entry in iCloud Keychain.
public struct ICloudMacRecord: Codable, Equatable, Sendable {
    public var v = 1
    /// Goes up with every change, so a device never acts on an older copy than one it has seen.
    public var rev: Int
    /// `SkyhandRelay.hostID` of the Mac's public key.
    public var id: String
    public var name: String
    /// The Mac's long-term public key (base64url).
    public var hostKey: String
    public var addresses: [String]
    public var port: UInt16
    /// The pairing code for devices on this Apple Account (base64url, 16 bytes).
    public var code: String
    /// Key fingerprints of the devices paired through iCloud and allowed on the Mac.
    public var devices: [String]
    public var updated: Date
    /// The relay it uses, as in `MacNow.relay`.
    public var relay: String?

    public init(rev: Int, name: String, hostKey: Data, addresses: [String], port: UInt16, code: Data,
                devices: [String], updated: Date = Date(), relay: String? = nil) {
        self.rev = rev
        self.id = SkyhandRelay.hostID(publicKey: hostKey)
        self.name = name
        self.hostKey = Base64URL.encode(hostKey)
        self.addresses = addresses
        self.port = port
        self.code = Base64URL.encode(code)
        self.devices = devices
        self.updated = updated
        self.relay = relay
    }

    public var hostKeyData: Data? { Base64URL.decode(hostKey).flatMap { $0.count == 32 ? $0 : nil } }
    public var codeData: Data? { Base64URL.decode(code).flatMap { $0.count == PairingConstants.codeLength ? $0 : nil } }

    /// Well-formed, and the id really is this key's id.
    public var isValid: Bool {
        guard v == 1, let key = hostKeyData, codeData != nil, !name.isEmpty, port != 0 else { return false }
        return id == SkyhandRelay.hostID(publicKey: key)
    }

    /// The same thing a QR code carries.
    public var invite: PairingInvite? {
        guard isValid, let key = hostKeyData, let code = codeData else { return nil }
        return PairingInvite(hostName: name, addresses: addresses, port: port, code: code,
                             hostFingerprint: KeyFingerprint.of(key), relay: relay.flatMap(RelayServer.init(own:)))
    }

    /// Same content apart from the revision and date (decides whether the Mac needs to write again).
    public func sameContent(as other: ICloudMacRecord) -> Bool {
        var a = self, b = other
        a.rev = 0; b.rev = 0
        a.updated = .distantPast; b.updated = .distantPast
        return a == b
    }
}

/// "This device removed that Mac", left by the iPhone for the Mac to act on.
public struct ICloudLeftNote: Codable, Equatable, Sendable {
    public var hostID: String
    /// Fingerprint of the device's key.
    public var device: String
    public var name: String
    public var at: Date

    public init(hostID: String, device: String, name: String, at: Date = Date()) {
        self.hostID = hostID
        self.device = device
        self.name = name
        self.at = at
    }
}

public enum ICloudStoreError: Error, Equatable, CustomStringConvertible {
    /// The app isn't signed with the shared Keychain group (see Config and the README).
    case notEntitled
    /// The Keychain can't be read right now (device locked since restart).
    case locked
    case failed(Int32)

    public var description: String {
        switch self {
        case .notEntitled: return "this build is not signed for iCloud Keychain"
        case .locked: return "the Keychain is locked"
        case .failed(let s): return "Keychain error \(s)"
        }
    }
}

/// Where the entries live. The real one is iCloud Keychain; a folder stands in for it in tests.
public protocol ICloudItemStore: Sendable {
    func items(prefix: String) throws -> [(account: String, data: Data)]
    func write(account: String, data: Data) throws
    func delete(account: String) throws
}

/// Synchronizable generic-password items in the access group both apps share.
public struct ICloudKeychainStore: ICloudItemStore {
    public static let service = "skyhand.icloud-pairing"
    public let accessGroup: String

    public init(accessGroup: String) { self.accessGroup = accessGroup }

    private func base(_ account: String? = nil) -> [CFString: Any] {
        var q: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: Self.service,
            kSecAttrAccessGroup: accessGroup,
            kSecAttrSynchronizable: true,
            // macOS: the iOS-style Keychain, the only one that syncs.
            kSecUseDataProtectionKeychain: true,
        ]
        if let account { q[kSecAttrAccount] = account }
        return q
    }

    private static func error(_ status: OSStatus) -> ICloudStoreError {
        switch status {
        case errSecMissingEntitlement: return .notEntitled
        case errSecInteractionNotAllowed: return .locked
        default: return .failed(status)
        }
    }

    public func items(prefix: String) throws -> [(account: String, data: Data)] {
        var q = base()
        q[kSecMatchLimit] = kSecMatchLimitAll
        q[kSecReturnAttributes] = true
        q[kSecReturnData] = true
        var out: CFTypeRef?
        let status = SecItemCopyMatching(q as CFDictionary, &out)
        if status == errSecItemNotFound { return [] }
        guard status == errSecSuccess else { throw Self.error(status) }
        return ((out as? [[String: Any]]) ?? []).compactMap { item in
            guard let account = item[kSecAttrAccount as String] as? String, account.hasPrefix(prefix),
                  let data = item[kSecValueData as String] as? Data else { return nil }
            return (account, data)
        }
    }

    public func write(account: String, data: Data) throws {
        let update = SecItemUpdate(base(account) as CFDictionary, [kSecValueData: data] as CFDictionary)
        if update == errSecSuccess { return }
        guard update == errSecItemNotFound else { throw Self.error(update) }
        var add = base(account)
        add[kSecValueData] = data
        add[kSecAttrLabel] = "Skyhand pairing"
        // Readable while locked after the first unlock, so the Mac can keep its entry current.
        add[kSecAttrAccessible] = kSecAttrAccessibleAfterFirstUnlock
        let status = SecItemAdd(add as CFDictionary, nil)
        guard status == errSecSuccess else { throw Self.error(status) }
    }

    public func delete(account: String) throws {
        let status = SecItemDelete(base(account) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw Self.error(status) }
    }
}

/// A folder of files, one per item. For tests only: nothing here syncs anywhere.
public struct ICloudFolderStore: ICloudItemStore {
    public let directory: URL

    public init(directory: URL) { self.directory = directory }

    public func items(prefix: String) throws -> [(account: String, data: Data)] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        return names.filter { $0.hasPrefix(prefix) }.sorted().compactMap { name in
            (try? Data(contentsOf: directory.appendingPathComponent(name))).map { (name, $0) }
        }
    }

    public func write(account: String, data: Data) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try data.write(to: directory.appendingPathComponent(account), options: .atomic)
    }

    public func delete(account: String) throws {
        let url = directory.appendingPathComponent(account)
        if FileManager.default.fileExists(atPath: url.path) { try FileManager.default.removeItem(at: url) }
    }
}

/// The Mac entries and removal notes, on top of a store.
public struct ICloudPairing: Sendable {
    public let store: any ICloudItemStore

    public init(store: any ICloudItemStore) { self.store = store }

    /// Info.plist key holding the shared access group ("TEAMID.bundle-id.pairing"). Empty or missing:
    /// the build has no iCloud pairing.
    public static let groupInfoKey = "SkyhandPairingGroup"

    /// The app's own iCloud Keychain group, when the build has one.
    public static var bundled: ICloudPairing? {
        guard let group = (Bundle.main.object(forInfoDictionaryKey: groupInfoKey) as? String)?
            .trimmingCharacters(in: .whitespaces), !group.isEmpty, !group.hasPrefix(".") else { return nil }
        return ICloudPairing(store: ICloudKeychainStore(accessGroup: group))
    }

    private static func encoder() -> JSONEncoder {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .iso8601
        e.outputFormatting = [.sortedKeys]
        return e
    }

    private static func decoder() -> JSONDecoder {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }

    private static func macAccount(_ id: String) -> String { "mac.\(id)" }
    private static func leftAccount(_ hostID: String, _ device: String) -> String { "left.\(hostID).\(device)" }

    /// Every Mac on this Apple Account that offers itself. Entries that don't check out are skipped.
    public func macRecords() throws -> [ICloudMacRecord] {
        try store.items(prefix: "mac.").compactMap { item in
            guard let r = try? Self.decoder().decode(ICloudMacRecord.self, from: item.data), r.isValid,
                  item.account == Self.macAccount(r.id) else { return nil }
            return r
        }
    }

    public func macRecord(id: String) throws -> ICloudMacRecord? {
        try macRecords().first { $0.id == id }
    }

    public func publish(_ record: ICloudMacRecord) throws {
        try store.write(account: Self.macAccount(record.id), data: try Self.encoder().encode(record))
    }

    public func removeMacRecord(id: String) throws {
        try store.delete(account: Self.macAccount(id))
    }

    /// Notes left for this Mac by phones that removed it.
    public func leftNotes(hostID: String) throws -> [ICloudLeftNote] {
        try store.items(prefix: "left.\(hostID).").compactMap { item in
            guard let n = try? Self.decoder().decode(ICloudLeftNote.self, from: item.data), n.hostID == hostID,
                  item.account == Self.leftAccount(hostID, n.device) else { return nil }
            return n
        }
    }

    public func leave(_ note: ICloudLeftNote) throws {
        try store.write(account: Self.leftAccount(note.hostID, note.device), data: try Self.encoder().encode(note))
    }

    public func clearLeft(hostID: String, device: String) throws {
        try store.delete(account: Self.leftAccount(hostID, device))
    }
}

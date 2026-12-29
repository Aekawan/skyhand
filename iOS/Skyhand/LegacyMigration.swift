import Foundation
import Security

/// Changing the app's bundle ID without pairing again. An app can't read another app's settings, but two
/// apps of one team can share a Keychain group. So the last build under the previous ID (the same code,
/// built with that ID) leaves its list of Macs in its own Keychain group, and this app, which lists that
/// group too, picks the list up on first launch. This phone's device key is already in that group, where
/// `DeviceKeychain` finds it. Nothing leaves the phone, and none of it is in backups.
///
/// Config/: `SKYHAND_PREVIOUS_BUNDLE_ID` names the previous ID (for anyone else's build it names nothing).
enum LegacyMigration {
    static let previousBundleID = Bundle.main.object(forInfoDictionaryKey: "SkyhandPreviousBundleID") as? String ?? ""
    /// The previous app's Keychain group ("TEAMID.previous-bundle-id").
    static let handoverGroup = Bundle.main.object(forInfoDictionaryKey: "SkyhandPreviousKeychainGroup") as? String ?? ""
    /// This build carries the previous ID: it hands over, and says the new app is the one to use.
    static var isLegacyApp: Bool { !previousBundleID.isEmpty && Bundle.main.bundleIdentifier == previousBundleID }

    private static let service = "com.example.skyhand.handover"
    private static let hostsAccount = "saved-hosts"

    /// Previous-ID build only, on every launch (cheap): keep the handed-over list current.
    static func exportIfLegacy() {
        guard isLegacyApp, !handoverGroup.isEmpty else { return }
        _ = DeviceKeychain.identity()   // make sure the key exists before the list that depends on it
        var bundle: [String: Data] = [:]
        if let hosts = UserDefaults.standard.data(forKey: "savedHosts.v1") { bundle["hosts"] = hosts }
        if let last = UserDefaults.standard.string(forKey: "lastHostID") { bundle["last"] = Data(last.utf8) }
        if let data = try? JSONEncoder().encode(bundle) { put(account: hostsAccount, data) }
    }

    /// Current app: the Mac list the previous app left, if this app has none yet.
    static func importedHosts() -> (hosts: Data, last: String?)? {
        guard !isLegacyApp, !handoverGroup.isEmpty, let data = get(account: hostsAccount),
              let bundle = try? JSONDecoder().decode([String: Data].self, from: data), let hosts = bundle["hosts"] else { return nil }
        return (hosts, bundle["last"].map { String(decoding: $0, as: UTF8.self) })
    }

    private static func put(account: String, _ value: Data) {
        let q: [CFString: Any] = [kSecClass: kSecClassGenericPassword, kSecAttrService: service,
                                  kSecAttrAccount: account, kSecAttrAccessGroup: handoverGroup]
        SecItemDelete(q as CFDictionary)
        var add = q
        add[kSecValueData] = value
        add[kSecAttrAccessible] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        SecItemAdd(add as CFDictionary, nil)
    }

    private static func get(account: String) -> Data? {
        let q: [CFString: Any] = [kSecClass: kSecClassGenericPassword, kSecAttrService: service,
                                  kSecAttrAccount: account, kSecAttrAccessGroup: handoverGroup, kSecReturnData: true]
        var out: CFTypeRef?
        return SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess ? out as? Data : nil
    }
}

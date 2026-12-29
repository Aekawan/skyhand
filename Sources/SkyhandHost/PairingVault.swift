import Foundation
import LocalAuthentication
import RemoteProtocol
import Security

/// Where the list of paired devices is kept so that other programs of the same user cannot add to it.
///
/// paired-devices.json is a plain file: anything running as the user can write itself into it. So the list
/// that counts is an item in the data protection Keychain, in an access group only Skyhand's own signature
/// opens (no prompt, also after an update). The file stays as a copy, for older versions and for people.
protocol PairingVault: Sendable {
    func load(_ account: String) -> PairingVaultResult
    /// false: not saved.
    func save(_ account: String, _ data: Data) -> Bool
}

enum PairingVaultResult: Equatable {
    case found(Data)
    case empty
    /// This build has no Keychain group (not signed with a provisioning profile): the file is all there is.
    case unavailable
    /// The Keychain did not answer as it should. Nothing is known about the list, so nobody is let in on it.
    case failed(String)
}

struct KeychainPairingVault: PairingVault {
    private static let service = "com.example.skyhand.mac.paired"

    /// The app's own group ("<team>.<bundle id>"), which no other app has. nil without a profile.
    static let ownGroup: String? = {
        guard let task = SecTaskCreateFromSelf(nil) else { return nil }
        return SecTaskCopyValueForEntitlement(task, "com.apple.application-identifier" as CFString, nil) as? String
    }()

    private func query(_ account: String, _ group: String) -> [CFString: Any] {
        [kSecClass: kSecClassGenericPassword, kSecUseDataProtectionKeychain: true, kSecAttrAccessGroup: group,
         kSecAttrService: Self.service, kSecAttrAccount: account]
    }

    func load(_ account: String) -> PairingVaultResult {
        guard let group = Self.ownGroup else { return .unavailable }
        var q = query(account, group)
        q[kSecReturnData] = true
        var out: CFTypeRef?
        let status = SecItemCopyMatching(q as CFDictionary, &out)
        switch status {
        case errSecSuccess: return (out as? Data).map { .found($0) } ?? .failed("no data")
        case errSecItemNotFound: return .empty
        default: return .failed("Keychain error \(status)")
        }
    }

    func save(_ account: String, _ data: Data) -> Bool {
        guard let group = Self.ownGroup else { return false }
        let update = SecItemUpdate(query(account, group) as CFDictionary, [kSecValueData: data] as CFDictionary)
        if update == errSecSuccess { return true }
        guard update == errSecItemNotFound else {
            remoteLog("pairing", "could not save the paired devices: Keychain error \(update)")
            return false
        }
        var add = query(account, group)
        add[kSecValueData] = data
        add[kSecAttrLabel] = "Skyhand paired devices"
        // Readable while the screen is locked; stays on this Mac.
        add[kSecAttrAccessible] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        let status = SecItemAdd(add as CFDictionary, nil)
        if status != errSecSuccess { remoteLog("pairing", "could not save the paired devices: Keychain error \(status)") }
        return status == errSecSuccess
    }

    /// `Skyhand --pairing-vault-check`, asked by scripts/make-app.sh of the app it has just signed: writes,
    /// reads and removes an item of its own. Touches no pairing.
    static func printCheck() -> Never {
        guard let group = ownGroup else {
            print("pairing vault: off (no provisioning profile)")
            exit(0)
        }
        let vault = KeychainPairingVault(), account = "check-\(UUID().uuidString)", data = Data("ok".utf8)
        let ok = vault.save(account, data) && vault.load(account) == .found(data)
        let gone = SecItemDelete(vault.query(account, group) as CFDictionary) == errSecSuccess
        print(ok && gone ? "pairing vault: on" : "pairing vault: FAILED (\(vault.load(account)))")
        exit(ok && gone ? 0 : 1)
    }
}

/// Asks for Touch ID or the Mac's password before anything that lets a new device in is shown: someone
/// passing by an unlocked Mac, or a program clicking through the menus, must not get a pairing code.
enum OwnerCheck {
    /// `done` is called on the main thread. A Mac whose account has no password has nothing to ask for.
    static func confirm(reason: String, done: @escaping @MainActor (Bool) -> Void) {
        let context = LAContext()
        var error: NSError?
        guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &error) else {
            let noPassword = (error as? LAError)?.code == .passcodeNotSet
            remoteLog("pairing", noPassword ? "this Mac's account has no password: showing the pairing code without asking"
                                            : "cannot ask for Touch ID or the password: \(error?.localizedDescription ?? "?")")
            DispatchQueue.main.async { MainActor.assumeIsolated { done(noPassword) } }
            return
        }
        context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason) { ok, error in
            if !ok { remoteLog("pairing", "pairing code not shown: \(error?.localizedDescription ?? "not confirmed")") }
            // The context must live until the answer.
            DispatchQueue.main.async { _ = context; MainActor.assumeIsolated { done(ok) } }
        }
    }
}

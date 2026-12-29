import LocalAuthentication
import RemoteClient
import RemoteProtocol
import Security
import SwiftUI

/// The Mac's login password, kept only in this iPhone's Keychain: this device only, only while a passcode
/// is set, and every read needs Face ID / Touch ID / passcode. Never written to a file or log.
enum PasswordVault {
    private static let service = "com.example.skyhand.mac-password"
    /// A password saved before the rename keeps its old name; it is still found, read and removed.
    private static let oldService = "local.macremote.mac-password"

    private static func base(_ host: SavedHost, service: String = service) -> [CFString: Any] {
        [kSecClass: kSecClassGenericPassword, kSecAttrService: service, kSecAttrAccount: host.id.uuidString]
    }

    static func save(_ password: String, for host: SavedHost) -> Bool {
        remove(for: host)
        guard let access = SecAccessControlCreateWithFlags(nil, kSecAttrAccessibleWhenPasscodeSetThisDeviceOnly,
                                                           .userPresence, nil) else { return false }
        var q = base(host)
        q[kSecValueData] = Data(password.utf8)
        q[kSecAttrAccessControl] = access
        return SecItemAdd(q as CFDictionary, nil) == errSecSuccess
    }

    static func remove(for host: SavedHost) {
        SecItemDelete(base(host) as CFDictionary)
        SecItemDelete(base(host, service: oldService) as CFDictionary)
    }

    /// Without prompting.
    static func has(_ host: SavedHost) -> Bool {
        [service, oldService].contains { service in
            let ctx = LAContext()
            ctx.interactionNotAllowed = true
            var q = base(host, service: service)
            q[kSecUseAuthenticationContext] = ctx
            q[kSecReturnAttributes] = true
            let status = SecItemCopyMatching(q as CFDictionary, nil)
            return status == errSecSuccess || status == errSecInteractionNotAllowed
        }
    }

    /// Shows Face ID. Call off the main thread.
    static func read(_ host: SavedHost, reason: String) -> String? {
        let ctx = LAContext()
        ctx.localizedReason = reason
        for service in [service, oldService] {
            var q = base(host, service: service)
            q[kSecUseAuthenticationContext] = ctx
            q[kSecReturnData] = true
            var out: CFTypeRef?
            let status = SecItemCopyMatching(q as CFDictionary, &out)
            if status == errSecSuccess, let d = out as? Data { return String(data: d, encoding: .utf8) }
            if status != errSecItemNotFound { return nil }   // cancelled or failed: don't ask a second time
        }
        return nil
    }
}

/// Talks to the Mac's root unlock helper (port 7421).
@MainActor
final class Unlocker: ObservableObject {
    @Published private(set) var busy = false
    @Published var lastMessage: String?
    /// nil = neutral info, true = worked, false = failed.
    @Published var lastOK: Bool?

    private let identity = DeviceKeychain.identity()

    func unlock(_ host: SavedHost) async { await run(.unlock, host, reason: String(localized: "Unlock \(host.name)")) }
    func authRestart(_ host: SavedHost) async {
        await run(.authRestart, host, reason: String(localized: "Restart \(host.name)"))
    }

    func status(_ host: SavedHost) async -> SecureResult? {
        try? await send(SecureAction(kind: .status), host)
    }

    private func run(_ kind: SecureAction.Kind, _ host: SavedHost, reason: String) async {
        guard !busy else { return }
        busy = true
        defer { busy = false }
        let password = await Task.detached { PasswordVault.read(host, reason: reason) }.value
        guard let password else {
            lastMessage = String(localized: "Face ID wasn't confirmed, or no Mac password is saved.")
            lastOK = false
            return
        }
        lastMessage = kind == .unlock ? String(localized: "Unlocking…") : String(localized: "Sending…")
        lastOK = nil
        do {
            let r = try await send(SecureAction(kind: kind, password: password), host)
            lastMessage = r.message
            lastOK = r.ok
            UINotificationFeedbackGenerator().notificationOccurred(r.ok ? .success : .error)
        } catch UnlockClient.Failure.refused(let text) {
            lastMessage = String(localized: "The Mac declined the request: \(text)")
            lastOK = false
            UINotificationFeedbackGenerator().notificationOccurred(.error)
        } catch {
            lastMessage = String(localized: "Can't reach the unlock helper on the Mac (port 7421). The Mac may be asleep or off, unreachable from this network, or the helper isn't installed.")
            lastOK = false
            UINotificationFeedbackGenerator().notificationOccurred(.error)
        }
    }

    private func send(_ action: SecureAction, _ host: SavedHost) async throws -> SecureResult {
        guard let key = host.hostKeyData else { throw UnlockClient.Failure.refused(String(localized: "this Mac's key is missing. Pair it again.")) }
        var lastError: Error = UnlockClient.Failure.timeout
        for address in host.addresses.prefix(4) {
            do {
                // Once this Mac's helper has sealed an answer, never accept a plain one again (L6).
                let flag = "unlockSealed." + key.base64EncodedString()
                var r = try await UnlockClient().send(action, host: address, hostPort: host.port, identity: identity,
                                                      pinnedHostKey: key, clientName: UIDevice.current.name,
                                                      timeout: action.kind == .status ? 4 : 20,
                                                      requireSealed: UserDefaults.standard.bool(forKey: flag))
                if r.sealed == true {
                    UserDefaults.standard.set(true, forKey: flag)
                } else if action.kind != .status {
                    r.message += "\n" + String(localized: "Update the unlock helper on the Mac: Skyhand Settings › Unlock › Reinstall helper.")
                }
                return r
            } catch UnlockClient.Failure.refused(let text) {
                throw UnlockClient.Failure.refused(text)
            } catch {
                lastError = error
            }
        }
        throw lastError
    }
}

/// Lock state + unlock for one Mac, written for a quick glance: a big card when the Mac is locked,
/// one line when it isn't, rarely used things under "More". Used in the Mac sheet and from the host list.
struct UnlockSection: View {
    let host: SavedHost
    /// What the live session knows (nil when not connected); the helper's own answer wins when it replies.
    var sessionLocked: Bool? = nil
    @StateObject private var unlocker = Unlocker()
    @State private var hasPassword = false
    @State private var editing = false
    @State private var confirmRestart = false
    @State private var password = ""
    @State private var saveError: String?
    @State private var helperState: String?      // "locked" / "unlocked" / "atLoginWindow"
    @State private var helperReachable = true
    @FocusState private var focused: Bool

    private enum Lock { case locked, loginWindow, unlocked, unknown }
    private var lock: Lock {
        switch helperState {
        case "locked": return .locked
        case "atLoginWindow": return .loginWindow
        case "unlocked": return .unlocked
        default:
            if let l = sessionLocked { return l ? .locked : .unlocked }
            return .unknown
        }
    }
    private var needsUnlock: Bool { lock == .locked || lock == .loginWindow }

    var body: some View {
        Section {
            statusCard
            if editing { passwordEditor }
            DisclosureGroup("More") {
                if !editing {
                    Button { editing = true } label: {
                        Label(hasPassword ? String(localized: "Change Mac password") : String(localized: "Set Mac password"), systemImage: "key")
                    }
                }
                if hasPassword {
                    Button(role: .destructive) {
                        PasswordVault.remove(for: host)
                        hasPassword = false
                    } label: { Label("Forget saved password", systemImage: "trash") }
                }
                Button { if hasPassword { confirmRestart = true } else { editing = true } } label: {
                    Label("Restart and sign right back in", systemImage: "arrow.clockwise.circle")
                }
                .disabled(unlocker.busy)
            }
        } footer: {
            Text("The password stays on this iPhone only, and Face ID is required each time it's used.")
        }
        .onAppear { hasPassword = PasswordVault.has(host) }
        .task(id: host.id) { await pollStatus() }
        .onChange(of: needsUnlock) { _, locked in
            // Don't keep an old "unlocked" / error once the state changed.
            if locked, unlocker.lastOK == true { unlocker.lastMessage = nil; unlocker.lastOK = nil }
        }
        .onChange(of: editing) { _, on in if on { DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { focused = true } } }
        .confirmationDialog("Restart \(host.name)?", isPresented: $confirmRestart, titleVisibility: .visible) {
            Button("Restart", role: .destructive) { Task { await unlocker.authRestart(host) } }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Unsaved work may be lost. The Mac will be back in 1–2 minutes, then you can unlock it from here.")
        }
    }

    @ViewBuilder private var statusCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                Image(systemName: needsUnlock ? "lock" : lock == .unlocked ? "lock.open" : "questionmark.circle")
                    .font(.title2.weight(.light))
                    .foregroundStyle(needsUnlock ? Theme.warn : lock == .unlocked ? Theme.ok : .secondary)
                    .frame(width: 32)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.headline)
                    if let sub = subtitle { Text(sub).font(.footnote).foregroundStyle(.secondary) }
                }
            }
            .accessibilityElement(children: .combine)
            if needsUnlock {
                Button {
                    if hasPassword { Task { await unlocker.unlock(host); await refresh() } } else { editing = true }
                } label: {
                    HStack {
                        if unlocker.busy { ProgressView().tint(Theme.onAccent) } else { Image(systemName: "faceid") }
                        Text(hasPassword ? String(localized: "Unlock") : String(localized: "Set a password to unlock"))
                    }
                    .font(.headline)
                    .frame(maxWidth: .infinity, minHeight: Theme.minTarget)
                }
                .buttonStyle(.primary)
                .disabled(unlocker.busy || editing)
            }
            if let m = unlocker.lastMessage {
                Label(m, systemImage: unlocker.lastOK == false ? "exclamationmark.triangle.fill"
                                    : unlocker.lastOK == true ? "checkmark.circle.fill" : "info.circle")
                    .font(.footnote)
                    .foregroundStyle(unlocker.lastOK == false ? Theme.bad : unlocker.lastOK == true ? Theme.ok : Color.secondary)
            }
        }
        .padding(.vertical, 6)
        .listRowBackground(needsUnlock ? Theme.warn.opacity(0.10) : nil)
    }

    private var title: String {
        switch lock {
        case .locked: return String(localized: "Mac is locked")
        case .loginWindow: return String(localized: "Mac is at the login window")
        case .unlocked: return String(localized: "Mac is unlocked")
        case .unknown: return helperReachable ? String(localized: "Checking status…") : String(localized: "Status unavailable")
        }
    }

    private var subtitle: String? {
        switch lock {
        case .locked: return String(localized: "Tap Unlock, then use Face ID")
        case .loginWindow: return String(localized: "Just restarted · Tap Unlock to sign in")
        case .unlocked: return nil
        case .unknown: return helperReachable ? nil : String(localized: "Can't reach the Mac. It may be asleep or off.")
        }
    }

    @ViewBuilder private var passwordEditor: some View {
        SecureField("Mac login password", text: $password)
            .fieldBackground()
            .listRowSeparator(.hidden)
            .textContentType(.password)
            .autocorrectionDisabled()
            .textInputAutocapitalization(.never)
            .focused($focused)
            .submitLabel(.done)
            .onSubmit(save)
        HStack {
            Button("Cancel") { password = ""; saveError = nil; editing = false }
                .buttonStyle(.quiet)
            Spacer()
            Button("Save", action: save)
                .buttonStyle(.primary)
                .disabled(password.isEmpty)
        }
        if let saveError { Text(saveError).font(.footnote).foregroundStyle(Theme.bad) }
    }

    private func pollStatus() async {
        while !Task.isCancelled {
            await refresh()
            try? await Task.sleep(nanoseconds: 3_000_000_000)
        }
    }

    private func refresh() async {
        if let r = await unlocker.status(host) {
            helperState = r.message
            helperReachable = true
        } else {
            helperState = nil
            helperReachable = false
        }
    }
}

extension UnlockSection {
    fileprivate func save() {
        guard !password.isEmpty else { return }
        if PasswordVault.save(password, for: host) {
            password = ""
            saveError = nil
            hasPassword = true
            editing = false
            unlocker.lastMessage = String(localized: "Password saved")
            unlocker.lastOK = true
        } else {
            saveError = String(localized: "Couldn't save. Set an iPhone passcode first.")
        }
    }
}

/// Sheet opened from the host list (e.g. when the Mac is at the login window and the stream can't connect).
struct UnlockSheet: View {
    let host: SavedHost
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        NavigationStack {
            List { UnlockSection(host: host) }
                .themedList()
                .sheetChrome(verbatim: host.name)
        }
        .presentationDetents([.medium, .large])
    }
}

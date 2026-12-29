import AppKit
import Foundation
import RemoteProtocol

/// Keeps this Mac's entry in iCloud Keychain (ICloudPairing.swift), so the user's other devices on
/// the same Apple Account find it without a QR code, and follows what those devices leave there.
///
/// On by default when the build is signed for it. Off: the entry is deleted and its code stops working.
final class ICloudHost: @unchecked Sendable {
    enum Status: Equatable {
        /// This build has no shared Keychain group (see the README: it needs a provisioning profile).
        case unavailable
        case off
        case starting
        /// The entry is in the Keychain. It reaches the other devices when iCloud Keychain is on.
        case published
        case failed(String)
    }

    /// <state dir>/icloud-pairing.json (0600: it holds the pairing code).
    private struct Saved: Codable {
        var enabled = true
        var code: String
        var rev = 0
    }

    private let state: HostState
    private let codes: PairingCodes
    private let port: UInt16
    private let bind: String?
    private let pairing: ICloudPairing?
    private let queue = DispatchQueue(label: "skyhand.icloud", qos: .utility)
    private let lock = NSLock()
    private var saved: Saved
    private var _status: Status
    private var timer: DispatchSourceTimer?
    private var lastWrite = Date.distantPast
    private var lastError: String?
    private let interval: TimeInterval
    /// Called on an arbitrary queue when the status changes.
    var onStatus: (() -> Void)?

    private var fileURL: URL { state.directory.appendingPathComponent("icloud-pairing.json") }
    private var hostID: String { SkyhandRelay.hostID(publicKey: state.identity.publicKey) }

    init(state: HostState, codes: PairingCodes, options: HostOptions, pairing: ICloudPairing?) {
        self.state = state
        self.codes = codes
        self.pairing = pairing
        port = options.port
        bind = options.bindAddress
        interval = options.iCloudDirectory == nil ? 30 : 2   // scripted tests don't wait half a minute
        let url = state.directory.appendingPathComponent("icloud-pairing.json")
        if let data = try? Data(contentsOf: url), let s = try? JSONDecoder().decode(Saved.self, from: data),
           Base64URL.decode(s.code)?.count == PairingConstants.codeLength {
            saved = s
        } else {
            saved = Saved(code: Base64URL.encode(PairingInvite.newCode()))
        }
        _status = pairing == nil ? .unavailable : (saved.enabled ? .starting : .off)
    }

    var available: Bool { pairing != nil }

    var enabled: Bool {
        lock.lock(); defer { lock.unlock() }
        return saved.enabled
    }

    var status: Status {
        lock.lock(); defer { lock.unlock() }
        return _status
    }

    func start() {
        guard pairing != nil else { return }
        state.onDevicesChanged = { [weak self] in self?.syncSoon() }
        state.whenRemoved { [weak self] _ in self?.renewCode() }
        let t = DispatchSource.makeTimerSource(queue: queue)
        // The Keychain has no change notifications: look every 30 s (a local read, no network).
        t.schedule(deadline: .now() + 0.5, repeating: interval)
        t.setEventHandler { [weak self] in self?.sync() }
        t.resume()
        timer = t
    }

    func syncSoon() {
        queue.async { self.sync() }
    }

    /// Off deletes the entry from iCloud and withdraws its code. On makes a new code, so one that was
    /// ever in iCloud before can't be used again.
    func setEnabled(_ on: Bool) {
        queue.async {
            self.lock.lock()
            let changed = self.saved.enabled != on
            self.saved.enabled = on
            if changed && on { self.saved.code = Base64URL.encode(PairingInvite.newCode()) }
            self.lock.unlock()
            if changed {
                self.persist()
                remoteLog("icloud", on ? "pairing through iCloud turned on" : "pairing through iCloud turned off")
            }
            self.sync()
        }
    }

    /// A device that was unpaired may still know the code: the next one to pair needs a new one. Paired devices
    /// don't use it, so nothing changes for them.
    private func renewCode() {
        queue.async {
            guard self.pairing != nil, self.enabled else { return }
            self.lock.lock()
            self.saved.code = Base64URL.encode(PairingInvite.newCode())
            self.lock.unlock()
            self.persist()
            remoteLog("icloud", "a device was unpaired: new pairing code for iCloud")
            self.sync()
        }
    }

    private func persist() {
        lock.lock()
        let snapshot = saved
        lock.unlock()
        guard let data = try? JSONEncoder().encode(snapshot) else { return }
        let url = fileURL
        FileManager.default.createFile(atPath: url.path, contents: data, attributes: [.posixPermissions: 0o600])
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }

    private func set(_ status: Status) {
        lock.lock()
        let changed = _status != status
        _status = status
        lock.unlock()
        if changed { onStatus?() }
    }

    /// Addresses a phone could use, in a steady order so the entry isn't rewritten for nothing.
    private func addresses() -> [String] {
        if let bind { return [bind] }
        var found = HostIdentity.addresses().map(\.ip)
        return Array(found.prefix(6))
    }

    private func sync() {
        guard let pairing else { return }
        lock.lock()
        let s = saved
        lock.unlock()
        let id = hostID
        do {
            guard s.enabled, let code = Base64URL.decode(s.code) else {
                codes.setICloud(nil)
                if try pairing.macRecord(id: id) != nil {
                    try pairing.removeMacRecord(id: id)
                    remoteLog("icloud", "removed this Mac's entry from iCloud Keychain")
                }
                set(.off)
                return
            }
            codes.setICloud(code)

            // Phones that removed this Mac: forget their key too, then clear the note. (Not while the list of devices
            // can't be read: the note would be gone and the device still there.)
            for note in try state.isUnread ? [] : pairing.leftNotes(hostID: id) {
                if let d = state.pairedDevices.first(where: { $0.fingerprint == note.device }), note.at > d.pairedAt {
                    state.removeDevice(publicKey: d.publicKey, by: "this Mac was removed on that device (told through iCloud)")
                }
                try pairing.clearLeft(hostID: id, device: note.device)
            }

            let current = try pairing.macRecord(id: id)
            var addrs = addresses()
            // Offline for a moment: keep what was there rather than publish an entry nobody can reach.
            if addrs.isEmpty, let old = current?.addresses { addrs = old }
            let devices = state.pairedDevices.filter { $0.iCloud == true }.map(\.fingerprint).sorted()
            var wanted = ICloudMacRecord(rev: s.rev, name: HostIdentity.name, hostKey: state.identity.publicKey,
                                         addresses: addrs, port: port, code: code, devices: devices,
                                         relay: RelayControl.shared.choice.told)
            var write = current == nil
            if let current, !current.sameContent(as: wanted) {
                var sameButAddresses = current
                sameButAddresses.addresses = wanted.addresses
                // A new address alone (Wi-Fi came back, an IPv6 address rotated) can wait a minute.
                write = !sameButAddresses.sameContent(as: wanted) || Date().timeIntervalSince(lastWrite) > 60
            }
            if write {
                lock.lock()
                saved.rev = max(saved.rev, current?.rev ?? 0) + 1
                wanted.rev = saved.rev
                lock.unlock()
                persist()
                try pairing.publish(wanted)
                lastWrite = Date()
                remoteLog("icloud", "\(current == nil ? "published" : "updated") this Mac's entry in iCloud Keychain "
                          + "(rev \(wanted.rev), \(devices.count) device(s) paired through iCloud)")
            }
            lastError = nil
            set(.published)
        } catch {
            if case ICloudStoreError.notEntitled = error { codes.setICloud(nil) }
            let text = "\(error)"
            if text != lastError {
                lastError = text
                remoteLog("icloud", "iCloud Keychain: \(text)")
            }
            set(.failed(text))
        }
    }
}

/// "Allow this device?" on the Mac, for a device that pairs through iCloud for the first time.
/// Holding the iCloud code shows the device is on the same Apple Account; this asks the person at the
/// Mac as well, so a stolen iCloud password alone never opens the Mac.
@MainActor
enum DeviceApproval {
    private static var alert: NSAlert?

    /// `done` is called on the main thread with the answer; nothing is called after `cancel()`.
    static func ask(deviceName: String, fingerprint: String, connected: String?, done: @escaping (Bool) -> Void) {
        cancel()
        let signs = CoercionCheck.signs(connectedDevice: connected)
        let a = NSAlert()
        a.alertStyle = signs.isEmpty ? .informational : .critical
        a.messageText = String(localized: "Allow “\(deviceName)” to control this Mac?")
        var text = String(localized: "This device is signed in to your Apple Account and wants to pair with this Mac. Allow it only if it is yours and you have it with you.\n\nDevice key: \(fingerprint)")
        if !signs.isEmpty {
            text += "\n\n" + String(localized: "This Mac may be controlled remotely right now (\(signs.joined(separator: ", "))). If someone asked you to do this, choose Don't Allow.")
        }
        a.informativeText = text
        // Return and Escape both mean no.
        a.addButton(withTitle: String(localized: "Don't Allow"))
        a.addButton(withTitle: String(localized: "Allow"))
        alert = a
        NSApp.activate(ignoringOtherApps: true)
        NSSound(named: "Glass")?.play()
        let answer = a.runModal()
        guard alert === a else { return }   // cancelled while open
        alert = nil
        done(answer == .alertSecondButtonReturn)
    }

    /// The device went away or took too long: take the question down.
    static func cancel() {
        guard let a = alert else { return }
        alert = nil
        NSApp.abortModal()
        a.window.orderOut(nil)
    }
}

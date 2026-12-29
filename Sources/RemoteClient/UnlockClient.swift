import Foundation
import RemoteProtocol

/// One request to the Mac's root unlock helper (host port + 1): handshake as a paired device,
/// send one sealed SecureAction, read the result, close.
public final class UnlockClient: @unchecked Sendable {
    public enum Failure: Error, CustomStringConvertible {
        case unreachable(String)
        case refused(String)
        case timeout
        public var description: String {
            switch self {
            case .unreachable(let s): return String(localized: "Couldn't reach the unlock helper (\(s)). Is it installed on the Mac?")
            case .refused(let s): return s
            case .timeout: return String(localized: "The Mac isn't responding")
            }
        }
    }

    private let queue = DispatchQueue(label: "skyhand.unlock-client")

    public init() {}

    public func send(_ action: SecureAction, host: String, hostPort: UInt16, identity: DeviceIdentity,
                     pinnedHostKey: Data, clientName: String, timeout: TimeInterval = 20,
                     requireSealed: Bool = false) async throws -> SecureResult {
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<SecureResult, Error>) in
            queue.async {
                let conn = MessageConnection(host: host, port: hostPort + UnlockHelperConstants.portOffset, queue: self.queue)
                conn.onlyHandshakeBeforeKeys = true
                let hs = ClientHandshake(identity: identity, pinnedHostKey: pinnedHostKey, pairingCode: nil,
                                         expectedFingerprint: nil)
                var finished = false
                var keys: SessionKeys?
                func finish(_ r: Result<SecureResult, Error>) {
                    guard !finished else { return }
                    finished = true
                    conn.onClose = nil
                    conn.close()
                    cont.resume(with: r)
                }
                conn.onReady = {
                    conn.send(.hello(hs.makeHello(clientName: clientName, transport: .tcp,
                                                  version: UnlockHelperConstants.protocolVersion)))
                }
                conn.onMessage = { message in
                    switch message {
                    case .challenge(let c):
                        do {
                            let (auth, result) = try hs.respond(to: c)
                            keys = result.keys
                            conn.send(.auth(auth))
                            let body = try JSONEncoder().encode(action)
                            conn.send(.secureAction(try result.keys.seal(body, purpose: SecureAction.sealPurpose)))
                        } catch {
                            finish(.failure(Failure.refused("\(error)")))
                        }
                    case .secureResultSealed(let data):
                        guard let keys, let plain = try? keys.open(data, purpose: SecureResult.sealPurpose),
                              var r = try? JSONDecoder().decode(SecureResult.self, from: plain) else {
                            finish(.failure(Failure.refused("bad answer"))); return
                        }
                        r.sealed = true
                        finish(.success(r))
                    case .secureResult(var r):
                        // An old helper. Once this Mac's helper has sealed its answers, a plain one is refused.
                        guard !requireSealed else { finish(.failure(Failure.refused("unsealed answer"))); return }
                        r.sealed = false
                        finish(.success(r))
                    case .error(let text): finish(.failure(Failure.refused(text)))
                    default: break
                    }
                }
                conn.onClose = { error in
                    finish(.failure(Failure.unreachable(error.map { "\($0)" } ?? String(localized: "Connection closed"))))
                }
                conn.start()
                self.queue.asyncAfter(deadline: .now() + timeout) { finish(.failure(Failure.timeout)) }
            }
        }
    }
}

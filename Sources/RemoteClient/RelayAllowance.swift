import Foundation
import Network
import RemoteProtocol

/// How much free relay time a Mac has left today ("LEFT <host id>", see relay/free.go).
public enum RelayAllowance {
    /// Seconds left, or nil when the relay sets no limit, is too old to know the question, or did not answer.
    public static func secondsLeft(_ relay: RelayServer, hostID: String) async -> Int? {
        guard let p = NWEndpoint.Port(rawValue: relay.port) else { return nil }
        let queue = DispatchQueue(label: "skyhand.relay-allowance")
        let nw = NWConnection(host: NWEndpoint.Host(relay.host), port: p, using: RelayTLS.parameters(relay))
        let text: String? = await withCheckedContinuation { done in
            // Everything below runs on `queue`, so `answered` is never raced.
            nonisolated(unsafe) var answered = false
            let finish: @Sendable (String?) -> Void = { text in
                guard !answered else { return }
                answered = true
                nw.cancel()
                done.resume(returning: text)
            }
            nw.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    nw.send(content: Data("LEFT \(hostID)\n".utf8), completion: .idempotent)
                    nw.receive(minimumIncompleteLength: 7, maximumLength: 64) { data, _, _, _ in
                        finish(data.flatMap { String(data: $0, encoding: .utf8) })
                    }
                case .failed: finish(nil)
                default: break
                }
            }
            nw.start(queue: queue)
            queue.asyncAfter(deadline: .now() + 6) { finish(nil) }
        }
        return text.flatMap(parse)
    }

    public static func parse(_ line: String) -> Int? {
        let parts = line.split(whereSeparator: { $0 == " " || $0.isNewline })
        guard parts.count == 2, parts[0] == "LEFT", let n = Int(parts[1]), n >= 0 else { return nil }
        return n
    }
}

/// Whether a Mac can be reached through the relay right now, without starting a session.
public enum RelayPresence {
    /// Dials the Mac and hangs up. The relay closes the line at once when that Mac isn't connected to it, and
    /// keeps it open while it fetches the Mac. Nothing is said to the Mac: a greeting would take the place of
    /// another device that is just connecting. A Mac that has just gone to sleep can count as there until the
    /// relay notices (a few minutes).
    public static func isOnline(_ relay: RelayServer, hostID: String, patience: TimeInterval = 1.5) async -> Bool {
        guard let p = NWEndpoint.Port(rawValue: relay.port) else { return false }
        let queue = DispatchQueue(label: "skyhand.relay-presence")
        let nw = NWConnection(host: NWEndpoint.Host(relay.host), port: p, using: RelayTLS.parameters(relay))
        return await withCheckedContinuation { done in
            // Everything below runs on `queue`, so `answered` is never raced.
            nonisolated(unsafe) var answered = false
            let finish: @Sendable (Bool) -> Void = { there in
                guard !answered else { return }
                answered = true
                nw.cancel()
                done.resume(returning: there)
            }
            nw.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    nw.send(content: SkyhandRelay.dialPreamble(hostID: hostID, pass: nil), completion: .idempotent)
                    nw.receive(minimumIncompleteLength: 1, maximumLength: 64) { data, _, _, _ in
                        finish(!(data ?? Data()).isEmpty)   // closed without a word: not there
                    }
                    queue.asyncAfter(deadline: .now() + patience) { finish(true) }
                case .failed, .cancelled: finish(false)
                default: break
                }
            }
            nw.start(queue: queue)
            queue.asyncAfter(deadline: .now() + 6) { finish(false) }
        }
    }
}

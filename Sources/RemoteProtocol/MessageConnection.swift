import CryptoKit
import Foundation
import Network

/// A framed message channel over a TCP NWConnection.
/// All callbacks run on `queue`, and `send`/`close` must be called on `queue` too.
public final class MessageConnection: @unchecked Sendable {
    public let queue: DispatchQueue
    private let connection: NWConnection
    private var parser: FrameParser = {
        var p = FrameParser()
        p.maxLength = RemoteProtocolConstants.maxUnauthenticatedPayload
        return p
    }()
    private var sendCipher: StreamCipher?
    private var receiveCipher: StreamCipher?
    /// A sealed frame from the peer has been opened: from then on only sealed frames count.
    private var receivedSealed = false
    /// True once every frame in both directions is encrypted.
    public var isEncrypted: Bool { sendCipher != nil }
    public private(set) var isClosed = false
    /// Bytes handed to the socket but not yet processed by the network stack.
    /// The host uses it to drop video frames instead of building up latency.
    public private(set) var queuedBytes = 0

    /// Set by the side that dials a Mac: until the keys are on, only the Mac's challenge (or its reason for
    /// refusing) is let in. Anything else can only come from somebody in between, so it ends the connection.
    public var onlyHandshakeBeforeKeys = false

    /// Raw bytes written before anything else once connected (the relay's "DIAL …" / "ACCEPT …" line).
    public var preamble: Data?
    public var onReady: (() -> Void)?
    public var onMessage: ((Message) -> Void)?
    public var onClose: ((Error?) -> Void)?

    public var remoteDescription: String { "\(connection.endpoint)" }

    /// TCP tuned for interactive streaming: Nagle off, keepalive on.
    public static func tcpParameters() -> NWParameters {
        let tcp = NWProtocolTCP.Options()
        tcp.noDelay = true
        tcp.enableKeepalive = true
        tcp.keepaliveIdle = 10
        tcp.keepaliveInterval = 5
        tcp.keepaliveCount = 3
        let params = NWParameters(tls: nil, tcp: tcp)
        params.serviceClass = .interactiveVideo
        return params
    }

    public init(connection: NWConnection, queue: DispatchQueue) {
        self.connection = connection
        self.queue = queue
    }

    public convenience init(host: String, port: UInt16, queue: DispatchQueue) {
        let nw = NWConnection(host: NWEndpoint.Host(host),
                              port: NWEndpoint.Port(rawValue: port)!,
                              using: Self.tcpParameters())
        self.init(connection: nw, queue: queue)
    }

    public func start() {
        connection.stateUpdateHandler = { [weak self] state in
            guard let self else { return }
            switch state {
            case .ready:
                if let p = self.preamble {
                    self.connection.send(content: p, completion: .contentProcessed { _ in })
                }
                self.onReady?()
            case .failed(let error): self.close(error)
            case .waiting(let error): self.close(error) // e.g. connection refused: don't retry silently
            case .cancelled: self.close(nil)
            default: break
            }
        }
        connection.start(queue: queue)
        receiveLoop()
    }

    private func receiveLoop() {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 1 << 20) { [weak self] data, _, isComplete, error in
            guard let self, !self.isClosed else { return }
            if let data, !data.isEmpty {
                self.parser.append(data)
                do {
                    while !self.isClosed, let (type, payload) = try self.parser.nextFrame() {
                        let message: Message
                        if var cipher = self.receiveCipher {
                            if type == MessageType.error.rawValue {
                                // A peer that rejects the handshake says why in plaintext, before it ever
                                // seals a frame. Once a sealed frame has arrived the session is proven, and a
                                // plaintext error can only be injected: close without showing its words.
                                guard !self.receivedSealed else {
                                    throw ProtocolError.invalid("plaintext frame on an encrypted connection")
                                }
                                self.onMessage?(try Message.decode(type: type, payload: payload))
                                self.close(nil)
                                return
                            }
                            guard type == MessageType.encrypted.rawValue else {
                                throw ProtocolError.invalid("plaintext frame on an encrypted connection")
                            }
                            let inner = try cipher.open(payload)
                            self.receiveCipher = cipher
                            self.receivedSealed = true
                            message = try Self.decodeInner(inner)
                        } else {
                            guard !self.onlyHandshakeBeforeKeys || type == MessageType.challenge.rawValue
                                    || type == MessageType.error.rawValue else {
                                throw ProtocolError.invalid("message before the handshake")
                            }
                            message = try Message.decode(type: type, payload: payload)
                        }
                        self.onMessage?(message)
                    }
                } catch {
                    self.close(error)
                    return
                }
            }
            if let error {
                self.close(error)
            } else if isComplete {
                self.close(nil)
            } else {
                self.receiveLoop()
            }
        }
    }

    /// From now on every frame both ways is sealed with these keys (call right after the handshake,
    /// on `queue`, before sending or handling anything else).
    public func enableEncryption(send: SymmetricKey, receive: SymmetricKey) {
        sendCipher = StreamCipher(key: send)
        receiveCipher = StreamCipher(key: receive)
        parser.maxLength = RemoteProtocolConstants.maxPayloadLength + 64
    }

    private static func decodeInner(_ frame: Data) throws -> Message {
        var r = ByteReader(frame)
        let type = try r.u8()
        let length = Int(try r.u32())
        let payload = r.rest()
        guard payload.count == length else { throw ProtocolError.truncated("inner frame") }
        guard type != MessageType.encrypted.rawValue else { throw ProtocolError.invalid("nested encrypted frame") }
        return try Message.decode(type: type, payload: payload)
    }

    public func send(_ message: Message) {
        guard !isClosed else { return }
        var data: Data
        do {
            data = try message.framed()
            if var cipher = sendCipher {
                let sealed = try cipher.seal(data)
                sendCipher = cipher
                var w = ByteWriter(capacity: RemoteProtocolConstants.headerLength + sealed.count)
                w.u8(MessageType.encrypted.rawValue)
                w.u32(UInt32(sealed.count))
                w.bytes(sealed)
                data = w.data
            }
        } catch {
            remoteLog("net", "encode failed: \(error)")
            return
        }
        queuedBytes += data.count
        connection.send(content: data, completion: .contentProcessed { [weak self] error in
            guard let self else { return }
            self.queuedBytes -= data.count
            if let error { self.close(error) }
        })
    }

    public func close(_ error: Error? = nil) {
        guard !isClosed else { return }
        isClosed = true
        connection.cancel()
        let handler = onClose
        onClose = nil
        onMessage = nil
        onReady = nil
        handler?(error)
    }
}

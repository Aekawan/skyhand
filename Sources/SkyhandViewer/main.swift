import AppKit
import Foundation
import RemoteClient
import RemoteProtocol

if CommandLine.arguments.contains("--nat") {
    print(NATProbe.run(bindPort: UInt16(ProcessInfo.processInfo.environment["NAT_PORT"] ?? "") ?? 0))
    exit(0)
}
var options: ViewerOptions
do {
    options = try ViewerOptions.parse(CommandLine.arguments)
    try options.applyICloud()
} catch {
    FileHandle.standardError.write(Data("error: \(error)\n\n\(ViewerOptions.usage)\n".utf8))
    exit(2)
}
signal(SIGPIPE, SIG_IGN)
StreamClient.raiseOpenFileLimit()
if let kind = options.secureAction { options.runSecure(kind) }
if options.relayLeft {
    guard let keys = try? ViewerKeys(directory: options.stateDirectory), let hostKey = keys.hostKey(for: options.endpoint),
          let relay = options.relayServer else { print("needs --relay and a paired Mac"); exit(1) }
    Task {
        let left = await RelayAllowance.secondsLeft(relay, hostID: SkyhandRelay.hostID(publicKey: hostKey))
        print("free relay seconds left: \(left.map(String.init) ?? "no limit")")
        exit(0)
    }
    dispatchMain()
}
if let stay = options.homeLink {
    guard let keys = try? ViewerKeys(directory: options.stateDirectory), let hostKey = keys.hostKey(for: options.endpoint) else { print("needs a paired Mac"); exit(1) }
    // With a relay only through it, else only to the address.
    let relay = options.relayServer.map { MacLinkClient.Relay($0, pass: nil) }
    let (addresses, port) = (relay == nil ? [options.host] : [], options.port)
    Task {
        do {
            let t = Date()
            let c = try await MacLinkClient.connect(identity: keys.identity, name: "SkyhandViewer", hostKey: hostKey, addresses: addresses, port: port, relay: relay)
            print(String(format: "home link: %@ in %.2f s", c.address == nil ? "through the relay" : "direct", -t.timeIntervalSinceNow))
            Task { for await n in c.news { print("home link: locked \(n.locked) hidden \(n.hidden) muted \(n.muted.map(String.init) ?? "?") picture \(n.picture ?? "none") relay \(n.relay.map { $0.isEmpty ? "the usual" : $0 } ?? "not said")") }; print("home link: ended"); exit(3) }
            let p = try await c.order(.hideScreen)
            print("home link: hide the screen \(p.map { $0.rawValue } ?? "done")")
            try await Task.sleep(for: .seconds(stay))
            if let p = await c.picture(), let i = MacPicture.image(p.jpeg) { print("home link: desktop picture \(p.id), \(i.width)x\(i.height), \(p.jpeg.count / 1000) KB") }
            print("home link: still there")
            exit(0)
        } catch { print("home link: \(error)"); exit(1) }
    }
    dispatchMain()
}
let client: StreamClient
do {
    client = try options.makeClient()
} catch {
    FileHandle.standardError.write(Data("error: \(error)\n".utf8))
    exit(2)
}

if let ctl = options.controls {
    client.onConfig = { _ in
        client.send(.video(on: false))
        if ctl.isEmpty { client.send(.controlsRequest) }
        for (c, v) in ctl { client.send(.setControl(c, value: v)) }
        if let r = options.snapRect {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { client.send(.snapshotRequest(id: "s", rect: r)) }
        }
    }
    var states = 0
    client.onService = { m in
        switch m {
        case .controlsState(let s):
            print("state: curtain \(s.curtain.map(String.init) ?? "-") brightness \(s.brightness.map { String(format: "%.2f", $0) } ?? "-") keyboard \(s.keyboard.map { String(format: "%.2f", $0) } ?? "-") volume \(s.volume.map { String(format: "%.2f", $0) } ?? "-") muted \(s.muted.map(String.init) ?? "-")")
            states += 1
            if options.snapRect == nil, states >= max(1, ctl.count) { exit(0) }
        case .snapshotResult(_, let data, let err):
            if let data { try? data.write(to: URL(fileURLWithPath: "snap.png")); print("snapshot \(data.count) bytes") } else { print("snapshot error \(err ?? "?")") }
            exit(0)
        default: break
        }
    }
    client.start()
    DispatchQueue.main.asyncAfter(deadline: .now() + 30) { print("timeout"); exit(3) }
    dispatchMain()
}

if let r = options.longRect {
    client.onConfig = { _ in client.send(.video(on: false)); client.send(.longCaptureRequest(id: "l", rect: r)) }
    client.onService = { m in
        if case .longCaptureResult(_, let data, let text, let pages, let err) = m {
            if let err { print("long capture error: \(err)"); exit(1) }
            if let data { try? data.write(to: URL(fileURLWithPath: "long.png")) }
            print("pages \(pages), image \(data?.count ?? 0) bytes, text \(text?.count ?? 0) chars")
            print(text?.prefix(1500) ?? "")
            exit(0)
        }
    }
    client.start()
    DispatchQueue.main.asyncAfter(deadline: .now() + 120) { print("timeout"); exit(3) }
    dispatchMain()
}

if options.snapRect != nil || options.watchRect != nil {
    client.onConfig = { _ in
        client.send(.video(on: false))
        if let r = options.snapRect { client.send(.snapshotRequest(id: "s", rect: r)) }
        if let r = options.watchRect { client.send(.watchStart(id: "w", rect: r, label: "test", untilText: ProcessInfo.processInfo.environment["UNTIL"])) }
    }
    client.onService = { m in
        switch m {
        case .snapshotResult(_, let data, let err):
            print("snapshot: \(data.map { "\($0.count) bytes, png=\($0.starts(with: [0x89, 0x50]))" } ?? "error \(err ?? "?")")")
            if options.watchRect == nil { exit(0) }
        case .watchState(let n): print("watching: \(n)")
        default: break
        }
    }
    client.onNotification = { n in print("notification: \(n.title) — \(n.body.prefix(120))"); exit(0) }
    client.start()
    DispatchQueue.main.asyncAfter(deadline: .now() + 90) { print("timeout"); exit(3) }
    dispatchMain()
}

if let put = options.putFile {
    // Upload in chunks (window 4), then download it back and compare.
    let original = try! Data(contentsOf: URL(fileURLWithPath: put))
    let chunk = FileTransferConstants.chunkSize
    let id = UUID().uuidString
    nonisolated(unsafe) var next = 0, acked = 0, saved = "", back = Data()
    let started = Date()
    func sendMore() {
        while next < original.count || (next == 0 && original.isEmpty), next - acked < chunk * FileTransferConstants.window {
            let end = min(original.count, next + chunk)
            client.send(.fileWrite(uploadID: id, directory: "~/Downloads", name: (put as NSString).lastPathComponent,
                                   offset: Int64(next), data: original.subdata(in: next..<end), final: end == original.count))
            next = end
            if end == original.count { break }
        }
    }
    client.onConfig = { _ in client.send(.video(on: false)); sendMore() }
    client.onService = { m in
        switch m {
        case .fileWriteAck(_, let off, let path, let err):
            if let err { print("upload error: \(err)"); exit(1) }
            acked = Int(off) + chunk
            if let path {
                saved = path
                print(String(format: "uploaded %d bytes → %@ in %.2fs", original.count, path, Date().timeIntervalSince(started)))
                client.send(.fileList(path: (path as NSString).deletingLastPathComponent))
                client.send(.fileRead(path: path, offset: 0, length: chunk * 4))
            } else { sendMore() }
        case .fileListing(let p, let entries, _):
            print("listing \(p): \(entries.count) entries, contains: \(entries.contains { $0.name == (saved as NSString).lastPathComponent })")
        case .fileData(_, let off, let data, let total, let err):
            if let err { print("read error: \(err)"); exit(1) }
            guard Int(off) == back.count else { return }
            back.append(data)
            if back.count < total { client.send(.fileRead(path: saved, offset: Int64(back.count), length: chunk * 4)) }
            else { print("downloaded \(back.count) bytes, identical: \(back == original)"); exit(back == original ? 0 : 1) }
        default: break
        }
    }
    client.start()
    DispatchQueue.main.asyncAfter(deadline: .now() + 120) { print("timeout"); exit(3) }
    dispatchMain()
}

if let r = options.ocrRect {
    // Service test: wait for the stream config, then send one request.
    client.onConfig = { _ in client.send(.video(on: false)); client.send(.ocrRequest(id: "t", rect: r)) }
    client.onService = { m in
        if case .ocrResult(_, let text, let error) = m {
            print("OCR:\n\(text ?? "error: \(error ?? "?")")")
            exit(text == nil ? 1 : 0)
        }
    }
    client.start()
    DispatchQueue.main.asyncAfter(deadline: .now() + 240) { print("timeout"); exit(3) }
    dispatchMain()
}

if options.headless {
    let viewer = HeadlessViewer(options: options, client: client)
    viewer.run()
    dispatchMain()
} else {
    let app = NSApplication.shared
    app.setActivationPolicy(.regular)
    let delegate = WindowViewer(options: options, client: client)
    app.delegate = delegate
    app.run()
}

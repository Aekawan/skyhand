import PhotosUI
import QuickLook
import RemoteProtocol
import SwiftUI
import UniformTypeIdentifiers

/// Browse the Mac's folders, download into the app's "From Mac" folder (visible in the Files app),
/// and send photos/files to the Mac. Transfers are chunked and pipelined over the sealed channel.
@MainActor
final class FileStore: ObservableObject {
    struct Transfer: Identifiable {
        let id = UUID().uuidString
        var name: String
        var upload: Bool
        var total: Int64
        var done: Int64 = 0
        var localURL: URL?
        var savedPath: String?
        var error: String?
        var finished = false
        var progress: Double { total > 0 ? Double(done) / Double(total) : (finished ? 1 : 0) }
    }

    @Published var path = ""
    @Published var entries: [FileEntry] = []
    @Published var loading = false
    @Published var error: String?
    @Published var transfers: [Transfer] = []

    private struct Download { var transferID: String; var handle: FileHandle; var url: URL; var next: Int64; var received: Int64; var total: Int64 }
    private struct Upload { var transferID: String; var data: Data; var name: String; var directory: String; var next: Int; var acked: Int }
    private var downloads: [String: Download] = [:]   // by remote path
    private var uploads: [String: Upload] = [:]       // by upload id
    private let chunk = FileTransferConstants.chunkSize

    static var downloadsFolder: URL {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        var dir = docs.appendingPathComponent("From Mac", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        // The Mac has them: no second copy in the iPhone's backup.
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? dir.setResourceValues(values)
        return dir
    }

    func open(_ p: String, send: (ServiceMessage) -> Void) {
        loading = true
        error = nil
        send(.fileList(path: p))
    }

    var parent: String? {
        guard !path.isEmpty, path != "/" else { return nil }
        return (path as NSString).deletingLastPathComponent
    }

    // MARK: Download

    func download(_ entry: FileEntry, send: (ServiceMessage) -> Void) {
        let remote = (path as NSString).appendingPathComponent(entry.name)
        guard downloads[remote] == nil else { return }
        let url = Self.unique(Self.downloadsFolder, ClipItem.safeName(entry.name, fallback: "file"))
        FileManager.default.createFile(atPath: url.path, contents: nil)
        guard let h = try? FileHandle(forWritingTo: url) else { return }
        var t = Transfer(name: entry.name, upload: false, total: entry.size)
        t.localURL = url
        transfers.insert(t, at: 0)
        downloads[remote] = Download(transferID: t.id, handle: h, url: url, next: 0, received: 0, total: entry.size)
        for _ in 0..<FileTransferConstants.window { requestNext(remote, send: send) }
        if entry.size == 0 { requestNext(remote, send: send, force: true) }
    }

    private func requestNext(_ remote: String, send: (ServiceMessage) -> Void, force: Bool = false) {
        guard var d = downloads[remote], d.next < d.total || force else { return }
        send(.fileRead(path: remote, offset: d.next, length: chunk))
        d.next += Int64(chunk)
        downloads[remote] = d
    }

    // MARK: Upload

    func upload(_ data: Data, name: String, send: (ServiceMessage) -> Void) {
        let t = Transfer(name: name, upload: true, total: Int64(data.count))
        transfers.insert(t, at: 0)
        let id = UUID().uuidString
        uploads[id] = Upload(transferID: t.id, data: data, name: name, directory: path, next: 0, acked: 0)
        pump(id, send: send)
    }

    private func pump(_ id: String, send: (ServiceMessage) -> Void) {
        guard var u = uploads[id] else { return }
        while u.next <= u.data.count, u.next - u.acked < chunk * FileTransferConstants.window {
            let end = min(u.data.count, u.next + chunk)
            let last = end == u.data.count
            send(.fileWrite(uploadID: id, directory: u.directory, name: u.name, offset: Int64(u.next),
                            data: u.data.subdata(in: u.next..<end), final: last))
            u.next = last ? u.data.count + 1 : end
        }
        uploads[id] = u
    }

    // MARK: Messages

    func apply(_ m: ServiceMessage, send: (ServiceMessage) -> Void) {
        switch m {
        case .fileListing(let p, let list, let err):
            loading = false
            path = p
            entries = list
            error = err
        case .fileData(let remote, let off, let data, let total, let err):
            guard var d = downloads[remote] else { return }
            if let err { return failDownload(remote, err) }
            do {
                try d.handle.seek(toOffset: UInt64(off))
                try d.handle.write(contentsOf: data)
            } catch { return failDownload(remote, error.localizedDescription) }
            d.received += Int64(data.count)
            d.total = total
            downloads[remote] = d
            update(d.transferID) { $0.done = d.received; $0.total = total }
            if d.received >= total {
                try? d.handle.close()
                downloads[remote] = nil
                update(d.transferID) { $0.finished = true }
            } else {
                requestNext(remote, send: send)
            }
        case .fileWriteAck(let id, let off, let saved, let err):
            guard var u = uploads[id] else { return }
            if let err {
                uploads[id] = nil
                update(u.transferID) { $0.error = err; $0.finished = true }
                return
            }
            u.acked = max(u.acked, Int(off) + chunk)
            uploads[id] = u
            update(u.transferID) { $0.done = Int64(min(u.acked, u.data.count)) }
            if let saved {
                uploads[id] = nil
                update(u.transferID) { $0.savedPath = saved; $0.done = $0.total; $0.finished = true }
                if (saved as NSString).deletingLastPathComponent == path { send(.fileList(path: path)) }
            } else {
                pump(id, send: send)
            }
        default:
            break
        }
    }

    private func failDownload(_ remote: String, _ why: String) {
        guard let d = downloads.removeValue(forKey: remote) else { return }
        try? d.handle.close()
        try? FileManager.default.removeItem(at: d.url)
        update(d.transferID) { $0.error = why; $0.finished = true }
    }

    /// The connection dropped: unfinished transfers can't resume.
    func connectionLost() {
        for remote in downloads.keys { failDownload(remote, String(localized: "Connection lost")) }
        for (id, u) in uploads {
            uploads[id] = nil
            update(u.transferID) { $0.error = String(localized: "Connection lost"); $0.finished = true }
        }
    }

    private func update(_ id: String, _ change: (inout Transfer) -> Void) {
        guard let i = transfers.firstIndex(where: { $0.id == id }) else { return }
        change(&transfers[i])
    }

    static func unique(_ dir: URL, _ name: String) -> URL {
        var url = dir.appendingPathComponent(name)
        let base = (name as NSString).deletingPathExtension, ext = (name as NSString).pathExtension
        var n = 2
        while FileManager.default.fileExists(atPath: url.path) {
            url = dir.appendingPathComponent(ext.isEmpty ? "\(base) (\(n))" : "\(base) (\(n)).\(ext)")
            n += 1
        }
        return url
    }
}

// MARK: - UI

struct FilesView: View {
    @EnvironmentObject var session: RemoteSession
    @ObservedObject var files: FileStore
    @Environment(\.dismiss) private var dismiss
    @AppStorage("agentPausesVideo") private var pausesVideo = true
    @State private var photoItems: [PhotosPickerItem] = []
    @State private var showImporter = false
    @State private var preview: URL?
    @State private var showPhotos = false

    private let places: [(String, String, String)] = [
        (String(localized: "Home"), "~", "house"), ("Desktop", "~/Desktop", "menubar.dock.rectangle"),
        ("Documents", "~/Documents", "doc"), ("Downloads", "~/Downloads", "arrow.down.circle"),
        ("workingspace", "~/workingspace", "hammer"),
    ]

    var body: some View {
        NavigationStack {
            List {
                if !files.transfers.isEmpty {
                    Section("Transfers") {
                        ForEach(files.transfers.prefix(8)) { t in TransferRow(t: t, preview: $preview) }
                    }
                }
                Section {
                    if let p = files.parent {
                        Button { files.open(p) { session.send($0) } } label: {
                            Label("Up to \((p as NSString).lastPathComponent)", systemImage: "arrow.turn.left.up")
                        }
                    }
                    if let e = files.error, !files.entries.isEmpty {
                        Label(e, systemImage: "exclamationmark.triangle").foregroundStyle(Theme.warn)
                    }
                    ForEach(files.entries) { e in
                        Button {
                            if e.isDir {
                                files.open((files.path as NSString).appendingPathComponent(e.name)) { session.send($0) }
                            } else {
                                files.download(e) { session.send($0) }
                            }
                        } label: { EntryRow(e: e) }
                        .tint(.primary)
                        .accessibilityHint(e.isDir ? String(localized: "Opens the folder") : String(localized: "Downloads to this iPhone"))
                    }
                } header: {
                    Text(shortPath(files.path)).textCase(nil).lineLimit(1).truncationMode(.head)
                } footer: {
                    Text("Tap a file to download it to Files › On My iPhone › Skyhand › From Mac. Use + to send photos or files to this folder on the Mac.")
                }
            }
            .overlay { emptyOrError }
            .refreshable { files.open(files.path) { session.send($0) } }
            .themedList()
            .sheetChrome(verbatim: files.path.isEmpty ? String(localized: "Files on Mac") : (files.path as NSString).lastPathComponent)
            .toolbar {
                ToolbarItemGroup(placement: .primaryAction) {
                    Menu {
                        ForEach(places, id: \.1) { p in
                            Button { files.open(p.1) { session.send($0) } } label: { Label(p.0, systemImage: p.2) }
                        }
                    } label: { Image(systemName: "folder") }
                    .accessibilityLabel("Go to folder")
                    Menu {
                        Button { showPhotos = true } label: { Label("Photos and videos", systemImage: "photo.on.rectangle") }
                        Button { showImporter = true } label: { Label("From Files", systemImage: "folder.badge.plus") }
                    } label: { Image(systemName: "plus.circle.fill") }
                    .accessibilityLabel("Send to this folder on the Mac")
                }
            }
            .photosPicker(isPresented: $showPhotos, selection: $photoItems, maxSelectionCount: 20, matching: nil)
            .fileImporter(isPresented: $showImporter, allowedContentTypes: [.item], allowsMultipleSelection: true) { result in
                guard case .success(let urls) = result else { return }
                for url in urls {
                    let scoped = url.startAccessingSecurityScopedResource()
                    defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                    if let data = try? Data(contentsOf: url) {
                        files.upload(data, name: url.lastPathComponent) { session.send($0) }
                    }
                }
            }
            .onChange(of: photoItems) { _, items in
                guard !items.isEmpty else { return }
                photoItems = []
                Task { await sendPhotos(items) }
            }
            .quickLookPreview($preview)
        }
        .onAppear {
            if files.entries.isEmpty { files.open(files.path.isEmpty ? "~/Downloads" : files.path) { session.send($0) } }
            if pausesVideo { session.setVideoPaused(true) }
        }
    }

    /// Loading, a folder that can't be read, or one with nothing in it: each says so, with a next step.
    @ViewBuilder private var emptyOrError: some View {
        if files.entries.isEmpty {
            if files.loading {
                ProgressView("Opening folder…")
            } else if let e = files.error {
                ContentUnavailableView {
                    Label("Can't open this folder", systemImage: "folder.badge.questionmark")
                } description: {
                    Text(e)
                } actions: {
                    Button("Try again") { files.open(files.path) { session.send($0) } }.buttonStyle(.quiet)
                    Button("Go to Downloads") { files.open("~/Downloads") { session.send($0) } }
                        .font(.subheadline.weight(.medium)).foregroundStyle(Theme.secondaryText)
                }
            } else if !files.path.isEmpty {
                ContentUnavailableView {
                    Label("This folder is empty", systemImage: "folder")
                } description: {
                    Text("Tap + to send photos or files here from your iPhone.")
                }
            }
        }
    }

    private func sendPhotos(_ items: [PhotosPickerItem]) async {
        let stamp = DateFormatter()
        stamp.dateFormat = "yyyyMMdd-HHmmss"
        for (i, item) in items.enumerated() {
            guard let data = try? await item.loadTransferable(type: Data.self) else { continue }
            let ext = item.supportedContentTypes.first?.preferredFilenameExtension ?? "jpg"
            let name = "iPhone-\(stamp.string(from: Date()))\(items.count > 1 ? "-\(i + 1)" : "").\(ext)"
            files.upload(data, name: name) { session.send($0) }
        }
    }
}

private struct EntryRow: View {
    let e: FileEntry
    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: e.isDir ? "folder.fill" : icon)
                .foregroundStyle(e.isDir ? Theme.accent : .secondary)
                .frame(width: 26)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(e.name).lineLimit(1).truncationMode(.middle)
                Text(e.isDir ? e.modified.formatted(date: .abbreviated, time: .shortened)
                     : "\(ByteCountFormatter.string(fromByteCount: e.size, countStyle: .file)) · \(e.modified.formatted(date: .abbreviated, time: .shortened))")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            if !e.isDir { Image(systemName: "arrow.down.circle").foregroundStyle(.tint).accessibilityHidden(true) }
        }
        .accessibilityElement(children: .combine)
    }

    private var icon: String {
        switch (e.name as NSString).pathExtension.lowercased() {
        case "png", "jpg", "jpeg", "heic", "gif", "webp": return "photo"
        case "mov", "mp4", "m4v": return "film"
        case "pdf": return "doc.richtext"
        case "zip", "gz", "tar": return "doc.zipper"
        case "swift", "js", "ts", "py", "json", "php", "html", "css", "md": return "chevron.left.forwardslash.chevron.right"
        default: return "doc"
        }
    }
}

private struct TransferRow: View {
    let t: FileStore.Transfer
    @Binding var preview: URL?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Image(systemName: t.upload ? "arrow.up.circle.fill" : "arrow.down.circle.fill")
                    .foregroundStyle(t.error != nil ? Theme.bad : (t.finished ? Theme.ok : Theme.accent))
                    .accessibilityLabel(t.upload ? String(localized: "Upload") : String(localized: "Download"))
                Text(t.name).lineLimit(1).truncationMode(.middle)
                Spacer()
                if t.finished, t.error == nil, let url = t.localURL {
                    Button { preview = url } label: { Image(systemName: "eye").hitTarget() }
                        .buttonStyle(.borderless)
                        .accessibilityLabel(String(localized: "Preview \(t.name)"))
                    ShareLink(item: url) { Image(systemName: "square.and.arrow.up").hitTarget() }
                        .buttonStyle(.borderless)
                        .accessibilityLabel(String(localized: "Share \(t.name)"))
                }
            }
            if let e = t.error {
                Text(e).font(.caption).foregroundStyle(Theme.bad)
            } else if t.finished {
                Text(t.upload ? String(localized: "Sent to \(shortPath(t.savedPath ?? ""))") : String(localized: "Downloaded · \(ByteCountFormatter.string(fromByteCount: t.total, countStyle: .file))"))
                    .font(.caption).foregroundStyle(.secondary)
            } else {
                ProgressView(value: t.progress)
                    .accessibilityLabel(t.upload ? String(localized: "Sending") : String(localized: "Downloading"))
                Text("\(ByteCountFormatter.string(fromByteCount: t.done, countStyle: .file)) / \(ByteCountFormatter.string(fromByteCount: t.total, countStyle: .file))")
                    .font(.caption2).foregroundStyle(.secondary)
            }
        }
    }
}

func shortPath(_ p: String) -> String {
    let parts = p.split(separator: "/")
    if parts.count >= 2, parts[0] == "Users" { return "~/" + parts.dropFirst(2).joined(separator: "/") }
    return p
}

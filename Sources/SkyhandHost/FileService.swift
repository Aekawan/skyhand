import Foundation
import RemoteProtocol

/// Browse, download and upload files for the phone. Runs as the logged-in user, so it reaches exactly
/// what that user can.
final class FileService {
    private var uploads: [String: (handle: FileHandle, path: String, written: Int64)] = [:]

    /// The folder for an upload: the one the phone named.
    private static func uploadDirectory(_ directory: String) throws -> String {
        return resolve(directory.isEmpty ? "~/Downloads" : directory)
    }

    static func resolve(_ path: String) -> String {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        if path.isEmpty || path == "~" { return home }
        return ((path as NSString).expandingTildeInPath as NSString).standardizingPath
    }

    func list(_ path: String) -> ServiceMessage {
        let dir = Self.resolve(path)
        let url = URL(fileURLWithPath: dir, isDirectory: true)
        let keys: [URLResourceKey] = [.isDirectoryKey, .fileSizeKey, .contentModificationDateKey, .isPackageKey]
        do {
            let items = try FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: keys,
                                                                    options: [.skipsHiddenFiles])
            let entries = items.compactMap { u -> FileEntry? in
                guard let v = try? u.resourceValues(forKeys: Set(keys)) else { return nil }
                let isDir = (v.isDirectory ?? false) && !(v.isPackage ?? false)
                return FileEntry(name: u.lastPathComponent, isDir: isDir, size: Int64(v.fileSize ?? 0),
                                 modified: v.contentModificationDate ?? .distantPast)
            }
            .sorted { ($0.isDir ? 0 : 1, $0.name.lowercased()) < ($1.isDir ? 0 : 1, $1.name.lowercased()) }
            return .fileListing(path: dir, entries: entries, error: nil)
        } catch {
            return .fileListing(path: dir, entries: [], error: String(localized: "Couldn't open the folder: \(error.localizedDescription)"))
        }
    }

    func read(_ path: String, offset: Int64, length: Int) -> ServiceMessage {
        let p = Self.resolve(path)
        do {
            let h = try FileHandle(forReadingFrom: URL(fileURLWithPath: p))
            defer { try? h.close() }
            let total = Int64(try h.seekToEnd())
            try h.seek(toOffset: UInt64(max(0, offset)))
            let data = try h.read(upToCount: min(max(length, 1), 4 * FileTransferConstants.chunkSize)) ?? Data()
            return .fileData(path: path, offset: offset, data: data, total: total, error: nil)
        } catch {
            return .fileData(path: path, offset: offset, data: Data(), total: 0, error: error.localizedDescription)
        }
    }

    func write(uploadID: String, directory: String, name: String, offset: Int64, data: Data, final: Bool) -> ServiceMessage {
        do {
            if offset == 0, uploads[uploadID] == nil {
                guard uploads.count < 4 else { throw Failure(String(localized: "Too many uploads at once. Try again when one finishes.")) }
                let dir = try Self.uploadDirectory(directory)
                var safe = (name as NSString).lastPathComponent.replacingOccurrences(of: ":", with: "-")
                if safe == "." || safe == ".." { safe = "file" }
                let path = Self.unique(in: dir, name: safe.isEmpty ? "file" : safe)
                guard FileManager.default.createFile(atPath: path, contents: nil) else {
                    throw Failure(String(localized: "Couldn't create a file in \(dir)"))
                }
                Self.quarantine(path)
                uploads[uploadID] = (try FileHandle(forWritingTo: URL(fileURLWithPath: path)), path, 0)
                remoteLog("files", "receiving \(path)")
            }
            guard var u = uploads[uploadID] else { throw Failure(String(localized: "Upload not found")) }
            guard u.written == offset else { throw Failure(String(localized: "Upload data is out of order")) }
            // Never fill the disk: macOS misbehaves badly with no free space.
            if let free = try? URL(fileURLWithPath: u.path).deletingLastPathComponent()
                .resourceValues(forKeys: [.volumeAvailableCapacityKey]).volumeAvailableCapacity,
               free - data.count < 1_000_000_000 {
                throw Failure(String(localized: "Not enough free space on the Mac."))
            }
            try u.handle.write(contentsOf: data)
            u.written += Int64(data.count)
            uploads[uploadID] = u
            if final {
                try u.handle.close()
                uploads[uploadID] = nil
                remoteLog("files", "saved \(u.path) (\(u.written) bytes)")
                return .fileWriteAck(uploadID: uploadID, offset: offset, savedPath: u.path, error: nil)
            }
            return .fileWriteAck(uploadID: uploadID, offset: offset, savedPath: nil, error: nil)
        } catch {
            if let u = uploads.removeValue(forKey: uploadID) {
                try? u.handle.close()
                try? FileManager.default.removeItem(atPath: u.path)
            }
            return .fileWriteAck(uploadID: uploadID, offset: offset, savedPath: nil, error: error.localizedDescription)
        }
    }

    /// Marks a file from the phone as downloaded, so Gatekeeper checks it before it first opens (L11).
    static func quarantine(_ path: String) {
        let value = String(format: "0083;%08x;Skyhand;", UInt32(Date().timeIntervalSince1970))
        _ = value.withCString { setxattr(path, "com.apple.quarantine", $0, strlen($0), 0, 0) }
    }

    /// Drops half-finished uploads (the phone went away).
    func cancelAll() {
        for u in uploads.values {
            try? u.handle.close()
            try? FileManager.default.removeItem(atPath: u.path)
        }
        uploads.removeAll()
    }

    static func unique(in dir: String, name: String) -> String {
        let fm = FileManager.default
        var path = (dir as NSString).appendingPathComponent(name)
        let base = (name as NSString).deletingPathExtension, ext = (name as NSString).pathExtension
        var n = 2
        while fm.fileExists(atPath: path) {
            path = (dir as NSString).appendingPathComponent(ext.isEmpty ? "\(base) (\(n))" : "\(base) (\(n)).\(ext)")
            n += 1
        }
        return path
    }

    struct Failure: LocalizedError {
        let message: String
        init(_ m: String) { message = m }
        var errorDescription: String? { message }
    }
}

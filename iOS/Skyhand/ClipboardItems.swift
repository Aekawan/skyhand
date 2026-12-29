import RemoteProtocol
import SwiftUI
import UniformTypeIdentifiers

/// Pictures and files on the clipboard, between the Mac and the phone.
///
/// Mac → phone happens on its own: copy a picture or files on the Mac and they're on the phone's
/// clipboard (files also saved to Files › Skyhand › From Mac). Phone → Mac: the paste button in the
/// Mac panel sends whatever is copied (text, a photo, a file) to the Mac's clipboard, ready for ⌘V.
extension RemoteSession {
    func receiveClipboard(_ items: [ClipItem]) {
        guard !items.isEmpty else { return }
        let named = items.filter { $0.name != nil }
        var saved: [String] = []
        if !named.isEmpty {
            let folder = FileStore.downloadsFolder
            for item in named {
                let name = ClipItem.safeName(item.name, fallback: "File")
                let url = Self.unique(folder.appendingPathComponent(name))
                if (try? item.data.write(to: url, options: .atomic)) != nil { saved.append(url.lastPathComponent) }
            }
        }
        UIPasteboard.general.setItems(items.map { [$0.type: $0.data] })
        if named.isEmpty {
            showToast(items.count == 1 ? String(localized: "Image from Mac is on the clipboard. Ready to paste.") : String(localized: "\(items.count) images from Mac are on the clipboard."))
        } else {
            let first = saved.first ?? named[0].name ?? String(localized: "File")
            let what = saved.count > 1 ? String(localized: "\(first) and \(saved.count - 1) more") : first
            showToast(String(localized: "From Mac: \(what). Paste it, or find it in Files › Skyhand › From Mac."))
        }
    }

    /// Sends what the paste button handed over: text as text, anything else as pictures/files.
    func sendPasted(_ providers: [NSItemProvider]) async {
        var items: [ClipItem] = []
        var total = 0
        for (i, p) in providers.prefix(20).enumerated() {
            let types = p.registeredContentTypes
            // Plain text or a link: the existing text path (fast, and types straight into any field).
            if items.isEmpty, providers.count == 1,
               let textType = types.first(where: { $0.conforms(to: .plainText) || $0.conforms(to: .url) }),
               !types.contains(where: { $0.conforms(to: .image) || $0.conforms(to: .fileURL) }) {
                if let text = await Self.loadText(p, textType), !text.isEmpty {
                    sendClipboard(text)
                    showToast(String(localized: "Text sent to the Mac clipboard. Press ⌘V."))
                }
                return
            }
            guard let type = types.first(where: { $0.conforms(to: .image) })
                    ?? types.first(where: { !$0.conforms(to: .text) && !$0.conforms(to: .url) })
                    ?? types.first,
                  let data = await Self.loadData(p, type) else { continue }
            total += data.count
            guard total <= ClipItem.maxTotalBytes else {
                showToast(String(localized: "Over \(ClipItem.maxTotalBytes / 1_048_576) MB. Send it from Files instead."))
                return
            }
            let ext = type.preferredFilenameExtension.map { ".\($0)" } ?? ""
            var name = p.suggestedName ?? ((type.conforms(to: .image) ? "Image" : "File") + (providers.count > 1 ? " \(i + 1)" : ""))
            if (name as NSString).pathExtension.isEmpty { name += ext }
            items.append(ClipItem(name: name, type: type.identifier, data: data))
        }
        guard !items.isEmpty else { showToast(String(localized: "Nothing on the clipboard can be sent")); return }
        send(.clipboardItems(items))
        let images = items.allSatisfy { UTType($0.type)?.conforms(to: .image) == true }
        showToast(images
            ? String(localized: "Images sent to the Mac clipboard. Press ⌘V. Also saved in Downloads › Skyhand.")
            : String(localized: "Files sent to the Mac clipboard. Press ⌘V. Also saved in Downloads › Skyhand."))
    }

    private static func loadData(_ p: NSItemProvider, _ type: UTType) async -> Data? {
        await withCheckedContinuation { c in
            _ = p.loadDataRepresentation(for: type) { data, _ in c.resume(returning: data) }
        }
    }

    private static func loadText(_ p: NSItemProvider, _ type: UTType) async -> String? {
        guard let data = await loadData(p, type) else { return nil }
        if type.conforms(to: .url), let url = URL(dataRepresentation: data, relativeTo: nil) { return url.absoluteString }
        return String(data: data, encoding: .utf8)
    }

    private static func unique(_ url: URL) -> URL {
        let fm = FileManager.default
        guard fm.fileExists(atPath: url.path) else { return url }
        let base = url.deletingPathExtension().lastPathComponent, ext = url.pathExtension
        for n in 2...999 {
            let c = url.deletingLastPathComponent().appendingPathComponent("\(base) \(n)" + (ext.isEmpty ? "" : ".\(ext)"))
            if !fm.fileExists(atPath: c.path) { return c }
        }
        return url
    }
}

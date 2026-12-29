import Photos
import RemoteProtocol
import SwiftUI

/// The floating button at the bottom corner: select part of the screen, joystick, saved spots,
/// files (and, in the full build, agents) without reaching for the top bar.
struct QuickFab: View {
    @EnvironmentObject var session: RemoteSession
    @Binding var showPad: Bool
    let openFiles: () -> Void

    var body: some View {
        SteadyMenu(title: String(localized: "Quick actions"),
                   value: session.watchCount > 0 ? String(localized: "Areas being watched: \(session.watchCount)") : "",
                   rows: rows) {
            Image(systemName: "circle.grid.2x2")
                .font(.system(size: 19, weight: .regular))
                .foregroundStyle(.white)
                .frame(width: 54, height: 54)
                .floatingChrome(Circle())
                .overlay(alignment: .topTrailing) {
                    if session.watchCount > 0 {
                        Circle().fill(Theme.accent).frame(width: 9, height: 9).offset(x: -6, y: 6)
                    }
                }
                .shadow(color: .black.opacity(0.3), radius: 12, y: 4)
        }
    }

    private func rows() -> [UIMenuElement] {
        let session = session
        var rows = [
            MenuRow.item(TextSelectionOverlay.menuTitle, "viewfinder") { session.ocr = .selecting },
            MenuRow.item(showPad ? String(localized: "Hide joystick") : String(localized: "Joystick"), "gamecontroller") {
                withAnimation { showPad.toggle() }
            },
        ]
        if !session.savedSpots.isEmpty {
            rows.append(MenuRow.section(String(localized: "Saved areas"), session.savedSpots.map(spotRow)))
        }
        rows.append(MenuRow.item(session.screenHidden ? String(localized: "Show Mac screen") : String(localized: "Hide Mac screen"),
                                 session.screenHidden ? "sun.max" : "eye.slash") {
            session.screenHidden ? session.showMacScreen() : session.hideMacScreen()
        })
        // The volume is read when a row is tapped: it may have changed on the Mac since the menu opened.
        let muted = session.macControls?.muted == true
        rows.append(MenuRow.submenu(String(localized: "Mac sound"), "speaker.wave.2", [
            MenuRow.item(muted ? String(localized: "Unmute") : String(localized: "Mute"), "speaker.slash") { session.setControl(.muted, muted ? 0 : 1) },
            MenuRow.item(String(localized: "Volume up"), "speaker.plus") { session.setControl(.volume, min(1, (session.macControls?.volume ?? 0.5) + 0.1)) },
            MenuRow.item(String(localized: "Volume down"), "speaker.minus") { session.setControl(.volume, max(0, (session.macControls?.volume ?? 0.5) - 0.1)) },
        ]))
        var more: [UIMenuElement] = []
        more += [
            MenuRow.item(String(localized: "Send text, passwords, codes"), "paperplane") { session.showSend = true },
            MenuRow.item(String(localized: "Files on Mac"), "folder", openFiles),
            MenuRow.item(String(localized: "Keyboard"), "keyboard") { session.toggleKeyboard?() },
        ]
        if session.watchCount > 0 {
            more.append(MenuRow.item(String(localized: "Stop all watches (\(session.watchCount))"), "eye.slash", destructive: true) {
                session.send(.watchStop(id: nil))
            })
        }
        rows.append(MenuRow.section("", more))
        return rows
    }

    private func spotRow(_ spot: SavedSpot) -> UIMenuElement {
        let session = session
        var rows = [
            MenuRow.item(spot.until.map { String(localized: "Watch for \"\($0)\"") } ?? String(localized: "Watch for changes"), "eye") {
                session.watch(spot.rect, label: spot.name, until: spot.until)
            },
            MenuRow.item(String(localized: "Other ways to watch…"), "eye.circle") { session.watchSetup = spot.rect },
            MenuRow.item(String(localized: "Copy text"), "doc.on.doc") { session.readText(in: spot.rect) },
            MenuRow.item(String(localized: "Copy as image"), "photo.on.rectangle") { session.snapshot(spot.rect, .copy) },
            MenuRow.item(String(localized: "Long capture"), "arrow.down.doc") { session.captureLong(spot.rect) },
        ]
        rows.append(MenuRow.item(String(localized: "Remove this area"), "trash", destructive: true) {
            session.savedSpots.removeAll { $0.id == spot.id }
        })
        return MenuRow.submenu(spot.name, "bookmark", rows)
    }
}

/// How to watch a part of the screen: any change, or until some words appear. Can save the spot.
struct WatchSetupSheet: View {
    @EnvironmentObject var session: RemoteSession
    @Environment(\.dismiss) private var dismiss
    let rect: NormRect
    @State private var untilText = false
    @State private var words = ""
    @State private var save = false
    @State private var name = ""

    private let presets = ["succeeded", "error", "failed", "done", "เสร็จ", "complete"]

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker("Notify when", selection: $untilText) {
                        Text("It changes").tag(false)
                        Text("Words appear").tag(true)
                    }
                    .pickerStyle(.segmented)
                } footer: {
                    Text(untilText
                         ? String(localized: "Your Mac reads the text in this area each time it changes and lets you know when any of these words appears. Separate words with commas.")
                         : String(localized: "You’ll be notified when this area changes and settles, along with the text in it."))
                }
                if untilText {
                    Section("Words to watch for") {
                        TextField("e.g. Build succeeded, error", text: $words)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack {
                                ForEach(presets, id: \.self) { p in
                                    Button(p) { add(p) }.buttonStyle(.quiet).controlSize(.small)
                                }
                            }
                        }
                    }
                }
                Section {
                    Toggle("Save this area for later", isOn: $save)
                    if save { TextField("Name, e.g. Build log", text: $name) }
                }
            }
            .themedList()
            .navigationTitle("Watch this area")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Start watching") {
                        let until = untilText ? words : nil
                        let label = name.trimmingCharacters(in: .whitespaces)
                        if save { session.saveSpot(rect, name: label, until: until) }
                        session.watch(rect, label: label.isEmpty ? String(localized: "Watched area") : label, until: until)
                        dismiss()
                    }
                    .disabled(untilText && words.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
        }
        .presentationDetents([.medium, .large])
    }

    private func add(_ w: String) {
        let have = words.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
        guard !have.contains(w) else { return }
        words = (have.filter { !$0.isEmpty } + [w]).joined(separator: ", ")
    }
}

/// A long (scrolled and stitched) capture: the tall image and its text.
struct LongCaptureSheet: View {
    @EnvironmentObject var session: RemoteSession
    @Environment(\.dismiss) private var dismiss
    let result: LongCaptureResult
    @State private var tab = 0

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                Picker("Show", selection: $tab) {
                    Text("Text").tag(0)
                    Text("Image (\(result.pages) pages)").tag(1)
                }
                .pickerStyle(.segmented)
                .padding()
                if tab == 0 {
                    if result.text.isEmpty {
                        ContentUnavailableView("No text found", systemImage: "text.magnifyingglass",
                                               description: Text("The capture has no readable text. The image may still have what you need."))
                    } else {
                        ScrollView {
                            Text(result.text)
                                .font(.system(.footnote, design: .monospaced))
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.horizontal)
                        }
                    }
                } else if let image = result.image {
                    ScrollView {
                        Image(uiImage: image).resizable().scaledToFit()
                            .accessibilityLabel("Captured image")
                    }
                } else {
                    ContentUnavailableView("No image", systemImage: "photo",
                                           description: Text("The image couldn't be put together. Try a long capture again."))
                }
                actions.padding()
            }
            .themedList()
            .sheetChrome("Long capture")
        }
    }

    private var actions: some View {
        HStack(spacing: 10) {
            Button {
                UIPasteboard.general.string = result.text
                session.showToast(String(localized: "Text copied"))
            } label: { Label("Text", systemImage: "doc.on.doc").frame(maxWidth: .infinity) }
            Button {
                if let i = result.image { UIPasteboard.general.image = i; session.showToast(String(localized: "Image copied")) }
            } label: { Label("Image", systemImage: "photo.on.rectangle").frame(maxWidth: .infinity) }
            Button {
                guard let data = result.data else { return }
                PHPhotoLibrary.shared().performChanges({
                    PHAssetCreationRequest.forAsset().addResource(with: .photo, data: data, options: nil)
                }) { ok, _ in
                    Task { @MainActor in session.showToast(ok ? String(localized: "Saved to Photos") : String(localized: "Couldn’t save. Check Photos access in Settings.")) }
                }
            } label: { Label("Save", systemImage: "square.and.arrow.down").frame(maxWidth: .infinity) }
        }
        .buttonStyle(.quiet)
        .controlSize(.large)
        .labelStyle(VerticalLabel())
    }
}

private struct VerticalLabel: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        VStack(spacing: 4) { configuration.icon; configuration.title.font(.caption) }
    }
}
extension NormRect: @retroactive Identifiable { public var id: String { "\(x),\(y),\(width),\(height)" } }

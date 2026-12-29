import RemoteProtocol
import SwiftUI

/// Live Preview as the phone sees it: the Mac's windows, to stream one of them on its own.
/// (In the full build this object also carries Agent Bridge and Guardian: see the Pro folder.)
@MainActor
final class BridgeStore: ObservableObject {
    @Published var windows: [MacWindow] = []
    @Published var windowsLoaded = false

    /// Handles the messages this object is for; false for anything else.
    func apply(_ m: ServiceMessage, session: RemoteSession) -> Bool {
        switch m {
        case .windowList(let list):
            windows = list
            windowsLoaded = true
            return true
        default:
            return false
        }
    }

    func requestWindows(session: RemoteSession) {
        windowsLoaded = false
        session.send(.windowListRequest)
    }

    func reset() {
    }
}

extension RemoteSession {
    var liveWindow: MacWindow? { streamConfig?.window }
}

// MARK: - Live Preview

/// Choose one Mac window to stream on its own (Simulator, a browser, the agent's terminal).
struct WindowPickerSheet: View {
    @EnvironmentObject private var session: RemoteSession
    @ObservedObject var bridge: BridgeStore
    @Environment(\.dismiss) private var dismiss

    private let columns = [GridItem(.adaptive(minimum: 150), spacing: Theme.Space.s)]

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: Theme.Space.m) {
                    Text("Stream one window instead of the whole screen. Taps and typing go into that window, even when other windows cover it on the Mac.")
                        .font(.subheadline)
                        .foregroundStyle(Theme.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)

                    Button {
                        session.selectWindow(nil)
                        dismiss()
                    } label: {
                        HStack(spacing: Theme.Space.s) {
                            Image(systemName: "display")
                                .font(.system(size: 17, weight: .medium))
                                .frame(width: 32, height: 32)
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Whole screen").font(Theme.TextStyle.rowTitle)
                                Text("Full control of the Mac").font(Theme.TextStyle.detail).foregroundStyle(Theme.secondaryText)
                            }
                            Spacer()
                            if session.liveWindow == nil {
                                Image(systemName: "checkmark").foregroundStyle(Theme.accent)
                            }
                        }
                        .padding(Theme.Space.s)
                        .background(Theme.surface, in: RoundedRectangle(cornerRadius: Theme.Radius.card - 4, style: .continuous))
                    }
                    .buttonStyle(.plain)

                    if !bridge.windowsLoaded {
                        HStack(spacing: Theme.Space.s) {
                            ProgressView()
                            Text("Looking at the Mac's windows…").foregroundStyle(Theme.secondaryText)
                        }
                        .frame(maxWidth: .infinity, minHeight: 160)
                    } else if bridge.windows.isEmpty {
                        Text("No windows open on the Mac's screen.")
                            .foregroundStyle(Theme.secondaryText)
                            .frame(maxWidth: .infinity, minHeight: 160)
                    } else {
                        LazyVGrid(columns: columns, spacing: Theme.Space.s) {
                            ForEach(bridge.windows) { w in
                                WindowTile(window: w, selected: session.liveWindow?.id == w.id) {
                                    session.selectWindow(w.id)
                                    dismiss()
                                }
                            }
                        }
                    }
                }
                .padding(Theme.Space.page)
            }
            .background(Theme.background.ignoresSafeArea())
            .refreshable { bridge.requestWindows(session: session) }
            .sheetChrome("Show one window")
        }
        .onAppear { bridge.requestWindows(session: session) }
    }
}

private struct WindowTile: View {
    let window: MacWindow
    let selected: Bool
    let pick: () -> Void

    var body: some View {
        Button(action: pick) {
            VStack(alignment: .leading, spacing: 6) {
                ZStack {
                    Theme.raised
                    if let data = window.thumbnail, let image = UIImage(data: data) {
                        Image(uiImage: image).resizable().scaledToFit()
                    } else {
                        Image(systemName: "macwindow").font(.title2).foregroundStyle(Theme.tertiaryText)
                    }
                }
                .frame(height: 96)
                .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.control, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: Theme.Radius.control, style: .continuous)
                    .strokeBorder(selected ? Theme.accent : Theme.hairline, lineWidth: selected ? 2 : 1))
                Text(verbatim: window.app)
                    .font(.footnote.weight(.semibold))
                    .lineLimit(1)
                Text(verbatim: window.title.isEmpty ? "\(window.width) × \(window.height)" : window.title)
                    .font(.caption)
                    .foregroundStyle(Theme.secondaryText)
                    .lineLimit(1)
            }
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
    }
}

/// Shown while one window is streamed: which, and the way back to the whole screen.
struct LivePreviewPill: View {
    @EnvironmentObject private var session: RemoteSession
    let window: MacWindow

    var body: some View {
        SteadyMenu(title: String(localized: "Showing one window: \(window.app). Open for the whole screen."), rows: { [session] in
            [MenuRow.item(String(localized: "Whole screen"), "display") { session.selectWindow(nil) }]
        }) {
            Label(window.app, systemImage: "macwindow")
                .lineLimit(1)
                .chromePill()
        }
    }
}

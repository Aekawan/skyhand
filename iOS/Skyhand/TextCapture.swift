import RemoteProtocol
import SwiftUI
import Translation

/// Drag a box over the Mac screen, then choose what to do with that part.
struct TextSelectionOverlay: View {
    /// Its name in the menus.
    static var menuTitle: String {
        String(localized: "Drag to capture")
    }

    @EnvironmentObject var session: RemoteSession
    @State private var start: CGPoint?
    @State private var current: CGPoint?
    @State private var naming = false
    @State private var spotName = ""

    var body: some View {
        GeometryReader { geo in
            let frame = geo.frame(in: .global)
            ZStack(alignment: .top) {
                Color.black.opacity(0.25)
                if let r = drawn {
                    Rectangle()
                        .fill(Theme.accent.opacity(0.08))
                        .overlay(Rectangle().strokeBorder(Theme.accent, lineWidth: 1.5))
                        .frame(width: r.width, height: r.height)
                        .position(x: r.midX - frame.minX, y: r.midY - frame.minY)
                }
                HStack(spacing: Theme.Space.xs + 2) {
                    Image(systemName: "viewfinder").accessibilityHidden(true)
                    Text(selectedRect == nil ? String(localized: "Drag over the part you want") : String(localized: "Pick one below, or drag again"))
                        .lineLimit(2)
                    Spacer()
                    if selectedRect != nil {
                        Button { naming = true } label: { Image(systemName: "bookmark").hitTarget() }
                            .buttonStyle(.plain)
                            .accessibilityLabel("Save this spot")
                    }
                    Button("Cancel") { session.ocr = .idle }
                        .buttonStyle(QuietButtonStyle())
                }
                .font(.subheadline.weight(.medium))
                .foregroundStyle(.white)
                .padding(.leading, Theme.Space.m).padding(.trailing, Theme.Space.xxs).padding(.vertical, Theme.Space.xxs)
                .floatingChrome(Capsule())
                .overlayTypeLimit()
                .frame(maxWidth: 560)
                // Below the camera, which would cover the words.
                .padding(.top, max(8, cameraInset)).padding(.horizontal, 12)

                if let (norm, _) = selectedRect {
                    VStack { Spacer(); ActionPanel(rect: norm).overlayTypeLimit() }
                        .padding(.bottom, 18)
                }
            }
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 4, coordinateSpace: .global)
                    .onChanged { v in
                        if start == nil { start = v.startLocation; session.ocr = .selecting }
                        current = v.location
                    }
                    .onEnded { _ in finish() }
            )
        }
        .ignoresSafeArea()
        .alert("Save this spot", isPresented: $naming) {
            TextField("Name, like Build log", text: $spotName)
            Button("Save") {
                if let (n, _) = selectedRect { session.saveSpot(n, name: spotName) }
                spotName = ""
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Use it again from the floating button to watch, copy text, or take a long capture in one tap.")
        }
    }

    /// This view fills the whole window, so SwiftUI no longer tells it about the safe area.
    private var cameraInset: CGFloat {
        UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.keyWindow }.first?.safeAreaInsets.top ?? 0
    }

    private var selectedRect: (NormRect, CGRect)? {
        if case .selected(let n, let w) = session.ocr { return (n, w) }
        return nil
    }

    private var dragging: CGRect? {
        guard let a = start, let b = current else { return nil }
        return CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(a.x - b.x), height: abs(a.y - b.y))
    }

    private var drawn: CGRect? { dragging ?? selectedRect?.1 }

    private func finish() {
        defer { start = nil; current = nil }
        guard let r = dragging, r.width > 12, r.height > 8, let map = session.normalizeWindowPoint else { return }
        let p1 = map(CGPoint(x: r.minX, y: r.minY)), p2 = map(CGPoint(x: r.maxX, y: r.maxY))
        let x = max(0, min(p1.x, p2.x)), y = max(0, min(p1.y, p2.y))
        let w = min(1, max(p1.x, p2.x)) - x, h = min(1, max(p1.y, p2.y)) - y
        guard w > 0.002, h > 0.002 else { return }
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        session.ocr = .selected(NormRect(x: x, y: y, width: w, height: h), r)
    }
}

/// What to do with the selected part of the screen.
private struct ActionPanel: View {
    @EnvironmentObject var session: RemoteSession
    @Environment(\.verticalSizeClass) private var vSize
    let rect: NormRect

    private struct Item: Identifiable {
        let id: String; let symbol: String; let tint: Color; let run: () -> Void
    }

    private var items: [Item] {
        [
            Item(id: String(localized: "Copy text"), symbol: "doc.on.doc", tint: Theme.accent) { session.readText(in: rect) },
            Item(id: String(localized: "Copy as image"), symbol: "photo.on.rectangle", tint: Theme.accent) { session.snapshot(rect, .copy) },
            Item(id: String(localized: "Save to Photos"), symbol: "square.and.arrow.down", tint: Theme.accent) { session.snapshot(rect, .save) },
            Item(id: String(localized: "Translate"), symbol: "character.bubble", tint: Theme.accent) { session.readText(in: rect, for: .translate) },
            Item(id: String(localized: "Zoom here"), symbol: "plus.magnifyingglass", tint: Theme.accent) {
                if case .selected(_, let w) = session.ocr { session.zoomToWindowRect?(w) }
                session.ocr = .idle
            },
            Item(id: String(localized: "Long capture"), symbol: "arrow.down.doc", tint: Theme.accent) { session.captureLong(rect) },
            Item(id: String(localized: "Watch"), symbol: "eye", tint: Theme.accent) { session.ocr = .idle; session.watchSetup = rect },
        ]
    }


    var body: some View {
        // Landscape iPhone: one row, so the panel covers as little of the screen as possible.
        let landscape = vSize == .compact
        let layout = landscape ? AnyLayout(HStackLayout(spacing: 12)) : AnyLayout(VStackLayout(spacing: 12))
        layout {
            others(columns: landscape ? 7 : 4)
        }
        .padding(14)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: Theme.Radius.panel, style: .continuous))
        .background(Theme.surface.opacity(0.7), in: RoundedRectangle(cornerRadius: Theme.Radius.panel, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: Theme.Radius.panel, style: .continuous).strokeBorder(Theme.hairline))
        .padding(.horizontal, 12)
        .frame(maxWidth: landscape ? 780 : 520)
    }

    private func others(columns: Int) -> some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: columns), spacing: 8) {
            ForEach(items) { item in
                Button(action: item.run) {
                    VStack(spacing: 6) {
                        Image(systemName: item.symbol)
                            .font(.system(size: 18, weight: .regular))
                            .frame(width: 44, height: 44)
                            .background(Theme.raised, in: RoundedRectangle(cornerRadius: Theme.Radius.tile, style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: Theme.Radius.tile, style: .continuous).strokeBorder(Theme.hairline))
                            .foregroundStyle(.white)
                            .accessibilityHidden(true)
                        Text(item.id).font(.caption2).foregroundStyle(Theme.secondaryText)
                            .multilineTextAlignment(.center).lineLimit(2)
                    }
                    .frame(maxWidth: .infinity, minHeight: 74)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(item.id)
            }
        }
    }
}

/// No text came back. The part is still good as a picture, and reading can be tried again.
struct TextNotReadSheet: View {
    @EnvironmentObject var session: RemoteSession
    /// nil: read, but there is no text in it.
    let why: String?

    var body: some View {
        ContentUnavailableView {
            Label(why == nil ? String(localized: "No text in this part") : String(localized: "Couldn’t read the text"),
                  systemImage: why == nil ? "photo" : "exclamationmark.triangle")
        } description: {
            Text(why ?? String(localized: "You can still use it as a picture."))
        } actions: {
            VStack(spacing: Theme.Space.s) {
                if let area = session.readArea {
                    if why != nil {
                        Button("Try again") { session.readText(in: area.rect, for: area.purpose) }.buttonStyle(.primary)
                    }
                    HStack {
                        Button("Copy as image") { session.snapshot(area.rect, .copy) }.buttonStyle(.quiet)
                        Button("Save to Photos") { session.snapshot(area.rect, .save) }.buttonStyle(.quiet)
                    }
                }
                HStack {
                    Button("Close") { session.ocr = .idle }.buttonStyle(.quiet)
                    Button("Drag again") { session.ocr = .selecting }.buttonStyle(.quiet)
                }
            }
        }
        .presentationDetents([.medium])
    }
}

/// The text that was read: edit, copy to the iPhone, or put on the Mac's clipboard.
struct TextResultSheet: View {
    @EnvironmentObject var session: RemoteSession
    @State var text: String
    @State var translate = false
    @State private var copied = false

    var body: some View {
        NavigationStack {
            VStack(spacing: 12) {
                TextEditor(text: $text)
                    .font(.body)
                    .scrollContentBackground(.hidden)
                    .padding(10)
                    .background(Theme.surface, in: RoundedRectangle(cornerRadius: Theme.Radius.tile, style: .continuous))
                    .accessibilityLabel("Recognized text")
                HStack(spacing: 10) {
                    Button {
                        UIPasteboard.general.string = text
                        copied = true
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { session.ocr = .idle }
                    } label: {
                        Label(copied ? String(localized: "Copied") : String(localized: "Copy to iPhone"), systemImage: copied ? "checkmark" : "doc.on.doc")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.primary)
                    ShareLink(item: text) { Image(systemName: "square.and.arrow.up").padding(.horizontal, 6) }
                        .buttonStyle(.quiet)
                        .accessibilityLabel("Share")
                }
                .controlSize(.large)
                Button {
                    session.sendClipboard(text)
                    session.showToast(String(localized: "Added to the Mac clipboard"))
                    session.ocr = .idle
                } label: {
                    Label("Send to Mac clipboard", systemImage: "laptopcomputer").frame(maxWidth: .infinity)
                }
                .buttonStyle(.quiet).controlSize(.large)
                HStack(spacing: 10) {
                    if #available(iOS 17.4, *) {
                        Button { translate = true } label: {
                            Label("Translate", systemImage: "character.bubble").frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.quiet)
                    }
                }
                .controlSize(.large)
            }
            .padding()
            .modifier(TranslateModifier(isPresented: $translate, text: text))
            .themedList()
            .sheetChrome("Recognized text", close: { session.ocr = .idle })
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    Button { session.ocr = .selecting } label: { Label("Select again", systemImage: "text.viewfinder") }
                }
            }
        }
        .presentationDetents([.medium, .large])
    }
}

private struct TranslateModifier: ViewModifier {
    @Binding var isPresented: Bool
    let text: String
    func body(content: Content) -> some View {
        if #available(iOS 17.4, *) {
            content.translationPresentation(isPresented: $isPresented, text: text)
        } else {
            content
        }
    }
}

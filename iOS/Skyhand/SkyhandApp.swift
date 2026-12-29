import RemoteClient
import RemoteProtocol
import SwiftUI

@main
struct SkyhandApp: App {
    @StateObject private var hosts: HostStore
    @StateObject private var session: RemoteSession
    @Environment(\.scenePhase) private var scenePhase
    @State private var didAutoConnect = false
    /// A pairing link opened from outside the app waits here until the user confirms it.
    @State private var pendingInvite: PairingInvite?
    @ObservedObject private var quick = QuickConnect.shared
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    init() {
        StreamClient.raiseOpenFileLimit()
        LegacyMigration.exportIfLegacy()
        let hosts = HostStore(), session = RemoteSession(hosts: hosts)
        _hosts = StateObject(wrappedValue: hosts)
        _session = StateObject(wrappedValue: session)
        AppLock.shared.onLock = { [weak session] in session?.suspend() }
        AppLock.shared.onUnlock = { [weak session] in session?.resume() }
        AppLock.shared.start()
    }

    /// Free opens one Mac by itself; another one stays on the home screen, where it says what Pro adds.
    private func mayOpen(_ host: SavedHost) -> Bool {
        return true
    }

    private func quickConnect() {
        guard let host = hosts.quickConnectHost else { return }
        if session.withoutPicture, session.targetName == host.name {
            session.wantScreen()
            session.agentsClosed()
        } else if session.state == .idle || session.targetName != host.name || { if case .failed = session.state { return true } else { return false } }() {
            session.connect(to: host)
        }
    }

    var body: some Scene {
        WindowGroup {
            Group {
                MainScreen()
            }
            .overlay { SplashOverlay() }
            .environmentObject(session)
            .environmentObject(hosts)
            .preferredColorScheme(.dark)
            .tint(Theme.accent)
            // skyhand://pair?… opened from the camera app, AirDrop or a link.
            // Paired once = connected from then on: open the app and it goes straight to the Mac, unless its screen
            // was closed the last time; then the home screen holds the connection.
            .task {
                guard !didAutoConnect else { return }
                didAutoConnect = true
                #if DEBUG
                if DevActions.run(session: session, hosts: hosts) { return }
                #endif
                if quick.requests > 0 { quickConnect(); return }
                if session.state == .idle, !RemoteSession.closedScreen, let host = hosts.autoConnectHost, mayOpen(host) { session.connect(to: host) }
            }
            .onOpenURL { url in
                if let invite = PairingInvite(url: url) {
                    // Any app or web page can open a link: never pair without the user saying so.
                    pendingInvite = invite
                } else if ["skyhand", "macremote"].contains(url.scheme ?? ""), url.host == "connect" || url.host == "agents" {
                    // From the widget.
                    quickConnect()
                }
            }
            .onChange(of: quick.requests) { _, _ in quickConnect() }
            .alert(String(localized: "Pair with \(pendingInvite?.hostName ?? "")?"),
                   isPresented: Binding(get: { pendingInvite != nil }, set: { if !$0 { pendingInvite = nil } }),
                   presenting: pendingInvite) { invite in
                Button("Pair") { session.pair(with: invite); pendingInvite = nil }
                Button("Cancel", role: .cancel) { pendingInvite = nil }
            } message: { invite in
                if let known = hosts.namesake(of: invite) {
                    Text("You already have a Mac called \(known.name), and this is not the same one, unless you have just set up Skyhand anew on it. Only pair if this key is on your Mac's screen right now: \(invite.hostFingerprint)")
                } else {
                    Text("Only pair with a Mac you own. Check that this key matches the one on the Mac's screen: \(invite.hostFingerprint)")
                }
            }
        }
        .onChange(of: scenePhase) { _, phase in
            // iOS freezes sockets in the background: close cleanly, then pick up where we were.
            switch phase {
            case .background:
                session.enterBackground()
            case .inactive: session.becomeInactive()
            case .active:
                session.resume()
            @unknown default: break
            }
        }
    }
}

/// The home screen, and the Mac's screen under it as soon as one is being connected to. The home screen stays
/// until the first picture is there, then makes way for it (`MacFlight`).
struct MainScreen: View {
    @EnvironmentObject private var session: RemoteSession
    @EnvironmentObject private var hosts: HostStore
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private enum Phase { case home, entering, there, leaving }
    @State private var phase = Phase.home
    @State private var flight: MacFlight
    @State private var greeting: Greeting
    /// The home page's words, and the Mac standing among them; without them the Mac of the flight is seen.
    @State private var words = 1.0
    @State private var mac = 1.0
    /// On the way back: the home page is there again.
    @State private var behind = false
    /// The Mac's picture on this display; kept for the way back, when the session no longer has it.
    @State private var place: CGRect?
    @Environment(\.scenePhase) private var scenePhase

    init() {
        let f = MacFlight()
        _flight = State(initialValue: f)
        _greeting = State(initialValue: Greeting(frame: f.frame))
    }

    var body: some View {
        GeometryReader { page in
            let safe = page.safeAreaInsets
            let whole = CGRect(x: 0, y: 0, width: page.size.width + safe.leading + safe.trailing, height: page.size.height + safe.top + safe.bottom)
            ZStack {
                Color.black.ignoresSafeArea()
                // On the way back too: its last picture goes back into the drawn Mac.
                if (session.state.showsStream && !session.withoutPicture) || phase != .home {
                    StreamScreen(covered: phase == .home, arrived: phase == .there, flight: flight)
                        .accessibilityHidden(phase == .home)
                }
                if phase == .home || phase == .entering || behind {
                    ConnectView(frame: flight.frame, greeting: greeting)
                        .mask { HomeWindow(mac: mac, words: words, page: flight.frame.toPage).ignoresSafeArea() }
                        .allowsHitTesting(phase == .home)   // touches go to the Mac at once
                        .accessibilityHidden(phase != .home)
                }
                GreetingLayer(greeting: greeting).ignoresSafeArea().allowsHitTesting(false).accessibilityHidden(true)
            }
            .onChange(of: phase, initial: true) { _, p in greeting.covered = p != .home }
            .onChange(of: scenePhase) { _, p in if p == .background { greeting.wentAway() } else if p == .active { greeting.cameBack() } }
            .onChange(of: session.state.showsStream) { _, on in
                if on { session.clearPicture?() }   // not the last Mac's picture, should its screen still be here
            }
            .onChange(of: session.showsPicture, initial: true) { _, shown in
                if shown { enter(whole) } else if phase != .home { leave(whole) }
            }
        }
    }

    private func enter(_ whole: CGRect) {
        let to = pictureFrame(whole), again = phase == .leaving
        place = to
        behind = false
        let arrive = { if session.showsPicture { phase = .there } }
        // The Mac that flies stands exactly where the drawn one did: one takes the other's place in a single frame.
        let same = flight.fits || again
        if !reduceMotion, flight.fly(in: true, place: to, near: arrive, end: arrive) {
            phase = .entering
            if same { mac = 0 } else { withAnimation(.easeOut(duration: 0.2)) { mac = 0 } }
            withAnimation(.easeOut(duration: 0.16)) { words = 0 }
        } else {
            phase = .entering
            withAnimation(.linear(duration: 0.18)) { words = 0; mac = 0 } completion: { arrive() }
        }
    }

    /// Also when the connection fails on the way in: back from wherever the flight was.
    private func leave(_ whole: CGRect) {
        let here = place.map { fitted($0.size, whole) } ?? whole, made = phase == .entering
        // Turned round meanwhile: the home page has to say first where its Mac stands now.
        let turned = flight.frame.display != whole.size
        if !made { words = 0 }
        mac = 0
        // The flight runs without this app: it starts at once. Making the home page is work, so the buttons get the
        // time to fade first.
        let away = !turned && !reduceMotion && back(here)
        phase = .leaving
        behind = made || !away
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(away ? 210 : turned ? 60 : 0))
            guard phase == .leaving else { return }
            behind = true
            if !away, reduceMotion || !back(here) {
                withAnimation(.linear(duration: 0.18)) { words = 1; mac = 1 } completion: { home() }
            }
        }
    }

    private func back(_ here: CGRect) -> Bool {
        flight.fly(in: false, place: here, near: { withAnimation(.easeOut(duration: 0.24)) { words = 1 } },
                   end: { withAnimation(.linear(duration: 0.1)) { mac = 1 } completion: { home() } })
    }

    private func home() {
        guard phase == .leaving, !session.showsPicture else { return }
        phase = .home
        behind = false
    }

    private func pictureFrame(_ whole: CGRect) -> CGRect {
        guard let c = session.streamConfig, c.pointWidth > 0, c.pointHeight > 0 else { return whole }
        return fitted(CGSize(width: Double(c.pointWidth), height: Double(c.pointHeight)), whole)
    }

    private func fitted(_ s: CGSize, _ whole: CGRect) -> CGRect {
        let k = min(whole.width / s.width, whole.height / s.height)
        let size = CGSize(width: s.width * k, height: s.height * k)
        return CGRect(x: (whole.width - size.width) / 2, y: (whole.height - size.height) / 2, width: size.width, height: size.height)
    }
}

/// What is seen of the home page: the Mac in its middle and everything around that, apart from each other.
private struct HomeWindow: View, Animatable {
    var mac: Double, words: Double
    let page: CGAffineTransform
    var animatableData: AnimatablePair<Double, Double> {
        get { .init(mac, words) }
        set { (mac, words) = (newValue.first, newValue.second) }
    }

    var body: some View {
        if mac == 1, words == 1 {
            Rectangle().transition(.identity)
        } else {
            Canvas { c, size in
                let desk = CGRect(x: 0, y: 232, width: 440, height: 450).applying(page)
                let top = (desk.minY * 3).rounded() / 3, bottom = (desk.maxY * 3).rounded() / 3   // no seam
                for (y0, y1, seen) in [(0, top, words), (top, bottom, mac), (bottom, size.height, words)] {
                    c.fill(Path(CGRect(x: 0, y: y0, width: size.width, height: max(0, y1 - y0))), with: .color(.black.opacity(seen)))
                }
            }
            .transition(.identity)
        }
    }
}

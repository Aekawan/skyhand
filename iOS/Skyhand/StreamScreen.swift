import RemoteClient
import RemoteProtocol
import SwiftUI

struct StreamScreen: View {
    @EnvironmentObject private var session: RemoteSession
    @EnvironmentObject private var hosts: HostStore
    /// The home screen is still in front.
    var covered = false
    /// The flight into the picture is over: the controls come up.
    var arrived = true
    var flight: MacFlight?
    @State private var showApps = false
    @State private var showVoice = false
    @State private var showMac = false
    @State private var showFiles = false
    @State private var showWindows = false
    @State private var showPermissions = false
    @AppStorage("showPad") private var showPad = false
    @Environment(\.horizontalSizeClass) private var widthClass
    @Environment(\.verticalSizeClass) private var heightClass
    private var upright: Bool { widthClass == .compact && heightClass == .regular }
    @AppStorage("showSpaces") private var showSpaces = true
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private var come: ComeUp { ComeUp(there: arrived) }
    private struct ComeUp: ViewModifier {
        let there: Bool
        func body(content: Content) -> some View { content.opacity(there ? 1 : 0).animation(.easeOut(duration: 0.18), value: there) }
    }
    private var bare: Bool { !session.typing && !session.typeBoxOpen }

    var body: some View {
        ZStack(alignment: .topTrailing) {
            RemoteScreen(flight: flight)
                // Not the keyboard: while typing the screen sits above it instead of behind it.
                .ignoresSafeArea(.container)

            if !covered, let message = overlayMessage {
                VStack(spacing: Theme.Space.s) {
                    ProgressView()
                    Text(message)
                        .font(.callout)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                    Button("Cancel") { session.disconnect() }.buttonStyle(.quiet)
                }
                .frame(maxWidth: 300)
                .card(padding: Theme.Space.l + 4)
                .accessibilityElement(children: .contain)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }

            if session.ocr.isSelecting {
                TextSelectionOverlay()
            } else if bare {
                // While typing the keyboard bar has the controls; keep the little space above it for the Mac.
                controls
                    .modifier(come)
                    .overlayTypeLimit()
                    .padding(.top, 6)
                    .padding(.trailing, 10)
            }

            if let busy = session.ocr.busyText {
                Label(busy, systemImage: "viewfinder")
                    .chromePill()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .allowsHitTesting(false)
            }

            if showPad, session.state == .streaming, bare {
                ControlPad { showPad = false }
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                    .padding(.bottom, session.appSwitcherOpen ? 90 : 16)
            }

            if showSpaces, !showPad, session.state == .streaming, !session.ocr.isSelecting, bare, !session.appSwitcherOpen {
                spacesBar
                    .modifier(come)
                    .overlayTypeLimit()
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
                    .padding(.leading, 16)
                    .padding(.bottom, 32)
            }

            if session.state == .streaming, !session.ocr.isSelecting, bare {
                quickFab
                    .modifier(come)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
                    .padding(.trailing, 16)
                    .padding(.bottom, showPad ? 250 : (session.appSwitcherOpen ? 96 : 28))
            }

            if session.typeBoxOpen, session.state == .streaming {
                TypeHereBar()
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
            }

            if session.appSwitcherOpen {
                appSwitcherBar
                    .overlayTypeLimit()
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                    .padding(.bottom, 24)
            }

        }
        .sheet(isPresented: $showApps) {
            AppsView().presentationDetents([.medium, .large])
        }
        .sheet(isPresented: $showVoice) {
            VoiceComposer().presentationDetents([.medium, .large])
        }
        .sheet(isPresented: $session.showSend) { SendToMacSheet() }
        .sheet(isPresented: $showMac) {
            MacPanel().presentationDetents([.medium, .large])
        }
        .sheet(item: $session.watchSetup) { rect in WatchSetupSheet(rect: rect) }
        .sheet(item: $session.longCapture) { r in LongCaptureSheet(result: r) }
        .sheet(isPresented: $showFiles, onDismiss: { session.setVideoPaused(false) }) {
            FilesView(files: session.files)
        }
        .sheet(isPresented: $showWindows) {
            WindowPickerSheet(bridge: session.bridge).presentationDetents([.medium, .large])
        }
        .sheet(isPresented: ocrSheet) {
            switch session.ocr {
            case .result(let text, let translate): TextResultSheet(text: text, translate: translate)
            case .failed(let why):
                TextNotReadSheet(why: why)
            default: EmptyView()
            }
        }
        .overlay(alignment: .bottom) {
            if session.hostStatus?.screenLocked == true, session.state == .streaming {
                Button { showMac = true } label: {
                    Label("Mac is locked · Tap to unlock", systemImage: "lock")
                        .chromePill(tint: Theme.warn)
                        .frame(minHeight: Theme.minTarget)
                }
                .overlayTypeLimit()
                .padding(.bottom, Theme.Space.l)
            }
        }
        .overlay(alignment: .topLeading) {
            if session.state == .streaming, !session.ocr.isSelecting, !session.typing {
                VStack(alignment: .leading, spacing: 6) {
                    if let w = session.liveWindow { LivePreviewPill(window: w) }
                    if session.showStats { StatsChip(feed: session.statsFeed) }
                    if session.screenHidden {
                        SteadyMenu(title: String(localized: "Mac screen is hidden"), rows: { [session] in
                            [MenuRow.item(String(localized: "Show Mac screen"), "sun.max") { session.showMacScreen() }]
                        }) {
                            if (session.macControls?.uncovered ?? 0) > 0 {
                                Label("One Mac screen isn’t hidden", systemImage: "exclamationmark.triangle.fill")
                                    .chromePill(tint: Theme.warn)
                            } else {
                                Label("Mac screen is hidden", systemImage: "eye.slash")
                                    .chromePill()
                            }
                        }
                    }
                }
                .overlayTypeLimit()
                // Upright, the buttons take the whole width: go below them, not over them.
                .padding(.top, upright && bare ? 6 + Theme.minTarget + Theme.Space.s : Theme.Space.xs).padding(.leading, 10)
            }
        }
        .overlay(alignment: .bottom) {
            PermissionBanner { showPermissions = true }
                .padding(.bottom, 120)
        }
        .sheet(isPresented: $showPermissions) {
            permissionHelp
                .presentationDetents([.medium, .large])
        }
        .overlay(alignment: .top) {
            if let toast = session.toast {
                Text(toast)
                    .lineLimit(3)
                    .multilineTextAlignment(.center)
                    .chromePill()
                    .overlayTypeLimit()
                    .padding(.top, 48)
                    .padding(.horizontal, Theme.Space.l)
                    .transition(reduceMotion ? .opacity : .move(edge: .top).combined(with: .opacity))
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)   // announced instead (below)
            }
        }
        .animation(.calm(reduceMotion), value: session.toast)
        .onChange(of: session.toast) { _, text in
            if let text { AccessibilityNotification.Announcement(text).post() }
        }
        // On the relay: move to a direct path (a private network such as Tailscale) once one reaches the Mac.
        .onReceive(Timer.publish(every: 4, on: .main, in: .common).autoconnect()) { _ in
            session.upgradeToTailscaleIfPossible()
            session.checkRelayTime()
        }
        #if DEBUG
        .onAppear { MenuWatch.start(session) }
        #endif
        .background(Color.black)
        .statusBarHidden(!covered && arrived)
        .persistentSystemOverlays(covered ? .automatic : .hidden)
    }

    /// The top bar: the few things used all the time. Everything else lives under More
    /// (and in the floating button), so the bar fits a small iPhone with 44-point targets.
    private var controls: some View {
        HStack(spacing: 0) {
            if session.zoom > 1.01 {
                Button { session.resetZoom?() } label: {
                    Text(String(format: "%.1f×", session.zoom))
                        .font(.footnote.weight(.semibold).monospacedDigit())
                        .padding(.horizontal, 6)
                        .hitTarget()
                }
                .accessibilityLabel("Reset zoom")
                .accessibilityValue(String(format: "%.1f×", session.zoom))
            }
            if session.watchCount > 0 {
                SteadyMenu(title: String(localized: "Areas being watched: \(session.watchCount)"), rows: { [session] in
                    [MenuRow.item(String(localized: "Stop all watches (\(session.watchCount))"), "eye.slash", destructive: true) {
                        session.send(.watchStop(id: nil))
                    }]
                }) {
                    Label("\(session.watchCount)", systemImage: "eye.fill")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(Theme.accent)
                        .padding(.horizontal, 4)
                        .hitTarget()
                }
            }
            iconButton("character.cursor.ibeam", label: String(localized: "Type into a field on the Mac")) { session.typeBoxOpen = true }
            iconButton("keyboard", label: String(localized: "Keyboard")) { session.toggleKeyboard?() }
            pointerMenu
            moreMenu
            iconButton("xmark", label: String(localized: "Disconnect")) { session.disconnect() }
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 2)
        .floatingChrome(Capsule())
    }

    /// How touches drive the Mac: shown on the bar (the best remote desktop apps keep it one tap away),
    /// with the joystick as the third way.
    private var pointerMenu: some View {
        SteadyMenu(title: String(localized: "Pointer"),
                   value: showPad ? String(localized: "Joystick") : session.inputMode == .trackpad ? String(localized: "Trackpad") : String(localized: "Direct touch"),
                   rows: { [session] in
                       [
                           MenuRow.section("", [
                               MenuRow.item(String(localized: "Trackpad"), "rectangle.and.hand.point.up.left", on: session.inputMode == .trackpad) { session.inputMode = .trackpad },
                               MenuRow.item(String(localized: "Direct touch"), "hand.tap", on: session.inputMode == .direct) { session.inputMode = .direct },
                           ]),
                           MenuRow.item(showPad ? String(localized: "Hide joystick") : String(localized: "Joystick and mouse buttons"), "gamecontroller") {
                               withAnimation { showPad.toggle() }
                           },
                       ]
                   }) {
            Image(systemName: showPad ? "gamecontroller.fill" : session.inputMode == .trackpad ? "rectangle.and.hand.point.up.left" : "hand.tap")
                .font(.system(size: 15, weight: .medium))
                .hitTarget()
        }
    }


    private var moreMenu: some View {
        SteadyMenu(title: String(localized: "More"), rows: moreRows) {
            Image(systemName: "ellipsis")
                .font(.system(size: 15, weight: .semibold))
                .hitTarget()
        }
    }

    private func moreRows() -> [UIMenuElement] {
        let session = session
        var send = [
            MenuRow.item(String(localized: "Passwords, codes, saved commands"), "key") { session.showSend = true },
            MenuRow.item(String(localized: "Apps and windows"), "macwindow.on.rectangle") { showApps = true },
            MenuRow.item(String(localized: "Files on Mac"), "folder") { showFiles = true },
        ]
        send += [
            MenuRow.item(String(localized: "Dictate"), "mic") { showVoice = true },
            MenuRow.item(TextSelectionOverlay.menuTitle, "viewfinder") { session.ocr = .selecting },
        ]

        var view: [UIMenuElement] = []
        if session.liveWindow != nil {
            view.append(MenuRow.item(String(localized: "Whole screen"), "display") { session.selectWindow(nil) })
        }
        if session.displays.count > 1 {
            view.append(MenuRow.submenu(String(localized: "Choose display"), "display.2", session.displays.map { d in
                let main = d.isMain ? String(localized: " (main)", comment: "Suffix after a display name: the main display") : ""
                return MenuRow.item("\(d.name)\(main) · \(d.width)×\(d.height)", d.index == session.displayIndex ? "checkmark" : "display") {
                    session.selectDisplay(d.index)
                }
            }))
        }
        view += [
            MenuRow.item(showSpaces ? String(localized: "Hide Spaces buttons") : String(localized: "Spaces buttons"), "rectangle.split.3x1") {
                showSpaces.toggle()
            },
            MenuRow.item(session.showStats ? String(localized: "Hide connection stats") : String(localized: "Connection stats"), "chart.bar") {
                session.showStats.toggle()
            },
        ]

        var mac = [
            MenuRow.item(String(localized: "Switch apps"), "square.on.square") { session.openAppSwitcher() },
            MenuRow.submenu(String(localized: "Shortcuts"), "command", RemoteSession.Shortcut.allCases.map { s in
                MenuRow.item(s.title, s.symbol) { session.run(s) }
            }),
            MenuRow.item(session.macSound ? String(localized: "Turn off Mac audio") : String(localized: "Turn on Mac audio"),
                         session.macSound ? "speaker.slash" : "speaker.wave.2") { session.setMacSound(!session.macSound) },
        ]
        mac.append(MenuRow.item(String(localized: "Mac controls"), "desktopcomputer") { showMac = true })
        mac.append(MenuRow.item(String(localized: "Permissions on the Mac"), "lock.shield") { showPermissions = true })

        return [
            MenuRow.section(String(localized: "Send and open"), send),
            MenuRow.section(String(localized: "View"), view),
            MenuRow.section(String(localized: "Mac"), mac),
        ]
    }

    /// Spaces: previous / Mission Control / next. Same as swiping with three fingers on the screen.
    private var spacesBar: some View {
        HStack(spacing: 0) {
            Button { session.space(-1) } label: { Image(systemName: "chevron.left").hitTarget() }
                .accessibilityLabel("Previous space")
            Button { session.missionControl() } label: { Image(systemName: "rectangle.3.group").hitTarget() }
                .accessibilityLabel("Mission Control: show all spaces")
            Button { session.space(1) } label: { Image(systemName: "chevron.right").hitTarget() }
                .accessibilityLabel("Next space")
        }
        .font(.system(size: 15, weight: .semibold))
        .foregroundStyle(.white)
        .padding(.horizontal, 2)
        .floatingChrome(Capsule())
    }

    /// While ⌘ is held on the Mac: step through apps, then release to switch.
    private var appSwitcherBar: some View {
        HStack(spacing: Theme.Space.xs) {
            Button { session.appSwitcherPrevious() } label: { Image(systemName: "chevron.left").hitTarget() }
                .accessibilityLabel("Previous app")
            Button { session.appSwitcherNext() } label: { Image(systemName: "chevron.right").hitTarget() }
                .accessibilityLabel("Next app")
            Button { session.closeAppSwitcher() } label: {
                Text("Open this app").padding(.horizontal, 4)
            }
            .buttonStyle(.primary)
            Button { session.closeAppSwitcher(cancel: true) } label: { Image(systemName: "xmark").hitTarget() }
                .accessibilityLabel("Cancel")
        }
        .font(.body.weight(.semibold))
        .foregroundStyle(.white)
        .padding(6)
        .floatingChrome(Capsule())
    }

    private func iconButton(_ symbol: String, label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 15, weight: .medium))
                .hitTarget()
        }
        .accessibilityLabel(label)
    }


    /// The floating button (the full build adds the way to the agents page).
    private var quickFab: QuickFab {
        QuickFab(showPad: $showPad, openFiles: { showFiles = true })
    }

    /// What is missing on the Mac and how to turn it on (the full build can hand the rest to command mode).
    private var permissionHelp: PermissionHelpSheet {
        PermissionHelpSheet()
    }

    private var ocrSheet: Binding<Bool> {
        Binding(get: {
            switch session.ocr {
            case .result, .failed: return true
            default: return false
            }
        }, set: { shown in
            if !shown, !session.ocr.isSelecting, session.ocr.busyText == nil { session.ocr = .idle }
        })
    }

    private var overlayMessage: String? {
        switch session.state {
        case .connecting(let name):
            if session.awaitingApproval { return String(localized: "Choose Allow on \(name)’s screen to finish pairing…") }
            return String(localized: "Connecting to \(name)…")
        case .reconnecting(let why): return String(localized: "\(why)\nReconnecting automatically…")
        default: return nil
        }
    }

}

/// Connection stats as a small corner chip; tap for the details.
private struct StatsChip: View {
    @EnvironmentObject private var session: RemoteSession
    @ObservedObject var feed: StatsFeed
    @State private var expanded = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let s = feed.stats
        Button { withAnimation(reduceMotion ? nil : .easeOut(duration: 0.18)) { expanded.toggle() } } label: {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Circle().fill(quality).frame(width: 6, height: 6).accessibilityHidden(true)
                    Text(String(format: "%.0f fps", s.fps))
                    if session.route == .relayed { Text("via Skyhand").foregroundStyle(Theme.warn) }
                    if let r = s.rttMs { Text(String(format: "%.0f ms", r)).foregroundStyle(Theme.secondaryText) }
                }
                if expanded {
                    Text(String(format: "%.1f Mbps", s.mbps))
                    if let l = s.udpLossPercent { Text(String(format: "loss %.1f%%", l)) }
                    if s.fecRecovered > 0 { Text("FEC \(s.fecRecovered)") }
                    Text(session.inputMode == .trackpad ? "trackpad" : "direct")
                    switch session.route {
                    case .lan: Text("Direct · Same Wi-Fi")
                    case .tailscale: Text("Direct over the internet")
                    case .directOverInternet: Text("Direct over the internet")
                    case .relayed: Text("Through Skyhand Wind")
                    }
                    if let left = session.relaySecondsLeft { Text("\((left + 59) / 60) min left today") }
                    if let nat = session.phoneNAT, session.route == .relayed || session.route == .directOverInternet {
                        switch nat {
                        case .easy: Text("iPhone NAT: easy")
                        case .hardPort: Text("iPhone NAT: hard (port changes per destination)")
                        case .hardAddress: Text("iPhone NAT: very hard (IP changes per destination)")
                        case .unknown: Text("iPhone NAT: unknown")
                        }
                    }
                    if session.route == .relayed, OtherNetworkApp.isOn {
                        Text("Another network app on this iPhone may be blocking a direct connection")
                    }
                    if let b = session.hostStatus?.batteryPercent { Text("battery \(b)%") }
                }
            }
            .font(Theme.TextStyle.mono)
            .foregroundStyle(.white.opacity(0.85))
            .padding(.horizontal, 8).padding(.vertical, 5)
            .background(Color.black.opacity(0.5), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Theme.hairline))
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Connection stats")
        .accessibilityHint(expanded ? String(localized: "Shows less") : String(localized: "Shows more detail"))
    }

    private var quality: Color {
        let s = feed.stats
        if (s.udpLossPercent ?? 0) > 3 || (s.rttMs ?? 0) > 120 { return Theme.bad }
        if (s.udpLossPercent ?? 0) > 0.5 || (s.rttMs ?? 0) > 50 { return Theme.warn }
        return Theme.ok
    }
}

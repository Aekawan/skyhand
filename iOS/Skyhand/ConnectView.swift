import RemoteProtocol
import SwiftUI

/// Home screen: the Mac itself on a desk, awake or asleep like the real one, its name above and what to do
/// about it at the bottom.
/// Everything that is set once lives behind the gear (SettingsView).
struct ConnectView: View {
    static let page = "home"
    var frame = ScreenFrame()
    var greeting: Greeting?
    /// This page itself, not one of those behind it.
    @State private var seen = false
    @State private var openFiles = false
    @State private var openWebsites = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var typeSize
    @EnvironmentObject private var session: RemoteSession
    @EnvironmentObject private var hosts: HostStore
    @StateObject private var watch = HostWatch()
    @ObservedObject private var lock = AppLock.shared
    @Environment(\.scenePhase) private var scenePhase
    @State private var managing: SavedHost?
    /// What to do once that sheet is gone.
    @State private var afterManaging: (() -> Void)?
    /// The Mac chosen in the menu for the middle of the screen; nil: the one used last.
    @State private var chosen: SavedHost.ID?
    @State private var unlockHost: SavedHost?
    @State private var showPairing = false

    @State private var removing: SavedHost?
    @State private var showWelcome = false
    @State private var scanAfterWelcome = false
    /// Why the link on the clipboard could not be used (first pairing).
    @State private var pasteError: String?
    @AppStorage("relayEnabled") private var relayEnabled = true
    @AppStorage("seenGettingStarted") private var seenGuide = false

    var body: some View {
        NavigationStack {
            GeometryReader { page in
                let whole = CGSize(width: page.size.width + page.safeAreaInsets.leading + page.safeAreaInsets.trailing,
                                   height: page.size.height + page.safeAreaInsets.top + page.safeAreaInsets.bottom)
                ScrollView {
                    Group {
                        switch layout(page.size) {
                        case .phone:
                            VStack(alignment: .leading, spacing: 0) {
                                header.padding(.top, page.windowButtons).zIndex(1)
                                stage(page, whole)
                                    // Large text takes its room from the picture, then the page scrolls.
                                    .frame(minHeight: 180, maxHeight: typeSize.isAccessibilitySize ? 180 : .infinity)
                                if typeSize.isAccessibilitySize { Spacer(minLength: Theme.Space.l) }
                                footer.zIndex(1)
                                    .padding(.bottom, page.safeAreaInsets.bottom > 0 ? Theme.Space.xxs : 16)   // no home indicator: a margin instead
                            }
                            // Landscape: one column, not edge to edge.
                            .frame(maxWidth: 440)
                            .frame(maxWidth: .infinity, minHeight: page.size.height)
                        case .column:
                            // iPad upright: the Mac as wide as the text and the buttons, all of it in the middle.
                            VStack(alignment: .leading, spacing: Theme.Space.s) {
                                name.padding(.horizontal, 24).zIndex(1)
                                stage(page, whole, most: 1.45).frame(minHeight: 180, maxHeight: items.isEmpty ? 460 : 720)
                                footer.zIndex(1)
                            }
                            .frame(maxWidth: 640)
                            .padding(.vertical, 60)
                            .frame(maxWidth: .infinity, minHeight: page.size.height)
                            .overlay(alignment: .topTrailing) { gear.padding(.trailing, 24).padding(.top, 8) }
                        case .beside:
                            HStack(spacing: 0) {
                                stage(page, whole, most: 2, ends: true).frame(maxWidth: .infinity, minHeight: 180, maxHeight: .infinity)
                                VStack(alignment: .leading, spacing: 36) {
                                    name.padding(.horizontal, 24)
                                    footer
                                }
                                .frame(width: min(420, page.size.width * 0.36)).zIndex(1)
                            }
                            .padding(.leading, 12).padding(.trailing, 36)
                            .frame(minHeight: page.size.height)
                            .overlay(alignment: .topTrailing) { gear.padding(.trailing, 24).padding(.top, 8) }
                        }
                    }
                    .coordinateSpace(.named(Self.page))
                }
                .scrollBounceBehavior(.basedOnSize)
                .scrollIndicators(.hidden)
                .scrollClipDisabled()
            }
            .background(Theme.background.ignoresSafeArea())
            .onAppear { seen = true }
            .onDisappear { seen = false }
            .onChange(of: desk, initial: true) { _, d in greeting?.show(d) }
            .toolbar(.hidden, for: .navigationBar)
            .navigationTitle(Text(verbatim: "Skyhand"))   // names the back button of the pages behind it
            .onChange(of: spoken) { _, text in
                if let text { AccessibilityNotification.Announcement(text).post() }
            }
            // One look-out per saved Mac.
            .background {
                ForEach(hosts.hosts) { host in
                    Color.clear.task(id: lookout(host)) {
                        let l = lookout(host)
                        if l.awake { await watch.watch(host, hold: l.hold, hosts: hosts) }
                    }
                }
            }
            .sheet(item: $unlockHost) { UnlockSheet(host: $0) }
            .sheet(item: $managing, onDismiss: { afterManaging?(); afterManaging = nil }) { host in
                ManageMac(host: host, watch: watch,
                          unlock: { afterManaging = { unlockHost = host } }, openScreen: { afterManaging = { connect(host) } })
            }
            .sheet(isPresented: $showWelcome, onDismiss: {
                if scanAfterWelcome { scanAfterWelcome = false; showPairing = true }
            }) {
                WelcomeView { scanAfterWelcome = true; showWelcome = false }
            }
            .onAppear {
                if !seenGuide { seenGuide = true; if hosts.hosts.isEmpty { showWelcome = true } }
            }
            .sheet(isPresented: $showPairing) {
                PairView(again: pairingAgain?.name, first: hosts.hosts.isEmpty, offers: pairingAgain == nil ? hosts.iCloudOffers : [], onAdd: { record in
                    showPairing = false
                    // Adding it is asking for it: go on to pair (Face ID, then Allow on the Mac).
                    if let host = hosts.addFromICloud(record) { session.connect(to: host) }
                }) { invite in
                    showPairing = false
                    session.pair(with: invite)
                }
            }
            .sheet(item: Binding(get: { relayQuestion }, set: { _ in })) { q in RelayQuestionView(question: q) { answer(q, $0) } }
            // Macs on the same Apple Account show up by themselves: read their entries in iCloud Keychain
            // while this screen is open (a local read; iOS syncs the Keychain in the background).
            .task {
                while !Task.isCancelled {
                    hosts.syncICloud()
                    try? await Task.sleep(for: .seconds(8))
                }
            }
            .confirmationDialog("Remove \(removing?.name ?? "")?", isPresented: Binding(get: { removing != nil },
                                set: { if !$0 { removing = nil } }), titleVisibility: .visible) {
                Button("Remove from iPhone", role: .destructive) { if let h = removing { hosts.remove(h.id) }; removing = nil }
                Button("Cancel", role: .cancel) { removing = nil }
            } message: {
                if removing?.iCloud?.paired == true {
                    Text("This is also passed on through iCloud, so the Mac forgets this iPhone. To use it again, add it from Pair a Mac.")
                } else {
                    Text("You'll need to pair it again to use it.")
                }
            }
        }
    }

    private func layout(_ page: CGSize) -> Pad.Home {
        if typeSize.isAccessibilitySize { return .phone }
        let home = Pad.home(page)
        return home == .beside && items.isEmpty ? .column : home   // no Mac to put on the other side
    }

    private func stage(_ page: GeometryProxy, _ whole: CGSize, most: Double = 1, ends: Bool = false) -> some View {
        MacStage(items: items, index: items.firstIndex { $0.id == focus?.id } ?? 0, frame: frame,
                 display: whole, pageTop: page.safeAreaInsets.top, pageLeading: page.safeAreaInsets.leading, most: most, ends: ends,
                 turn: connecting ? nil : { choose(hosts.hosts[$0]) })
    }

    // MARK: What to show

    /// The Mac in the middle: the one being connected to, the one that just failed, the one chosen, or the one
    /// used last. nil: none saved, or a new one is being paired.
    private var focus: SavedHost? {
        if connecting { return session.connectingHost }
        if case .failed = session.state, let h = session.failedHost, let saved = hosts.host(h.id) { return saved }
        return hosts.host(chosen) ?? hosts.quickConnectHost
    }

    /// The saved Mac to pair again: it answered that it doesn't have this iPhone in its list.
    private var pairingAgain: SavedHost? { session.failedNotPaired ? session.failedHost : nil }

    /// Said in place of the state: why the last attempt failed, or that the Mac unpaired this iPhone.
    private var problem: (title: String, text: String)? {
        if case .failed(let message) = session.state {
            return (session.failedWhilePairing ? String(localized: "Couldn't pair") : String(localized: "Couldn't connect"), message)
        }
        if let name = hosts.removedOnMacNotice {
            return (String(localized: "Removed on the Mac"), String(localized: "\(name) unpaired this iPhone, so it was removed here too. To use it again, add it from Pair a Mac."))
        }
        return pasteError.map { (String(localized: "That didn't work"), $0) }
    }

    private var connecting: Bool { session.state.showsStream && !session.withoutPicture }

    /// How a saved Mac is watched. Only the one in the middle is held on to, and only while its owner looks at this
    /// screen: iOS lets no connection live in the background, and none is made before Face ID.
    private struct Lookout: Equatable { var id: SavedHost.ID, port: UInt16, key: String, relay: String?, network: Int, awake: Bool, hold: Bool }
    private func lookout(_ host: SavedHost) -> Lookout {
        let awake = scenePhase != .background && !lock.locked
        var hold = awake && host.id == focus?.id && !host.needsICloudPairing && pairingAgain?.id != host.id
        return Lookout(id: host.id, port: host.port, key: host.hostKey, relay: host.relay, network: watch.network, awake: awake, hold: hold)
    }


    /// About a server this iPhone doesn't know yet: while pairing, or when a paired Mac has changed to another one.
    private var relayQuestion: RelayQuestion? {
        if let q = session.relayQuestion { return showPairing ? nil : q }
        guard seen, !connecting, !showPairing, !showWelcome, managing == nil, unlockHost == nil, scenePhase == .active, !lock.locked else { return nil }
        return hosts.hosts.lazy.filter { !$0.needsICloudPairing }.compactMap(RelayQuestion.init(about:)).first
    }

    private func answer(_ q: RelayQuestion, _ yes: Bool) {
        session.relayQuestion = nil
        switch q.why {
        case .pairing(let invite): if yes { session.pair(with: invite, serverAgreed: true) }
        case .pairingICloud(let h):
            guard yes else { return }
            hosts.answerRelay(h.id, use: true)
            session.connect(to: h)
        case .changed(let h): hosts.answerRelay(h.id, use: yes)
        }
    }

    private func dismissProblem() {
        if case .failed = session.state { session.clearFailure() } else { hosts.removedOnMacNotice = nil }
        pasteError = nil
    }

    private func connect(_ host: SavedHost) {
        watch.stopResting(host)
        session.connect(to: host, via: way(host))
    }

    /// Where the Mac answers right now, so its screen comes without trying the other addresses first.
    private func way(_ host: SavedHost) -> String? {
        let s = watch[host]
        return s.now == nil ? nil : s.address ?? RelaySettings.marker
    }

    private func addMac() {
        showPairing = true
    }

    private func choose(_ host: SavedHost) {
        // A failure belongs to the Mac that was in the middle.
        if session.failedHost != nil { session.clearFailure() }
        chosen = host.id
    }

    /// Wakes the Mac and connects as soon as it answers, unless another Mac was chosen meanwhile.
    private func wakeAndConnect(_ host: SavedHost) {
        watch.wake(host) { if focus?.id == host.id, !connecting { connect(host) } }
    }

    // MARK: The desk

    private var items: [MacStage.Item] {
        // Pairing a new Mac: an empty desk, waiting for it.
        if connecting, focus == nil { return [] }
        return hosts.hosts.map { h in
            #if DEBUG
            // `-macShape mini -macFinish silver`: another Mac's drawing with a real connection.
            let shape = UserDefaults.standard.string(forKey: "macShape").map { MacModel.Shape(rawValue: $0) } ?? h.model?.shape ?? MacModel.Shape(guessedFrom: h.name)
            let finish = UserDefaults.standard.string(forKey: "macFinish").map { MacFinish(rawValue: $0) } ?? h.model?.finish
            #else
            let shape = h.model?.shape ?? MacModel.Shape(guessedFrom: h.name)
            let finish = h.model?.finish
            #endif
            return .init(id: h.id, shape: shape, finish: finish, displays: displays(h), glow: .of(h),
                  mood: mood(h), wasAsleep: watch.wasAsleep(h))
        }
    }

    private func displays(_ host: SavedHost) -> [MacDisplay]? {
        #if DEBUG
        // `-macDisplays 27|wide|tall|two|many|unsized|none`
        if let name = UserDefaults.standard.string(forKey: "macDisplays") { return MacDisplay.pretended(name) }
        #endif
        return host.model?.displays
    }

    private var desk: Greeting.Stage {
        let mac = items.isEmpty ? nil : focus
        return .init(mac: mac?.id, mood: mac.map(mood) ?? .ready,
                     open: seen && !lock.locked && !showWelcome && !showPairing && managing == nil && unlockHost == nil)
    }

    private func mood(_ host: SavedHost) -> MacMood {
        if focus?.id == host.id {
            if session.state == .streaming { return .ready }   // it answered: the picture is on its way
            if case .failed = session.state { return .dark }
        }
        let s = watch[host]
        if s.waking { return .waking }
        if s.loginWindow { return .login }
        if let now = s.now { return now.hidden || now.lightOff == true ? .dark : now.locked ? .login : .ready }
        switch s.online {
        case nil: return .checking
        case true?: return host.needsICloudPairing ? .login : .ready
        case false?: return s.resting || watch.canWake(host) ? .asleep : .away   // the same as the button says
        }
    }

    // MARK: Top

    @ScaledMetric(relativeTo: .largeTitle) private var nameSize: CGFloat = 30
    @ScaledMetric(relativeTo: .body) private var textSize: CGFloat = 17

    private var header: some View {
        HStack(alignment: .top, spacing: Theme.Space.s) {
            name
            gear
        }
        .padding(.leading, 24).padding(.trailing, 20).padding(.top, 8)
    }

    private var name: some View {
        VStack(alignment: .leading, spacing: 3) {
            if let host = focus {
                macMenu(host)
            } else {
                Text(connecting ? session.targetName ?? "Mac" : String(localized: "No Mac yet"))
                    .font(.system(size: nameSize, weight: .bold))
                    .accessibilityAddTraits(.isHeader)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var gear: some View {
        NavigationLink { SettingsView() } label: {
            Image(systemName: "gearshape").font(.system(size: 19)).foregroundStyle(.white)
                .frame(width: 44, height: 44)
                .background(Color(red: 0.110, green: 0.110, blue: 0.122), in: Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Settings")
    }

    /// "MacBook Pro 14 นิ้ว · ดำสเปซแบล็ค"; nil when we don't know, or when the name says the same.
    private func modelText(_ host: SavedHost) -> String? {
        guard let m = host.model else { return nil }
        let name = m.shortName ?? "Mac"
        if MacDesk.has(m.shape) {   // its displays say more than its colour
            let parts = [name == host.name ? nil : name, mood(host) == .away ? nil : displays(host).flatMap(displayText)].compactMap { $0 }
            return parts.isEmpty ? nil : parts.joined(separator: " · ")
        }
        let text = m.inches.map { String(localized: "\($0)-inch \(name)") } ?? name
        // Told only by the Mac itself; a model that comes in one colour needs no word for it.
        let color = m.color == nil ? nil : m.finish.map(\.name)
        guard text != host.name, name != host.name else { return color }
        return color.map { "\(text) · \($0)" } ?? text
    }

    /// "27-inch display", "2 displays"; nil: it doesn't say its size.
    private func displayText(_ displays: [MacDisplay]) -> String? {
        guard let d = displays.first else { return String(localized: "No display") }
        guard displays.count == 1 else { return String(localized: "\(displays.count) displays") }
        return d.inches.map { d.isPortrait ? String(localized: "\($0)-inch display, portrait") : String(localized: "\($0)-inch display") }
    }

    /// The Mac's name; behind it, everything that isn't connecting.
    private func macMenu(_ host: SavedHost) -> some View {
        Menu {
            Section {
                Button {} label: {
                    Text(verbatim: host.addresses.first.map { "\($0):\(host.port)" } ?? host.name)
                    if let used = lastUsed(host) { Text(used) }
                }
                .disabled(true)
                if host.iCloud != nil {
                    Button {} label: { Label("On your Apple Account", systemImage: "icloud") }.disabled(true)
                }
            }
            if !connecting {
                Section("Your Macs") {
                    ForEach(hosts.hosts) { h in
                        Toggle(isOn: Binding(get: { h.id == host.id }, set: { _ in
                            withAnimation(reduceMotion ? .linear(duration: 0.18) : .settle(0.42)) { choose(h) }
                        })) { Text(verbatim: h.name) }
                    }
                    Button(action: addMac) { Label("Add a Mac", systemImage: "plus") }
                }
            }
            Section {
                // Also for a Mac that seems out of reach: keep trying until it answers.
                if !connecting, mainAction(host) != .connect, pairingAgain?.id != host.id {
                    Button { connect(host) } label: { Label("Connect", systemImage: "display") }
                }
                // Only what this Mac needs right now, as far as is known.
                if watch.canWake(host) {
                    Button { watch.wake(host) } label: { Label("Wake Mac", systemImage: "power") }
                }
                if canUnlock(host) {
                    Button { unlockHost = host } label: { Label("Unlock", systemImage: "lock.open") }
                }
                if !connecting {
                    Button(role: .destructive) { removing = host } label: { Label("Remove from iPhone", systemImage: "trash") }
                }
            }
        } label: {
            VStack(alignment: .leading, spacing: 3) {
                (Text(verbatim: host.name).font(.system(size: nameSize, weight: .bold)).foregroundStyle(.white)
                    + Text(verbatim: "\u{00A0}")   // the arrow stays with the last word
                    + Text(Image(systemName: "chevron.down")).font(.system(size: textSize, weight: .bold)).foregroundStyle(Color(red: 0.541, green: 0.541, blue: 0.557)))
                    .lineLimit(typeSize.isAccessibilitySize ? nil : 2)
                    .minimumScaleFactor(0.7)
                if let model = modelText(host) {
                    Text(verbatim: model).font(.system(size: textSize)).foregroundStyle(Self.second)
                }
            }
            .multilineTextAlignment(.leading)
            .frame(minHeight: Theme.minTarget, alignment: .topLeading)
            .contentShape(Rectangle())
        }
        .transaction { $0.animation = nil }   // the text changes at once
        .accessibilityLabel([host.name, modelText(host)].compactMap { $0 }.joined(separator: ", "))
        .accessibilityHint("Choose another Mac, add one, or see what else you can do with this one")
        .accessibilityAdjustableAction { way in
            guard !connecting, let i = hosts.hosts.firstIndex(where: { $0.id == host.id }) else { return }
            let next = way == .increment ? i + 1 : i - 1
            if hosts.hosts.indices.contains(next) { choose(hosts.hosts[next]) }
        }
    }

    // MARK: Bottom

    private static let second = Color(red: 0.671, green: 0.671, blue: 0.682)   // #ABABAE

    private var footer: some View {
        VStack(alignment: .leading, spacing: 18) {
            let state = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 12)) : AnyLayout(HStackLayout(spacing: 12))
            state {
                VStack(alignment: .leading, spacing: 3) {
                    let s = status
                    Text(s.title).font(.system(size: textSize * 19 / 17, weight: .semibold))
                    if let detail = s.detail {
                        Text(detail).font(.system(size: textSize * 16 / 17)).foregroundStyle(Self.second)
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityElement(children: .combine)
                if let host = focus, !connecting, problem == nil, watch[host].now != nil {
                    Button { managing = host } label: {
                        HStack(spacing: 6) {
                            Text("Manage")
                            Image(systemName: "chevron.up").font(.system(size: textSize * 12 / 17, weight: .bold)).foregroundStyle(Self.second)
                        }
                        .font(.system(size: textSize * 16 / 17, weight: .medium))
                        .padding(.horizontal, 16).frame(minHeight: Theme.minTarget)
                        .background(Theme.raised, in: Capsule())
                        .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(String(localized: "Manage \(host.name)"))
                    .accessibilityHint("Lock it, put it to sleep, hide its screen or mute it")
                }
            }
            .padding(.horizontal, 4)
            actions
        }
        .padding(.horizontal, 20)
        .transaction { $0.animation = nil }   // words and buttons change at once, never through each other
    }

    /// The state in words: the picture above never says it alone.
    private var status: (title: String, detail: String?) {
        if connecting {
            if session.state == .streaming { return (String(localized: "Connected"), nil) }
            if session.awaitingApproval { return (String(localized: "Choose Allow on \(session.targetName ?? "Mac")’s screen to finish pairing…"), nil) }
            if case .reconnecting(let why) = session.state, watch.status(focus)?.waking != true { return (why, focus.flatMap(lastUsed)) }
            guard let host = focus else { return (String(localized: "Connecting…"), nil) }
            return hostStatus(host)
        }
        if case .failed(let why) = session.state, session.failedNotPaired { return (String(localized: "Needs pairing again"), why) }
        if let p = problem { return (p.title, p.text) }
        guard let host = focus else { return (String(localized: "Install Skyhand on your Mac, then open the QR code from its menu bar"), nil) }
        return hostStatus(host)
    }

    private func hostStatus(_ host: SavedHost) -> (title: String, detail: String?) {
        let s = watch[host]
        // Found through iCloud and not paired yet: say what the first tap will do.
        if host.needsICloudPairing, s.online != false {
            return (String(localized: "On your Apple Account, not paired yet"), String(localized: "Needs Face ID here, then Allow on the Mac"))
        }
        if s.waking { return (String(localized: "Waking your Mac"), nil) }
        if let now = s.now { return linked(now) }
        if watch.offline { return (String(localized: "This iPhone isn't connected to the internet"), lastSeen(host)) }
        if s.resting { return (String(localized: "The Mac is asleep. You put it to sleep from here"), wakeHint(host)) }
        if s.loginWindow { return (String(localized: "Your Mac is on, waiting for login"), nil) }
        switch s.online {
        case nil: return (String(localized: "Checking"), lastSeen(host))
        case true? where s.refuses:
            return (String(localized: "The Mac isn't taking connections"), String(localized: "Remote access may be paused in Skyhand on the Mac"))
        case true?: return (String(localized: "Ready to use"), s.tooOld ? String(localized: "Update Skyhand on the Mac to manage it from here") : lastUsed(host))
        case false?:
            // With the server switched off, being on another network is reason enough.
            return (relayEnabled ? String(localized: "Can't reach the Mac. It may be asleep")
                                 : String(localized: "Can't reach · The Mac may be asleep or on another network"),
                    [lastSeen(host), wakeHint(host)].compactMap { $0 }.joined(separator: "\n"))
        }
    }

    /// Connected without its screen: what the Mac says about itself.
    private func linked(_ now: MacNow) -> (title: String, detail: String?) {
        let open = now.hidden && (now.uncovered ?? 0) > 0
        let title = now.locked ? String(localized: "Connected · Mac is locked")
            : open ? String(localized: "Connected · One screen isn’t hidden")
            : now.hidden ? String(localized: "Connected · Screen hidden")
            : now.lightOff == true ? String(localized: "Connected · Screen light off")
            : String(localized: "Connected")
        var parts: [String] = []
        if now.locked, now.hidden { parts.append(open ? String(localized: "One screen isn’t hidden") : String(localized: "Screen hidden")) }
        if now.muted == true { parts.append(String(localized: "Muted")) }
        if parts.count < 2, let b = now.battery { parts.append(now.charging == true ? String(localized: "Charging, \(b)%") : String(localized: "Battery \(b)%")) }
        return (title, parts.isEmpty ? String(localized: "Open its screen any time") : parts.joined(separator: " · "))
    }

    /// When a wake-up call can't get there from here, say what would help instead of offering it.
    private func wakeHint(_ host: SavedHost) -> String? {
        host.wake == nil || watch.canWake(host) ? nil : String(localized: "To wake it from here, use the same Wi-Fi as the Mac")
    }

    private func lastSeen(_ host: SavedHost) -> String? {
        guard let at = [HostWatch.Seen.at(host.id), host.lastConnected].compactMap({ $0 }).max() else { return nil }
        if Date().timeIntervalSince(at) < 60 { return String(localized: "Seen just now") }
        return String(localized: "Last seen \(at.formatted(.relative(presentation: .named)))")
    }

    /// The Mac says that it is locked (or only its unlock helper answers), and the password can get there.
    private func canUnlock(_ host: SavedHost) -> Bool {
        let s = watch[host]
        return s.loginWindow || (s.now?.locked == true && s.address != nil)
    }

    /// Read out when it changes: waking, awake or not, connecting, connected. Not every look at the Mac.
    private var spoken: String? {
        if session.showsPicture { return String(localized: "Connected") }
        if session.awaitingApproval { return status.title }
        guard let host = focus else { return nil }
        if watch[host].waking { return String(localized: "Waking your Mac") }
        if connecting { return String(localized: "Connecting…") }
        if watch[host].now != nil { return status.title }
        return watch[host].online == nil ? nil : status.title
    }

    private func lastUsed(_ host: SavedHost) -> String? {
        host.lastConnected.map { String(localized: "Last used \($0.formatted(.relative(presentation: .named)))") }
    }

    private enum Main { case connect, pair, wake, stopWaking, unlock, retry }

    private func mainAction(_ host: SavedHost) -> Main {
        let s = watch[host]
        if case .failed = session.state, session.failedHost?.id == host.id { return .retry }
        if s.waking { return .stopWaking }
        if s.loginWindow { return .unlock }
        if host.needsICloudPairing { return .pair }
        if s.now != nil { return .connect }
        if s.online == false { return watch.canWake(host) ? .wake : .retry }
        return .connect
    }

    @ViewBuilder private var actions: some View {
        let row = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(spacing: 10)) : AnyLayout(HStackLayout(spacing: 10))
        if connecting {
            row {
                Button { session.disconnect() } label: {
                    HStack(spacing: 9) {
                        ProgressView().tint(Theme.onAccent).controlSize(.small)
                        Text("Connecting…")
                    }
                }
                .buttonStyle(.home(.main))
                .accessibilityLabel("Connecting…")
                .accessibilityHint("Tap to cancel")
                // The attempt goes on by itself once the Mac is awake.
                if let host = focus, watch.canWake(host) {
                    Button("Wake") { watch.wake(host) }.buttonStyle(.home(.side))
                        .accessibilityLabel(String(localized: "Wake \(host.name)"))
                }
            }
        } else if let host = focus {
            if pairingAgain?.id == host.id {
                // The saved Mac stays until the new pairing works (HostStore.upsert replaces it then), so Free's
                // one-Mac limit doesn't come into it: a code from the same Mac is always allowed (canPair).
                Button("Scan a new code") { showPairing = true }.buttonStyle(.home(.main))
            } else {
                row {
                    if case .failed = session.state, session.failedWhilePairing {
                        Button("Scan a new code") { session.clearFailure(); showPairing = true }.buttonStyle(.home(.main))
                    } else {
                        mainButton(host)
                    }
                    if problem != nil {
                        Button("Dismiss", action: dismissProblem).buttonStyle(.home(.side))
                    } else {
                    }
                }
            }
        } else {
            VStack(spacing: 10) {
                Button("Scan pairing code") { dismissProblem(); showPairing = true }.buttonStyle(.home(.main))
                Button("Paste link from Mac", action: paste).buttonStyle(.home(.wide))
            }
        }
    }

    private var canOpenPages: Bool { hosts.hosts.contains { !$0.needsICloudPairing } }

    @ViewBuilder private func mainButton(_ host: SavedHost) -> some View {
        switch mainAction(host) {
        case .connect:
            if watch[host].now != nil {
                Button("View screen") { connect(host) }.buttonStyle(.home(.main))
                    .accessibilityLabel(String(localized: "View the screen of \(host.name)"))
            } else {
                Button("Connect") { connect(host) }.buttonStyle(.home(.main))
                    .accessibilityLabel(String(localized: "Connect to \(host.name)"))
            }
        case .pair:
            Button("Pair and connect") { connect(host) }.buttonStyle(.home(.main))
                .accessibilityLabel(String(localized: "Pair and connect to \(host.name)"))
        case .wake:
            Button("Wake and connect") { wakeAndConnect(host) }.buttonStyle(.home(.main))
        case .stopWaking:
            Button("Cancel") { watch.cancelWake(host) }.buttonStyle(.home(.wide))
        case .unlock:
            Button("Unlock") { unlockHost = host }.buttonStyle(.home(.main))
        case .retry:
            Button("Try again") { connect(host) }.buttonStyle(.home(.main))
        }
    }

    private func paste() {
        dismissProblem()
        switch PairingClipboard.read() {
        case .success(let invite): session.pair(with: invite)
        case .failure(let why): pasteError = why.text
        }
    }
}

/// The buttons at the bottom of the home screen: 56 high, one row.
struct HomeButtonStyle: ButtonStyle {
    enum Kind {
        /// Ivory, takes the room there is.
        case main
        /// As wide as its text.
        case side
        /// Quiet, but as wide as the main one.
        case wide
        /// Only a symbol.
        case round
    }
    let kind: Kind
    @ScaledMetric(relativeTo: .body) private var size: CGFloat = 18
    @Environment(\.dynamicTypeSize) private var typeSize

    func makeBody(configuration: Configuration) -> some View {
        let large = typeSize.isAccessibilitySize
        configuration.label
            .font(.system(size: size, weight: kind == .main ? .semibold : .medium))
            .multilineTextAlignment(.center)
            .lineLimit(large ? nil : 1)
            .minimumScaleFactor(large ? 1 : 0.7)
            .foregroundStyle(kind == .main ? Theme.background : .white)
            .padding(.horizontal, kind == .round && !large ? 0 : kind == .main ? 14 : 22)
            .padding(.vertical, large ? 10 : 0)
            .frame(minWidth: 56, maxWidth: large || kind == .main || kind == .wide ? .infinity : nil, minHeight: 56)
            .fixedSize(horizontal: !large && (kind == .side || kind == .round), vertical: large)
            .background(kind == .main ? Color(red: 0.922, green: 0.906, blue: 0.871) : Theme.raised, in: Capsule())   // #EBE7DE, #202023
            .contentShape(Capsule())
            .opacity(configuration.isPressed ? 0.8 : 1)
    }
}

extension ButtonStyle where Self == HomeButtonStyle {
    static func home(_ kind: HomeButtonStyle.Kind) -> HomeButtonStyle { HomeButtonStyle(kind: kind) }
}

private extension MacFinish {
    /// As Apple calls it.
    var name: String {
        switch self {
        case .silver: String(localized: "Silver")
        case .starlight: String(localized: "Starlight")
        case .midnight: String(localized: "Midnight")
        case .gold: String(localized: "Gold")
        case .indigo: String(localized: "Indigo")
        case .citrus: String(localized: "Citrus")
        case .blush: String(localized: "Blush")
        case .spaceGray: String(localized: "Space Gray")
        case .spaceBlack: String(localized: "Space Black")
        case .skyBlue: String(localized: "Sky Blue")
        case .roseGold: String(localized: "Rose Gold")
        case .blue: String(localized: "Blue")
        case .green: String(localized: "Green")
        case .pink: String(localized: "Pink")
        case .yellow: String(localized: "Yellow")
        case .orange: String(localized: "Orange")
        case .purple: String(localized: "Purple")
        }
    }
}

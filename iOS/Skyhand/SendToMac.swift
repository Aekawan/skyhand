import LocalAuthentication
import RemoteProtocol
import SwiftUI

/// Everything you would otherwise walk to the Mac to type: answers to prompts, a password or API key
/// an agent or `sudo` is waiting for, a 2FA code, a link, a command you use often.
struct SendToMacSheet: View {
    @EnvironmentObject private var session: RemoteSession
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""
    @State private var secret = ""
    @State private var secretEnter = true
    @State private var rememberSecret = false
    @State private var secretName = ""
    @State private var otp = ""
    @State private var snippets = SnippetStore.load()
    @State private var adding = false
    @State private var newName = ""
    @State private var newText = ""
    @FocusState private var focus: Field?

    private enum Field { case text, secret, otp }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: Theme.Space.section) {
                    quickReplies
                    textCard
                    secretCard
                    otpCard
                    savedCard
                }
                .padding(.horizontal, Theme.Space.page)
                .padding(.vertical, Theme.Space.s)
                .frame(maxWidth: 640)
                .frame(maxWidth: .infinity)
            }
            .scrollDismissesKeyboard(.interactively)
            .background(Theme.background.ignoresSafeArea())
            .sheetChrome("Send to Mac")
            .alert("Save a command", isPresented: $adding) {
                TextField("Name, e.g. Deploy", text: $newName)
                TextField("Text or command", text: $newText)
                Button("Save") {
                    guard !newText.isEmpty else { return }
                    snippets.append(Snippet(name: newName.isEmpty ? newText : newName, text: newText, secret: false))
                    SnippetStore.save(snippets)
                    newName = ""; newText = ""
                }
                Button("Cancel", role: .cancel) {}
            }
        }
        .presentationDetents([.large])
    }

    // MARK: Quick replies

    private var quickReplies: some View {
        section(String(localized: "Quick replies"), footer: String(localized: "For prompts in Terminal or an agent waiting for an answer. Sent to the selected field on the Mac.")) {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 96), spacing: Theme.Space.xs)], spacing: Theme.Space.xs) {
                chip("Enter") { session.key(KeyMap.returnKey) }
                chip("y  Enter") { session.type("y"); session.key(KeyMap.returnKey) }
                chip("n  Enter") { session.type("n"); session.key(KeyMap.returnKey) }
                chip("Esc") { session.key(KeyMap.escape) }
                chip("Tab") { session.key(KeyMap.tab) }
                chip("Ctrl C") { session.key(8, modifiers: .control) }          // C
                chip(String(localized: "Previous command")) { session.key(KeyMap.up) }
                chip(String(localized: "Clear line")) { session.key(32, modifiers: .control) }    // ⌃U
            }
        }
    }

    // MARK: Text, paste, link

    private var textCard: some View {
        section(String(localized: "Text"), footer: String(localized: "Paste or type on your iPhone, then send it to the selected field on the Mac. Links can open right on the Mac.")) {
            VStack(alignment: .leading, spacing: 12) {
                TextField("Type or paste from iPhone", text: $text, axis: .vertical)
                    .lineLimit(1...6)
                    .focused($focus, equals: .text)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .fieldBackground()
                HStack(spacing: 8) {
                    PasteButton(payloadType: String.self) { strings in
                        if let s = strings.first { Task { @MainActor in text = s } }
                    }
                    .labelStyle(.titleAndIcon)
                    .buttonBorderShape(.capsule)
                    .tint(Theme.raised)
                    Spacer(minLength: 0)
                    if let url = link {
                        Button { session.send(.openURL(url.absoluteString)); session.showToast(String(localized: "Link opened on Mac")) } label: {
                            Label("Open on Mac", systemImage: "safari")
                        }
                        .buttonStyle(.quiet)
                    }
                }
                HStack(spacing: 8) {
                    Button { sendText(enter: false) } label: { Text("Type on Mac").frame(maxWidth: .infinity) }
                        .buttonStyle(.quiet)
                    Button { sendText(enter: true) } label: { Text("Type + Enter").frame(maxWidth: .infinity) }
                        .buttonStyle(.primary)
                }
                .disabled(text.isEmpty)
                Button { pasteViaClipboard() } label: {
                    Label("Paste with ⌘V (faster for long text)", systemImage: "doc.on.clipboard")
                        .font(.footnote)
                        .frame(minHeight: Theme.minTarget)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(Theme.secondaryText)
                .disabled(text.isEmpty)
            }
        }
    }

    private var link: URL? {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.contains(" "), let u = URL(string: t), ["http", "https"].contains(u.scheme?.lowercased() ?? ""),
              u.host != nil else { return nil }
        return u
    }

    private func sendText(enter: Bool) {
        session.type(text)
        if enter { session.key(KeyMap.returnKey) }
        session.showToast(enter ? String(localized: "Typed and pressed Enter") : String(localized: "Typed"))
        text = ""
    }

    /// Long text: put it on the Mac clipboard and press ⌘V (much faster than typing it out).
    private func pasteViaClipboard() {
        session.sendClipboard(text)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { session.key(9, modifiers: .command) }   // V
        session.showToast(String(localized: "Pasted on Mac"))
        text = ""
    }

    // MARK: Secret

    private var secretCard: some View {
        section(String(localized: "Password or key"), footer: String(localized: "Typed straight into the selected field on the Mac. It never touches the clipboard, isn’t shown on screen or logged, and is sent encrypted. Use it for sudo, API keys, tokens or .env files.")) {
            VStack(alignment: .leading, spacing: 12) {
                SecureField("Password, API key, token", text: $secret)
                    .focused($focus, equals: .secret)
                    .textContentType(.password)
                    .fieldBackground()
                Toggle("Press Enter after", isOn: $secretEnter).font(.subheadline)
                Toggle("Remember for next time (Face ID each time)", isOn: $rememberSecret).font(.subheadline)
                if rememberSecret {
                    TextField("Name, e.g. OpenAI key", text: $secretName)
                        .fieldBackground()
                }
                Button {
                    if rememberSecret {
                        let s = Snippet(name: secretName.isEmpty ? String(localized: "Secret") : secretName, text: "", secret: true, enter: secretEnter)
                        if SecretVault.save(secret, id: s.id) {
                            snippets.append(s)
                            SnippetStore.save(snippets)
                        }
                    }
                    session.type(secret)
                    if secretEnter { session.key(KeyMap.returnKey) }
                    secret = ""; secretName = ""; rememberSecret = false
                    focus = nil
                    session.showToast(String(localized: "Sent"))
                } label: {
                    Label("Send securely", systemImage: "lock").frame(maxWidth: .infinity)
                }
                .buttonStyle(.primary)
                .disabled(secret.isEmpty)
            }
            .tint(Theme.ok)
        }
    }

    // MARK: OTP

    private var otpCard: some View {
        section(String(localized: "Verification code"), footer: String(localized: "Codes from SMS appear above the keyboard. Tap to fill them in.")) {
            HStack(spacing: 10) {
                TextField("123456", text: $otp)
                    .focused($focus, equals: .otp)
                    .textContentType(.oneTimeCode)
                    .keyboardType(.numberPad)
                    .font(.title3.monospacedDigit())
                    .fieldBackground()
                Button {
                    session.type(otp)
                    session.key(KeyMap.returnKey)
                    otp = ""
                    focus = nil
                    session.showToast(String(localized: "Code sent"))
                } label: { Text("Send") }
                .buttonStyle(.primary)
                .disabled(otp.isEmpty)
            }
        }
    }

    // MARK: Saved

    private var savedCard: some View {
        ThemedSection(title: Text("Saved"),
                      footer: snippets.isEmpty ? nil : Text("Touch and hold an item to delete it or have it press Enter."),
                      padding: 0) {
            Button { adding = true } label: {
                Label("Add command", systemImage: "plus").font(.footnote.weight(.medium))
                    .frame(minHeight: Theme.minTarget).contentShape(Rectangle())
            }
        } content: {
            VStack(spacing: 0) {
                if snippets.isEmpty {
                    Text("Save commands you use often or keys you enter again and again, then send them with one tap.")
                        .font(Theme.TextStyle.detail).foregroundStyle(Theme.secondaryText)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(Theme.Space.m)
                }
                ForEach(snippets) { s in
                    Button { use(s) } label: {
                        HStack(spacing: Theme.Space.s) {
                            Image(systemName: s.secret ? "key" : "terminal").frame(width: 20)
                                .foregroundStyle(Theme.secondaryText)
                                .accessibilityHidden(true)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(s.name).font(.body).lineLimit(1)
                                Text(s.secret ? String(localized: "Hidden · Face ID to send") : s.text)
                                    .font(.caption.monospaced()).foregroundStyle(Theme.tertiaryText).lineLimit(1)
                            }
                            Spacer()
                            if s.enter {
                                Image(systemName: "return").font(.caption).foregroundStyle(Theme.tertiaryText)
                                    .accessibilityLabel("Presses Enter after")
                            }
                        }
                        .padding(.horizontal, Theme.Space.m).padding(.vertical, Theme.Space.s)
                        .frame(minHeight: Theme.minTarget)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityHint("Sends it to the selected field on the Mac")
                    .contextMenu {
                        Button { toggleEnter(s) } label: { Label(s.enter ? String(localized: "Don’t press Enter after") : String(localized: "Press Enter after"), systemImage: "return") }
                        Button(role: .destructive) { delete(s) } label: { Label("Delete", systemImage: "trash") }
                    }
                    .accessibilityAction(named: s.enter ? Text("Don’t press Enter after") : Text("Press Enter after")) { toggleEnter(s) }
                    .accessibilityAction(named: Text("Delete")) { delete(s) }
                    if s.id != snippets.last?.id { Divider().overlay(Theme.hairline).padding(.leading, 48) }
                }
            }
        }
    }

    private func toggleEnter(_ s: Snippet) {
        if let i = snippets.firstIndex(where: { $0.id == s.id }) {
            snippets[i].enter.toggle(); SnippetStore.save(snippets)
        }
    }

    private func delete(_ s: Snippet) {
        if s.secret { SecretVault.remove(id: s.id) }
        snippets.removeAll { $0.id == s.id }
        SnippetStore.save(snippets)
    }

    private func use(_ s: Snippet) {
        if s.secret {
            Task.detached {
                let value = SecretVault.read(id: s.id, reason: String(localized: "Send \(s.name) to your Mac"))
                await MainActor.run {
                    guard let value else { session.showToast(String(localized: "Not sent")); return }
                    session.type(value)
                    if s.enter { session.key(KeyMap.returnKey) }
                    session.showToast(String(localized: "Sent \(s.name)"))
                }
            }
        } else {
            session.type(s.text)
            if s.enter { session.key(KeyMap.returnKey) }
            session.showToast(String(localized: "Sent \(s.name)"))
        }
    }

    // MARK: Pieces

    private func chip(_ title: String, _ action: @escaping () -> Void) -> some View {
        Button {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            action()
        } label: {
            Text(title)
                .font(.subheadline.weight(.medium))
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                .frame(maxWidth: .infinity, minHeight: Theme.minTarget)
                .background(Theme.raised, in: RoundedRectangle(cornerRadius: Theme.Radius.control, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: Theme.Radius.control, style: .continuous).strokeBorder(Theme.hairline))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func section<Content: View>(_ title: String, footer: String, @ViewBuilder _ content: @escaping () -> Content) -> some View {
        ThemedSection(verbatimTitle: title, footer: footer, content: content)
    }
}

struct Snippet: Codable, Identifiable, Equatable {
    var id = UUID()
    var name: String
    /// Empty for secrets: their value lives in the Keychain (SecretVault).
    var text: String
    var secret: Bool
    var enter: Bool = false
}

enum SnippetStore {
    private static let key = "snippets"
    static func load() -> [Snippet] {
        (UserDefaults.standard.data(forKey: key)).flatMap { try? JSONDecoder().decode([Snippet].self, from: $0) } ?? []
    }
    static func save(_ s: [Snippet]) {
        UserDefaults.standard.set(try? JSONEncoder().encode(s), forKey: key)
    }
}

/// Saved secrets: Keychain, this device only, Face ID / passcode for every read.
enum SecretVault {
    private static let service = "com.example.skyhand.secret"
    /// Items saved before the rename keep their old name; they are still read and removed.
    private static let oldService = "local.macremote.secret"

    private static func base(_ id: UUID, service: String = service) -> [CFString: Any] {
        [kSecClass: kSecClassGenericPassword, kSecAttrService: service, kSecAttrAccount: id.uuidString]
    }

    static func save(_ value: String, id: UUID) -> Bool {
        guard let access = SecAccessControlCreateWithFlags(nil, kSecAttrAccessibleWhenPasscodeSetThisDeviceOnly,
                                                           .userPresence, nil) else { return false }
        var q = base(id)
        q[kSecValueData] = Data(value.utf8)
        q[kSecAttrAccessControl] = access
        return SecItemAdd(q as CFDictionary, nil) == errSecSuccess
    }

    static func remove(id: UUID) {
        SecItemDelete(base(id) as CFDictionary)
        SecItemDelete(base(id, service: oldService) as CFDictionary)
    }

    /// Shows Face ID. Call off the main thread.
    static func read(id: UUID, reason: String) -> String? {
        let ctx = LAContext()
        ctx.localizedReason = reason
        for service in [service, oldService] {
            var q = base(id, service: service)
            q[kSecUseAuthenticationContext] = ctx
            q[kSecReturnData] = true
            var out: CFTypeRef?
            let status = SecItemCopyMatching(q as CFDictionary, &out)
            if status == errSecSuccess, let d = out as? Data { return String(data: d, encoding: .utf8) }
            if status != errSecItemNotFound { return nil }   // cancelled or failed: don't ask a second time
        }
        return nil
    }
}

import RemoteProtocol
import SwiftUI

/// macOS lets only the person at the Mac turn on Screen Recording and Accessibility for an app: no app or
/// agent can do it for them. This explains, in plain steps, what's missing and how to turn it on, and can
/// put Skyhand's setup window on the Mac's screen for whoever is there.
struct PermissionBanner: View {
    @EnvironmentObject private var session: RemoteSession
    let open: () -> Void

    var body: some View {
        if let missing = session.hostStatus?.missingPermissions, !missing.isEmpty, session.state == .streaming {
            Button(action: open) {
                Label(missing.contains("screenRecording")
                      ? String(localized: "The Mac hasn't allowed screen sharing yet · Tap to fix")
                      : String(localized: "The Mac hasn't allowed mouse and keyboard yet · Tap to fix"),
                      systemImage: "exclamationmark.shield")
                    .chromePill(tint: Theme.warn)
                    .frame(minHeight: Theme.minTarget)
            }
            .overlayTypeLimit()
        }
    }
}

struct PermissionHelpSheet: View {
    @EnvironmentObject private var session: RemoteSession
    @Environment(\.dismiss) private var dismiss
    @State private var shown = false

    private var missing: [String] { session.hostStatus?.missingPermissions ?? [] }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: Theme.Space.section) {
                    if missing.isEmpty {
                        Label("Everything is allowed on the Mac.", systemImage: "checkmark.seal.fill")
                            .foregroundStyle(Theme.ok).font(.headline)
                    } else {
                        Text("For your privacy, macOS only lets someone at the Mac turn these on. It takes about a minute, once.")
                            .foregroundStyle(Theme.secondaryText)
                    }
                    ForEach(missing, id: \.self) { p in permissionCard(p) }

                    if !missing.isEmpty {
                        VStack(alignment: .leading, spacing: Theme.Space.xs) {
                            Button {
                                session.send(.showPermissionSetup)
                                shown = true
                                UINotificationFeedbackGenerator().notificationOccurred(.success)
                            } label: {
                                Label("Show the setup on the Mac's screen", systemImage: "macwindow.badge.plus")
                                    .frame(maxWidth: .infinity)
                            }
                            .buttonStyle(.primary)
                            Text(shown ? String(localized: "Skyhand's setup window is open on the Mac. Each switch turns green on this iPhone as soon as it's on.")
                                       : String(localized: "Opens a window on the Mac with one button per permission, for you or whoever is at the Mac."))
                                .font(.footnote).foregroundStyle(Theme.secondaryText)
                        }
                    }

                }
                .padding(.horizontal, Theme.Space.page)
                .padding(.vertical, Theme.Space.m)
                .frame(maxWidth: 640)
                .frame(maxWidth: .infinity)
            }
            .themedList()
            .sheetChrome("Permissions on the Mac")
        }
    }

    private func permissionCard(_ p: String) -> some View {
        let screen = p == "screenRecording"
        return ThemedSection(screen ? "Screen & System Audio Recording" : "Accessibility") {
            VStack(alignment: .leading, spacing: Theme.Space.xs) {
                Text(screen ? String(localized: "Lets Skyhand show the Mac's screen and sound on this iPhone.")
                            : String(localized: "Lets Skyhand move the pointer, click and type for you."))
                    .font(.subheadline)
                step(1, String(localized: "On the Mac, open  › System Settings › Privacy & Security."))
                step(2, screen ? String(localized: "Choose Screen & System Audio Recording.") : String(localized: "Choose Accessibility."))
                step(3, String(localized: "Turn on Skyhand. If it isn't in the list, click +, then pick Skyhand in Applications."))
                step(4, screen ? String(localized: "When macOS asks, choose Quit & Reopen. This iPhone reconnects by itself.")
                               : String(localized: "That's it: this iPhone notices within a few seconds."))
            }
        }
    }

    private func step(_ n: Int, _ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: Theme.Space.xs) {
            Text("\(n)").font(.caption.bold()).frame(width: 20, height: 20).background(Theme.raised, in: Circle())
            Text(text).font(.callout).fixedSize(horizontal: false, vertical: true)
        }
    }
}

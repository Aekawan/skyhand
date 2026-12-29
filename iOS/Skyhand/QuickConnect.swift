import AppIntents
import SwiftUI

/// One place for "connect to my Mac now", whether it came from Siri, a Shortcut,
/// the widget (skyhand://connect) or the app's own launch.
@MainActor
final class QuickConnect: ObservableObject {
    static let shared = QuickConnect()
    @Published var requests = 0
    func request() { requests += 1 }
}

struct ConnectMacIntent: AppIntent {
    // App Store Connect refuses Siri phrases, titles and descriptions that name an Apple product ("Mac").
    static var title: LocalizedStringResource = "Connect to my computer"
    static var description = IntentDescription("Opens Skyhand and connects to the computer you used last.")
    static var openAppWhenRun = true

    @MainActor
    func perform() async throws -> some IntentResult {
        QuickConnect.shared.request()
        return .result()
    }
}

struct SkyhandShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: ConnectMacIntent(),
            phrases: [
                "Connect to my computer with \(.applicationName)",
                "Open my computer in \(.applicationName)",
            ],
            shortTitle: "Connect",
            systemImageName: "desktopcomputer"
        )
    }
}

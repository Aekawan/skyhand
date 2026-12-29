import Foundation
import Security

/// Installs the unlock helper as root, after macOS asked for an administrator's password.
///
/// What root runs must not be something other programs of this user can change on the way. So the script is part of
/// this program (HelperInstallScript.swift) and is handed over as text, not as a file; zsh starts without anybody's
/// startup files (-f) and with an empty environment; and the script installs only a helper signed by this app's team.
enum HelperInstaller {
    /// The helper that came with this app, else the copy scripts/make-app.sh leaves next to it.
    static var helper: URL {
        let inApp = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/Skyhand-helper")
        return FileManager.default.fileExists(atPath: inApp.path) ? inApp
            : FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Applications/Skyhand-helper")
    }

    /// The team this running program is signed by, checked against the process itself: the app on disk may have been
    /// replaced since it started. nil for a development build.
    static func runningTeam() -> String? {
        var me: SecCode?
        var requirement: SecRequirement?
        guard let team = LockTyper.ownTeam(), isTeam(team), SecCodeCopySelf([], &me) == errSecSuccess, let me,
              SecRequirementCreateWithString("anchor apple generic and certificate leaf[subject.OU] = \"\(team)\"" as CFString, [], &requirement) == errSecSuccess,
              SecCodeCheckValidity(me, [], requirement) == errSecSuccess else { return nil }
        return team
    }

    static func isTeam(_ text: String) -> Bool {
        text.utf8.count == 10 && text.utf8.allSatisfy { (48...57).contains($0) || (65...90).contains($0) }
    }

    /// The shell command. Without a team the script says that it needs one and installs nothing.
    static func command(helper: String, team: String?, user: String, checkOnly: Bool = false) -> String {
        var words = ["/usr/bin/env", "-i", "PATH=/usr/bin:/bin:/usr/sbin:/sbin", "/bin/zsh", "-f", "-c", HelperInstallScript.text, "install-helper",
                     "--helper", helper, "--user", user]
        if let team { words += ["--team", team] }
        if checkOnly { words.append("--check") }
        return words.map(quoted).joined(separator: " ") + " </dev/null 2>&1"
    }

    static func quoted(_ word: String) -> String { "'" + word.replacingOccurrences(of: "'", with: "'\\''") + "'" }

    /// The AppleScript for osascript: macOS shows its own password dialog, Skyhand never sees the password.
    static func appleScript(_ command: String, asAdministrator: Bool = true) -> String {
        let literal = command.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
        return "do shell script \"\(literal)\"" + (asAdministrator ? " with administrator privileges" : "")
    }
}

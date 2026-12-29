import Foundation
@testable import SkyhandHost
import XCTest

/// What Settings hands to root when it installs the unlock helper. Nothing here runs as root or installs anything.
final class HelperInstallerTests: XCTestCase {
    private var dir: URL!
    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("helper \"it's\" \\ \(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }
    override func tearDown() { try? FileManager.default.removeItem(at: dir) }

    private func run(_ path: String, _ args: [String], home: String? = nil) throws -> (Int32, String) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: path)
        p.arguments = args
        if let home { p.environment = ["HOME": home, "ZDOTDIR": home] }
        let out = Pipe()
        p.standardOutput = out
        p.standardError = out
        try p.run()
        let data = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return (p.terminationStatus, String(decoding: data, as: UTF8.self))
    }

    func testTheProgramCarriesTheScript() throws {
        let file = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("scripts/install-helper.sh")
        let script = try String(contentsOf: file, encoding: .utf8)
        XCTAssertEqual(HelperInstallScript.text + "\n", script, "run scripts/embed-install-helper.sh")
        XCTAssertTrue(script.utf8.allSatisfy { $0 < 128 })
    }

    /// Through AppleScript and two shells, with a path that needs all the quoting, and without the user's own zsh files.
    func testAnUnsignedHelperIsRefusedAndNoStartupFileIsRead() throws {
        let helper = dir.appendingPathComponent("Skyhand-helper")
        try FileManager.default.copyItem(atPath: "/bin/zsh", toPath: helper.path)   // signed, but not as the helper
        let mark = dir.appendingPathComponent("was-read")
        try Data("/usr/bin/touch \(HelperInstaller.quoted(mark.path))\n".utf8).write(to: dir.appendingPathComponent(".zshenv"))
        let command = HelperInstaller.command(helper: helper.path, team: "ABCDE12345", user: NSUserName(), checkOnly: true)
        let (status, output) = try run("/usr/bin/osascript", ["-e", HelperInstaller.appleScript(command, asAdministrator: false)], home: dir.path)
        XCTAssertNotEqual(status, 0)
        XCTAssertTrue(output.contains("must be signed with an Apple-issued certificate"), output)
        XCTAssertFalse(FileManager.default.fileExists(atPath: mark.path))
    }

    func testOnlyATeamIDIsATeam() {
        XCTAssertTrue(HelperInstaller.isTeam("ABCDE12345"))
        for bad in ["", "abcde12345", "ABCDE1234", "ABCDE12345\"", "not set"] { XCTAssertFalse(HelperInstaller.isTeam(bad), bad) }
    }

    /// With a real signed helper: SKYHAND_SIGNED_HELPER=<file> SKYHAND_SIGNED_TEAM=<team>.
    func testASignedHelper() throws {
        let env = ProcessInfo.processInfo.environment
        guard let helper = env["SKYHAND_SIGNED_HELPER"], let team = env["SKYHAND_SIGNED_TEAM"] else { throw XCTSkip("no signed helper given") }
        func check(_ file: String, _ team: String) throws -> (Int32, String) {
            try run("/bin/sh", ["-c", HelperInstaller.command(helper: file, team: team, user: NSUserName(), checkOnly: true)])
        }
        XCTAssertEqual(try check(helper, team).0, 0)
        let other = try check(helper, "ABCDE12345")
        XCTAssertNotEqual(other.0, 0)
        XCTAssertTrue(other.1.contains("refusing"), other.1)
        // One byte changed in the middle.
        var data = try Data(contentsOf: URL(fileURLWithPath: helper))
        data[data.count / 2] ^= 0xFF
        let changed = dir.appendingPathComponent("changed")
        try data.write(to: changed)
        XCTAssertNotEqual(try check(changed.path, team).0, 0)
    }
}

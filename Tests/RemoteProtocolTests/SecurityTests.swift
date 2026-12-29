import XCTest
@testable import RemoteProtocol

/// Hardening checks from the security review.
final class SecurityTests: XCTestCase {
    /// L8: the Mac signs only well-formed relay challenges.
    func testRelayChallengeFormat() {
        XCTAssertTrue(SkyhandRelay.isChallenge(String(repeating: "a1", count: 32)))
        XCTAssertFalse(SkyhandRelay.isChallenge(""))
        XCTAssertFalse(SkyhandRelay.isChallenge(String(repeating: "a", count: 63)))
        XCTAssertFalse(SkyhandRelay.isChallenge(String(repeating: "A", count: 64)), "uppercase is not what the relay sends")
        XCTAssertFalse(SkyhandRelay.isChallenge(String(repeating: "g", count: 64)))
        XCTAssertFalse(SkyhandRelay.isChallenge(String(repeating: "a", count: 60) + " foo"))
        XCTAssertFalse(SkyhandRelay.isChallenge("skyhand-pro:" + String(repeating: "0", count: 52)))
    }

    /// The missing-permission list rides along in HostStatus and survives a round trip; older Macs omit it.
    func testHostStatusMissingPermissions() throws {
        var s = HostStatus(batteryPercent: nil, charging: nil, onACPower: true, diskFreeBytes: 1, diskTotalBytes: 2,
                           uptimeSeconds: 3, macOSVersion: "27.0.0", screenLocked: false, keepingAwake: false)
        s.missingPermissions = ["accessibility"]
        let back = try JSONDecoder().decode(HostStatus.self, from: JSONEncoder().encode(s))
        XCTAssertEqual(back.missingPermissions, ["accessibility"])
        var old = try JSONSerialization.jsonObject(with: JSONEncoder().encode(s)) as! [String: Any]
        old["missingPermissions"] = nil
        let fromOld = try JSONDecoder().decode(HostStatus.self, from: JSONSerialization.data(withJSONObject: old))
        XCTAssertNil(fromOld.missingPermissions)
    }
}

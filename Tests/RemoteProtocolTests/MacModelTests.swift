import XCTest
@testable import RemoteProtocol

final class MacModelTests: XCTestCase {
    private func family(_ name: String?, _ id: String, battery: Bool = false) -> MacModel.Family {
        MacModel(name: name, identifier: id, hasBattery: battery).family
    }

    func testFamilyFromAppleName() {
        XCTAssertEqual(family("MacBook Pro (14-inch, Nov 2023)", "Mac15,6"), .macBookPro)
        XCTAssertEqual(family("MacBook Air (15-inch, M3, 2024)", "Mac15,13"), .macBookAir)
        XCTAssertEqual(family("Mac mini (2024)", "Mac16,10"), .macMini)
        XCTAssertEqual(family("Mac Studio (2025)", "Mac16,9"), .macStudio)
        XCTAssertEqual(family("Mac Pro (2023)", "Mac14,8"), .macPro)
        XCTAssertEqual(family("iMac (24-inch, 2024, Two ports)", "Mac16,2"), .iMac)
        XCTAssertEqual(family("MacBook Something (2030)", "Mac99,1"), .macBook)
    }

    func testFamilyWithoutName() {
        XCTAssertEqual(family(nil, "MacBookPro16,1"), .macBookPro)
        XCTAssertEqual(family(nil, "MacBookAir9,1"), .macBookAir)
        XCTAssertEqual(family(nil, "Macmini8,1"), .macMini)
        XCTAssertEqual(family(nil, "MacPro7,1"), .macPro)
        XCTAssertEqual(family(nil, "iMacPro1,1"), .iMac)
        XCTAssertEqual(family("", "iMac20,2"), .iMac)
        // An identifier that says nothing: only the battery is left.
        XCTAssertEqual(family(nil, "Mac99,1", battery: true), .macBook)
        XCTAssertEqual(family(nil, "Mac99,1"), .unknown)
        XCTAssertEqual(family("Apple Virtual Machine 1", "VirtualMac2,1"), .unknown)
    }

    func testShortNameAndSize() {
        let pro = MacModel(name: "MacBook Pro (14-inch, Nov 2023)", identifier: "Mac15,6", hasBattery: true)
        XCTAssertEqual(pro.shortName, "MacBook Pro")
        XCTAssertEqual(pro.screenInches, 14)
        XCTAssertEqual(MacModel(name: "iMac (21.5-inch, 2017)", identifier: "iMac18,1", hasBattery: false).screenInches, 21)
        let mini = MacModel(name: nil, identifier: "Macmini8,1", hasBattery: false)
        XCTAssertEqual(mini.shortName, "Mac mini")
        XCTAssertNil(mini.screenInches)
        XCTAssertNil(MacModel(name: nil, identifier: "Mac99,1", hasBattery: false).shortName)
    }

    private func status() -> HostStatus {
        HostStatus(batteryPercent: nil, charging: nil, onACPower: true, diskFreeBytes: 1, diskTotalBytes: 2,
                   uptimeSeconds: 3, macOSVersion: "27.0.0", screenLocked: false, keepingAwake: false)
    }

    func testOldAndNewVersionsUnderstandEachOther() throws {
        var s = status()
        s.model = MacModel(name: "Mac mini (2024)", identifier: "Mac16,10", hasBattery: false)
        let data = try JSONEncoder().encode(s)
        XCTAssertEqual(try JSONDecoder().decode(HostStatus.self, from: data), s)

        // From an older Mac: no model.
        var json = try JSONSerialization.jsonObject(with: data) as! [String: Any]
        json["model"] = nil
        XCTAssertNil(try JSONDecoder().decode(HostStatus.self, from: JSONSerialization.data(withJSONObject: json)).model)

        // To an older phone, which knows only these fields: the new one is passed over.
        struct OldStatus: Decodable { var onACPower: Bool; var macOSVersion: String }
        XCTAssertEqual(try JSONDecoder().decode(OldStatus.self, from: data).macOSVersion, "27.0.0")
    }

    /// Whatever a later version puts there, the rest of the status (and the saved Macs) stays readable.
    func testUnknownModelNeverFails() throws {
        var json = try JSONSerialization.jsonObject(with: JSONEncoder().encode(status())) as! [String: Any]
        for odd in [["family": "macCube", "name": "Mac Cube (2031)", "identifier": "Mac40,1"], ["family": 7, "name": [1]],
                    [String: Any](), "text", 5, [1, 2]] as [Any] {
            json["model"] = odd
            let back = try JSONDecoder().decode(HostStatus.self, from: JSONSerialization.data(withJSONObject: json))
            XCTAssertEqual(back.model?.family, .unknown)
            XCTAssertEqual(back.uptimeSeconds, 3)
        }
    }

    func testShape() {
        func shape(_ name: String?, _ id: String, battery: Bool = false, screen: Bool = false) -> MacModel.Shape {
            MacModel(name: name, identifier: id, hasBattery: battery, hasOwnScreen: screen).shape
        }
        XCTAssertEqual(shape("MacBook Pro (14-inch, Nov 2023)", "Mac15,6"), .pro14)
        XCTAssertEqual(shape("MacBook Pro (16-inch, 2024)", "Mac16,5"), .pro16)
        XCTAssertEqual(shape("MacBook Pro (16-inch, 2030)", "Mac99,5"), .pro16)   // not in the table: the name tells
        XCTAssertEqual(shape("MacBook Pro (13-inch, M2, 2022)", "Mac14,7"), .pro13)
        XCTAssertEqual(shape(nil, "MacBookPro16,1"), .pro16Old)
        XCTAssertEqual(shape(nil, "MacBookPro18,3"), .pro14)
        XCTAssertEqual(shape("MacBook Air (M1, 2020)", "MacBookAir10,1"), .airOld)
        XCTAssertEqual(shape("MacBook Air (13-inch, M4, 2025)", "Mac16,12"), .air13)
        XCTAssertEqual(shape("MacBook Neo", "Mac17,5"), .neo)
        XCTAssertEqual(shape("MacBook Neo (2028)", "Mac99,7"), .neo)
        XCTAssertEqual(shape("iMac (24-inch, 2024)", "Mac16,2"), .iMac)
        XCTAssertEqual(shape("iMac (24-inch, M1, 2021)", "iMac21,1"), .iMac)
        XCTAssertEqual(shape(nil, "iMac20,1"), .iMacOld)
        XCTAssertEqual(shape("MacBook Air (15-inch, M3, 2024)", "Mac15,13"), .air15)
        XCTAssertEqual(shape("Mac mini (2024)", "Mac16,10"), .mini)
        XCTAssertEqual(shape("Mac mini (2023)", "Mac14,3"), .miniOld)
        XCTAssertEqual(shape(nil, "Macmini8,1"), .miniOld)
        XCTAssertEqual(shape(nil, "Mac99,1", battery: true, screen: true), .air13)
        XCTAssertEqual(shape(nil, "Mac99,1", screen: true), .iMac)
        XCTAssertEqual(shape(nil, "Mac99,1"), .mini)
        XCTAssertEqual(MacModel(name: nil, identifier: "MacBookPro17,1", hasBattery: true).inches, 13)

        XCTAssertEqual(MacModel.Shape(guessedFrom: "Pat’s MacBook Pro"), .pro14)
        XCTAssertEqual(MacModel.Shape(guessedFrom: "Mac mini ที่บ้าน"), .mini)
        XCTAssertNil(MacModel.Shape(guessedFrom: "เครื่องทำงาน"))
    }

    func testFinish() throws {
        // macOS's names for the Macs, as they are in its list.
        for (type, finish) in [("macbookpro-14-late-2023-2-space-black", MacFinish.spaceBlack), ("macbookpro-14-2021-space-gray", .spaceGray),
                               ("macbookair-13-2022-stardust", .starlight), ("macbookair-13-2025-sky-blue", .skyBlue),
                               ("macbookair-late-2020-gold", .gold), ("macbook-retina-rose-gold-2017", .roseGold),
                               ("macbookpro-13-retina-touchid-silver-late-2020", .silver), ("imac-2021-red", .pink), ("imac-2024-blue", .blue),
                               ("macbookneo-2026-citrus", .citrus)] {
            XCTAssertEqual(MacFinish(typeName: "com.apple." + type), finish, type)
        }
        for none in ["com.apple.macbookpro-14-late-2023-2", "com.apple.macpro-2023-rackmount", "com.apple.macstudio-2025", ""] {
            XCTAssertNil(MacFinish(typeName: none), none)
        }
        func finish(_ name: String?, _ id: String, _ color: String? = nil) -> MacFinish? {
            MacModel(name: name, identifier: id, hasBattery: false, color: color).finish
        }
        XCTAssertEqual(finish("MacBook Pro (14-inch, Nov 2023)", "Mac15,6", "space-black"), .spaceBlack)
        XCTAssertNil(finish("MacBook Pro (14-inch, Nov 2023)", "Mac15,6"))              // an older Mac app: it doesn't say
        XCTAssertNil(finish("MacBook Air (13-inch, 2031)", "Mac40,1", "sunset"))        // a colour from after this version
        XCTAssertEqual(finish("Mac mini (2024)", "Mac16,10"), .silver)                  // made in one colour only
        XCTAssertEqual(finish(nil, "Macmini8,1"), .spaceGray)
        XCTAssertNil(finish(nil, "Mac99,1"))

        // Sent, kept, and passed over by versions that don't know it.
        var s = status()
        s.model = MacModel(name: "MacBook Pro (14-inch, Nov 2023)", identifier: "Mac15,6", hasBattery: true, color: "space-black")
        let data = try JSONEncoder().encode(s)
        XCTAssertEqual(try JSONDecoder().decode(HostStatus.self, from: data).model?.finish, .spaceBlack)
        struct OldModel: Decodable { var family: String; var name: String?; var identifier: String }
        struct OldStatus: Decodable { var model: OldModel }
        XCTAssertEqual(try JSONDecoder().decode(OldStatus.self, from: data).model.identifier, "Mac15,6")
        var json = try JSONSerialization.jsonObject(with: data) as! [String: Any]
        json["model"] = ["family": "macBookPro", "identifier": "Mac15,6", "color": 9] as [String: Any]
        let odd = try JSONDecoder().decode(HostStatus.self, from: JSONSerialization.data(withJSONObject: json)).model
        XCTAssertEqual(odd?.family, .macBookPro)
        XCTAssertNil(odd?.finish)
    }

    func testLight() throws {
        let colors = (0..<12).map { 0x102030 + $0 * 0x080808 }
        var s = status()
        s.light = MacLight(colors: colors)
        XCTAssertEqual(try JSONDecoder().decode(HostStatus.self, from: JSONEncoder().encode(s)).light?.colors, colors)
        XCTAssertNil(MacLight(colors: Array(repeating: 0x050505, count: 12)))   // almost black: no light
        XCTAssertNil(MacLight(colors: [1, 2, 3]))
        var json = try JSONSerialization.jsonObject(with: JSONEncoder().encode(s)) as! [String: Any]
        for odd in ["blue", [1, 2], ["a": 1], 7] as [Any] {
            json["light"] = odd
            let back = try JSONDecoder().decode(HostStatus.self, from: JSONSerialization.data(withJSONObject: json))
            XCTAssertEqual(back.light?.isValid, false)
            XCTAssertEqual(back.uptimeSeconds, 3)
        }
    }
}

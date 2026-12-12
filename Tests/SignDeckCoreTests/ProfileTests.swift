import XCTest
@testable import SignDeckCore

final class ProfileTests: XCTestCase {
    func testExtractsPlistFromCMSEnvelope() throws {
        let data = Fixture.mobileprovision(Fixture.profilePlist())
        let xml = try XCTUnwrap(ProvisioningProfile.extractPlistData(from: data))
        XCTAssertTrue(String(decoding: xml, as: UTF8.self).hasPrefix("<?xml"))
        XCTAssertTrue(String(decoding: xml, as: UTF8.self).hasSuffix("</plist>"))
    }

    func testParsesFields() throws {
        let p = try ProvisioningProfile(data: Fixture.mobileprovision(Fixture.profilePlist()))
        XCTAssertEqual(p.name, "SignDeck Test Profile")
        XCTAssertEqual(p.teamID, "TEAMID1234")
        XCTAssertEqual(p.teamName, "Test Team")
        XCTAssertEqual(p.applicationIdentifier, "TEAMID1234.*")
        XCTAssertTrue(p.isWildcard)
        XCTAssertEqual(p.developerCertificates.count, 1)
        XCTAssertEqual(p.provisionedDevices.count, 1)
        XCTAssertFalse(p.isExpired())
        XCTAssertTrue(p.contains(device: "00008101-000000000000001e"))
        XCTAssertTrue(p.entitlementsXML.contains("application-identifier"))
    }

    func testProfileKinds() throws {
        XCTAssertEqual(try ProvisioningProfile(plist: Fixture.profilePlist()).kind, .development)
        XCTAssertEqual(try ProvisioningProfile(plist: Fixture.profilePlist(getTaskAllow: false)).kind, .adHoc)
        XCTAssertEqual(try ProvisioningProfile(plist: Fixture.profilePlist(devices: nil, getTaskAllow: false)).kind, .distribution)
        XCTAssertEqual(try ProvisioningProfile(plist: Fixture.profilePlist(devices: nil, allDevices: true)).kind, .enterprise)
    }

    func testExpiredProfile() throws {
        let p = try ProvisioningProfile(plist: Fixture.profilePlist(expires: Date(timeIntervalSinceNow: -60)))
        XCTAssertTrue(p.isExpired())
    }

    func testRejectsNonProfile() {
        XCTAssertThrowsError(try ProvisioningProfile(data: Data("hello world".utf8)))
        let bad = Data("<?xml version=\"1.0\"?><plist><string>x</string></plist>".utf8)
        XCTAssertThrowsError(try ProvisioningProfile(data: bad))
    }

    func testEntitlementsResolveWildcards() throws {
        let p = try ProvisioningProfile(plist: Fixture.profilePlist())
        let e = EntitlementsBuilder.build(profile: p.entitlements, bundleID: "com.example.demo.clone", teamID: p.teamID)
        XCTAssertEqual(e["application-identifier"] as? String, "TEAMID1234.com.example.demo.clone")
        XCTAssertEqual(e["keychain-access-groups"] as? [String], ["TEAMID1234.com.example.demo.clone", "com.apple.token"])
        XCTAssertEqual(e["get-task-allow"] as? Bool, true)
        let xml = String(decoding: try EntitlementsBuilder.xmlData(e), as: UTF8.self)
        XCTAssertTrue(xml.contains("TEAMID1234.com.example.demo.clone"))
    }

    func testExplicitAppIDUnchanged() {
        let e = EntitlementsBuilder.build(profile: ["application-identifier": "T.com.x.y"], bundleID: "com.other", teamID: "T")
        XCTAssertEqual(e["application-identifier"] as? String, "T.com.x.y")
    }
}

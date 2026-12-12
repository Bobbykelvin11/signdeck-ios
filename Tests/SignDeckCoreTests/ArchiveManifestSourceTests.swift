import XCTest
@testable import SignDeckCore

final class ArchiveTests: XCTestCase {
    func testZipRoundTripKeepsFilesModesAndSymlinks() throws {
        let fm = FileManager.default
        let root = Fixture.tempDir()
        let app = Fixture.makeApp(in: root)
        let exe = app.appendingPathComponent("Demo")
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: exe.path)
        let big = Data((0..<300_000).map { UInt8(truncatingIfNeeded: $0 &* 31) })
        try big.write(to: app.appendingPathComponent("big.bin"))
        try fm.createSymbolicLink(atPath: app.appendingPathComponent("link.bin").path, withDestinationPath: "big.bin")

        let ipa = root.appendingPathComponent("Demo.ipa")
        let written = try IPAArchive.pack(root: root, to: ipa)
        XCTAssertGreaterThan(written, 8)

        let out = Fixture.tempDir()
        let read = try IPAArchive.extract(ipa: ipa, to: out)
        XCTAssertEqual(read, written)
        let app2 = try XCTUnwrap(IPAInspector.findApp(in: out))
        XCTAssertEqual(try Data(contentsOf: app2.appendingPathComponent("big.bin")), big)
        XCTAssertEqual(try Data(contentsOf: app2.appendingPathComponent("Info.plist")), try Data(contentsOf: app.appendingPathComponent("Info.plist")))
        let perms = try fm.attributesOfItem(atPath: app2.appendingPathComponent("Demo").path)[.posixPermissions] as? NSNumber
        XCTAssertEqual(perms?.intValue ?? 0 & 0o777, 0o755)
        XCTAssertEqual(try fm.destinationOfSymbolicLink(atPath: app2.appendingPathComponent("link.bin").path), "big.bin")
        XCTAssertTrue(fm.fileExists(atPath: app2.appendingPathComponent("PlugIns/Widget.appex/Info.plist").path))

        let entry = IPAArchive.readEntry(ipa: ipa, name: "Payload/Demo.app/Info.plist")
        XCTAssertNotNil(entry)
        XCTAssertEqual(try InfoPlist(data: entry!).bundleIdentifier, "com.example.demo")
    }

    func testRejectsGarbage() throws {
        let root = Fixture.tempDir()
        let bad = root.appendingPathComponent("bad.ipa")
        try Data("not a zip".utf8).write(to: bad)
        XCTAssertThrowsError(try IPAArchive.extract(ipa: bad, to: root.appendingPathComponent("out")))
    }
}

final class MachOTests: XCTestCase {
    func testThinArm64() {
        let info = MachOInspector.inspect(data: Fixture.machO64(arch: 0x0100000C, libs: ["@rpath/A.framework/A", "/usr/lib/libz.1.dylib"]))
        XCTAssertEqual(info?.architectures, ["arm64"])
        XCTAssertEqual(info?.linkedLibraries, ["@rpath/A.framework/A", "/usr/lib/libz.1.dylib"])
        XCTAssertEqual(info?.isEncrypted, false)
    }

    func testFatBinary() {
        let a = Fixture.machO64(arch: 0x0100000C, libs: ["/x"])
        let b = Fixture.machO64(arch: 0x0100000C, sub: 2, libs: ["/y"])
        var d = Data()
        d.appendBE(0xCAFEBABE); d.appendBE(2)
        let off1: UInt32 = 4096, off2 = off1 + UInt32(a.count)
        d.appendBE(0x0100000C); d.appendBE(0); d.appendBE(off1); d.appendBE(UInt32(a.count)); d.appendBE(12)
        d.appendBE(0x0100000C); d.appendBE(2); d.appendBE(off2); d.appendBE(UInt32(b.count)); d.appendBE(12)
        d.append(Data(repeating: 0, count: Int(off1) - d.count))
        d.append(a); d.append(b)
        let info = MachOInspector.inspect(data: d)
        XCTAssertEqual(info?.architectures, ["arm64", "arm64e"])
        XCTAssertEqual(info?.linkedLibraries, ["/x"])
        XCTAssertTrue(MachOInspector.isMachO(d))
        XCTAssertFalse(MachOInspector.isMachO(Data("PK".utf8)))
    }
}

final class ManifestTests: XCTestCase {
    func testManifestXML() throws {
        let ipa = URL(string: "http://127.0.0.1:8173/app.ipa")!
        let icon = URL(string: "http://127.0.0.1:8173/icon.png")!
        let data = try InstallManifest.xml(ipaURL: ipa, bundleID: "com.example.demo", version: "2.0", title: "Demo & Co", displayImageURL: icon)
        let s = String(decoding: data, as: UTF8.self)
        XCTAssertTrue(s.contains("software-package"))
        XCTAssertTrue(s.contains("Demo &amp; Co"))
        let obj = try XCTUnwrap(PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any])
        let item = try XCTUnwrap((obj["items"] as? [[String: Any]])?.first)
        let assets = try XCTUnwrap(item["assets"] as? [[String: Any]])
        XCTAssertEqual(assets.first?["url"] as? String, ipa.absoluteString)
        XCTAssertEqual(assets.last?["kind"] as? String, "display-image")
        let meta = try XCTUnwrap(item["metadata"] as? [String: Any])
        XCTAssertEqual(meta["bundle-identifier"] as? String, "com.example.demo")
        XCTAssertEqual(meta["bundle-version"] as? String, "2.0")
        XCTAssertEqual(meta["kind"] as? String, "software")
    }

    func testInstallURLs() throws {
        let m = URL(string: "https://example.com/m.plist?a=1&b=2")!
        let u = try XCTUnwrap(InstallManifest.installURL(manifestURL: m))
        XCTAssertEqual(u.absoluteString, "itms-services://?action=download-manifest&url=https%3A%2F%2Fexample.com%2Fm.plist%3Fa%3D1%26b%3D2")
        let relay = InstallManifest.relayManifestURL(template: "https://relay.example/m?url={url}", localManifest: URL(string: "http://127.0.0.1:8173/manifest.plist")!)
        XCTAssertEqual(relay?.absoluteString, "https://relay.example/m?url=http%3A%2F%2F127.0.0.1%3A8173%2Fmanifest.plist")
        XCTAssertNil(InstallManifest.relayManifestURL(template: "http://insecure/{url}", localManifest: m))
    }
}

final class SourceTests: XCTestCase {
    let json = """
    {
      "name": "Example Source",
      "identifier": "com.example.source",
      "subtitle": "Open-source apps",
      "iconURL": "https://example.com/icon.png",
      "apps": [
        {
          "name": "TopLevel App",
          "bundleIdentifier": "com.example.top",
          "developerName": "Dev One",
          "version": "1.2",
          "downloadURL": "https://example.com/top.ipa",
          "localizedDescription": "Has a top-level downloadURL",
          "iconURL": "https://example.com/top.png",
          "size": 1234
        },
        {
          "name": "Versions App",
          "bundleIdentifier": "com.example.versions",
          "developerName": "Dev Two",
          "iconURL": "https://example.com/v.png",
          "localizedDescription": "Only has versions[]",
          "versions": [
            {"version": "3.0", "date": "2026-11-01", "downloadURL": "https://example.com/v3.ipa", "size": 99},
            {"version": "2.0", "downloadURL": "https://example.com/v2.ipa"}
          ]
        },
        { "bundleIdentifier": "broken.no.name" },
        { "name": "Numeric Version", "bundleIdentifier": "com.example.num", "version": 2, "downloadURL": "https://example.com/n.ipa" }
      ],
      "news": []
    }
    """

    func testParsesAltStoreSource() throws {
        let src = try AppSource.parse(Data(json.utf8), sourceURL: URL(string: "https://example.com/apps.json"))
        XCTAssertEqual(src.name, "Example Source")
        XCTAssertEqual(src.identifier, "com.example.source")
        XCTAssertEqual(src.iconURL?.absoluteString, "https://example.com/icon.png")
        XCTAssertEqual(src.apps.count, 4, "an app with no name falls back to its bundle ID instead of being dropped")
        XCTAssertEqual(src.apps[2].name, "broken.no.name")
        XCTAssertEqual(src.id, "https://example.com/apps.json")

        let top = src.apps[0]
        XCTAssertEqual(top.resolvedDownloadURL?.absoluteString, "https://example.com/top.ipa")
        XCTAssertEqual(top.resolvedVersion, "1.2")
        XCTAssertEqual(top.developerName, "Dev One")
        XCTAssertEqual(top.resolvedSize, 1234)

        let v = src.apps[1]
        XCTAssertNil(v.downloadURL)
        XCTAssertEqual(v.resolvedDownloadURL?.absoluteString, "https://example.com/v3.ipa")
        XCTAssertEqual(v.resolvedVersion, "3.0")
        XCTAssertEqual(v.resolvedSize, 99)
        XCTAssertEqual(v.versions.count, 2)

        XCTAssertEqual(src.apps[3].resolvedVersion, "2.0")
        XCTAssertTrue(v.matches("dev two"))
        XCTAssertFalse(v.matches("zzz"))
    }

    func testRejectsNonSourceJSON() {
        XCTAssertThrowsError(try AppSource.parse(Data("[1,2,3]".utf8)))
        XCTAssertThrowsError(try AppSource.parse(Data("{\"foo\": 1}".utf8)))
    }

    func testURLNormalizer() {
        XCTAssertEqual(SourceURLNormalizer.normalize(" apps.example.com/repo.json ")?.absoluteString, "https://apps.example.com/repo.json")
        XCTAssertEqual(SourceURLNormalizer.normalize("altstore://source?url=https%3A%2F%2Fa.example.com%2Fx.json")?.absoluteString, "https://a.example.com/x.json")
        XCTAssertNil(SourceURLNormalizer.normalize("not a url"))
        XCTAssertNil(SourceURLNormalizer.normalize(""))
    }

    func testDefaultSourcesAreHTTPS() {
        XCTAssertGreaterThanOrEqual(DefaultSources.urls.count, 5)
        XCTAssertLessThanOrEqual(DefaultSources.urls.count, 10)
        for u in DefaultSources.urls { XCTAssertNotNil(SourceURLNormalizer.normalize(u)); XCTAssertTrue(u.hasPrefix("https://")) }
        XCTAssertEqual(Set(DefaultSources.urls).count, DefaultSources.urls.count)
    }
}

final class PickKindTests: XCTestCase {
    func testAcceptsRightExtensions() {
        XCTAssertNil(PickKind.ipa.validationError(forFileName: "My App.IPA"))
        XCTAssertNil(PickKind.p12.validationError(forFileName: "cert.p12"))
        XCTAssertNil(PickKind.p12.validationError(forFileName: "cert.pfx"))
        XCTAssertNil(PickKind.mobileprovision.validationError(forFileName: "Dev.mobileprovision"))
        XCTAssertNil(PickKind.dylib.validationError(forFileName: "Tweak.dylib"))
        XCTAssertNil(PickKind.dylib.validationError(forFileName: "Kit.framework"))
    }

    func testWrongFileGivesClearMessage() throws {
        let m = try XCTUnwrap(PickKind.p12.validationError(forFileName: "profile.mobileprovision"))
        XCTAssertTrue(m.contains("profile.mobileprovision"))
        XCTAssertTrue(m.contains(".p12"))
        XCTAssertNotNil(PickKind.ipa.validationError(forFileName: "photo.png"))
        XCTAssertNotNil(PickKind.mobileprovision.validationError(forFileName: "noextension"))
    }
}

final class SourceQuirkTests: XCTestCase {
    func parse(_ s: String) throws -> AppSource { try AppSource.parse(Data(s.utf8), sourceURL: URL(string: "https://x.example/a.json")) }

    func testSizeAsIntStringDoubleOrMissing() throws {
        let src = try parse("""
        {"name":"S","apps":[
         {"name":"A","bundleIdentifier":"a","size":1234,"downloadURL":"https://e.com/a.ipa"},
         {"name":"B","bundleIdentifier":"b","size":"5678","downloadURL":"https://e.com/b.ipa"},
         {"name":"C","bundleIdentifier":"c","size":99.0,"downloadURL":"https://e.com/c.ipa"},
         {"name":"D","bundleIdentifier":"d","downloadURL":"https://e.com/d.ipa"},
         {"name":"E","bundleIdentifier":"e","versions":[{"version":"1","size":"42","downloadURL":"https://e.com/e.ipa"}]}
        ]}
        """)
        XCTAssertEqual(src.apps.map { $0.resolvedSize }, [1234, 5678, 99, nil, 42])
        XCTAssertEqual(src.apps.count, 5)
    }

    func testScreenshotsAndOddFieldsAreIgnored() throws {
        let src = try parse("""
        {"name":"S","apps":[
         {"name":"A","bundleIdentifier":"a","screenshotURLs":["https://e.com/1.png"],"screenshots":{"iphone":[{"imageURL":"https://e.com/2.png"}]},
          "version":1.5,"iconURL":"","downloadURL":"https://e.com/a.ipa","permissions":{"x":1},"beta":true},
         {"name":"B","bundleIdentifier":"b","screenshots":[{"imageURL":"https://e.com/3.png","width":1}],"versions":[{"version":"2","downloadURL":"https://e.com/b.ipa","date":null}]},
         {"bundleIdentifier":"only.bundle","downloadURL":"https://e.com/c.ipa"}
        ]}
        """)
        XCTAssertEqual(src.apps.count, 3)
        XCTAssertEqual(src.apps[0].resolvedVersion, "1.5")
        XCTAssertNil(src.apps[0].iconURL)
        XCTAssertEqual(src.apps[1].resolvedDownloadURL?.absoluteString, "https://e.com/b.ipa")
        XCTAssertEqual(src.apps[2].name, "only.bundle")
    }

    func testVersionsWithoutTopLevelURLAndNulls() throws {
        let src = try parse("""
        {"name":"S","apps":[{"name":"A","bundleIdentifier":"a","developerName":null,"versions":[
          {"version":"3","downloadURL":null},{"version":"2","downloadURL":"https://e.com/2.ipa"}]}]}
        """)
        XCTAssertEqual(src.apps[0].resolvedDownloadURL?.absoluteString, "https://e.com/2.ipa")
    }

    func testSafetyHidesModdedAndClosedAppCopies() throws {
        let src = try parse("""
        {"name":"S","apps":[
         {"name":"Delta","bundleIdentifier":"com.rileytestut.Delta","downloadURL":"https://e.com/d.ipa"},
         {"name":"Spotify++","bundleIdentifier":"com.x.spotifypp","downloadURL":"https://e.com/s.ipa"},
         {"name":"My Player","bundleIdentifier":"com.spotify.client","downloadURL":"https://e.com/p.ipa"},
         {"name":"Cool Thing","subtitle":"Cracked premium unlocked","bundleIdentifier":"cool","downloadURL":"https://e.com/c.ipa"},
         {"name":"appdb","bundleIdentifier":"ac.appdb","downloadURL":"https://e.com/a.ipa"},
         {"name":"Aidoku","bundleIdentifier":"app.aidoku.Aidoku","downloadURL":"https://e.com/ai.ipa"}
        ]}
        """)
        XCTAssertEqual(src.apps.map { $0.name }, ["Delta", "Aidoku"])
        XCTAssertEqual(src.hiddenCount, 4)
    }

    func testStarterSourcesAreCleanHTTPSAndBounded() {
        XCTAssertTrue((6...10).contains(DefaultSources.entries.count))
        let all = DefaultSources.urls.joined(separator: " ").lowercased()
        for bad in ["apptesters", "cypwn", "wuxu", "quantumsource++", "uyou"] { XCTAssertFalse(all.contains(bad)) }
    }
}

final class LocalInstallTests: XCTestCase {
    func testLinksAndItmsURL() throws {
        let l = LocalInstallLinks(httpPort: 5000, httpsPort: 5001)
        XCTAssertEqual(l.manifestURL.absoluteString, "https://127.0.0.1:5001/manifest.plist")
        XCTAssertEqual(l.ipaURL.absoluteString, "https://127.0.0.1:5001/app.ipa")
        XCTAssertEqual(l.installPageURL.absoluteString, "http://127.0.0.1:5000/install")
        XCTAssertEqual(l.trustProfileURL.absoluteString, "http://127.0.0.1:5000/trust.mobileconfig")
        let itms = try XCTUnwrap(l.itmsURL).absoluteString
        XCTAssertEqual(itms, "itms-services://?action=download-manifest&url=https%3A%2F%2F127.0.0.1%3A5001%2Fmanifest.plist")
    }

    func testInstallPageRedirectsToItmsServicesAndEscapes() throws {
        let l = LocalInstallLinks(httpPort: 1, httpsPort: 2)
        let html = try XCTUnwrap(l.installPageHTML(appName: "A<b>\"&"))
        XCTAssertTrue(html.contains("window.location=\"itms-services://?action=download-manifest&url="))
        XCTAssertTrue(html.contains("href=\"itms-services://?action=download-manifest&amp;url="))
        XCTAssertFalse(html.contains("A<b>"))
        XCTAssertTrue(html.contains("A&lt;b&gt;&quot;&amp;"))
    }

    func testTrustProfileIsAValidRootPayload() throws {
        let der = Data((0..<300).map { UInt8($0 % 251) })
        let data = try LocalTrustProfile.mobileconfig(caDER: der, caName: "SignDeck Local CA ABC123")
        let plist = try XCTUnwrap(PropertyListSerialization.propertyList(from: data, options: [], format: nil) as? [String: Any])
        XCTAssertEqual(plist["PayloadType"] as? String, "Configuration")
        let content = try XCTUnwrap(plist["PayloadContent"] as? [[String: Any]])
        XCTAssertEqual(content.count, 1)
        XCTAssertEqual(content[0]["PayloadType"] as? String, "com.apple.security.root")
        XCTAssertEqual(content[0]["PayloadContent"] as? Data, der)
        let u1 = try XCTUnwrap(plist["PayloadUUID"] as? String)
        let again = try LocalTrustProfile.mobileconfig(caDER: der, caName: "x")
        let p2 = try XCTUnwrap(PropertyListSerialization.propertyList(from: again, options: [], format: nil) as? [String: Any])
        XCTAssertEqual(p2["PayloadUUID"] as? String, u1, "same CA gives the same profile UUID")
        XCTAssertNotNil(UUID(uuidString: u1))
        XCTAssertNotEqual(u1, content[0]["PayloadUUID"] as? String)
    }

    func testManifestPointsAtHTTPSLoopback() throws {
        let l = LocalInstallLinks(httpPort: 1, httpsPort: 2)
        let data = try InstallManifest.xml(ipaURL: l.ipaURL, bundleID: "com.x.y", version: "1.2", title: "X", displayImageURL: l.iconURL, fullSizeImageURL: l.iconURL)
        let s = String(decoding: data, as: UTF8.self)
        XCTAssertTrue(s.contains("https://127.0.0.1:2/app.ipa"))
        XCTAssertTrue(s.contains("software-package"))
    }
}

